import AppKit
import Foundation
import WebKit

// MARK: - PDFExporter

/// Converts HTML content to a paginated PDF using WKWebView.
///
/// Must run on the main actor — WKWebView is a UIKit/AppKit-backed view
/// and is not safe to use off the main thread.
///
/// Usage:
/// ```swift
/// try await PDFExporter.export(htmlString: myHTML, to: outputURL)
/// ```
@MainActor
final class PDFExporter {

    // MARK: - Errors

    enum PDFExportError: Error, LocalizedError {
        case loadFailed(String)
        case renderFailed(String)
        case timeout

        var errorDescription: String? {
            switch self {
            case .loadFailed(let detail):
                return "PDF export failed during HTML load: \(detail)"
            case .renderFailed(let detail):
                return "PDF export failed during render: \(detail)"
            case .timeout:
                return "PDF export timed out while WKWebView loaded or printed the report."
            }
        }
    }

    // MARK: - Public API

    /// How long each phase of an export may take before it fails with `.timeout`.
    struct PrintLimits: Sendable {
        var load: Duration
        var print: Duration

        static let standard = PrintLimits(load: .seconds(10), print: .seconds(120))
    }

    /// Starts `operation` for `window` and arranges for `delegate` to be messaged when it ends.
    /// WebKit's print runs modally for a window; a test supplies a step of its own.
    typealias PrintStep = @MainActor (NSPrintOperation, NSWindow, PrintDelegate) -> Void

    static let modalPrintStep: PrintStep = { operation, window, delegate in
        operation.runModal(
            for: window, delegate: delegate,
            didRun: #selector(PrintDelegate.printOperationDidRun(_:success:contextInfo:)),
            contextInfo: nil)
    }

    /// Export an HTML string to a PDF file at `outputURL`.
    ///
    /// - Parameters:
    ///   - htmlString: Complete HTML document content.
    ///   - outputURL: Destination file URL. Parent directory is created if absent.
    ///   - paperSize: PDF page size in points. Defaults to US Letter (8.5×11 in at 72 dpi).
    ///   - limits: How long WebKit may take to load the HTML and to print it.
    ///   - render: Prints the HTML to PDF bytes. WebKit (under `limits`) unless a test supplies
    ///     bytes; whatever it returns goes through `writePDF`, so a refused print creates nothing.
    static func export(
        htmlString: String,
        to outputURL: URL,
        paperSize: CGSize = CGSize(width: 612, height: 792),
        limits: PrintLimits = .standard,
        render: ((String, CGSize) async throws -> Data)? = nil
    ) async throws {
        let data: Data
        if let render {
            data = try await render(htmlString, paperSize)
        } else {
            data = try await printToPDF(htmlString, paperSize, limits: limits)
        }
        try writePDF(data: data, to: outputURL)
    }

    static func printToPDF(
        _ htmlString: String,
        _ paperSize: CGSize,
        limits: PrintLimits = .standard,
        printStep: @escaping PrintStep = PDFExporter.modalPrintStep
    ) async throws -> Data {
        let coordinator = Coordinator(paperSize: paperSize, limits: limits, printStep: printStep)
        // The coordinator lives until `render` returns; the compiler's lifetime check otherwise
        // calls the weak capture in `render` always-nil, depending on an unrelated expression.
        defer { withExtendedLifetime(coordinator) {} }
        return try await coordinator.render(htmlString: htmlString, baseURL: nil)
    }

    /// WebKit reports a print as done when it stalls under load too, so the bytes it left are
    /// checked before they become the report: not empty, and a `%PDF-` header.
    /// shortcut: a truncated file that still has the header passes; a page-count or `%%EOF`
    /// check needs its own design, once we know what a stalled print leaves.
    nonisolated static func requirePDF(_ data: Data) throws {
        if data.isEmpty {
            throw PDFExportError.renderFailed("the print operation wrote an empty file")
        }
        if !data.starts(with: Data("%PDF-".utf8)) {
            throw PDFExportError.renderFailed("the print operation wrote a file that is not a PDF")
        }
    }

    // MARK: - Helpers

    /// The print file holds the report's data, so a removal that fails for any reason other than
    /// the file being gone (the common case once `finish` has removed it) is logged. The line
    /// carries no folder.
    static func removePrintFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError
            where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        } catch {
            AppLogger.event(.report, .notice, "PDF print file not removed: \(error.englishDescription)")
        }
    }

    /// The one place a PDF reaches the destination: nothing is created or replaced unless the
    /// bytes pass `requirePDF`.
    static func writePDF(data: Data, to outputURL: URL) throws {
        try requirePDF(data)
        try ReportWriteFailure.naming(outputURL) {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: outputURL, options: .atomic)
        }
    }
}

// MARK: - PrintDelegate

/// What AppKit messages when a print operation ends. AppKit keeps its delegate unretained, and
/// the operation can end long after the export gave up on it (a timeout), so this object holds
/// itself until that one message. If the message never comes, this code keeps this object, its
/// closure (which reaches the coordinator only weakly) and a file URL; the operation, and the
/// print view and window it holds, are AppKit's, and a file it wrote stays in the temp folder.
@MainActor
final class PrintDelegate: NSObject {
    private let printURL: URL
    private let ended: @MainActor (Bool) -> Void
    private var heldUntilRun: PrintDelegate?

    init(printURL: URL, ended: @escaping @MainActor (Bool) -> Void) {
        self.printURL = printURL
        self.ended = ended
        super.init()
        heldUntilRun = self
    }

    /// AppKit calls this on the print operation's own thread, not the main one.
    @objc nonisolated func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in
            heldUntilRun = nil
            ended(success)
            // A print that ends after its timeout still writes its file.
            PDFExporter.removePrintFile(printURL)
        }
    }
}

// MARK: - Coordinator

/// Owns the WKWebView for one export: loads the HTML, then prints it to a PDF file through
/// WebKit's print operation, which paginates the whole document and applies the page's print
/// CSS and page breaks. (`createPDF` captures one rect, which held only the first page.)
///
/// The webview and its window must be retained for the full load and print cycle.
@MainActor
private final class Coordinator: NSObject, WKNavigationDelegate {

    /// Margin on every side of a page: half an inch.
    static let pageMargin: CGFloat = 36

    private let paperSize: CGSize
    private let limits: PDFExporter.PrintLimits
    private let printStep: PDFExporter.PrintStep
    private let printURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("jamf_report_print_\(UUID().uuidString).pdf")
    private var webView: WKWebView?
    /// WebKit runs a WKWebView print operation only modally for a window. It is never shown.
    private var window: NSWindow?
    private var continuation: CheckedContinuation<Data, Error>?
    private var timeoutTask: Task<Void, Never>?

    init(
        paperSize: CGSize,
        limits: PDFExporter.PrintLimits,
        printStep: @escaping PDFExporter.PrintStep
    ) {
        self.paperSize = paperSize
        self.limits = limits
        self.printStep = printStep
    }

    /// Load `htmlString` and print it to PDF data.
    func render(htmlString: String, baseURL: URL?) async throws -> Data {
        return try await withCheckedThrowingContinuation { [weak self] continuation in
            guard let self else {
                continuation.resume(throwing: PDFExporter.PDFExportError.renderFailed("coordinator deallocated"))
                return
            }
            self.continuation = continuation

            // P9-A-04: the PDF surface only rasterizes the report's own static
            // HTML/CSS, so JavaScript is off at the per-page preferences level
            // and the navigation delegate below cancels every navigation other
            // than the initial about:blank load. Subresource loads (an absolute
            // <img src> or CSS url()) are not navigations and are not filtered;
            // the report escapes every inserted value and loads nothing remote,
            // which is what keeps the renderer offline.
            let prefs = WKWebpagePreferences()
            prefs.allowsContentJavaScript = false
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences = prefs
            // The report's bars and severity pills are backgrounds, which printing leaves out
            // by default.
            config.preferences.shouldPrintBackgrounds = true
            // The delegate allows only `about:` (the initial loadHTMLString) and
            // cancels the rest; with JS off and a nil baseURL, nothing in the
            // report can navigate the view anywhere.
            let frame = CGRect(origin: .zero, size: paperSize)
            let wv = WKWebView(frame: frame, configuration: config)
            wv.navigationDelegate = self
            let window = NSWindow(contentRect: frame, styleMask: [.borderless],
                                  backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = wv
            self.webView = wv
            self.window = window

            self.arm(limits.load)
            wv.loadHTMLString(htmlString, baseURL: baseURL)
        }
    }

    /// Fails the export with `.timeout` after `limit`, replacing any earlier limit.
    private func arm(_ limit: Duration) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.finish(.failure(PDFExporter.PDFExportError.timeout))
        }
    }

    /// Resumes the caller once; a later call (a print finishing after its timeout) does nothing.
    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.navigationDelegate = nil
        webView = nil
        window = nil
        PDFExporter.removePrintFile(printURL)
        continuation.resume(with: result)
    }

    private func printInfo() -> NSPrintInfo {
        let info = NSPrintInfo()
        info.paperSize = paperSize
        info.topMargin = Self.pageMargin
        info.bottomMargin = Self.pageMargin
        info.leftMargin = Self.pageMargin
        info.rightMargin = Self.pageMargin
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = printURL
        return info
    }

    private func printFinished(success: Bool) {
        // A late message: `finish` would drop the result, so the file is not read at all.
        guard continuation != nil else { return }
        guard success else {
            finish(.failure(PDFExporter.PDFExportError.renderFailed(
                "the print operation did not complete")))
            return
        }
        do {
            finish(.success(try Data(contentsOf: printURL)))
        } catch {
            finish(.failure(PDFExporter.PDFExportError.renderFailed(
                "no PDF at \(printURL.lastPathComponent): \(error.englishDescription)")))
        }
    }

    // MARK: - WKNavigationDelegate

    /// P9-A-04: allow only the initial `loadHTMLString` navigation. Any other
    /// navigation (HTTP fetch, file:// load, redirect chain) is cancelled. The
    /// initial load shows up with `navigationType == .other` and a URL of
    /// `about:blank` because no `baseURL` is set.
    ///
    /// Signature note: `WKNavigationDelegate`'s optional requirement is
    /// `@MainActor @Sendable` for the `decisionHandler` closure under
    /// Swift 6 strict concurrency. Match it exactly to silence the
    /// "nearly matches optional requirement" warning (S-05).
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        let scheme = url?.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme.isEmpty {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard continuation != nil, let window else { return }
        arm(limits.print)
        let operation = webView.printOperation(with: printInfo())
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        // The coordinator is gone once a timeout resumes the caller, so the operation's
        // message goes to the delegate, which does not need the coordinator to be alive.
        let delegate = PrintDelegate(printURL: printURL) { [weak self] success in
            self?.printFinished(success: success)
        }
        printStep(operation, window, delegate)
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(.failure(PDFExporter.PDFExportError.loadFailed(error.englishDescription)))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(.failure(PDFExporter.PDFExportError.loadFailed(error.englishDescription)))
    }
}
