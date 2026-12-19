import Foundation

extension SourceTimingParser {
    // MARK: - The request target

    /// Path segments that name a person or a device in a Classic URL: the segment after one is a
    /// name even when it reads as a plain word (`/computers/name/lab-mac`).
    private static let selectorSegments: Set<String> = [
        "id", "name", "serialnumber", "udid", "macaddress", "username", "email",
    ]

    /// The Classic API's root, the one fixed capitalised segment (open question Q1: kept, since
    /// it is a constant of the API and names nobody).
    private static let classicRoot = "JSSResource"

    /// The templated path and the integer page values of `http(s)://host/path?query`; nil for
    /// anything else. The host, the scheme, the fragment and every other query value are dropped.
    static func target(of url: Substring) -> (path: String, page: Int?, pageSize: Int?)? {
        guard let scheme = url.range(of: "://"),
              ["http", "https"].contains(url[..<scheme.lowerBound]) else { return nil }
        let withoutFragment = url[scheme.upperBound...].split(
            separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let halves = withoutFragment.split(
            separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let hostAndPath = halves[0]
        let host = hostAndPath.prefix { $0 != "/" }
        guard !host.isEmpty else { return nil }
        let segments = hostAndPath.dropFirst(host.count).split(
            separator: "/", omittingEmptySubsequences: true)
        var page: Int?
        var pageSize: Int?
        for pair in (halves.count > 1 ? halves[1] : "").split(separator: "&") {
            let keyValue = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard keyValue.count == 2, keyValue[1].count <= 9, isDigits(keyValue[1]),
                  let value = Int(keyValue[1]) else { continue }
            if keyValue[0] == "page" { page = value }
            if keyValue[0] == "page-size" || keyValue[0] == "pageSize" { pageSize = value }
        }
        return (templated(segments), page, pageSize)
    }

    /// Default-deny: a segment survives only as a lowercase word (hyphens between letters), a
    /// version (`v1`) or the Classic root; everything else, and the segment after a selector, is
    /// `{id}`.
    static func templated(_ segments: [Substring]) -> String {
        var parts: [String] = []
        var previous = ""
        for segment in segments {
            let keep = !selectorSegments.contains(previous)
                && (isPlainWord(segment) || isVersion(segment) || segment == classicRoot)
            parts.append(keep ? String(segment) : "{id}")
            previous = segment.lowercased()
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func isPlainWord(_ segment: Substring) -> Bool {
        segment.split(separator: "-", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLowercase }
        }
    }

    private static func isVersion(_ segment: Substring) -> Bool {
        segment.first == "v" && isDigits(segment.dropFirst())
    }

    private static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy(isDigit)
    }

    // MARK: - The run's state

    /// The calls read so far, in arrival order, and the requests still waiting for a response.
    struct State {
        private var calls: [SourceTiming.Call] = []
        /// Indices of requests with no response yet, oldest first.
        private var open: [Int] = []
        /// The call the next `[resp body …]` line belongs to: set only by a response that came
        /// while it was the one request outstanding, and cleared by any other `-v` line.
        private var bodyTarget: Int?
        private var dropped = 0
        private var waited: Double?
        private var bytes: Int?

        mutating func consume(_ raw: String) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            guard !line.isEmpty else { return }
            let understood: Bool
            if line.hasPrefix("--> ") {
                understood = parseRequest(line.dropFirst(4)).map { request($0) } != nil
            } else if line.hasPrefix("<-- ") {
                understood = parseResponse(line.dropFirst(4)).map { response($0) } != nil
            } else if line.hasPrefix("[resp body ") {
                understood = parseBody(line).map { body($0) } != nil
            } else if line.hasPrefix("--- waited ") {
                understood = parseWaited(line).map { wait($0) } != nil
            } else {
                understood = false
            }
            if !understood { dropped += 1 }
        }

        private mutating func request(_ request: Request) {
            bodyTarget = nil
            calls.append(SourceTiming.Call(
                method: request.method, path: request.path, page: request.page,
                pageSize: request.pageSize, retry: request.retry))
            open.append(calls.count - 1)
        }

        /// A response line carries no URL, so it is paired with the oldest request only while
        /// that is the one request outstanding. With several outstanding (the parallel
        /// commands), no path is claimed for any of them, and the response still counts. A
        /// request that lost its path that way stays unpaired for its body line too: which
        /// response is its own was never known.
        private mutating func response(_ response: Response) {
            bodyTarget = nil
            let alone = open.count == 1 && calls[open[0]].path != nil
            if open.count > 1 {
                for index in open {
                    calls[index].path = nil
                    calls[index].page = nil
                    calls[index].pageSize = nil
                }
            }
            guard let index = open.first else {
                calls.append(SourceTiming.Call(retry: response.retrying ? 1 : nil))
                if response.retrying {
                    open.append(calls.count - 1)
                } else {
                    finish(calls.count - 1, with: response, alone: false)
                }
                return
            }
            if response.retrying {
                calls[index].retry = (calls[index].retry ?? 0) + 1
                return
            }
            open.removeFirst()
            finish(index, with: response, alone: alone)
        }

        private mutating func finish(_ index: Int, with response: Response, alone: Bool) {
            calls[index].status = response.code
            calls[index].headersMs = response.headersMs
            if let size = response.size {
                calls[index].size = size.text
                calls[index].approxBytes = size.bytes
                bytes = (bytes ?? 0) + size.bytes
            } else if alone {
                bodyTarget = index
            }
        }

        private mutating func body(_ body: Body) {
            bytes = (bytes ?? 0) + body.bytes
            guard let index = bodyTarget else { return }
            bodyTarget = nil
            calls[index].size = body.size
            calls[index].approxBytes = body.bytes
            calls[index].drained = body.drained
            calls[index].totalMs = body.totalMs
        }

        private mutating func wait(_ seconds: Double) {
            bodyTarget = nil
            waited = (waited ?? 0) + seconds
        }

        func finish() -> Result {
            Result(
                calls: capped(calls), callsSeen: calls.count, droppedLines: dropped,
                throttleWaitSeconds: waited, approxBytesTotal: bytes,
                nonSuccessCalls: calls.filter { $0.status.map { !(200..<300).contains($0) } ?? false }
                    .count,
                retriedCalls: calls.filter { ($0.retry ?? 0) > 0 }.count)
        }

        /// The `callCap` slowest calls, in arrival order. The cut is made on elapsed time, so a
        /// long run never drops the call a reader is looking for.
        private func capped(_ all: [SourceTiming.Call]) -> [SourceTiming.Call] {
            guard all.count > SourceTiming.callCap else { return all }
            let slowest = all.indices.sorted {
                let (a, b) = (all[$0].elapsedMs ?? -1, all[$1].elapsedMs ?? -1)
                return a != b ? a > b : $0 < $1
            }.prefix(SourceTiming.callCap)
            return slowest.sorted().map { all[$0] }
        }
    }
}
