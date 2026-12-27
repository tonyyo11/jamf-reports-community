import Foundation

/// The Jamf Security Cloud figures a daily summary records (environment model P12), from the
/// reduced `security-risk` snapshot. nil when this run did not land and read that snapshot, so
/// the summary keeps the earlier value.
struct SecurityCloudSummaryFigures: Equatable, Sendable {
    var count: Int
    /// nil when there is nothing to match against; see `SecurityCloudCorrelation.matchedShare`.
    var matched: MobileSummary.Share?
    /// By lower-cased `riskCategory`; nil when no row carries one.
    var riskCounts: [String: Int]?
    /// The match was not made because an input was past `max_cache_age_hours`, could not be read
    /// or leaves out a different number of Macs than the day did, so this run measured no share:
    /// the summary keeps the earlier `matched` instead of blanking it.
    var matchWithheld = false
}

extension SecurityCloudSummaryFigures {
    /// The one builder of the figures, for the engine and the demo: every row counts, the match
    /// is the correlation's (nil when none could be made). In an extension to keep the
    /// memberwise initializer.
    init(
        rows: [SecurityRiskRow], correlation: SecurityCloudCorrelation?, matchWithheld: Bool = false
    ) {
        self.init(
            count: rows.count, matched: correlation?.matchedShare,
            riskCounts: SecurityRiskRow.riskCounts(rows), matchWithheld: matchWithheld)
    }
}

extension DailySummary {
    /// Devices in the HIGH risk category: a real 0 once risk counts are recorded and none is
    /// high, absent when they are not. The one reader for the alert key and the Trends metric.
    var securityCloudHighRiskCount: Int? {
        securityCloudRiskCounts.map { $0["high"] ?? 0 }
    }

    /// The same for the MEDIUM category; the Trends metric's reader (no alert key reads it).
    var securityCloudMediumRiskCount: Int? {
        securityCloudRiskCounts.map { $0["medium"] ?? 0 }
    }
}

/// What `SecurityRiskRow.read` found: the rows, or why there are none.
enum SecurityRiskRead: Equatable, Sendable {
    case rows([SecurityRiskRow])
    case notCollected(NotCollectedReason)
}

/// One row of the reduced `security-risk` snapshot: only what the screens and the summary read.
/// Each field decodes alone, so one odd value costs that field, not the row.
struct SecurityRiskRow: Decodable, Equatable, Sendable {
    var externalId: String?
    var riskCategory: String?
    var guid: String?
    var status: String?
    var connectorState: String?
    var deploymentState: String?
    /// From `hardwareSpec.osType`.
    var osType: String?
    var lastDnsTraffic: Date?

    private enum CodingKeys: String, CodingKey {
        case externalId, riskCategory, guid, status, connectorState, deploymentState
        case hardwareSpec, lastDnsTraffic
    }

    private enum HardwareKeys: String, CodingKey { case osType }

    /// A Unix-millisecond number or an ISO 8601 string is a date only between these: a value in
    /// seconds reads as 1970, and a far-future one is not a traffic time either.
    private static let earliestDnsTraffic = Date(timeIntervalSince1970: 1_420_070_400)
    private static let latestDnsTraffic = Date(timeIntervalSince1970: 4_102_444_800)

    init(
        externalId: String? = nil, riskCategory: String? = nil, guid: String? = nil,
        status: String? = nil, connectorState: String? = nil, deploymentState: String? = nil,
        osType: String? = nil, lastDnsTraffic: Date? = nil
    ) {
        self.externalId = externalId
        self.riskCategory = riskCategory
        self.guid = guid
        self.status = status
        self.connectorState = connectorState
        self.deploymentState = deploymentState
        self.osType = osType
        self.lastDnsTraffic = lastDnsTraffic
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        externalId = try? c.decodeIfPresent(String.self, forKey: .externalId)
        riskCategory = try? c.decodeIfPresent(String.self, forKey: .riskCategory)
        guid = try? c.decodeIfPresent(String.self, forKey: .guid)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        connectorState = try? c.decodeIfPresent(String.self, forKey: .connectorState)
        deploymentState = try? c.decodeIfPresent(String.self, forKey: .deploymentState)
        let hardware = try? c.nestedContainer(keyedBy: HardwareKeys.self, forKey: .hardwareSpec)
        osType = try? hardware?.decodeIfPresent(String.self, forKey: .osType)
        lastDnsTraffic = Self.dnsTraffic(c)
    }

    private static func dnsTraffic(_ c: KeyedDecodingContainer<CodingKeys>) -> Date? {
        let date: Date?
        if let milliseconds = try? c.decodeIfPresent(Double.self, forKey: .lastDnsTraffic) {
            date = Date(timeIntervalSince1970: milliseconds / 1_000)
        } else if let text = try? c.decodeIfPresent(String.self, forKey: .lastDnsTraffic) {
            date = ISO8601Time.parse(text)
        } else {
            date = nil
        }
        return date.flatMap { (earliestDnsTraffic...latestDnsTraffic).contains($0) ? $0 : nil }
    }

    /// The five platforms the Security Cloud screens count: Apple's own, compared lower-cased
    /// with spaces, underscores and hyphens removed (`MAC_OS` is macOS). Every other value,
    /// known or not, is another platform. The one list.
    static func isApplePlatform(_ osType: String?) -> Bool {
        osType.flatMap(applePlatform) != nil
    }

    private static func applePlatform(_ osType: String) -> DevicePlatform? {
        let name = osType.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
        return [DevicePlatform.macOS, .iOS, .iPadOS, .tvOS, .visionOS].first {
            $0.rawValue.lowercased() == name
        }
    }

    /// An `osType` as the screens name the platform: Apple's own as `DevicePlatform` words
    /// (`MAC_OS` is macOS), another value title-cased when Jamf sends it in capitals (`ANDROID`),
    /// anything else as sent. The Security Cloud part's Other fields card keeps the raw value.
    static func platformName(_ osType: String) -> String {
        if let platform = applePlatform(osType) { return platform.rawValue }
        return osType == osType.uppercased() ? osType.capitalized : osType
    }

    /// The rows in a `security-risk` snapshot; nil when `data` is not a list of objects. The app
    /// saves it after `reducingSecurityRisk`, which writes `[]` for a `null` answer, so `null`
    /// here is a damaged file.
    static func rows(from data: Data) -> [SecurityRiskRow]? {
        try? JSONDecoder().decode([SecurityRiskRow].self, from: data)
    }

    /// The newest `security-risk` snapshot in `dataDir`, or why there is none: never collected,
    /// or present and unreadable (a link or other non-regular file at the newest stamp, over
    /// the read limit, not a list of rows). The picker drops a planted link, so it is asked first,
    /// or the kind would read as never collected.
    static func read(dataDir: URL) -> SecurityRiskRead { readDated(dataDir: dataDir).read }

    /// `read`, with the date of the file its rows came from; nil without rows.
    static func readDated(dataDir: URL) -> (read: SecurityRiskRead, date: Date?) {
        let kind = ReportEngine.securityRiskKind
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
            return (.notCollected(.unreadable(L("not a regular file"))), nil)
        }
        guard let url = FileManager.newestJSONFile(in: dataDir.appendingPathComponent(kind))
        else { return (.notCollected(.neverCollected), nil) }
        switch BoundedFile.readLoggedResult(url, inside: dataDir) {
        case .failure(let failure):
            if failure == .unreadable(ENOENT) { return (.notCollected(.neverCollected), nil) }
            return (.notCollected(.unreadable(reason(for: failure))), nil)
        case .success(let data):
            guard let rows = rows(from: data) else {
                return (.notCollected(.unreadable(L("not a list of rows"))), nil)
            }
            return (.rows(rows), FileManager.snapshotDate(of: url))
        }
    }

    /// A fixed sentence per refusal: `Failure.localizedDescription` carries system text.
    private static func reason(for failure: BoundedFile.Failure) -> String {
        switch failure {
        case .notRegular: L("not a regular file")
        case .tooLarge: L("larger than the read limit")
        case .unreadable: L("the file could not be read")
        }
    }

    /// The newest `security-risk` snapshot in `dataDir`; nil when none exists or it cannot be
    /// read or decoded (absent is not an empty list).
    static func load(dataDir: URL) -> [SecurityRiskRow]? {
        if case .rows(let rows) = read(dataDir: dataDir) { return rows }
        return nil
    }

    /// Device counts by lower-cased category; a blank or missing category is not counted, and
    /// nil when no row has one.
    static func riskCounts(_ rows: [SecurityRiskRow]) -> [String: Int]? {
        let counts = Dictionary(
            grouping: rows.compactMap {
                $0.riskCategory?.trimmingCharacters(in: .whitespaces).lowercased()
            }.filter { !$0.isEmpty }, by: { $0 }
        ).mapValues(\.count)
        return counts.isEmpty ? nil : counts
    }
}
