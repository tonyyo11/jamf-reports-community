import Foundation

// MARK: - SOFAFeedService

/// Reads and refreshes the macadmins SOFA OS-version feeds.
///
/// **Read path:** loads each platform feed from the shared cache at
/// `<workspace>/jamf-cli-data/sofa/<platform>_data_feed.json`. Python's
/// `SOFAFeedClient` writes to the same location, so both engines share a
/// single cached copy per workspace.
///
/// **Refresh path:** downloads every platform feed from SOFA v2 via
/// URLSession (TLS — no curl needed in Swift) and atomically replaces each
/// cached file on success. Failures preserve the existing cache and surface
/// a warning string rather than throwing, so callers can render partial data.
///
/// Inject `referenceDate` in tests to pin "today" for deterministic
/// `daysSinceRelease` computation (mirrors Python's `reference_date` param).
struct SOFAFeedService: Sendable {

    // MARK: - Platform constants

    /// SOFA v2 base URL — one feed per platform slug.
    static let feedBaseURL = "https://sofafeed.macadmins.io/v2"

    /// Every platform slug the app fetches.
    static let allPlatforms: [String] = ["macos", "ios", "tvos", "watchos", "visionos"]

    /// Platform slug → human-readable report label.
    /// Must match Python's `SOFA_PLATFORM_LABELS` exactly — fleet currency join
    /// uses string equality on these labels.
    static let platformLabels: [String: String] = [
        "macos":   "macOS",
        "ios":     "iOS / iPadOS",
        "tvos":    "tvOS",
        "watchos": "watchOS",
        "visionos": "visionOS",
    ]

    // MARK: - Model

    /// One normalized OS-family row, ready for the "OS Currency" sheet and view.
    struct OSFamilyRow: Sendable, Equatable {
        let platform: String         // e.g. "macOS"
        let osFamily: String         // e.g. "Tahoe 26"
        let productVersion: String   // e.g. "26.5.1"
        let build: String            // e.g. "25F80"
        let releaseDate: String      // ISO date only, e.g. "2026-06-01" (empty when missing)
        let daysSinceRelease: Int?   // nil when releaseDate is absent
        /// Nil when the feed gives no list for the release: not known, not none.
        let activelyExploitedCVEs: Int?
        let securityInfoURL: String
    }

    /// Full SOFA snapshot ready for rendering.
    struct Snapshot: Sendable {
        let rows: [OSFamilyRow]
        let loadedAt: Date
        /// Warning messages from individual platform loads (non-fatal).
        let warnings: [String]

        static let empty = Snapshot(rows: [], loadedAt: .distantPast, warnings: [])
    }

    // MARK: - Read path

    /// Load cached SOFA feeds from `dataDir/sofa/` for all platforms.
    ///
    /// - Parameters:
    ///   - dataDir: The workspace's `jamf-cli-data` directory URL.
    ///   - referenceDate: "Today" for daysSinceRelease. Defaults to `Date()`.
    /// - Returns: A `Snapshot` with one row per OS family across all platforms.
    ///            Empty when no cache files exist.
    static func load(
        dataDir: URL, referenceDate: Date = Date(), recording: Bool = true
    ) -> Snapshot {
        // A screen passes `recording: false`: the record is the one a report run prints.
        func refused(_ reason: String) {
            if recording { BoundedFile.noteOtherRefusal(kind: "sofa", reason: reason) }
        }
        guard let sofaDir = WorkspacePaths.confinedFolderOrWarn(["sofa"], under: dataDir),
              FileManager.kindFolderProblem(sofaDir) == nil else {
            refused(BoundedFile.folderNotUsedReason)
            return .empty
        }
        var rows: [OSFamilyRow] = []
        var warnings: [String] = []
        var found = 0
        for platform in allPlatforms {
            let cacheURL = sofaDir.appendingPathComponent("\(platform)_data_feed.json")
            // Not `fileExists`, which follows a link: a dangling one is there and is not read.
            guard (try? FileManager.default.attributesOfItem(atPath: cacheURL.path)) != nil
            else { continue }
            found += 1
            let read = BoundedFile.readLoggedResult(
                cacheURL, inside: sofaDir.deletingLastPathComponent(), sizeKind: "sofa",
                record: recording)
            guard case .success(let data) = read,
                  let feed = try? JSONDecoder().decode(SOFAFeed.self, from: data)
            else {
                switch read {
                case .success: refused(BoundedFile.unexpectedShapeReason)
                case .failure(.tooLarge): break  // the reader recorded the size
                case .failure(let failure): refused(failure.refusalReason)
                }
                warnings.append("Could not decode SOFA cache for \(platform)")
                continue
            }
            rows.append(contentsOf: normalizeFeed(platform: platform, feed: feed,
                                                  referenceDate: referenceDate))
        }
        if recording, found == 0 {
            AttentionLog.noteNone(["sofa"], in: dataDir)
        } else if recording, warnings.isEmpty {
            AttentionLog.noteReadable(["sofa"])
        }
        return Snapshot(rows: rows, loadedAt: Date(), warnings: warnings)
    }

    /// Load from a single fixture file for tests.
    static func load(from url: URL, platform: String, referenceDate: Date = Date()) -> [OSFamilyRow] {
        guard let data = BoundedFile.readLogged(url),
              let feed = try? JSONDecoder().decode(SOFAFeed.self, from: data)
        else { return [] }
        return normalizeFeed(platform: platform, feed: feed, referenceDate: referenceDate)
    }

    // MARK: - Refresh path

    /// Download all platform feeds, write atomically to `dataDir/sofa/`, and
    /// return a fresh `Snapshot`. On per-platform failure, keeps the existing
    /// cache and adds a warning — never throws.
    ///
    /// - Parameters:
    ///   - dataDir: The workspace's `jamf-cli-data` directory URL.
    ///   - timeout: Per-feed download timeout. Defaults to 30 seconds.
    ///   - referenceDate: "Today" for daysSinceRelease.
    /// - Returns: A `Snapshot` from the post-refresh state (mix of fresh and cached).
    /// Most bytes one feed may be; the macOS feed was about 340 KB on 2026-11-12. A bigger
    /// answer is a failed fetch and the cached feed stays in use.
    static let maxFeedBytes = 8 * 1_048_576

    static func refresh(
        dataDir: URL,
        timeout: TimeInterval = 30,
        referenceDate: Date = Date()
    ) async -> (Snapshot, [String]) {
        guard let sofaDir = WorkspacePaths.confinedFolderOrWarn(["sofa"], under: dataDir) else {
            return (.empty, ["SOFA: the sofa cache folder is a symbolic link, so it is not used"])
        }
        do {
            try FileManager.default.createDirectory(
                at: sofaDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            let msg = "SOFA: could not create cache dir — \(error.englishDescription)"
            return (.empty, [msg])
        }

        var rows: [OSFamilyRow] = []
        var warnings: [String] = []

        let session = HTTPSession.make(request: timeout, resource: timeout + 5)
        defer { session.finishTasksAndInvalidate() }

        for platform in allPlatforms {
            let urlString = "\(feedBaseURL)/\(platform)_data_feed.json"
            guard let url = URL(string: urlString) else {
                warnings.append("SOFA: invalid URL for \(platform)")
                continue
            }
            do {
                let (bytes, response) = try await session.bytes(
                    for: URLRequest(url: url),
                    delegate: HTTPSession.RedirectRule.sameHost(as: url))
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw URLError(.badServerResponse)
                }
                let data = try await AppUpdateCheck.collect(bytes, limit: maxFeedBytes)
                // Validate the shape before caching.
                let feed = try JSONDecoder().decode(SOFAFeed.self, from: data)
                writeCacheAtomic(data: data, to: sofaDir
                    .appendingPathComponent("\(platform)_data_feed.json"))
                rows.append(contentsOf: normalizeFeed(platform: platform, feed: feed,
                                                      referenceDate: referenceDate))
            } catch {
                let msg = "SOFA \(platform): fetch failed (\(error.englishDescription)); using cached feed"
                warnings.append(msg)
                // Fall back to existing cache.
                let cacheURL = sofaDir.appendingPathComponent("\(platform)_data_feed.json")
                if let data = BoundedFile.readLogged(
                    cacheURL, inside: sofaDir.deletingLastPathComponent()),
                   let feed = try? JSONDecoder().decode(SOFAFeed.self, from: data) {
                    rows.append(contentsOf: normalizeFeed(platform: platform, feed: feed,
                                                          referenceDate: referenceDate))
                }
            }
        }
        return (Snapshot(rows: rows, loadedAt: Date(), warnings: warnings), warnings)
    }

    // MARK: - Internal helpers

    /// Parse a SOFA date string into a `Date`.
    ///
    /// Handles both ISO timestamp format (`2026-06-01T00:00:00Z`, every v2 feed since late 2026)
    /// and date-only format (`2026-05-11`, older tvOS/watchOS feeds).
    static func parseSOFADate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let d = ISO8601Time.parse(trimmed) { return d }
        // Date-only ("2026-05-11").
        return utcDayFormatter.date(from: String(trimmed.prefix(10)))
    }

    private static let utcDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = TimeZone(identifier: "UTC")
        return df
    }()

    /// Parse a dotted version string into an array of Int components for comparison.
    /// "15.7.10" → [15, 7, 10]. Non-numeric leading chars become 0.
    static func versionTuple(_ version: String) -> [Int] {
        version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".")
            .map { component -> Int in
                let s = String(component)
                // Take the leading digits only ("0-rc1" → 0).
                let digits = s.prefix(while: { $0.isNumber })
                return Int(digits) ?? 0
            }
    }

    /// Returns (onLatest, behind) counts for one OS family against its SOFA latest.
    ///
    /// Only devices whose major version matches the family's major are counted.
    /// A device is "on latest" when its full version tuple >= familyLatest tuple.
    static func fleetCurrency(latestVersion: String, osCounts: [String: Int]) -> (Int, Int) {
        let latestTuple = versionTuple(latestVersion)
        guard !latestTuple.isEmpty else { return (0, 0) }
        let major = latestTuple[0]
        var onLatest = 0
        var behind = 0
        for (version, count) in osCounts {
            let devTuple = versionTuple(version)
            guard !devTuple.isEmpty, devTuple[0] == major else { continue }
            if compareTuples(devTuple, latestTuple) >= 0 {
                onLatest += count
            } else {
                behind += count
            }
        }
        return (onLatest, behind)
    }

    /// Newest release per major version among `rows` — pass macOS rows only.
    /// Where two rows share a major, the numerically greater version wins.
    static func latestByMajor(_ rows: [OSFamilyRow]) -> [Int: String] {
        var latest: [Int: String] = [:]
        for row in rows {
            let tuple = versionTuple(row.productVersion)
            guard let major = tuple.first else { continue }
            if let existing = latest[major],
               compareTuples(tuple, versionTuple(existing)) <= 0 {
                continue
            }
            latest[major] = row.productVersion
        }
        return latest
    }

    /// The feeds a mobile device is judged against, by slug.
    static let mobileFeeds = ["ios", "tvos", "visionos"]

    /// `latestByMajor` of each mobile feed, by slug: `MobileSummary`, the Mobile Devices filters
    /// and the Health Audit judge a device against its own platform's feed, never a bare major
    /// (iOS, tvOS and visionOS all have a 26). A feed not cached is empty.
    static func mobileLatestByMajor(_ rows: [OSFamilyRow]) -> [String: [Int: String]] {
        Dictionary(uniqueKeysWithValues: mobileFeeds.map { slug in
            (slug, latestByMajor(rows.filter { $0.platform == platformLabels[slug] }))
        })
    }

    /// The mobile feed for a platform word ("iOS", "iPadOS", "tvOS", "visionOS"); nil for any
    /// other, such as macOS.
    static func mobileFeed(platform: String) -> String? {
        switch platform.lowercased() {
        case "ios", "ipados": "ios"
        case "tvos": "tvos"
        case "visionos": "visionos"
        default: nil
        }
    }

    /// `isCurrent` against `feed`'s releases in `latest`; nil when that feed is not cached or
    /// does not list the major.
    static func isCurrent(_ version: String, feed: String, in latest: [String: [Int: String]])
        -> Bool? {
        latest[feed].flatMap { isCurrent(version, latestByMajor: $0) }
    }

    /// Whether `version` is at or past the newest release of its own major.
    /// nil when the feed does not track that major, so "behind" and
    /// "unknown" stay distinct.
    static func isCurrent(_ version: String, latestByMajor: [Int: String]) -> Bool? {
        let tuple = versionTuple(version)
        guard let major = tuple.first, let latest = latestByMajor[major] else { return nil }
        return compareTuples(tuple, versionTuple(latest)) >= 0
    }

    /// Returns (eolDevices, eolVersionCount) for devices older than every tracked family.
    ///
    /// Devices whose major < min(familyMajors) have no supported OS — EOL row.
    static func fleetEOLCount(familyMajors: Set<Int>, osCounts: [String: Int]) -> (Int, Int) {
        guard !familyMajors.isEmpty else { return (0, 0) }
        let oldestSupported = familyMajors.min()!
        var devices = 0
        var versions = 0
        for (version, count) in osCounts {
            let devTuple = versionTuple(version)
            guard !devTuple.isEmpty, devTuple[0] < oldestSupported else { continue }
            devices += count
            versions += 1
        }
        return (devices, versions)
    }

    /// SOFA names an iOS family by its bare major ("27"); every other feed names it ("tvOS 27").
    nonisolated static func familyName(_ osVersion: String, platformLabel: String) -> String {
        let trimmed = osVersion.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber),
              let name = platformLabel.split(separator: " ").first else { return osVersion }
        return "\(name) \(trimmed)"
    }

    // MARK: - Private

    private static func normalizeFeed(
        platform: String,
        feed: SOFAFeed,
        referenceDate: Date
    ) -> [OSFamilyRow] {
        let label = platformLabels[platform] ?? platform
        var result: [OSFamilyRow] = []
        for entry in feed.osVersions {
            guard let latest = entry.latest else { continue }
            let product = latest.productVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !product.isEmpty else { continue }
            let parsedDate = parseSOFADate(latest.releaseDate ?? "")
            let daysAgo: Int?
            if let pd = parsedDate {
                let diff = Calendar.current.dateComponents([.day], from: pd, to: referenceDate)
                daysAgo = max(0, diff.day ?? 0)
            } else {
                daysAgo = nil
            }
            // In UTC: the feed's day is UTC midnight, the day before in the Mac's zone west of UTC.
            let relStr = parsedDate.map(utcDayFormatter.string(from:)) ?? ""
            let cveCount = latest.activelyExploitedCVEs?.count
            result.append(OSFamilyRow(
                platform: label,
                osFamily: familyName(entry.osVersion, platformLabel: label),
                productVersion: product,
                build: latest.build ?? "",
                releaseDate: relStr,
                daysSinceRelease: daysAgo,
                activelyExploitedCVEs: cveCount,
                securityInfoURL: latest.securityInfo ?? ""
            ))
        }
        return result
    }

    static func writeCacheAtomic(data: Data, to url: URL) {
        do {
            try AtomicInstall.write(data, to: url)
        } catch {
            let msg = "SOFAFeedService: could not write cache \(url.lastPathComponent): " +
                      error.englishDescription
            AppLogger.collect.warning("\(msg, privacy: .private)")
        }
    }

    /// Lexicographic compare on Int arrays.  Returns 0 if equal, >0 if a > b, <0 if a < b.
    static func compareTuples(_ a: [Int], _ b: [Int]) -> Int {
        let len = max(a.count, b.count)
        for i in 0..<len {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av - bv }
        }
        return 0
    }
}

// MARK: - SOFAFeed Codable

/// Decodable shape for the SOFA v2 feed JSON.
struct SOFAFeed: Decodable, Sendable {
    let osVersions: [SOFAOSEntry]

    private enum CodingKeys: String, CodingKey {
        case osVersions = "OSVersions"
    }
}

struct SOFAOSEntry: Decodable, Sendable {
    let osVersion: String
    let latest: SOFALatest?

    private enum CodingKeys: String, CodingKey {
        case osVersion = "OSVersion"
        case latest = "Latest"
    }
}

struct SOFALatest: Decodable, Sendable {
    let productVersion: String
    let build: String?
    let releaseDate: String?
    let securityInfo: String?
    let activelyExploitedCVEs: [String]?

    private enum CodingKeys: String, CodingKey {
        case productVersion = "ProductVersion"
        case build = "Build"
        case releaseDate = "ReleaseDate"
        case securityInfo = "SecurityInfo"
        case activelyExploitedCVEs = "ActivelyExploitedCVEs"
    }
}
