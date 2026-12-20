import SwiftUI
import AppKit

/// Shared PNG export plumbing for the v3.5-port dashboards. Each chart card
/// renders its primary visual into a fixed 848×448 light-mode canvas with a
/// consistent title / subtitle / footnote frame, then `ImageRenderer` writes
/// the PNG to a user-chosen file via `NSSavePanel`.
///
/// Kept separate from `ChartExportView` in `TrendsSupport.swift` so this helper
/// can evolve without changing the TrendsView export pipeline. The visual
/// framing matches `ChartExportView` (same canvas size, same neutral
/// background, same serif title + monospaced kicker + footnote) so exports
/// across the app look like they came from the same template.
@MainActor
enum DashboardChartExport {

    /// A count as an exported image prints it: English, digits grouped ("1,234"), like the bar
    /// labels beside it. The image renders in English whatever the app's language is, so this
    /// does not follow the screen's locale.
    nonisolated static func count(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    /// A count and its noun as an exported image prints them: "1 device", "1,234 devices".
    nonisolated static func counted(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(count(n)) \(many)"
    }

    /// "2026-11-06 → 2026-12-05 · 30 snapshots", or "2026-12-05 · 1 snapshot": the range line of
    /// a slide image and of the Trends export, one text for both.
    nonisolated static func snapshotRange(
        first: Date, last: Date, count n: Int
    ) -> String {
        let day = SummaryJSONParser.dateFormatter
        let from = day.string(from: first)
        if first == last { return "\(from) · 1 snapshot" }
        return "\(from) → \(day.string(from: last)) · \(counted(n, "snapshot", "snapshots"))"
    }

    /// Distinguishes the two failure modes so callers can give the user an
    /// accurate explanation. Render failures point at the SwiftUI/ImageRenderer
    /// path (rare; usually a SwiftUI/AppKit bug). Write failures are common
    /// (permissions, full disk, removable media ejected).
    enum ExportError: Error {
        case renderFailed
        case writeFailed(underlying: Error)

        var userMessage: String {
            switch self {
            case .renderFailed:
                return L("Could not render the chart for export.")
            case .writeFailed(let error):
                return L("Could not save PNG: \(error.localizedDescription)")
            }
        }
    }

    /// Present an `NSSavePanel`, render `content` at 848×448 light-mode, and
    /// write a PNG to the chosen path.
    ///
    /// Returns:
    /// - `nil` when the user cancelled the save panel (no toast needed).
    /// - `.success(url)` after the PNG was written.
    /// - `.failure(error)` if render or write failed; the caller is
    ///   responsible for surfacing the message via `Toast`/alert.
    @discardableResult
    static func run<Content: View>(
        title: String,
        subtitle: String? = nil,
        footnote: String? = nil,
        source: String = FigureSource.saved,
        suggestedFilename: String,
        percentFormat: PercentFormat,
        @ViewBuilder content: @escaping () -> Content
    ) -> Result<URL, ExportError>? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = suggestedFilename
        panel.title = L("Export Chart as PNG")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let exportView = DashboardExportCanvas(
            title: title,
            subtitle: subtitle,
            footnote: footnote,
            source: source,
            content: content
        )
        // An image renders outside the window, so it gets the workspace's format here.
        guard let pngData = png(exportView.environment(\.percentFormat, percentFormat)) else {
            AppLogger.ui.error(
                "DashboardChartExport: render pipeline returned nil for '\(title, privacy: .private)'"
            )
            return .failure(.renderFailed)
        }

        do {
            try pngData.write(to: url)
            return .success(url)
        } catch {
            AppLogger.ui.error(
                "DashboardChartExport: write failed for chart '\(title, privacy: .private)' — \(error.englishDescription, privacy: .private)"
            )
            return .failure(.writeFailed(underlying: error))
        }
    }

    /// Variant for views that already supply their own title/footer framing
    /// (e.g. `BarChartExportView` in `ExtensionAttributesView`). The runner
    /// still wraps the content in a fixed 848×448 light-mode canvas so every
    /// exported PNG has the same dimensions. Used when the dashboard's chart
    /// is rich enough to design its own frame; for plain charts use `run(...)`
    /// and let `DashboardExportCanvas` provide the title/subtitle/footnote.
    @discardableResult
    static func render<Content: View>(
        suggestedFilename: String,
        percentFormat: PercentFormat,
        @ViewBuilder content: @escaping () -> Content
    ) -> Result<URL, ExportError>? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = suggestedFilename
        panel.title = L("Export Chart as PNG")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let framed = content()
            .frame(width: 848, height: 448)
            .environment(\.colorScheme, .light)
            .environment(\.percentFormat, percentFormat)
            .environment(\.dynamicTypeSize, .large) // pin DynamicTypeSize so PNG exports stay deterministic regardless of OS accessibility settings
        guard let pngData = png(framed) else {
            AppLogger.ui.error(
                "DashboardChartExport.render: render pipeline returned nil for '\(suggestedFilename, privacy: .private)'"
            )
            return .failure(.renderFailed)
        }

        do {
            try pngData.write(to: url)
            return .success(url)
        } catch {
            AppLogger.ui.error(
                "DashboardChartExport.render: write failed for '\(suggestedFilename, privacy: .private)' — \(error.englishDescription, privacy: .private)"
            )
            return .failure(.writeFailed(underlying: error))
        }
    }

    /// The one render step both exports share. An exported image is output, like a report, so it
    /// renders in English: `L` text through `Localization.english`, `Text` literals and number
    /// formats through the locale.
    static func png(_ view: some View) -> Data? {
        Localization.english {
            let renderer = ImageRenderer(
                content: view.environment(\.locale, Locale(identifier: "en_US")))
            renderer.scale = 2.0
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
            return bitmap.representation(using: .png, properties: [:])
        }
    }

    /// Build a PNG filename prefilled with profile, label, and a full timestamp.
    ///
    /// Format: `"<profile>-<label>-<yyyy-MM-dd_HHmmss>.png"`. If the sanitized
    /// profile is empty the profile segment is omitted:
    /// `"<label>-<yyyy-MM-dd_HHmmss>.png"`.
    ///
    /// Sanitization and the timestamp come from `ExportNaming` so chart PNGs,
    /// CSV exports, and engine reports all share one convention.
    static func filename(for label: String, profile: String) -> String {
        let sanitizedProfile = ExportNaming.profilePart(profile)
        let sanitizedLabel = ExportNaming.sanitize(label)
        let stamp = ExportNaming.timestamp()
        if sanitizedProfile.isEmpty {
            return "\(sanitizedLabel)-\(stamp).png"
        }
        return "\(sanitizedProfile)-\(sanitizedLabel)-\(stamp).png"
    }
}

/// Shared export header used by both `DashboardExportCanvas` and other custom
/// export views like `BarChartExportView`. Provides consistent title typography
/// across all export templates.
public struct DashboardExportHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let headerTrailing: Trailing

    public init(title: String, subtitle: String? = nil, @ViewBuilder headerTrailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.headerTrailing = headerTrailing()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle.uppercased())
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .tracking(1.5)
                        .foregroundStyle(Color(hex: 0x64748B))
                }
                Text(title)
                    .font(.system(size: 28, weight: .bold, design: .serif))
                    .foregroundStyle(Color(hex: 0x111827))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.leading)
            }
            Spacer()
            headerTrailing
        }
    }
}

extension DashboardExportHeader where Trailing == EmptyView {
    public init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Fixed-size light-mode canvas used by `DashboardChartExport.run`. Stands
/// alone — no environment dependencies — so it renders correctly off-screen
/// under `ImageRenderer`.
struct DashboardExportCanvas<Content: View>: View {
    let title: String
    let subtitle: String?
    let footnote: String?
    /// What the default footer names as the figures' source; a `footnote` replaces the footer.
    var source = FigureSource.saved
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardExportHeader(title: title, subtitle: subtitle)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Text(footnote ?? Self.footer(source: source))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: 0x64748B))
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 848, height: 448)
        .background(Color(hex: 0xF8FAFC))
        .environment(\.colorScheme, .light)
        .environment(\.dynamicTypeSize, .large) // pin DynamicTypeSize so PNG exports stay deterministic regardless of OS accessibility settings
    }

    /// English, like the rest of the image (`png` renders in the English scope).
    static func footer(source: String, now: Date = Date()) -> String {
        "Source: \(source) · Generated \(timestamp(now))"
    }

    private static func timestamp(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: now)
    }
}
