import Foundation

extension SourceTimingParser {
    // MARK: - The request target

    /// Path segments that name a person or a device in a Classic URL: the segment after one is a
    /// name even when it reads as a plain word (`/computers/name/lab-mac`).
    private static let selectorSegments: Set<String> = [
        "id", "name", "serialnumber", "udid", "macaddress", "username", "email",
        "match", "groupname", "user", "group", "application",
    ]

    /// A kept word is at most this long and a path at most this deep, so one hostile line cannot
    /// make the record outgrow the file's read cap.
    private static let maxWordLength = 64
    private static let maxSegments = 16

    /// The Classic API's root, the one fixed capitalised segment (open question Q1: kept, since
    /// it is a constant of the API and names nobody).
    private static let classicRoot = "JSSResource"

    /// The templated path and the integer page values of `http(s)://host/path?query`; nil for
    /// anything else. The host, the scheme, the fragment and every other query value are dropped.
    /// The longest of `basePaths` that leads the path is taken off before templating, at a whole
    /// segment, so a context named like a selector word (`/group`) does not mask the root after
    /// it. `start` cuts what is still in front of the API's own path (`PathStart`).
    static func target(
        of url: Substring, basePaths: [[String]] = [], start: PathStart? = nil
    ) -> (path: String, page: Int?, pageSize: Int?)? {
        guard let scheme = url.range(of: "://"),
              ["http", "https"].contains(url[..<scheme.lowerBound]) else { return nil }
        let withoutFragment = url[scheme.upperBound...].split(
            separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let halves = withoutFragment.split(
            separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let hostAndPath = halves[0]
        let host = hostAndPath.prefix { $0 != "/" }
        guard !host.isEmpty else { return nil }
        // An empty value stays, so nothing after it is read as a word; the slashes at both ends
        // are not values.
        var segments = Array(hostAndPath.dropFirst(host.count)
            .split(separator: "/", omittingEmptySubsequences: false)
            .drop(while: \.isEmpty).reversed().drop(while: \.isEmpty).reversed())
        let base = basePaths
            .filter { !$0.isEmpty && segments.starts(with: $0.map { Substring($0) }) }
            .max { $0.count < $1.count }
        // A profile URL that holds the Classic root itself keeps it.
        let root = segments.firstIndex(of: Substring(classicRoot)) ?? segments.count
        segments.removeFirst(min(base?.count ?? 0, root))
        segments = Array(segments.drop(while: \.isEmpty))
        var page: Int?
        var pageSize: Int?
        for pair in (halves.count > 1 ? halves[1] : "").split(separator: "&") {
            let keyValue = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard keyValue.count == 2, keyValue[1].count <= 9, isDigits(keyValue[1]),
                  let value = Int(keyValue[1]) else { continue }
            if keyValue[0] == "page" { page = value }
            if keyValue[0] == "page-size" || keyValue[0] == "pageSize" { pageSize = value }
        }
        return (templated(segments, start: start), page, pageSize)
    }

    /// Where the API's own path begins in a request path, by the product of the row that made
    /// the call: at the last of `roots`, else, for a product whose calls can have none
    /// (`versionFallback`, Security Cloud), at the last version, taking a root right before it
    /// along. What is in front is the server's own path whatever its words read like, so it is
    /// found on the raw segments: a root word in front of the API is not its root, and a
    /// server word that reads like a selector cannot hide the root, since the last candidate is
    /// never before the API's own. A value that equals a root word shortens the stored path,
    /// the safe direction. No start means the whole path is `{id}`.
    struct PathStart: Sendable {
        let roots: Set<String>
        let versionFallback: Bool

        func index(in segments: [Substring]) -> Int? {
            let lastRoot = segments.lastIndex { roots.contains(String($0)) }
            guard versionFallback,
                  let version = segments.lastIndex(where: { SourceTimingParser.isVersion($0) })
            else { return lastRoot }
            return version > 0 && roots.contains(String(segments[version - 1]))
                ? version - 1 : version
        }
    }

    /// Default-deny: a segment survives only as a lowercase word (hyphens between letters), a
    /// version (`v1`) or the Classic root; everything else, and the segment after a selector, is
    /// `{id}`. After the Classic root and its resource, every second segment is a value
    /// (`/JSSResource/policies/category/<name>`), so the position decides there, whatever the
    /// selector word is. With a `start` the path is cut there first and only what follows is read,
    /// the Classic root being the one the cut begins at; then the 16-segment cap applies.
    ///
    /// The root word the cut or the position rule starts at can itself be a value (a group named
    /// `api`). A Classic root in front of it, an odd distance of three or more away, would make it
    /// one, and the values after it run on from that root, so they are `{id}` too
    /// (`classicValueRoots`). That reading costs a server path that holds a `JSSResource`
    /// word a stored word, never a name.
    static func templated(_ all: [Substring], start: PathStart? = nil) -> String {
        var segments = all
        var cut = 0
        if let start, !all.isEmpty {
            guard let index = start.index(in: all) else { return "/{id}" }
            cut = index
            // One more than the cap is all `templated` reads, so a very long line is not walked.
            segments = Array(all[index...].prefix(maxSegments + 1))
        }
        let (valueRoots, anchor) = classicValueRoots(
            in: all, cut: cut, segments: segments, start: start)
        var parts: [String] = []
        var previous = ""
        // An empty value in front of the cut counts too: the root it cut at may be a value.
        var afterGap = all[..<cut].contains { $0.isEmpty }
        for (index, segment) in segments.enumerated() {
            if segment.isEmpty { afterGap = true }
            let classicValue = index != anchor
                && valueRoots.contains { index - $0 >= 3 && (index - $0) % 2 == 1 }
            let keep = !afterGap && !classicValue && !selectorSegments.contains(previous)
                && segment.count <= maxWordLength
                && (isPlainWord(segment) || isVersion(segment) || segment == classicRoot)
            parts.append(keep ? String(segment) : "{id}")
            previous = segment.lowercased()
        }
        if parts.count > maxSegments { parts = Array(parts.prefix(maxSegments)) + ["{id}"] }
        return "/" + parts.joined(separator: "/")
    }

    /// The words the Classic position rule counts from, as places in `segments` (the path from
    /// `cut`), and the place of the word the cut or the rule starts at, which is never read as a
    /// value of its own. The rule counts from the Classic root the path starts at (the last one
    /// with no `start`) and from every Classic root in front of that word at an odd distance of
    /// three or more, since the word could be a value of that root.
    private static func classicValueRoots(
        in all: [Substring], cut: Int, segments: [Substring], start: PathStart?
    ) -> (roots: [Int], anchor: Int?) {
        let own: Int? = start == nil
            ? segments.lastIndex { $0 == classicRoot }
            : segments.first.flatMap { $0 == classicRoot ? 0 : nil }
        let anchor = start == nil ? own : (segments.isEmpty ? nil : 0)
        var roots = own.map { [$0] } ?? []
        if let anchor, anchor + cut >= 3, start?.roots.contains(classicRoot) ?? true {
            roots += stride(from: anchor + cut - 3, through: 0, by: -2)
                .filter { all[$0] == classicRoot }.map { $0 - cut }
        }
        return (roots, anchor)
    }

    private static func isPlainWord(_ segment: Substring) -> Bool {
        segment.split(separator: "-", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLowercase }
        }
    }

    static func isVersion(_ segment: Substring) -> Bool {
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
        /// Requests waiting for a response at once, at most: a log that never answers cannot make
        /// each reply scan an ever longer list, and the oldest is given up on as unanswered.
        private static let maxOpen = 64
        /// The requests given up on, oldest first, and how many of them a late reply has since
        /// claimed. Only replies are paired with them, once nothing is open, so a run with more
        /// than `maxOpen` in flight still counts every request answered and none twice.
        private var givenUp: [Int] = []
        private var givenUpClaimed = 0
        private var dropped = 0
        /// Notices that named a retry no call could be tied to: the retried count is then not
        /// known, and says so (a dash), instead of reading 0 beside a retry the app saw.
        private var unmatchedNotices = 0
        private var waited: Double?
        private var bytes: Int?
        /// Chunked responses whose `[resp body …]` line has not come. Every one gets a body line
        /// (the captures), so a header answered while another body is owed cannot say which body
        /// is its own.
        private var bodiesOwed = 0
        /// The configured server URL's own path segments, taken off every request path.
        private let basePaths: [[String]]
        private let start: PathStart?

        init(basePaths: [[String]] = [], start: PathStart? = nil) {
            self.basePaths = basePaths
            self.start = start
        }

        mutating func consume(_ raw: String) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)[...]
            guard !line.isEmpty, !line.hasPrefix(CLIBridge.timedOutLinePrefix) else { return }
            let understood: Bool
            if line.hasPrefix("--> ") {
                understood = parseRequest(line.dropFirst(4), basePaths: basePaths, start: start)
                    .map { request($0) } != nil
            } else if line.hasPrefix("<-- ") {
                understood = parseResponse(line.dropFirst(4)).map { response($0) } != nil
            } else if line.hasPrefix("[resp body ") {
                understood = parseBody(line).map { body($0) } != nil
            } else if line.hasPrefix("no answer to ") {
                understood = parseNotice(
                    line.dropFirst("no answer to ".count), basePaths: basePaths, start: start
                ).map { notice($0) } == true
            } else if line.hasPrefix("--- waited ") {
                understood = parseWaited(line).map { wait($0) } != nil
            } else {
                understood = false
            }
            if !understood { dropped += 1 }
        }

        private mutating func request(_ request: Request) {
            bodyTarget = nil
            // A retry of a request still open means that request never got a reply: it stays
            // unanswered, so the retry's reply is not paired with it.
            if request.retry != nil, let stale = open.firstIndex(where: {
                let call = calls[$0]
                return call.method == request.method && call.path == request.path
                    && call.page == request.page && call.pageSize == request.pageSize
            }) {
                open.remove(at: stale)
            }
            calls.append(SourceTiming.Call(
                method: request.method, path: request.path, page: request.page,
                pageSize: request.pageSize, retry: request.retry))
            open.append(calls.count - 1)
            if open.count > Self.maxOpen { givenUp.append(open.removeFirst()) }
        }

        /// jamf-cli 1.40 sends a read again after its `--timeout` without printing another
        /// request line, so the notice is what says the call was retried and how long it waited.
        /// It names the method and the path without the query, so it counts for the one open
        /// request with both. With none, or more than one (parallel reads of one path, or pages
        /// of one list), no call can be told from the others and it is not attached: false, so
        /// the line counts as unread, and the retried count shows a dash (`unmatchedNotices`).
        private mutating func notice(_ notice: Notice) -> Bool {
            bodyTarget = nil
            let matches = open.filter {
                calls[$0].method == notice.method && calls[$0].path == notice.path
            }
            // An open request of this method whose address was blanked may be the one retried.
            let unknownAddress = open.contains {
                calls[$0].method == notice.method && calls[$0].path == nil
            }
            guard matches.count == 1, !unknownAddress, let index = matches.first else {
                unmatchedNotices += 1
                return false
            }
            calls[index].retry = min((calls[index].retry ?? 0) + 1, maxRetry)
            calls[index].retryWaitMs = min(
                (calls[index].retryWaitMs ?? 0) + notice.silenceMs + notice.pauseMs, maxWaitMs)
            return true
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
                if !response.retrying, givenUpClaimed < givenUp.count {
                    // Nothing is open, so this is the reply of a request given up on: several
                    // were out when it was, so no path is claimed for it either.
                    let late = givenUp[givenUpClaimed]
                    givenUpClaimed += 1
                    calls[late].path = nil
                    calls[late].page = nil
                    calls[late].pageSize = nil
                    finish(late, with: response, alone: false)
                    return
                }
                calls.append(SourceTiming.Call(retry: response.retrying ? 1 : nil))
                if response.retrying {
                    open.append(calls.count - 1)
                } else {
                    finish(calls.count - 1, with: response, alone: false)
                }
                return
            }
            if response.retrying {
                calls[index].retry = min((calls[index].retry ?? 0) + 1, maxRetry)
                return
            }
            open.removeFirst()
            finish(index, with: response, alone: alone)
        }

        private mutating func finish(_ index: Int, with response: Response, alone: Bool) {
            // The response may be another open request's, so a wait already added to this call
            // would be timed with an answer that is not its own: the retry stays counted, the wait
            // does not, and the time is marked unknown rather than read as the answer's alone
            // (requests do overlap in the parallel commands; none was seen retried).
            if !alone, calls[index].retryWaitMs != nil {
                calls[index].retryWaitMs = nil
                calls[index].retryWaitUnknown = true
            }
            calls[index].status = response.code
            calls[index].headersMs = response.headersMs
            if let size = response.size {
                calls[index].size = size.text
                calls[index].approxBytes = size.bytes
                add(bytes: size.bytes)
            } else {
                if alone, bodiesOwed == 0 { bodyTarget = index }
                bodiesOwed += 1
            }
        }

        /// The run's byte total, which a lying size can push past `Int`: it stops at `Int.max`.
        private mutating func add(bytes extra: Int) {
            let (sum, overflow) = (bytes ?? 0).addingReportingOverflow(extra)
            bytes = overflow ? Int.max : sum
        }

        private mutating func body(_ body: Body) {
            add(bytes: body.bytes)
            bodiesOwed = max(0, bodiesOwed - 1)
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
            let seen = !calls.isEmpty
            return Result(
                calls: capped(calls), callsSeen: calls.count, droppedLines: dropped,
                throttleWaitSeconds: waited, approxBytesTotal: bytes,
                nonSuccessCalls: seen ? calls.filter {
                    $0.status.map { !(200..<300).contains($0) } ?? false
                }.count : nil,
                retriedCalls: seen && unmatchedNotices == 0
                    ? calls.filter { ($0.retry ?? 0) > 0 }.count : nil,
                callsWithoutResponse: seen ? calls.filter { $0.status == nil }.count : nil)
        }

        private func capped(_ all: [SourceTiming.Call]) -> [SourceTiming.Call] {
            SourceTiming.slowest(all, keeping: SourceTiming.callCap)
        }
    }
}
