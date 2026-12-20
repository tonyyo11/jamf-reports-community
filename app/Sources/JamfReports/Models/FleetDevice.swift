import Foundation

/// One device of any source in one shape, for the device list, its counts, the device page and
/// the export. Each source converts its own record (`FleetDeviceConverters`); the source records
/// keep their shape. `staleAge`, `riskLevel`, `riskScore`, `managementFindings` and `reasons` are
/// verdicts: they depend on the workspace's rules, and `FleetDeviceStore` derives them again when
/// the rules change.
struct FleetDevice: Sendable, Equatable, Identifiable {
    /// "udid:<lowercased>" for Macs and Jamf Pro mobile, "serial:<lowercased>" for Jamf School,
    /// "id:<source>:<server ID>" when the preferred value is absent (`fallbackKey`).
    var key: String
    var source: DeviceSource
    var platform: DevicePlatform
    var name: String?
    var serial: String?
    var model: String?
    var osVersion: String?
    var user: String?
    var assetTag: String?
    var enrollmentMethod: String?
    var lastContact: LastContact?
    /// The stale rule's age; nil when the source gives nothing to judge.
    var staleAge: StaleAge?
    /// Facts the device's platform has; a fact that does not apply to it is absent.
    var readings: [DeviceFact: Reading<String>] = [:]
    /// Macs only: whether the summary's keys keep this Mac under `devices.exclude_unmanaged`,
    /// whatever the switch says; nil when the store had no keys to ask and for mobile and School
    /// devices. The kept chip reads it (`DevicePredicate.matches`); the Managed reading stays the
    /// row's own flag, so a kept Mac can read off.
    var scopeKept: Bool?
    /// Macs only, from `RiskScoringService`.
    var riskLevel: DeviceRisk.Level?
    /// The risk score beside the level, for the list's Risk badge ("High · 72").
    var riskScore: Int?
    /// Macs only: the `ManagementHealth` findings whose Macs include this one.
    var managementFindings: Set<ManagementHealth.Finding> = []
    var protect: ProtectFacts?
    /// The matched Security Cloud risk row; nil when no row matches or the layer is not matched.
    var securityCloud: SecurityCloudFacts?
    /// Per layer, whether a record of it names this device and why not. No entry: the layer's
    /// product is not in the workspace, or does not run on this platform.
    var layers: [SecurityLayer: LayerState] = [:]
    var groups = DeviceGroups()
    /// Most severe first (`AttentionReason.allInOrder`).
    var reasons: [AttentionReason] = []
    var sourceID: String
    /// The date of the snapshot this device came from.
    var collected: Date

    var id: String { key }

    /// The key from a server ID. It names the source: Jamf Pro numbers computers and mobile
    /// devices separately, so one ID can be a Mac and an iPad.
    static func fallbackKey(_ source: DeviceSource, _ id: String) -> String {
        "id:\(source.rawValue):\(id)"
    }

    /// `key`, or `key#2`, `key#3`… once `seen` holds it, so two rows with no usable ID, or a
    /// serial listed twice, stay two devices.
    static func unique(_ key: String, in seen: inout Set<String>) -> String {
        var candidate = key
        var count = 1
        while !seen.insert(candidate).inserted {
            count += 1
            candidate = "\(key)#\(count)"
        }
        return candidate
    }

    /// `Reading` values for a fact that is on or off.
    static let on = "on"
    static let off = "off"

    static func onOff(_ value: Bool?) -> Reading<String> {
        value.map { .value($0 ? on : off) } ?? .notReported
    }
}

enum DeviceSource: String, Codable, Sendable, CaseIterable {
    case jamfProComputer, jamfProMobile, jamfSchool
}

enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case macOS, iPadOS, iOS, tvOS, visionOS, watchOS, unknown

    /// Every platform but macOS: what a mobile count opens.
    static let mobile = Set(allCases).subtracting([.macOS])

    /// What a summary's mobile count opens: a Jamf School summary leaves out devices of no known
    /// platform (`ReportEngine+SchoolSummary`), so its links do too.
    static func mobile(school: Bool) -> Set<DevicePlatform> {
        school ? mobile.subtracting([.unknown]) : mobile
    }

    /// Whether `platforms` is what a mobile count opens, on either kind of workspace.
    static func isMobile(_ platforms: Set<DevicePlatform>) -> Bool {
        platforms == mobile || platforms == mobile(school: true)
    }

    /// The platform word the summary and School rows use ("iPadOS", "macOS"); anything else is
    /// `unknown`.
    init(word: String?) {
        self = word.flatMap { word in
            Self.allCases.first {
                $0 != .unknown && $0.rawValue.caseInsensitiveCompare(word) == .orderedSame
            }
        } ?? .unknown
    }
}

enum DeviceFact: String, Codable, Sendable, CaseIterable {
    case managed, supervised, fileVault, sip, firewall, gatekeeper, bootstrapToken, patchFailures
    case passcode, dataProtection, activationLock, jailbreak, sharedIPad
    case enrolType, battery, capacity
    case protectConnection, protectSignatures, protectAgent
}

/// A device's value for one fact: what it reported, that it reported nothing, or that the
/// workspace holds no data for the fact. Absent is never zero or false.
enum Reading<Value: Sendable & Equatable>: Sendable, Equatable {
    case value(Value)
    case notReported
    case notCollected(NotCollectedReason)

    var value: Value? {
        if case .value(let value) = self { return value }
        return nil
    }
}

enum NotCollectedReason: Sendable, Equatable, Hashable {
    case neverCollected, turnedOff, needsProduct(String), needsPlatformAPI
    case unreadable(String), collectFailed(Date)
    /// The device's source holds no value the layer joins on.
    case noJoinKey(JoinGap)
    /// The layer's list is newer than the inventory by more than `max_cache_age_hours`, so the
    /// match is left out (the summary's rule).
    case inventoryOlderThanSource(hours: Int)
    /// The layer's match is left out because the mobile device snapshot could not be read, so
    /// the share would count every mobile row as unmatched (the summary's rule).
    case mobileSnapshotUnreadable
}

/// Why a device cannot be joined to Security Cloud. A type, not prose: the reason is compared
/// and used as a dictionary value.
enum JoinGap: Sendable, Hashable {
    case mobileListWithoutUDID
}

/// The products whose records the device list joins to a device.
enum SecurityLayer: String, Codable, Hashable, Sendable {
    case protect, securityCloud
}

/// What one layer says about one device.
enum LayerState: Sendable, Equatable {
    /// A record of the layer names this device.
    case record
    /// The layer was read and no record names it.
    case noRecord
    /// The device carries no identifier the layer joins on, or only a placeholder one.
    case noIdentifier
    /// A record could be this device and others.
    case ambiguous
    case notCollected(NotCollectedReason)

    /// The state without its reason: what a saved query names (`DevicePredicate.layerState`).
    enum Kind: String, Codable, Hashable, Sendable {
        case record, noRecord, noIdentifier, ambiguous, notCollected
    }

    var kind: Kind {
        switch self {
        case .record: .record
        case .noRecord: .noRecord
        case .noIdentifier: .noIdentifier
        case .ambiguous: .ambiguous
        case .notCollected: .notCollected
        }
    }
}

/// The Security Cloud row that describes a device, as written; `riskCategory` is lowercased
/// where it is counted (`SecurityRiskRow.riskCounts`).
struct SecurityCloudFacts: Sendable, Equatable {
    var riskCategory: String?
    var status: String?
    var connectorState: String?
    var deploymentState: String?
    var osType: String?
    var lastDnsTraffic: Date?
}

struct LastContact: Sendable, Equatable {
    enum Kind: String, Sendable, Equatable { case checkIn, inventory }

    var date: Date
    var kind: Kind
}

struct ProtectFacts: Sendable, Equatable {
    var connection: String?
    var plan: String?
    var signatures: String?
    var agentVersion: String?
    var disconnected = false
    var signaturesBehind = false
    var agentBehindInstaller = false
}

struct DeviceGroups: Sendable, Equatable {
    var department: String?
    var building: String?
    var site: String?
    var location: String?

    init(
        department: String? = nil, building: String? = nil, site: String? = nil,
        location: String? = nil
    ) {
        self.department = department
        self.building = building
        self.site = Self.siteName(site)
        self.location = location
    }

    /// Jamf Pro names a device in no site "None" (site ID -1); on screen that is "Not set", the
    /// same as a device with no site field. The literal is Jamf's value, not a translated word.
    static func siteName(_ name: String?) -> String? {
        guard let name, name.trimmingCharacters(in: .whitespaces).lowercased() != "none"
        else { return nil }
        return name
    }
}

/// The workspace settings verdicts depend on. A change derives verdicts again without reading
/// files, except a change of the security agent's column, which re-reads its lookup.
struct DeviceRules: Sendable, Equatable {
    var staleRule: StaleRule
    var contactGapDays: Int
    var securityPolicy: SecurityControlPolicy
    /// `thresholds.cert_warning_days`, for the management findings.
    var certWarningDays: Int
    /// `thresholds.warning_disk_percent` and `critical_disk_percent`, for the boot-volume
    /// findings.
    var diskLevels: ManagementHealth.DiskLevels
    /// The first configured security agent with a column (`RiskScoringService.configuredAgent`).
    var securityAgent: SecurityAgentSetting?
    /// Issues-block figures over their level, as the issues block judged them
    /// (`OverviewHealth.crossed`); their reasons sort first.
    var overLevel: Set<IssueFigure> = []
    /// `devices.exclude_unmanaged`: the counts and the Devices list leave unmanaged devices out.
    /// It changes no verdict and no stored device, so a flip only re-derives and raises the
    /// store's revision (the left-out devices stay in the list, the unmanaged lists and the
    /// binary-missing findings).
    var excludeUnmanaged = false
    /// config.yaml was there and could not be read for the setting (`FleetScope.unreadable`):
    /// the counts are the whole fleet's and a screen says the Macs could not be counted.
    var scopeUnreadable = false

    var scope: FleetScope {
        var scope = FleetScope(excludesUnmanaged: excludeUnmanaged)
        scope.unreadable = scopeUnreadable
        return scope
    }

    /// The reason order these rules give (`AttentionReason.order(overLevel:)`).
    var reasonOrder: [AttentionReason] { AttentionReason.order(overLevel: overLevel) }

    struct SecurityAgentSetting: Sendable, Equatable {
        var column: String
        var connectedValue: String
    }
}
