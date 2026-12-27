import Foundation

/// What the score's two currency factors and the exploited-vulnerability exposure read from
/// the cached macOS SOFA feed (`jamf-cli-data/sofa/macos_data_feed.json`, written by
/// `SOFAFeedService.refresh`): every release of each major version with its date and the
/// vulnerabilities Apple says may have been actively exploited that it fixed, and the newest
/// XProtect.
struct SOFAScoreFeed: Sendable, Equatable {
    struct Release: Sendable, Equatable {
        let version: String
        let date: Date
        /// The feed's `ActivelyExploitedCVEs` for this release; empty when it lists none.
        var exploitedCVEs: [String] = []
        /// The feed's list for this release was missing, of another type or read only in part:
        /// `exploitedCVEs` then does not hold all of them.
        var exploitedCVEsUnreadable = false
    }

    /// Releases by major version, newest version first.
    let releasesByMajor: [Int: [Release]]
    /// Majors whose `SecurityReleases` list was missing or of another type, so the releases
    /// above are not all of them and `isCurrent` cannot be answered.
    var unreadableMajors: Set<Int> = []
    /// The newest release of a major the reader had to leave out (no readable version or date,
    /// or not an object); `[Int.max]` where its version is not known. Apart from
    /// `unreadableMajors`: the currency factors still judge such a major.
    var newestLostByMajor: [Int: [Int]] = [:]
    let xprotectVersion: Int?
    let xprotectReleased: Date?

    /// A cached feed that cannot answer a currency factor is logged, and recorded under `sofa`
    /// for a report run to name: the score drops the factor and is rescaled. A screen passes
    /// `recording: false`. `onUnreadable` tells a cached feed that was not read from none cached.
    static func load(
        dataDir: URL, recording: Bool = true, onUnreadable: () -> Void = {},
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> SOFAScoreFeed? {
        func refused(_ reason: String) {
            if recording { BoundedFile.noteOtherRefusal(kind: "sofa", reason: reason) }
        }
        func warn(_ text: String) {
            let line = "[warn] \(text)"
            AppLogger.collect.warning("\(line, privacy: .public)")
            onLine?(.init(timestamp: Date(), level: .warn, text: line))
        }
        guard let folder = WorkspacePaths.confinedFolderOrWarn(
            ["sofa"], under: dataDir, onLine: onLine ?? CLIBridge.noOpOnLine)
        else {
            refused(BoundedFile.folderNotUsedReason)
            onUnreadable()
            return nil
        }
        let url = folder.appendingPathComponent("macos_data_feed.json")
        let read = BoundedFile.readLoggedResult(
            url, inside: folder.deletingLastPathComponent(), sizeKind: "sofa", record: recording)
        switch read {
        case .success(let data):
            let feed = decode(data)
            if feed == nil { onUnreadable() }
            if feed?.answersCurrency != true {
                warn("The SOFA feed cannot answer a currency factor")
                refused(BoundedFile.unexpectedShapeReason)
            }
            return feed
        case .failure(.unreadable(ENOENT)):
            return nil  // none cached
        case .failure(let failure):
            onUnreadable()
            warn("The SOFA feed is not used: \(failure.refusalReason).")
            if case .tooLarge = failure { return nil }  // the reader records a size
            refused(failure.refusalReason)
            return nil
        }
    }

    /// Both currency factors can be answered: there is an XProtect version, and a major whose
    /// releases were read, one at least not dated ahead of now (`isCurrent`).
    var answersCurrency: Bool {
        let now = Date()
        return xprotectVersion != nil && releasesByMajor.contains { major, releases in
            !unreadableMajors.contains(major)
                && releases.contains { !Self.isFutureDated($0.date, now: now) }
        }
    }

    static func decode(_ data: Data) -> SOFAScoreFeed? {
        guard let feed = try? JSONDecoder().decode(Feed.self, from: data) else { return nil }
        var byMajor: [Int: [Release]] = [:]
        var unreadable: Set<Int> = []
        for entry in feed.osVersions {
            if entry.securityReleases == nil, let major = entry.major { unreadable.insert(major) }
            for item in entry.listed {
                guard let version = item.version,
                      let major = SOFAFeedService.versionTuple(version).first,
                      let date = item.releaseDate.flatMap(Self.date(from:))
                else { continue }
                var releases = byMajor[major] ?? []
                if !releases.contains(where: { $0.version == version }) {
                    releases.append(Release(
                        version: version, date: date, exploitedCVEs: item.exploitedCVEs ?? [],
                        exploitedCVEsUnreadable: item.exploitedCVEsIncomplete))
                }
                byMajor[major] = releases
            }
        }
        for (major, releases) in byMajor {
            byMajor[major] = releases.sorted {
                SOFAFeedService.compareTuples(
                    SOFAFeedService.versionTuple($0.version),
                    SOFAFeedService.versionTuple($1.version)) > 0
            }
        }
        let xprotect = feed.xprotectConfig?.version.flatMap {
            Int($0.trimmingCharacters(in: .whitespaces))
        }
        let released = feed.xprotectConfig?.releaseDate.flatMap(Self.date(from:))
        return SOFAScoreFeed(
            releasesByMajor: byMajor, unreadableMajors: unreadable,
            newestLostByMajor: newestLost(in: feed.osVersions, given: byMajor),
            xprotectVersion: xprotect, xprotectReleased: released)
    }

    /// For each major, the newest release `decode` had to leave out and no other item gave.
    private static func newestLost(
        in entries: [Entry], given byMajor: [Int: [Release]]
    ) -> [Int: [Int]] {
        var newest: [Int: [Int]] = [:]
        for entry in entries {
            // Nil: a release whose version is not known.
            var dropped: [[Int]?] = entry.listed
                .filter { $0.version == nil || $0.releaseDate.flatMap(Self.date(from:)) == nil }
                .map { $0.version.map(SOFAFeedService.versionTuple) }
            if entry.lostAnItem { dropped.append(nil) }
            for version in dropped {
                guard let major = version?.first ?? entry.major else { continue }
                let tuple = version ?? [Int.max]
                // Another item, `Latest` mostly, may have given the same release.
                let given = byMajor[major]?.contains {
                    let other = SOFAFeedService.versionTuple($0.version)
                    return SOFAFeedService.compareTuples(other, tuple) == 0
                }
                guard given != true else { continue }
                if newest[major].map({ SOFAFeedService.compareTuples($0, tuple) < 0 }) ?? true {
                    newest[major] = tuple
                }
            }
        }
        return newest
    }

    /// Whether `version` counts as current with `graceDays`: at least the newest release of
    /// its major that came out `graceDays` or more before `now`. True when every release of
    /// that major is newer than that (nothing is required yet); nil for a major the feed does
    /// not list, a version that does not parse, or a major whose releases are all dated in the
    /// future (a feed cannot be trusted to say nothing is required).
    func isCurrent(_ version: String, graceDays: Int, now: Date) -> Bool? {
        let tuple = SOFAFeedService.versionTuple(version)
        guard let major = tuple.first, !unreadableMajors.contains(major),
              let releases = releasesByMajor[major] else { return nil }
        let dated = releases.filter { !Self.isFutureDated($0.date, now: now) }
        guard !dated.isEmpty else { return nil }
        let cutoff = now.addingTimeInterval(-Double(graceDays) * 86_400)
        guard let required = dated.first(where: { $0.date <= cutoff }) else { return true }
        return SOFAFeedService.compareTuples(
            tuple, SOFAFeedService.versionTuple(required.version)) >= 0
    }

    /// Whether an XProtect version counts as current: at least the newest, or the newest came
    /// out less than `graceDays` before `now`. Nil when the feed has no XProtect version.
    func isXProtectCurrent(_ version: Int, graceDays: Int, now: Date) -> Bool? {
        guard let latest = xprotectVersion else { return nil }
        if version >= latest { return true }
        guard let released = xprotectReleased else { return false }
        guard !Self.isFutureDated(released, now: now) else { return false }
        return now.timeIntervalSince(released) < Double(graceDays) * 86_400
    }

    /// The feed is trusted on TLS alone, so a release dated ahead of now would otherwise stretch
    /// the grace period without bound. A day of allowance covers time zones on release day.
    static func isFutureDated(_ date: Date, now: Date) -> Bool {
        date > now.addingTimeInterval(86_400)
    }

    private static func date(from raw: String) -> Date? {
        if let date = ISO8601Time.parse(raw) { return date }
        return try? Date.ISO8601FormatStyle().year().month().day().parse(String(raw.prefix(10)))
    }

    /// Every field is read on its own: a value of another type costs that field, a release
    /// that lacks what a factor needs is skipped by `decode`, and the rest of the feed stands.
    private struct Feed: Decodable {
        let osVersions: [Entry]
        let xprotectConfig: XProtectConfig?

        enum CodingKeys: String, CodingKey {
            case osVersions = "OSVersions"
            case xprotectConfig = "XProtectPlistConfigData"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            osVersions = (try? c.decodeIfPresent([Lossy<Entry>].self, forKey: .osVersions))?
                .compactMap(\.value) ?? []
            xprotectConfig = try? c.decodeIfPresent(XProtectConfig.self, forKey: .xprotectConfig)
        }
    }

    /// A list element that fails to decode is nil, not a failure of the whole list.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    /// A value of another type reads as absent rather than failing the whole feed.
    private struct XProtectConfig: Decodable {
        let version: String?
        let releaseDate: String?

        enum CodingKeys: String, CodingKey {
            case version = "com.apple.XProtect"
            case releaseDate = "ReleaseDate"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try? c.decodeIfPresent(String.self, forKey: .version)
            releaseDate = try? c.decodeIfPresent(String.self, forKey: .releaseDate)
        }
    }

    private struct Entry: Decodable {
        let latest: Item?
        /// Nil when the key is missing or not a list: unknown, not "no releases".
        let securityReleases: [Item]?
        /// A release here was not an object, so it is in neither of the above.
        let lostAnItem: Bool

        /// `SecurityReleases` and `Latest`, which mostly repeats one of them.
        var listed: [Item] { (securityReleases ?? []) + [latest].compactMap { $0 } }

        /// The major of the first release here whose version can be read.
        var major: Int? {
            listed.lazy.compactMap {
                $0.version.flatMap { SOFAFeedService.versionTuple($0).first }
            }.first
        }

        enum CodingKeys: String, CodingKey {
            case latest = "Latest"
            case securityReleases = "SecurityReleases"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let newest = try? c.decodeIfPresent(Lossy<Item>.self, forKey: .latest)
            let listed = (try? c.decodeIfPresent(
                [Lossy<Item>].self, forKey: .securityReleases)) ?? nil
            latest = newest?.value
            securityReleases = listed?.compactMap(\.value)
            lostAnItem = listed?.contains { $0.value == nil } == true
                || newest.map { $0.value == nil } == true
        }
    }

    private struct Item: Decodable {
        let productVersion: String?
        let releaseDate: String?
        /// Nil when the key is missing or not a list: unknown, not "none".
        let exploitedCVEs: [String]?
        /// No list, or an entry in it that is not text or is blank: the IDs above are not all
        /// of them.
        let exploitedCVEsIncomplete: Bool

        /// Nil when the feed gives no version that can be ordered.
        var version: String? {
            let text = productVersion?.trimmingCharacters(in: .whitespaces)
            return text?.first?.isNumber == true ? text : nil
        }

        enum CodingKeys: String, CodingKey {
            case productVersion = "ProductVersion"
            case releaseDate = "ReleaseDate"
            case exploitedCVEs = "ActivelyExploitedCVEs"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Only text IDs: the feed is trusted on TLS alone and the IDs reach the screen.
            let listed = (try? c.decodeIfPresent(
                [Lossy<String>].self, forKey: .exploitedCVEs)) ?? nil
            let ids = listed?.compactMap(\.value)
                .map { ConfigSchema.displayText($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            exploitedCVEs = ids
            exploitedCVEsIncomplete = listed.map { $0.count != ids?.count } ?? true
            productVersion = try? c.decodeIfPresent(String.self, forKey: .productVersion)
            releaseDate = try? c.decodeIfPresent(String.self, forKey: .releaseDate)
        }
    }
}
