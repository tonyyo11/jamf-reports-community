import Foundation

/// Reduces the stderr of a `jamf-cli -v` run to `SourceTiming.Call`s. A line is read only when it
/// has one of the shapes jamf-cli 1.38.0 prints at `-v` (`internal/client/wirestats.go` and the
/// two `-v` loggers in `client.go` and `pro_platform_helpers.go`), and only its allow-listed
/// fields are kept; every other line, jamf-cli's own warnings and error text included, is
/// counted and dropped. Nothing here keeps a host, a query value other than the integer page
/// values, or a path segment that is not a plain word or a version.
enum SourceTimingParser {
    struct Result: Equatable, Sendable {
        var calls: [SourceTiming.Call]
        var callsSeen: Int
        var droppedLines: Int
        var throttleWaitSeconds: Double?
        var approxBytesTotal: Int?
        /// The three counts below are nil when no call was read: nothing read is not zero.
        var nonSuccessCalls: Int?
        var retriedCalls: Int?
        /// Requests no response line answered, ranked slowest when the calls are capped.
        var callsWithoutResponse: Int?
    }

    /// Pure: the lines in arrival order, as the bridge delivered them. `basePaths` are the
    /// segments of the configured server URL's own path (a self-hosted `/acmecorp`), which
    /// jamf-cli puts in front of every request path and which name the server. `start` cuts what
    /// is left in front of the API's own path, by the product of the command that ran.
    static func parse(
        lines: [String], basePaths: [[String]] = [], start: PathStart? = nil
    ) -> Result {
        var state = State(basePaths: basePaths, start: start)
        for line in lines { state.consume(line) }
        return state.finish()
    }

    // MARK: - Line shapes

    struct Request: Equatable {
        var method: String
        var path: String
        var page: Int?
        var pageSize: Int?
        var retry: Int?
    }

    struct Response: Equatable {
        var code: Int
        var retrying: Bool
        var headersMs: Int?
        var size: (text: String, bytes: Int)?

        static func == (lhs: Response, rhs: Response) -> Bool {
            lhs.code == rhs.code && lhs.retrying == rhs.retrying && lhs.headersMs == rhs.headersMs
                && lhs.size?.text == rhs.size?.text && lhs.size?.bytes == rhs.size?.bytes
        }
    }

    struct Body: Equatable {
        var size: String
        var bytes: Int
        var drained: Bool
        var totalMs: Int?
    }

    /// No retry count is above this: a larger printed one is kept as this, so the count never
    /// overflows when it is raised by a later retry line.
    static let maxRetry = 1_000

    /// The longest number a size may print (`999999.999`), since the text is stored as printed.
    private static let maxSizeDigits = 12

    /// The HTTP methods jamf-cli sends; a word before the URL that is none of them is free text.
    private static let methods: Set<Substring> = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS",
    ]

    /// `METHOD URL` plus any of the notes jamf-cli appends: `(req SIZE)`, `(retry N, waited D)`,
    /// `(N bytes|chunked[, attempt N/M])`. A note of another shape drops the line.
    static func parseRequest(
        _ text: Substring, basePaths: [[String]] = [], start: PathStart? = nil
    ) -> Request? {
        guard let space = text.firstIndex(of: " ") else { return nil }
        let method = text[..<space]
        guard methods.contains(method) else { return nil }
        let afterMethod = text[text.index(after: space)...]
        let urlEnd = afterMethod.firstIndex(of: " ") ?? afterMethod.endIndex
        guard let target = target(of: afterMethod[..<urlEnd], basePaths: basePaths, start: start)
        else { return nil }
        guard let notes = parseRequestNotes(afterMethod[urlEnd...]) else { return nil }
        return Request(method: String(method), path: target.path, page: target.page,
                       pageSize: target.pageSize, retry: notes.retry)
    }

    private struct RequestNotes {
        var retry: Int?
    }

    /// The notes after the URL; nil when one is of an unknown shape.
    private static func parseRequestNotes(_ text: Substring) -> RequestNotes? {
        var rest = text.trimmingCharacters(in: .whitespaces)[...]
        var retry: Int?
        while !rest.isEmpty {
            guard rest.first == "(", let close = rest.firstIndex(of: ")") else { return nil }
            let inner = rest[rest.index(after: rest.startIndex)..<close]
            if inner.hasPrefix("retry ") {
                guard let count = retryCount(inner) else { return nil }
                retry = count
            } else if !isRequestNote(inner) {
                return nil
            }
            rest = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)[...]
        }
        return RequestNotes(retry: retry)
    }

    /// `retry N, waited D` → N.
    private static func retryCount(_ note: Substring) -> Int? {
        let parts = note.dropFirst("retry ".count).components(separatedBy: ", waited ")
        guard parts.count == 2, let count = Int(parts[0]), count >= 0,
              goSeconds(parts[1][...]) != nil else { return nil }
        return min(count, maxRetry)
    }

    /// `req SIZE`, `chunked`, `N bytes`, each with an optional `, attempt N/M`.
    private static func isRequestNote(_ note: Substring) -> Bool {
        if note.hasPrefix("req ") {
            let rest = note.dropFirst("req ".count)
            return rest == "chunked" || size(rest) != nil
        }
        let parts = note.components(separatedBy: ", attempt ")
        if parts.count == 2 {
            let counts = parts[1].split(separator: "/", omittingEmptySubsequences: false)
            guard counts.count == 2, counts.allSatisfy({ isDigits($0) }) else { return false }
        } else if parts.count != 1 {
            return false
        }
        let framing = parts[0]
        if framing == "chunked" { return true }
        return framing.hasSuffix(" bytes") && isDigits(framing.dropLast(" bytes".count)[...])
    }

    /// `PROTO CODE[ text][, retrying in D][ (ELAPSED[, resp SIZE])]`.
    static func parseResponse(_ text: Substring) -> Response? {
        var head = text
        var note: Substring?
        if text.hasSuffix(")"), let open = text.lastIndex(of: "(") {
            note = text[text.index(after: open)..<text.index(before: text.endIndex)]
            head = text[..<open]
        }
        let tokens = head.trimmingCharacters(in: .whitespaces).split(
            separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard tokens.count >= 2, tokens[0].hasPrefix("HTTP/"),
              let code = Int(tokens[1]), (100...599).contains(code) else { return nil }
        var retrying = false
        if tokens.count == 3, let marker = tokens[2].range(of: ", retrying in ") {
            guard goSeconds(tokens[2][marker.upperBound...]) != nil else { return nil }
            retrying = true
        }
        var response = Response(code: code, retrying: retrying, headersMs: nil, size: nil)
        if let note {
            let parts = note.components(separatedBy: ", resp ")
            guard parts.count <= 2, let seconds = goSeconds(parts[0][...]) else { return nil }
            response.headersMs = Int((seconds * 1000).rounded())
            if parts.count == 2 {
                guard let parsed = size(parts[1][...]) else { return nil }
                response.size = parsed
            }
        }
        return response
    }

    /// `[resp body SIZE[ read, not drained], ELAPSED total]`.
    static func parseBody(_ text: Substring) -> Body? {
        let prefix = "[resp body ", suffix = " total]"
        guard text.hasPrefix(prefix), text.hasSuffix(suffix) else { return nil }
        let inner = text.dropFirst(prefix.count).dropLast(suffix.count)
        guard let comma = inner.range(of: ", ", options: .backwards) else { return nil }
        guard let seconds = goSeconds(inner[comma.upperBound...]) else { return nil }
        var sizeText = inner[..<comma.lowerBound]
        var drained = true
        if sizeText.hasSuffix(" read, not drained") {
            sizeText = sizeText.dropLast(" read, not drained".count)
            drained = false
        }
        guard let parsed = size(sizeText) else { return nil }
        return Body(size: parsed.text, bytes: parsed.bytes, drained: drained,
                    totalMs: Int((seconds * 1000).rounded()))
    }

    /// What a jamf-cli 1.40 retry notice says: the read it sent again, how long that attempt was
    /// silent and the pause before the next one.
    struct Notice: Equatable {
        var method: String
        var path: String
        var silenceMs: Int
        var pauseMs: Int
    }

    /// The most a call's retry wait adds up to, so one hostile line cannot overflow the sum.
    static let maxWaitMs = 24 * 3600 * 1000

    /// `no answer to METHOD PATH after D; sending it again in D (retry N of M)` (the text after
    /// `no answer to `). The path is the request's without its query (a captured paged read
    /// prints `/api/v4/computers-inventory` for a `?page=1&page-size=5` request), so it is
    /// templated as the request line is and carries no page.
    static func parseNotice(
        _ text: Substring, basePaths: [[String]] = [], start: PathStart? = nil
    ) -> Notice? {
        let tokens = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard tokens.count == 3, methods.contains(tokens[0]), tokens[1].hasPrefix("/"),
              tokens[2].hasPrefix("after "),
              let target = target(
                of: Substring("http://h" + tokens[1]), basePaths: basePaths, start: start)
        else { return nil }
        let rest = tokens[2].dropFirst("after ".count)
        let halves = rest.components(separatedBy: "; sending it again in ")
        guard halves.count == 2, let silence = goSeconds(halves[0][...]) else { return nil }
        let tail = halves[1].components(separatedBy: " (retry ")
        guard tail.count == 2, let pause = goSeconds(tail[0][...]), tail[1].hasSuffix(")")
        else { return nil }
        let counts = tail[1].dropLast().components(separatedBy: " of ")
        guard counts.count == 2, counts.allSatisfy({ isDigits($0[...]) }) else { return nil }
        return Notice(
            method: String(tokens[0]), path: target.path, silenceMs: Int((silence * 1000).rounded()),
            pauseMs: Int((pause * 1000).rounded()))
    }

    /// `--- waited D for the gateway rate-limit window` → D in seconds.
    static func parseWaited(_ text: Substring) -> Double? {
        let suffix = " for the gateway rate-limit window"
        guard text.hasSuffix(suffix) else { return nil }
        return goSeconds(text.dropFirst("--- waited ".count).dropLast(suffix.count))
    }

    // MARK: - Fields

    /// `512 B`, `1.4 KB`, `2.3 MB` (base 1024): the text as printed and the bytes it stands for.
    static func size(_ text: Substring) -> (text: String, bytes: Int)? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        let powers = ["B": 0, "KB": 1, "MB": 2, "GB": 3]
        guard parts.count == 2, isNumber(parts[0]), parts[0].count <= maxSizeDigits,
              let value = Double(parts[0]), value < 1_000_000,
              let power = powers[String(parts[1])] else { return nil }
        return ("\(parts[0]) \(parts[1])", Int((value * pow(1024, Double(power))).rounded()))
    }

    /// A Go duration (`412ms`, `2.31s`, `1m2.5s`) in seconds.
    static func goSeconds(_ text: Substring) -> Double? {
        let units: [String: Double] = [
            "h": 3600, "m": 60, "s": 1, "ms": 0.001, "us": 1e-6, "µs": 1e-6, "ns": 1e-9,
        ]
        var rest = text
        var total = 0.0
        var any = false
        while !rest.isEmpty {
            let numberEnd = rest.firstIndex { !isDigit($0) && $0 != "." } ?? rest.endIndex
            guard numberEnd > rest.startIndex, let value = Double(rest[..<numberEnd]),
                  value < 1_000_000 else { return nil }
            rest = rest[numberEnd...]
            let unitEnd = rest.firstIndex { isDigit($0) || $0 == "." } ?? rest.endIndex
            guard let scale = units[String(rest[..<unitEnd])] else { return nil }
            total += value * scale
            rest = rest[unitEnd...]
            any = true
        }
        return any ? total : nil
    }

    static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }

    private static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy(isDigit)
    }

    private static func isNumber(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy { isDigit($0) || $0 == "." }
    }
}
