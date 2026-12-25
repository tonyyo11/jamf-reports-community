import Foundation

/// Reads the latest mobile device snapshots from jamf-cli (`mobile-devices-list` and
/// the config profiles) for the device store, Fleet and the Overview. Decoupled from
/// the SwiftUI views for unit testing.
///
/// The view consumes a single `Snapshot` value containing device lists, KPI counts,
/// OS distribution, and config profiles. Returns `.empty` when no mobile data
/// sources exist — many tenants don't manage mobile devices.
struct MobileFleetService: Sendable {

    /// The one mobile device kind collect writes: `pro mobile-devices list` with the
    /// GENERAL, HARDWARE, SECURITY and USER_AND_LOCATION sections.
    static let deviceKind = "mobile-devices-list"

    /// Written by collect before it fetched mobile devices once. Read only when it is
    /// newer than `deviceKind`, for a workspace that has not collected since.
    static let legacyInventoryKind = "mobile-device-inventory-details"

    /// The supervision donut's buckets, in slice order. The view picks a colour
    /// per case and filters the devices table by it; the raw value is the label
    /// the legend shows. `unknown` holds the devices `supervisionRole(of:)`
    /// cannot place, so the ring adds up to the fleet.
    enum SupervisionRole: String, Sendable, CaseIterable {
        case supervised = "Supervised"
        case unsupervised = "Unsupervised"
        case unmanaged = "Unmanaged"
        case unknown = "Unknown"

        var label: String { rawValue }
    }

    /// One plotted slice of the supervision donut.
    typealias SupervisionSlice = (role: SupervisionRole, count: Int)

    /// The donut bucket a device falls in, or nil when it cannot be placed: an
    /// unknown management state, or a managed device whose supervision state
    /// is unknown. Unmanaged wins over supervised, because an unmanaged
    /// device's supervised flag may be stale.
    static func supervisionRole(of device: MobileDeviceInventoryItem) -> SupervisionRole? {
        guard let managed = MobileSummary.managedFlag(of: device) else { return nil }
        guard managed else { return .unmanaged }
        guard let supervised = device.general?.supervised else { return nil }
        return supervised ? .supervised : .unsupervised
    }

    /// The donut bucket a device is counted and filtered in: its role, or
    /// `unknown` when it has none.
    static func bucket(of device: MobileDeviceInventoryItem) -> SupervisionRole {
        supervisionRole(of: device) ?? .unknown
    }

    /// The slice at an angle value. An angle value is the running device count
    /// at an angle, so walk the plotted slices in order: a slice owns the values
    /// up to and including its running total, and the first also owns 0. Nil
    /// below 0 or past the ring's total. Pass the exact array the chart plots,
    /// or a click resolves against slices that were never drawn.
    static func role(
        atAngleValue value: Double, in slices: [SupervisionSlice]
    ) -> SupervisionRole? {
        guard value >= 0 else { return nil }
        var runningTotal = 0
        for slice in slices where slice.count > 0 {
            runningTotal += slice.count
            if value <= Double(runningTotal) { return slice.role }
        }
        return nil
    }

    /// The slice under a click at `point`, relative to the donut's plot, or nil
    /// in the hole or outside the ring. Charts draws the ring across the plot's
    /// shorter side, starting at 12 o'clock and running clockwise.
    static func role(
        at point: CGPoint, plotSize: CGSize, innerRadiusRatio: Double,
        in slices: [SupervisionSlice]
    ) -> SupervisionRole? {
        let total = slices.reduce(0) { $0 + max($1.count, 0) }
        let outer = min(plotSize.width, plotSize.height) / 2
        guard total > 0, outer > 0 else { return nil }
        let dx = point.x - plotSize.width / 2
        let dy = point.y - plotSize.height / 2
        let radius = (dx * dx + dy * dy).squareRoot()
        guard radius >= outer * innerRadiusRatio, radius <= outer else { return nil }
        var radians = atan2(dx, -dy)
        if radians < 0 { radians += 2 * .pi }
        return role(atAngleValue: radians / (2 * .pi) * Double(total), in: slices)
    }

    /// The devices in `role`'s bucket, in their original order, or all of them
    /// when `role` is nil: the devices table's filter.
    static func devices(
        _ devices: [MobileDeviceInventoryItem], in role: SupervisionRole?
    ) -> [MobileDeviceInventoryItem] {
        guard let role else { return devices }
        return devices.filter { bucket(of: $0) == role }
    }

    /// Coarse device form factor. jamf-cli's `deviceType` is the OS family
    /// ("iOS") and cannot separate iPad from iPhone — that lives in the
    /// hardware model — so form factor is its own axis.
    enum FormFactor: Sendable, Equatable {
        case iPad, iPhone, appleTV, visionPro, other
    }

    /// Classify a device by hardware model, preferring the precise
    /// `modelIdentifier` ("iPhone5,2" / "iPad13,1" / "AppleTV5,3" / "RealityDevice14,1"), then the
    /// marketing `model` string ("iPhone 5 (CDMA)"), then the OS-family
    /// `deviceType` (only useful for distinguishing tvOS, and for legacy/list
    /// shapes that put the form factor there).
    static func classifyFormFactor(
        model: String?, modelIdentifier: String?, deviceType: String?
    ) -> FormFactor {
        let ident = (modelIdentifier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if ident.hasPrefix("iPad") { return .iPad }
        if ident.hasPrefix("iPhone") { return .iPhone }
        if ident.hasPrefix("AppleTV") { return .appleTV }
        if ident.hasPrefix("RealityDevice") { return .visionPro }

        if let m = model?.trimmingCharacters(in: .whitespacesAndNewlines),
           !m.isEmpty {
            if m.containsValue("iPad") { return .iPad }
            if m.containsValue("iPhone") { return .iPhone }
            if m.containsValue("Apple TV") ||
               m.containsValue("AppleTV") { return .appleTV }
            if m.containsValue("Vision Pro") { return .visionPro }
        }

        if let t = deviceType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !t.isEmpty {
            // Before the "TV" test; Jamf Pro 11.34 names the device type VISION_PRO.
            if t.containsValue("vision") { return .visionPro }
            if t.containsValue("tvOS") ||
               t.containsValue("AppleTV") ||
               t.containsValue("TV") { return .appleTV }
            if t.containsValue("iPad") { return .iPad }
            if t.containsValue("iPhone") { return .iPhone }
        }
        return .other
    }

    /// Form factor of one list row, read from the same fields `Snapshot` counts
    /// iPads and iPhones with: the current shape's `hardware` and `deviceType`,
    /// or the older flat shape's top-level `model` and `type`.
    static func formFactor(of row: MobileDeviceListRow) -> FormFactor {
        classifyFormFactor(
            model: row.hardware?.model ?? row.model,
            modelIdentifier: row.hardware?.modelIdentifier,
            deviceType: row.deviceType ?? row.type
        )
    }

    /// Form factor of one inventory row. The collected inventory's `hardware`
    /// section is null and its `deviceType` is the OS family ("iOS"), so when
    /// the row's own fields name nothing, the model comes from `listRow`: the
    /// `mobile-devices-list` row with the same id.
    static func formFactor(
        of device: MobileDeviceInventoryItem, listRow: MobileDeviceListRow?
    ) -> FormFactor {
        let own = classifyFormFactor(
            model: device.hardware?.model,
            modelIdentifier: device.hardware?.modelIdentifier,
            deviceType: device.deviceType
        )
        guard own == .other, let listRow else { return own }
        return formFactor(of: listRow)
    }

    // MARK: - Per-device fields
    //
    // The Jamf Pro API puts serial and model under `hardware` and the posture flags under
    // `security`. Earlier decoders read them under `general`, which stays as the fallback:
    // each accessor reads the current section first. nil means the device does not report
    // the field: unknown, never false or zero.

    /// Serial number from `hardware`, `general`, then the list row with the same id.
    static func serialNumber(
        of device: MobileDeviceInventoryItem, listRow: MobileDeviceListRow?
    ) -> String? {
        firstNonBlank(
            device.hardware?.serialNumber, device.general?.serialNumber, listRow?.serialNumber)
    }

    /// Marketing model from `hardware`, then the list row with the same id.
    static func model(
        of device: MobileDeviceInventoryItem, listRow: MobileDeviceListRow?
    ) -> String? {
        firstNonBlank(device.hardware?.model, listRow?.hardware?.model, listRow?.model)
    }

    /// No passcode set is not compliant, whatever Jamf's own flag says. Nil stays nil.
    static func passcodeCompliant(of device: MobileDeviceInventoryItem) -> Bool? {
        if device.security?.passcodePresent == false { return false }
        return device.security?.passcodeCompliant ?? device.general?.passcodeCompliant
    }

    static func activationLockEnabled(of device: MobileDeviceInventoryItem) -> Bool? {
        device.security?.activationLockEnabled ?? device.general?.activationLockEnabled
    }

    static func dataProtected(of device: MobileDeviceInventoryItem) -> Bool? {
        device.security?.dataProtected ?? device.general?.dataProtectionEnabled
    }

    /// Jailbreak status text: `security`'s flag as "Detected" or "None", else the status
    /// string earlier decoders read under `general`. A blank status is not a report.
    static func jailbreakStatus(of device: MobileDeviceInventoryItem) -> String? {
        if let flag = device.security?.jailBreakDetected { return flag ? "Detected" : "None" }
        return firstNonBlank(device.general?.jailbreakDetected)
    }

    /// The first value that is not blank after trimming, or nil when all are.
    static func firstNonBlank(_ values: String?...) -> String? {
        for value in values {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Text for the devices table's Type pill: the form factor when the model
    /// names one, otherwise the type jamf-cli reported, or "Unknown".
    static func typeLabel(for formFactor: FormFactor, deviceType: String?) -> String {
        switch formFactor {
        case .iPad: return "iPad"
        case .iPhone: return "iPhone"
        case .appleTV: return L("Apple TV")
        case .visionPro: return L("Apple Vision Pro")
        case .other:
            let type = (deviceType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return type.isEmpty ? L("Unknown") : type
        }
    }

    /// Version distribution order: higher count first, then the newer version.
    /// Dictionary order changes between runs, so tied counts need the tiebreak
    /// or their rows swap places between renders.
    static func osDistributionOrder(
        _ lhs: (osVersion: String, count: Int), _ rhs: (osVersion: String, count: Int)
    ) -> Bool {
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.osVersion.compare(rhs.osVersion, options: .numeric) == .orderedDescending
    }

    /// Everything the screens need from mobile device snapshots.
    /// Provides both light and rich device data sources, with computed KPIs
    /// preferring rich data when available.
    struct Snapshot: Sendable, Equatable {
        let isDetected: Bool
        var lightDevices: [MobileDeviceListRow]
        var richDevices: [MobileDeviceInventoryItem]
        let profiles: [MobileConfigProfileRow]
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keys are the
        /// on-disk kind names (`mobile-devices-list`, `classic-ios-profiles`); a
        /// kind absent from disk is absent from the map.
        var sourceDates: [String: Date] = [:]
        /// The date of the read file the device rows came from: the inventory's when its rows
        /// are the devices, else the list's.
        var rowsDate: Date?
        /// A device snapshot was collected and read, whether or not it holds any device.
        var inventoryCollected = false
        /// Each cached mobile feed's newest release per major, for the OS-behind finding.
        var latestByFeed: [String: [Int: String]] = [:]
        /// The devices the update scan lists with errors (`MobileFinding`); nil when no scan
        /// has run.
        var updateErrors: MobileFinding.UpdateErrors?
        /// The kind folder the device rows came from (`deviceKind` or `legacyInventoryKind`);
        /// nil when none was read.
        var inventoryKind: String?
        /// The date of the file those rows came from; nil with none, or when its folder is not
        /// read (a link at the newest name).
        var inventoryDate: Date?
        /// A mobile device file of either kind is on disk and neither it nor the list could be
        /// read, or a link sits at the newest stamp of the kind the rows came from (of either
        /// kind when none were read): the rows are missing or stand in from an older file
        /// because the read failed, which a count of 0 devices does not say.
        var inventoryUnreadable = false

        // MARK: - Computed properties

        var totalDevices: Int {
            richDevices.isEmpty ? lightDevices.count : richDevices.count
        }

        /// The form factor of each device `totalDevices` counts, so the families and "Other" add
        /// up to it: an inventory device through `formFactor(of:listRow:)`, joined to its list row
        /// by id (a legacy `mobile-device-inventory-details` snapshot can have a null `hardware`
        /// section while the list beside it carries the model), or each list row when no
        /// inventory was collected. A list row no inventory device joins is no device of the total.
        private var formFactors: [FormFactor] {
            guard !richDevices.isEmpty else {
                return lightDevices.map(MobileFleetService.formFactor(of:))
            }
            let listRows = lightDevicesByID
            return richDevices.map { device in
                MobileFleetService.formFactor(
                    of: device, listRow: device.mobileDeviceId.flatMap { listRows[$0] })
            }
        }

        private func formFactorCount(_ factor: FormFactor) -> Int {
            formFactors.filter { $0 == factor }.count
        }

        /// List rows keyed by id, to join an inventory row to its list row:
        /// jamf-cli's list `id` is the inventory's `mobileDeviceId`. The first
        /// row wins when an id repeats.
        var lightDevicesByID: [String: MobileDeviceListRow] {
            var byID: [String: MobileDeviceListRow] = [:]
            for row in lightDevices {
                guard let id = row.id, byID[id] == nil else { continue }
                byID[id] = row
            }
            return byID
        }

        var iPadCount: Int { formFactorCount(.iPad) }

        var iPhoneCount: Int { formFactorCount(.iPhone) }

        var appleTVCount: Int { formFactorCount(.appleTV) }

        var visionProCount: Int { formFactorCount(.visionPro) }

        /// Devices no family above names (an iPod touch, a model it does not know), counted
        /// over the same devices as the families, so the cards add up to `totalDevices`.
        var otherCount: Int { formFactorCount(.other) }

        var managedCount: Int {
            richDevices.filter { MobileSummary.managedFlag(of: $0) == true }.count
        }

        var unmanagedCount: Int {
            richDevices.filter { MobileSummary.device($0).isUnmanaged }.count
        }

        var supervisedCount: Int {
            richDevices.filter { $0.general?.supervised == true }.count
        }

        /// Bucket count of supervised / unsupervised / unmanaged devices for the
        /// supervision counts, counted through
        /// `MobileFleetService.bucket(of:)` so the donut and the devices table's
        /// filter can never disagree about a device. The Unknown row appears
        /// only when some device falls in it; the other three always show.
        var supervisionBreakdown: [(label: String, count: Int, role: SupervisionRole)] {
            var counts: [SupervisionRole: Int] = [:]
            for device in richDevices {
                counts[MobileFleetService.bucket(of: device), default: 0] += 1
            }
            return SupervisionRole.allCases
                .filter { $0 != .unknown || counts[$0] != nil }
                .map { role in (label: role.label, count: counts[role] ?? 0, role: role) }
        }

        /// The slices the donut plots: the breakdown without its empty buckets.
        /// The chart and the click path, which enters through
        /// `MobileFleetService.role(at:plotSize:innerRadiusRatio:in:)`, both read
        /// this one array.
        var supervisionSlices: [SupervisionSlice] {
            supervisionBreakdown
                .filter { $0.count > 0 }
                .map { (role: $0.role, count: $0.count) }
        }

        /// Per-method counts derived from `general.deviceOwnershipType`. Maps the
        /// raw enum to a human label; falls back to the raw value for forward
        /// compatibility when Jamf adds new methods. Sorted descending by count.
        var enrollmentMethodDistribution: [(method: String, count: Int)] {
            let raw = richDevices.compactMap { device -> String? in
                guard let value = device.general?.deviceOwnershipType?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
                else { return nil }
                return Self.enrollmentMethodLabel(for: value)
            }
            let grouped = Dictionary(grouping: raw) { $0 }
            return grouped
                .map { (method: $0.key, count: $0.value.count) }
                .sorted { lhs, rhs in
                    if lhs.count != rhs.count { return lhs.count > rhs.count }
                    return lhs.method < rhs.method
                }
        }

        /// Map a raw `deviceOwnershipType` value to a display label that matches
        /// the Python side's `_mobile_enrollment_label`. Unknown values pass
        /// through unchanged for forward compatibility.
        static func enrollmentMethodLabel(for raw: String) -> String {
            switch raw {
            case "Institutional": return L("ADE / Institutional")
            case "UserEnrollment": return L("User Enrollment")
            case "AccountDrivenUserEnrollment": return L("Account-Driven User Enrollment")
            case "AccountDrivenDeviceEnrollment": return L("Account-Driven Device Enrollment")
            case "Personal": return L("Personal / BYOD")
            case "PersonalDeviceProfile": return L("Personal Device Profile (legacy)")
            default: return raw
            }
        }

        // The three posture counts below are nil when no device in the snapshot
        // carries the field at all. A snapshot collected without the SECURITY
        // section (an older collect, or a hand-run command) has none of them,
        // so "absent everywhere" means not collected; counting it as 0 compliant
        // or "Clean" states a fact the data does not hold.

        /// Devices reporting `passcodeCompliant == true`, or nil when no device
        /// reports the field.
        var passcodeCompliantCount: Int? {
            let reported = richDevices.compactMap(MobileFleetService.passcodeCompliant(of:))
            guard !reported.isEmpty else { return nil }
            return reported.filter { $0 }.count
        }

        /// Devices reporting `activationLockEnabled == true`, or nil when no
        /// device reports the field.
        var activationLockEnabledCount: Int? {
            let reported = richDevices.compactMap(MobileFleetService.activationLockEnabled(of:))
            guard !reported.isEmpty else { return nil }
            return reported.filter { $0 }.count
        }

        /// Devices whose jailbreak status is anything but "none", or nil when no
        /// device reports a status. A blank status is not a report.
        var jailbreakDetectedCount: Int? {
            let reported = richDevices.compactMap { MobileSummary.device($0).jailbroken }
            guard !reported.isEmpty else { return nil }
            return reported.filter { $0 }.count
        }

        /// Every measured version, most devices first; a screen that caps it says "N of M".
        var osDistribution: [(osVersion: String, count: Int)] {
            let osVersions: [String] = richDevices.compactMap { device in
                device.general?.osVersion
            }.filter(OSVersionName.isMeasured).map(OSVersionName.normalized)

            let grouped = Dictionary(grouping: osVersions) { $0 }
            let sorted = grouped.map { (osVersion: $0.key, count: $0.value.count) }
                .sorted { MobileFleetService.osDistributionOrder($0, $1) }
            return sorted
        }

        /// The date beside the devices: their own file's, or `snapshotDate` (the profiles') when
        /// no device file was read. `snapshotDate` alone can be a file that held no device.
        var devicesDate: Date? { inventoryCollected ? rowsDate : snapshotDate }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: MobileFleetService.deviceKind)
        }

        /// Empty snapshot used when no mobile device data exists.
        static let empty = Snapshot(
            isDetected: false,
            lightDevices: [],
            richDevices: [],
            profiles: [],
            sourceFile: nil,
            snapshotDate: nil
        )

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.isDetected == rhs.isDetected &&
            lhs.lightDevices.count == rhs.lightDevices.count &&
            lhs.richDevices.count == rhs.richDevices.count &&
            lhs.profiles.count == rhs.profiles.count &&
            lhs.sourceFile == rhs.sourceFile &&
            lhs.snapshotDate == rhs.snapshotDate &&
            lhs.rowsDate == rhs.rowsDate &&
            lhs.sourceDates == rhs.sourceDates &&
            lhs.inventoryCollected == rhs.inventoryCollected &&
            lhs.inventoryUnreadable == rhs.inventoryUnreadable &&
            lhs.inventoryDate == rhs.inventoryDate &&
            lhs.latestByFeed == rhs.latestByFeed &&
            lhs.updateErrors == rhs.updateErrors
        }
    }

    /// Returns the newest mobile device snapshot for `profile`. Returns `.empty`
    /// when no data is available — that's a normal state for tenants that don't
    /// manage mobile devices.
    static func load(profile: String) -> Snapshot {
        guard let dir = WorkspacePaths.dataDirOrLog(for: profile, category: .ui) else {
            // A refused data folder is an inventory that could not be read, not one never run.
            guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
            var refused = Snapshot.empty
            refused.inventoryUnreadable = true
            return refused
        }
        // A screen's read is not a report's: it records no SOFA refusal.
        return load(dataDir: dir, recordingFeed: false)
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    ///
    /// The inventory rows come from the newest of `mobile-devices-list` and a legacy
    /// `mobile-device-inventory-details` snapshot whose rows carry inventory sections.
    static func load(dataDir dir: URL, recordingFeed: Bool = true) -> Snapshot {
        func newest(_ kind: String) -> URL? {
            FileManager.newestJSONFile(in: dir.appendingPathComponent(kind, isDirectory: true))
        }
        // The pick drops a link that leaves its folder and says nothing; this records one for
        // the report's "Left out" list, whichever file the rows come from.
        for kind in [deviceKind, legacyInventoryKind, "classic-ios-profiles"] {
            _ = ServerHealth.newestIsPlanted(dataDir: dir, kind: kind)
        }
        let listURL = newest(deviceKind)
        let candidates = [listURL, newest(legacyInventoryKind)].compactMap { $0 }
        let source = inventorySource(among: candidates, inside: dir)
        let profilesURL = newest("classic-ios-profiles")
        for (kind, url) in [
            (deviceKind, listURL), (legacyInventoryKind, newest(legacyInventoryKind)),
            ("classic-ios-profiles", profilesURL),
        ] where url == nil {
            AttentionLog.noteNone([kind], in: dir)
        }
        var snapshot = assemble(
            listURL: listURL, inventoryURL: source?.url, inventoryRows: source?.devices,
            profilesURL: profilesURL)
        // A picked inventory file with no rows leaves the list's devices, so the list is named.
        let pickedKind = source?.url.deletingLastPathComponent().lastPathComponent
        let listSupplies = source?.devices.isEmpty == true && !snapshot.lightDevices.isEmpty
        snapshot.inventoryKind = listSupplies ? deviceKind : pickedKind
        // The picker drops a link planted at the newest stamp, which would read as no devices or
        // let an older file of its kind stand in; the other readers ask `newestIsPlanted` first
        // too. Rows read from the other kind stay a read inventory, so only the kind the rows
        // came from (and the picked file's) counts, or either kind when none were read.
        let planted = [deviceKind, legacyInventoryKind].contains {
            (pickedKind == nil || pickedKind == $0 || snapshot.inventoryKind == $0)
                && ServerHealth.newestIsPlanted(dataDir: dir, kind: $0)
        }
        snapshot.inventoryUnreadable = planted
            || (!candidates.isEmpty && !snapshot.inventoryCollected)
        let rowsKind = snapshot.inventoryKind ?? deviceKind
        if !FileManager.isUnreadableSnapshotFolder(
            dir.appendingPathComponent(rowsKind, isDirectory: true)) {
            snapshot.inventoryDate = snapshot.rowsDate
        }
        guard snapshot.isDetected else { return snapshot }
        snapshot.latestByFeed = SOFAFeedService.mobileLatestByMajor(
            SOFAFeedService.load(dataDir: dir, recording: recordingFeed).rows)
        // The workbook's pick: the newest file across the scan's spellings, a planted link
        // included, so a refusal is recorded for the file the report read, not an older one.
        let scanKinds = CoreDashboard.updateFailureKinds
        snapshot.updateErrors = CoreDashboard.newestSnapshot(names: scanKinds, dataDir: dir)
            .flatMap { BoundedFile.readNewestSnapshotLogged($0, kind: scanKinds, inside: dir) }
            .flatMap(MobileFinding.updateErrors(in:))
        return snapshot
    }

    /// Test seam: load directly from arbitrary file URLs.
    static func load(listURL: URL?, inventoryURL: URL?, profilesURL: URL?) -> Snapshot {
        assemble(
            listURL: listURL, inventoryURL: inventoryURL,
            inventoryRows: inventoryURL.flatMap { inventoryRows(at: $0) }, profilesURL: profilesURL)
    }

    /// Whether a decoded row has any inventory section. The flat list older jamf-cli
    /// wrote to `mobile-devices-list` decodes into rows with every field nil; counting
    /// those as inventory would report every device as one that says nothing about
    /// itself.
    static func carriesInventory(_ device: MobileDeviceInventoryItem) -> Bool {
        device.mobileDeviceId != nil || device.deviceType != nil || device.general != nil
            || device.hardware != nil || device.security != nil
            || device.userAndLocation != nil || device.applications != nil
    }

    /// The inventory rows in `url`, or nil when the file cannot be read or decoded.
    static func inventoryRows(
        at url: URL, inside root: URL? = nil
    ) -> [MobileDeviceInventoryItem]? {
        inventoryRead(at: url, inside: root)?.rows
    }

    /// The rows and the bytes they came from, so a caller that verifies the file does not read
    /// it twice.
    private static func inventoryRead(
        at url: URL, inside root: URL?
    ) -> (rows: [MobileDeviceInventoryItem], data: Data)? {
        guard let data = BoundedFile.readLogged(url, inside: root),
              let rows = inventoryRows(from: data, file: url) else { return nil }
        return (rows, data)
    }

    /// The inventory rows in a file's bytes: only the rows that carry an inventory section.
    /// Throws `.undecodable` where `inventoryRows(at:)` returns nil for a read and a decode
    /// failure alike.
    static func inventoryRows(decoding data: Data) throws -> [MobileDeviceInventoryItem] {
        guard let devices = try? JSONDecoder().decode(
            [MobileDeviceInventoryItem].self, from: data.nullAsEmptyList)
        else { throw SnapshotReadFailure(.undecodable) }
        return devices.filter(carriesInventory)
    }

    private static func inventoryRows(from data: Data, file: URL) -> [MobileDeviceInventoryItem]? {
        guard let rows = try? inventoryRows(decoding: data) else {
            AppLogger.collect.info(
                "MobileFleetService: failed to decode \(file.lastPathComponent, privacy: .private)"
            )
            return nil
        }
        return rows
    }

    /// A file the inventory reader takes instead of the list reader: some row holds a field
    /// no list row has. `deviceType` and `hardware` are in both shapes.
    static func isInventoryFile(_ data: Data) -> Bool {
        (try? inventoryRows(decoding: data)).map(hasInventoryOnlyField) == true
    }

    private static func hasInventoryOnlyField(_ rows: [MobileDeviceInventoryItem]) -> Bool {
        rows.contains {
            $0.mobileDeviceId != nil || $0.general != nil || $0.security != nil
                || $0.userAndLocation != nil || $0.applications != nil
        }
    }

    /// The light list's rows in a file's bytes; throws `.undecodable`.
    static func listRows(decoding data: Data) throws -> [MobileDeviceListRow] {
        guard let devices = try? JSONDecoder().decode(
            [MobileDeviceListRow].self, from: data.nullAsEmptyList)
        else { throw SnapshotReadFailure(.undecodable) }
        return devices
    }

    /// The newest of `candidates` that holds inventory rows, by filename stamp. A newer
    /// file with none (the flat list) does not hide an older one that has them. When no
    /// candidate has rows, the newest readable one is returned empty, so an empty
    /// snapshot still counts as detected.
    static func inventorySource(
        among candidates: [URL], inside root: URL? = nil
    ) -> (url: URL, devices: [MobileDeviceInventoryItem], data: Data)? {
        // No root is a test's own files, which no run reports on.
        guard let root else {
            return inventoryChoice(among: candidates) { BoundedFile.readLogged($0) }
        }
        func kind(of url: URL) -> String {
            CoreDashboard.spelling(of: url, in: [
                deviceKind, "mobile_devices_list",
                legacyInventoryKind, "mobile_device_inventory_details",
            ]) ?? deviceKind
        }
        return inventoryChoice(among: candidates, decoded: { url, data, ok in
            let name = kind(of: url)
            if ok { return AttentionLog.noteReadable([name]) }
            // The devices list has a second reader (`listRows`): refused only when both fail.
            if [deviceKind, "mobile_devices_list"].contains(name),
               (try? listRows(decoding: data)) != nil { return }
            BoundedFile.noteOtherRefusal(kind: name, reason: BoundedFile.notAListReason)
        }) {
            BoundedFile.readNewestSnapshotLogged($0, kind: [kind(of: $0)], inside: root)
        }
    }

    /// The choice `inventorySource` makes, with the bytes of a candidate supplied by `bytes`
    /// (nil: unreadable). `inventorySource` reads each file only when the walk reaches it; a
    /// caller that already holds the bytes of a day's files returns them from the closure.
    static func inventoryChoice(
        among candidates: [URL], decoded: (URL, Data, Bool) -> Void = { _, _, _ in },
        bytes: (URL) -> Data?
    ) -> (url: URL, devices: [MobileDeviceInventoryItem], data: Data)? {
        let newestFirst = FileManager.sortedBySnapshotAge(
            candidates.filter(FileManager.isSelectableSnapshot), newestFirst: true) { $0 }
        var readableButEmpty: (url: URL, data: Data)?
        for url in newestFirst {
            guard let data = bytes(url) else { continue }
            // A file with no inventory-only field is the list reader's: where that reader
            // refuses it too, neither read it, and no rows is not no devices.
            let read = inventoryRows(from: data, file: url).flatMap {
                hasInventoryOnlyField($0) || (try? listRows(decoding: data)) != nil ? $0 : nil
            }
            decoded(url, data, read != nil)
            guard let rows = read else { continue }
            if !rows.isEmpty { return (url, rows, data) }
            readableButEmpty = readableButEmpty ?? (url, data)
        }
        return readableButEmpty.map { (url: $0.url, devices: [], data: $0.data) }
    }

    private static func assemble(
        listURL: URL?, inventoryURL: URL?, inventoryRows: [MobileDeviceInventoryItem]?,
        profilesURL: URL?
    ) -> Snapshot {
        guard listURL != nil || inventoryURL != nil || profilesURL != nil else {
            return .empty
        }

        // Track whether at least one loader decoded a non-nil result. A readable
        // empty file counts as "detected" (mirrors ProtectDashboardService). A URL
        // that is present but whose data cannot be decoded is a decode failure and
        // is logged; it does NOT count as detected.
        var readSomething = inventoryRows != nil
        var listRead = false
        let lightDevices = loadDeviceList(from: listURL, success: &listRead)
        readSomething = readSomething || listRead
        var profilesRead = false
        let profiles = loadProfiles(from: profilesURL, success: &profilesRead)
        readSomething = readSomething || profilesRead

        // Determine source file and date from the most recent of the three
        // The date a file stands for is its name's stamp, mtime only without one, so a sync
        // re-stamp cannot make an old snapshot look fresh (`FileManager.snapshotDate`).
        let sourceFiles = [listURL, inventoryURL, profilesURL].compactMap { $0 }
        let sourceFile = sourceFiles.max {
            (FileManager.snapshotDate(of: $0) ?? .distantPast)
                < (FileManager.snapshotDate(of: $1) ?? .distantPast)
        }
        // Only a file that was read dates the snapshot.
        let snapshotDate = [
            (listURL, listRead), (inventoryURL, inventoryRows != nil),
            (profilesURL, profilesRead),
        ].compactMap { FileManager.dateOfData(in: $0.0, read: $0.1) }.max()

        // Per-kind freshness for the chip row, from a file that is there — honest even when a
        // kind's own decode failed (see PatchStatusService). A stamp that lies reads as no date.
        var sourceDates: [String: Date] = [:]
        for (kind, url) in [
            (deviceKind, listURL),
            ("classic-ios-profiles", profilesURL),
        ] {
            guard let url, FileManager.default.fileExists(atPath: url.path),
                  let d = FileManager.snapshotDate(of: url)
            else { continue }
            sourceDates[kind] = d
        }

        // The inventory's file only when its rows were read and the list does not supply the
        // devices: a file's name dates nothing that was not read.
        let fromInventory = inventoryRows.map { !$0.isEmpty || lightDevices.isEmpty } ?? false
        let rowsURL = fromInventory ? inventoryURL : listURL

        return Snapshot(
            isDetected: readSomething,
            lightDevices: lightDevices,
            richDevices: inventoryRows ?? [],
            profiles: profiles,
            sourceFile: sourceFile,
            snapshotDate: snapshotDate,
            sourceDates: sourceDates,
            rowsDate: FileManager.dateOfData(in: rowsURL, read: fromInventory || listRead),
            inventoryCollected: listRead || inventoryRows != nil
        )
    }

    // MARK: - Summary count derivation

    /// Device count from a raw `mobile-devices-list` snapshot's bytes, for the
    /// "Devices" summary/tile field: the `totalCount` of a
    /// `{totalCount, results}` envelope, unless its rows are more, else the rows of the list, bare
    /// or in its envelope (`loadDeviceList`'s decode). Returns nil when the data
    /// decodes as neither — absence is never reported as 0.
    static func deviceCount(fromMobileDevicesListData data: Data) -> Int? {
        // Asked first: a list read out of its envelope has lost the total.
        if let envelope = try? JSONDecoder().decode(MobileDevicesListEnvelope.self, from: data),
           let total = envelope.totalCount, total >= envelope.results?.count ?? 0 { return total }
        return (try? JSONDecoder().decode(
            [MobileDeviceListRow].self, from: data.nullAsEmptyList))?.count
    }

    private struct MobileDevicesListEnvelope: Decodable, Sendable {
        let totalCount: Int?
        /// Decoded so that a damaged list fails the envelope, and its count with it.
        let results: [MobileDeviceListRow]?
    }

    // MARK: - Internals

    private static func loadDeviceList(
        from url: URL?, success: inout Bool
    ) -> [MobileDeviceListRow] {
        guard let url else { return [] }
        // A refusal is filed under this reader's kind, as its readable mark below is: the kind
        // read off an odd file name is one nothing marks, so its item never cleared.
        guard let data = BoundedFile.readNewestSnapshotLogged(
            url, kind: [deviceKind],
            inside: url.deletingLastPathComponent().deletingLastPathComponent())
        else { return [] }
        guard let devices = try? listRows(decoding: data) else {
            // A file in the inventory shape is used as inventory rows: refused only when
            // neither reader can use it.
            if isInventoryFile(data) {
                AttentionLog.noteReadable([deviceKind])
            } else {
                BoundedFile.noteOtherRefusal(kind: deviceKind, reason: BoundedFile.notAListReason)
            }
            AppLogger.collect.info(
                "MobileFleetService: failed to decode mobile-devices-list at \(url.lastPathComponent, privacy: .private)"
            )
            return []
        }
        AttentionLog.noteReadable([deviceKind])
        success = true
        return devices
    }

    private static func loadProfiles(
        from url: URL?, success: inout Bool
    ) -> [MobileConfigProfileRow] {
        guard let url else { return [] }
        // A file that is there and cannot be read is named in the report's "Left out" list.
        guard let data = BoundedFile.readNewestSnapshotLogged(
            url, kind: ["classic-ios-profiles"],
            inside: url.deletingLastPathComponent().deletingLastPathComponent())
        else { return [] }
        if let profiles = try? JSONDecoder().decode(
            [MobileConfigProfileRow].self, from: data.nullAsEmptyList) {
            AttentionLog.noteReadable(["classic-ios-profiles"])
            success = true
            return profiles
        }
        BoundedFile.noteOtherRefusal(
            kind: "classic-ios-profiles", reason: BoundedFile.notAListReason)
        AppLogger.collect.info(
            "MobileFleetService: failed to decode classic-ios-profiles at \(url.lastPathComponent, privacy: .private)"
        )
        return []
    }
}
extension MobileFleetService {
    /// What Mobile Devices shows from a snapshot, counted once when it loads (off the main
    /// actor) instead of walking every device on each redraw.
    struct Figures: Sendable {
        var iPadCount = 0
        var iPhoneCount = 0
        var passcodeCompliantCount: Int?
        var activationLockEnabledCount: Int?
        var jailbreakDetectedCount: Int?
        var supervisionBreakdown: [(label: String, count: Int, role: SupervisionRole)] = []
        var supervisionSlices: [SupervisionSlice] = []
        var enrollmentMethodDistribution: [(method: String, count: Int)] = []
        var osDistribution: [(osVersion: String, count: Int)] = []
        var lightDevicesByID: [String: MobileDeviceListRow] = [:]

        init() {}

        init(_ snapshot: Snapshot) {
            iPadCount = snapshot.iPadCount
            iPhoneCount = snapshot.iPhoneCount
            passcodeCompliantCount = snapshot.passcodeCompliantCount
            activationLockEnabledCount = snapshot.activationLockEnabledCount
            jailbreakDetectedCount = snapshot.jailbreakDetectedCount
            supervisionBreakdown = snapshot.supervisionBreakdown
            supervisionSlices = snapshot.supervisionSlices
            enrollmentMethodDistribution = snapshot.enrollmentMethodDistribution
            osDistribution = snapshot.osDistribution
            lightDevicesByID = snapshot.lightDevicesByID
        }
    }
}
