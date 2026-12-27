import Foundation
@testable import JamfReports

/// Answers every request to `captureHost` with 200 and records its body, so a test sees the
/// webhook cards a run posts without a network. Reaches the sessions `HTTPSession.make` builds
/// through `HTTPSession.testProtocolClasses`.
final class WebhookCapture: URLProtocol, @unchecked Sendable {
    static let captureHost = "hooks.example.test"
    static let webhookURL = "https://\(captureHost)/incoming"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bodies: [String] = []
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var headers: [[String: String]] = []

    /// The HTTP status the stand-in webhook answers with; `start()` resets it to 200.
    static func respond(with code: Int) { lock.withLock { status = code } }

    nonisolated(unsafe) private static var hook: (@Sendable () -> Void)?

    /// Runs `body` as each request arrives, before it is answered; `start()` takes it away.
    static func onRequest(_ body: @escaping @Sendable () -> Void) { lock.withLock { hook = body } }

    /// The request bodies seen since `start()`.
    static var posted: [String] { lock.withLock { bodies } }

    /// The headers of each request seen since `start()`.
    static var sentHeaders: [[String: String]] { lock.withLock { headers } }

    static func start() {
        lock.withLock { bodies = []; headers = []; status = 200; hook = nil }
        HTTPSession.testProtocolClasses = [WebhookCapture.self]
    }

    static func stop() {
        onRequest {}
        HTTPSession.testProtocolClasses = nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == captureHost
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            stream.close()
            data = collected
        }
        let body = String(decoding: data ?? Data(), as: UTF8.self)
        let sent = request.allHTTPHeaderFields ?? [:]
        Self.lock.withLock {
            Self.bodies.append(body)
            Self.headers.append(sent)
            return Self.hook
        }?()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: Self.lock.withLock { Self.status }, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
