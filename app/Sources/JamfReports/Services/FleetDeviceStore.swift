import Foundation

/// The workspace's devices as `FleetDevice`s, for the device list and every count that opens it.
/// Collected facts are read off the main actor and kept until a snapshot changes; verdicts are
/// derived from them and a `DeviceRules` value, again whenever the rules change, by the existing
/// calculators (`StaleRule`, `RiskScoringService`, `ManagementHealth`, `ContactGap`,
/// `MobileFinding`, `ProtectAgentHealth`).
@MainActor
@Observable
final class FleetDeviceStore {
    enum State: Sendable, Equatable { case idle, loading, loaded }

    private(set) var devices: [FleetDevice] = []
    /// The Mac records the devices were built from, for the change match and prestage check.
    private(set) var macRecords: [DeviceInventoryRecord] = []
    /// Newest snapshot date per source.
    private(set) var collected: [DeviceSource: Date] = [:]
    /// Why the workspace has no data for a fact.
    private(set) var notCollected: [DeviceFact: NotCollectedReason] = [:]
    /// Sources whose snapshot exists but could not be read, with why; the list says so and
    /// lists the other sources.
    private(set) var unreadable: [DeviceSource: String] = [:]
    /// Why `jamf_cli.data_dir` is not used, when it is not: the list then has no source to name.
    private(set) var folderRefusal: WorkspacePaths.DataDirRefusal?
    /// What reading the Mac inventory skipped or could not parse, as the inventory reports it.
    private(set) var readWarnings: [String] = []
    /// The Jamf Protect match behind the devices' Protect layer; nil when the workspace has no
    /// Protect or its list gave none.
    private(set) var protectCorrelation: ProtectProCorrelation?
    /// The Security Cloud match; nil when the layer is withheld, not read or cannot run (Jamf
    /// School, no inventory).
    private(set) var securityCloudCorrelation: SecurityCloudCorrelation?
    /// What the Security Cloud list held, or why it held nothing; nil when the workspace has no
    /// Security Cloud.
    private(set) var securityCloudRead: SecurityRiskRead?
    /// When each layer's list was collected.
    private(set) var layerDates: [SecurityLayer: Date] = [:]
    /// The limit, in hours, of a layer whose list is newer than its inventory by more.
    private(set) var layerWithheld: [SecurityLayer: Int] = [:]
    /// `macRecords` positions by Jamf Pro ID, built on first use after each assignment.
    @ObservationIgnored private var macRecordIndex: [String: Int]?
    @ObservationIgnored private var fileVaultNotedKeys: Set<String>?
    private(set) var state = State.idle
    /// Raised whenever `devices` is replaced, so a view keys its work on it instead of the array.
    private(set) var revision = 0
    /// How many times facts, and the security agent's lookup, were read from disk; the seam
    /// tests count through.
    @ObservationIgnored private(set) var factReads = 0
    @ObservationIgnored private(set) var lookupReads = 0
    @ObservationIgnored private var noBinaryCount: (revision: Int, count: Int)?
    @ObservationIgnored private var noBinaryInBand: (revision: Int, counts: [DevicePredicate: Int])?

    /// The change comparison behind a change link (`WorkspaceStore.resolveChangeFilter`),
    /// set by the owning `WorkspaceStore`.
    @ObservationIgnored var resolveChange:
        (@MainActor (ChangeFilter, StaleRule, SecurityControlPolicy) async -> ChangeFilterResult)?

    /// The Changed filter's match from the change log (`WorkspaceStore.resolveChangeLog`), set
    /// by the owning `WorkspaceStore`.
    @ObservationIgnored var resolveChangeLog:
        (@MainActor (ChangeWindow, ChangeFact?) async -> ChangeLogMatch)?

    /// Awaited after a load's read and before it lands: tests hold a load here to finish
    /// another first.
    @ObservationIgnored var beforeLanding: (@MainActor () async -> Void)?
    /// A Refresh that no load has landed yet.
    @ObservationIgnored private var refreshAsked = false

    @ObservationIgnored private var facts: Facts?
    @ObservationIgnored private var rules: DeviceRules?
    @ObservationIgnored private var generation = 0

    /// Where the facts came from: a different value reads them again.
    struct Source: Sendable, Equatable {
        var workspace: String
        var demoMode: Bool
        var school: Bool
        /// Jamf Protect is part of the workspace (`EnvironmentProducts`).
        var protect: Bool
        /// Security Cloud is part of the workspace.
        var securityCloud = false
        /// `jamf_cli.max_cache_age_hours` as the summary reads it: a match against inventory
        /// older than this, behind a newer list, is left out.
        var maxCacheAgeHours = JamfCLIConfig.defaultMaxCacheAgeHours
    }

    /// What was read from disk; rules do not change it.
    struct Facts: Sendable {
        var source: Source
        var stamps: [String: Date]
        var macRecords: [DeviceInventoryRecord] = []
        /// The keys the summary leaves Macs out by, from the load that read `macRecords`; nil
        /// when it had none (no file read, the demo). Every per-Mac scope count reads them.
        var unmanagedKeys: UnmanagedKeys?
        /// The per-Mac section snapshots the management findings join to `macRecords`.
        var macSections = MacSectionFacts.empty
        var macCollected: Date?
        /// The day of the `computers` snapshot `macRecords` was read from, which the enrollment
        /// safety net judges the inventory by; `macCollected` is that of the file that supplied
        /// the Macs.
        var computersDate: Date?
        var patchCollected = false
        var mobile: [FleetDevice] = []
        var mobileFindings: [String: Set<MobileFinding>] = [:]
        var school: [FleetDevice] = []
        /// The School rows `school` was converted from, in the same order, for the stale check.
        var schoolSources: [SchoolFleetService.Device] = []
        var collected: [DeviceSource: Date] = [:]
        var notCollected: [DeviceFact: NotCollectedReason] = [:]
        var unreadable: [DeviceSource: String] = [:]
        var folderRefusal: WorkspacePaths.DataDirRefusal?
        var readWarnings: [String] = []
        var protect: ProtectProCorrelation?
        var protectHealth: ProtectAgentHealth?
        /// Why the Protect readings are missing when `protect` is nil.
        var protectMissing = NotCollectedReason.neverCollected
        var securityCloud: SecurityCloudCorrelation?
        /// What the Security Cloud list held; nil when the workspace has none or nothing was read.
        var securityCloudRead: SecurityRiskRead?
        /// The collect date of each layer's newest list.
        var layerStamps: [SecurityLayer: Date] = [:]
        /// The limit of each layer whose match is withheld (`layerWithheld(_:)`).
        var layerWithheld: [SecurityLayer: Int] = [:]
        /// The UDID of each Jamf Pro mobile device, in `mobile` order, nil where it has none;
        /// empty with the light list.
        var mobileUDIDs: [String?] = []
        /// The security agent column the lookup was read for, and the lookup.
        var agentColumn: String?
        var agentLookup: [String: String] = [:]
        var agentResultsUnread = false
        /// The date each source's devices are judged at: its snapshot's collect date, so a count
        /// taken at collect time and the list opened later agree (spec section 3, "As of when").
        var judgedAt: [DeviceSource: Date] = [:]
        /// The day the Macs' ages are counted to, which can be later than the `computers` date
        /// shown as collected; nil when no inventory was loaded from files.
        var macJudging: JudgingDate?
        /// When the facts were read: the date a source with no snapshot date is judged at.
        var readAt = Date()
        /// The clock certificates and MDM profiles are judged against: when the facts were read,
        /// then each later Refresh or new day.
        var expiryAt = Date()
    }

    // MARK: - Load

    /// `previous` while its source and file stamps still hold, nil when they must be read again.
    /// Expiry runs against today, so a Refresh or a new day moves its clock without a read.
    private nonisolated static func kept(
        _ previous: Facts?, source: Source, stamps: [String: Date], refresh: Bool, now: Date
    ) -> (facts: Facts, expiryMoved: Bool)? {
        guard var facts = previous, facts.source == source, facts.stamps == stamps else {
            return nil
        }
        let moved = refresh || !Calendar.current.isDate(facts.expiryAt, inSameDayAs: now)
        if moved { facts.expiryAt = now }
        return (facts, moved)
    }

    /// Reads the workspace's snapshots off the main actor unless the source and the snapshot
    /// stamps are unchanged, then derives verdicts unless the rules are unchanged too. A change
    /// of the security agent's column re-reads only its lookup. A nil `maxCacheAgeHours` is read
    /// from the workspace's config with the file, as the summary reads it (168 with no limit
    /// set, and in demo mode without a read); a changed limit reads the facts again.
    func load(
        workspace: String, rules: DeviceRules, demoMode: Bool, products: EnvironmentProducts,
        maxCacheAgeHours: Int? = nil, refresh: Bool = false, now: Date = Date()
    ) async {
        // A later load or a clear() drops this one when it lands, whatever order they finish in.
        generation += 1
        let generation = self.generation
        // Asked for until a load lands, so a plain reload that overtakes a Refresh keeps it.
        refreshAsked = refreshAsked || refresh
        let refresh = refreshAsked
        let previous = facts
        let previousRules = self.rules
        if previous == nil { state = .loading }
        let agentColumn = rules.securityAgent?.column
        let outcome = await Task.detached(priority: .userInitiated) {
            () -> (facts: Facts, reread: Bool, lookupRead: Bool, devices: [FleetDevice]?) in
            let source = Source(
                workspace: workspace, demoMode: demoMode, school: products.isSchool,
                protect: products.has(.protect), securityCloud: products.has(.securityCloud),
                maxCacheAgeHours: maxCacheAgeHours
                    ?? (demoMode
                        ? JamfCLIConfig.defaultMaxCacheAgeHours
                        : Self.configuredMaxCacheAgeHours(workspace: workspace)))
            let stamps = demoMode ? [:] : Self.stamps(workspace: workspace)
            let kept = Self.kept(
                previous, source: source, stamps: stamps, refresh: refresh, now: now)
            var facts = kept?.facts ?? Self.readFacts(source: source, stamps: stamps)
            let reread = kept == nil
            let lookupRead = !demoMode && agentColumn != nil
                && (reread || facts.agentColumn != agentColumn)
            if reread || facts.agentColumn != agentColumn {
                facts.agentColumn = agentColumn
                let lookup = demoMode || agentColumn == nil ? [:]
                    : RiskScoringService.agentStatusLookup(
                        profile: workspace, eaColumn: agentColumn ?? "")
                facts.agentLookup = lookup ?? [:]
                facts.agentResultsUnread = lookup == nil
            }
            let unchanged = !reread && kept?.expiryMoved != true && previousRules == rules
                && previous?.agentColumn == agentColumn
            return (facts, reread, lookupRead,
                    unchanged ? nil : Self.derive(facts, rules: rules))
        }.value
        await beforeLanding?()
        guard generation == self.generation else { return }
        refreshAsked = false
        if outcome.reread { factReads += 1 }
        if outcome.lookupRead { lookupReads += 1 }
        facts = outcome.facts
        self.rules = rules
        if let derived = outcome.devices {
            devices = derived
            revision += 1
        }
        macRecords = outcome.facts.macRecords
        macRecordIndex = nil
        fileVaultNotedKeys = nil
        collected = outcome.facts.collected
        notCollected = outcome.facts.notCollected
        unreadable = outcome.facts.unreadable
        folderRefusal = outcome.facts.folderRefusal
        readWarnings = outcome.facts.readWarnings
        if outcome.facts.agentResultsUnread {
            readWarnings.append(L("The newest extension-attribute results file could not be read, so risk scores leave out the security agent."))
        }
        protectCorrelation = outcome.facts.protect
        securityCloudCorrelation = outcome.facts.securityCloud
        securityCloudRead = outcome.facts.securityCloudRead
        layerDates = outcome.facts.layerStamps
        layerWithheld = outcome.facts.layerWithheld
        state = .loaded
    }

    /// The scope the loaded devices' counts follow: the whole fleet before a load.
    var fleetScope: FleetScope { rules?.scope ?? .whole }
    /// The saved scope the last load read; nil before a load, when it is not known.
    var loadedScope: FleetScope? { rules?.scope }

    /// Called on a profile switch and on the demo-mode toggle: nothing of the previous
    /// workspace stays, and a load still running is dropped.
    func clear() {
        generation += 1
        facts = nil
        rules = nil
        devices = []
        revision += 1
        macRecords = []
        macRecordIndex = nil
        fileVaultNotedKeys = nil
        collected = [:]
        notCollected = [:]
        unreadable = [:]
        folderRefusal = nil
        readWarnings = []
        protectCorrelation = nil
        securityCloudCorrelation = nil
        securityCloudRead = nil
        layerDates = [:]
        layerWithheld = [:]
        state = .idle
    }

    /// Macs with no Jamf binary that the stale rule alone would call stale, judged at their
    /// snapshot date: the list leaves them out of Stale, the summary's stale count does not.
    /// Under the scope an unmanaged one is in neither, as the summary leaves it out: the Macs the
    /// load's keys name (`UnmanagedKeys`), and a record's own managed text only when the load
    /// had no keys.
    /// Counted once per load: the list asks on every recount while it shows that figure.
    func staleWithoutBinaryCount() -> Int {
        if let cached = noBinaryCount, cached.revision == revision { return cached.count }
        guard let facts, let rule = rules?.staleRule else { return 0 }
        let judging = Self.judging(.jamfProComputer, in: facts)
        let scope = fleetScope
        let keys = facts.unmanagedKeys
        let count = macRecords.filter {
            $0.isBinaryMissing && scope.keeps($0, keys: keys)
                && rule.isStale(Self.judged($0).staleInputs, judging: judging)
        }.count
        noBinaryCount = (revision, count)
        return count
    }

    /// Macs with no Jamf binary whose contact date falls in a last-seen band (`ageBand` or
    /// `neverSeen`). The summary bands them (`SummaryDeviceMaps.computers`); the list gives them
    /// no age and holds them under that reason, so a Fleet band link says how many.
    /// Cached per revision and band, as `staleWithoutBinaryCount` is: the list asks on every
    /// recount, each search keystroke included.
    func noBinaryMacs(in band: DevicePredicate) -> Int {
        if let cached = noBinaryInBand, cached.revision == revision,
           let count = cached.counts[band] { return count }
        guard let facts, let rule = rules?.staleRule else { return 0 }
        let count = Self.noBinaryMacs(
            in: band, records: macRecords, rule: rule,
            judging: Self.judging(.jamfProComputer, in: facts), scope: fleetScope,
            keys: facts.unmanagedKeys)
        var counts = noBinaryInBand?.revision == revision ? noBinaryInBand?.counts ?? [:] : [:]
        counts[band] = count
        noBinaryInBand = (revision, counts)
        return count
    }

    /// Bands each record as the summary does: its own age, not the store's `judged` copy. The
    /// scope is the keys' answer, as `staleWithoutBinaryCount` takes it.
    nonisolated static func noBinaryMacs(
        in band: DevicePredicate, records: [DeviceInventoryRecord], rule: StaleRule,
        judging: JudgingDate, scope: FleetScope = .whole, keys: UnmanagedKeys? = nil
    ) -> Int {
        records.filter { record in
            guard record.isBinaryMissing, scope.keeps(record, keys: keys) else { return false }
            var probe = FleetDevice(
                key: record.id, source: .jamfProComputer, platform: .macOS, sourceID: record.id,
                collected: judging.day)
            probe.staleAge = record.staleAge(rule, judging: judging)
            return band.matches(probe, resolved: DeviceQueryInputs.none)
        }.count
    }

    // MARK: - Resolve

    /// The device keys each `change` filter and the `noPrestage` predicate name, from the kept
    /// Mac records, with the existing calculators. Every set a predicate asks for is settled;
    /// one that cannot be worked out is empty and says why (`changeResults`,
    /// `noPrestageUnavailable`), so the list shows a note instead of a bare "no match". One no
    /// predicate asks for is absent.
    func resolve(_ query: DeviceQuery) async -> DeviceQueryInputs {
        var inputs = DeviceQueryInputs()
        inputs.reasonOrder = rules?.reasonOrder ?? AttentionReason.allInOrder
        let records = macRecords
        for predicate in Self.flattened(query.predicates) {
            switch predicate {
            case .change(let filter):
                guard inputs.changeKeys[filter] == nil else { continue }
                inputs.changeKeys[filter] = []
                guard let rules, let resolveChange else {
                    inputs.changeResults[filter] = ChangeFilterResult(
                        outcome: .unreadable(.readError))
                    continue
                }
                let result = await resolveChange(filter, rules.staleRule, rules.securityPolicy)
                inputs.changeResults[filter] = result
                guard case .macs(let keys) = result.outcome else { continue }
                let match = ChangeMatch(keys)
                inputs.notInList[filter] = match.unmatchedCount(in: records)
                inputs.changeKeys[filter] = Set(
                    records.filter(match.contains).map(FleetDeviceConverters.key(mac:)))
            case .changed(let window, let fact):
                guard inputs.changeLogMatches[predicate] == nil else { continue }
                inputs.changeLogMatches[predicate] = ChangeLogMatch()
                guard let resolveChangeLog else { continue }
                inputs.changeLogMatches[predicate] = await resolveChangeLog(window, fact)
            case .noPrestage:
                inputs.noPrestageKeys = inputs.noPrestageKeys ?? []
                guard let source = facts?.source,
                      let keys = await Self.noPrestageSerialKeys(
                        source: source, records: records, day: facts?.computersDate)
                else {
                    inputs.noPrestageUnavailable = true
                    continue
                }
                inputs.noPrestageKeys = Set(records.filter { record in
                    HardwareEncryption.serialKey(record.serial).map(keys.contains) ?? false
                }.map(FleetDeviceConverters.key(mac:)))
            default: continue
            }
        }
        return inputs
    }

    private static func flattened(_ predicates: [DevicePredicate]) -> [DevicePredicate] {
        predicates.flatMap { predicate -> [DevicePredicate] in
            if case .anyOf(let options) = predicate { return flattened(options) }
            return [predicate]
        }
    }

    /// The no-prestage set from today's safety net, off the main actor; nil when the net cannot
    /// be loaded or did not judge the section or the prestage rule (a list, an inventory or a
    /// scope it could not read), which is not the same as no Mac without a prestage.
    private static func noPrestageSerialKeys(
        source: Source, records: [DeviceInventoryRecord], day: Date?
    ) async -> Set<String>? {
        let profile = source.workspace
        let demo = source.demoMode
        let net = await Task.detached { () -> EnrollmentSafetyNet? in
            if demo { return DemoData.safetyNet }
            guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return nil }
            return EnrollmentSafetyNet.load(
                dataDir: dataDir, inventory: .init(records: records, day: day),
                maxCacheAgeHours: configuredMaxCacheAgeHours(workspace: profile))
        }.value
        guard let net, net.section == .judged, net.noPrestage == .judged else { return nil }
        return net.noPrestageKeys
    }

    // MARK: - Reading

    /// The snapshot folders whose newest file decides whether facts are read again.
    nonisolated static let stampKinds = [
        "computers", "computers-list", "computers_list", "device-compliance",
        "device_compliance", "patch-device-failures", "patch_device_failures",
        MobileFleetService.deviceKind, MobileFleetService.legacyInventoryKind,
        "classic-ios-profiles", "update-device-failures", "protect-computers",
        ReportEngine.protectSignatureVersionsKind,
        ReportEngine.protectInstallerKind, "departments", "buildings", "sites",
        "ea-results", SchoolFleetService.devicesKind, SchoolFleetService.depDevicesKind,
        "school-locations", SchoolFleetService.deviceDetailKind,
        ReportEngine.computerCertificatesKind, ReportEngine.computerLocalAccountsKind,
        ReportEngine.computerStorageKind, ReportEngine.securityRiskKind,
    ]

    /// Newest file date per kind; an unreadable data folder gives none.
    nonisolated static func stamps(workspace: String) -> [String: Date] {
        guard let dataDir = try? WorkspacePaths.dataDir(for: workspace) else {
            return ["refused:data": .distantPast]
        }
        var stamps: [String: Date] = [:]
        for kind in stampKinds {
            // A refused folder gives no file below; its own entry makes repairing it a change.
            if FileManager.isUnreadableSnapshotFolder(
                dataDir.appendingPathComponent(kind, isDirectory: true)) {
                stamps["refused:" + kind] = .distantPast
            }
            guard let folder = kindFolder(kind, in: dataDir),
                  let file = FileManager.newestJSONFile(in: folder) else { continue }
            stamps[kind + "/" + file.lastPathComponent] = modified(file)
        }
        // The Mac inventory as its loader finds it, loose files in the data folder included.
        let inventory = DeviceInventoryService.sourceDates(profile: workspace, demoMode: false)
        for (kind, date) in inventory {
            stamps["inventory:" + kind] = date
        }
        // SOFA caches keep one name per platform, so every file's date counts.
        for file in kindFolder("sofa", in: dataDir).flatMap({
            try? FileManager.default.contentsOfDirectory(
                at: $0, includingPropertiesForKeys: [.contentModificationDateKey])
        }) ?? [] where file.pathExtension == "json" {
            stamps["sofa/" + file.lastPathComponent] = modified(file)
        }
        return stamps
    }

    /// `kind`'s folder below the data folder, nil when it is a link: a peer on a shared folder
    /// can point it elsewhere, and its file names and dates would then stamp the facts.
    private nonisolated static func kindFolder(_ kind: String, in dataDir: URL) -> URL? {
        try? WorkspacePaths.confinedFolder([kind], under: dataDir)
    }

    /// `jamf_cli.max_cache_age_hours` of the workspace's config.yaml, 168 when the block, the
    /// key or the file is absent (`resolvedMaxCacheAgeHours`; 0 would withhold nothing).
    private nonisolated static func configuredMaxCacheAgeHours(workspace: String) -> Int {
        ReportConfig.cacheAgeHours(
            ProfileService.workspaceURL(for: workspace).flatMap {
                ConfigLoader.loadBestEffort(
                    from: $0.appendingPathComponent("config.yaml"),
                    defaultsEffect: "the cache age limit reads as 168 hours")
            })
    }

    private nonisolated static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }

    nonisolated static func readFacts(source: Source, stamps: [String: Date]) -> Facts {
        var facts = Facts(source: source, stamps: stamps)
        if source.demoMode { return DemoData.fleetDeviceFacts(school: source.school, into: facts) }
        let dataDir: URL
        do {
            dataDir = try WorkspacePaths.dataDir(for: source.workspace)
        } catch {
            facts.folderRefusal = WorkspacePaths.dataDirRefusalKind(error)
            let why = L("The workspace's data folder could not be read")
            for fact in DeviceFact.allCases { facts.notCollected[fact] = .unreadable(why) }
            // Only the layers the workspace has: another product's layer has no entry.
            if source.protect { facts.protectMissing = .unreadable(why) }
            if source.securityCloud { facts.securityCloudRead = .notCollected(.unreadable(why)) }
            return facts
        }
        if source.securityCloud {
            let risk = SecurityRiskRow.readDated(dataDir: dataDir)
            facts.securityCloudRead = risk.read
            facts.layerStamps[.securityCloud] = risk.date
        }
        let protect = ProtectDashboardService.load(dataDir: dataDir)
        // The Protect reader's own pick, which may be flat in the data folder. A list that was not
        // read dates nothing.
        facts.layerStamps[.protect] = protect.unreadableKinds.contains("protect-computers")
            ? nil : protect.sourceDates["protect-computers"]
        if source.school {
            readSchool(into: &facts, dataDir: dataDir, protect: protect)
        } else {
            readJamfPro(into: &facts, dataDir: dataDir, protect: protect)
        }
        // Some loaders date a source by file modified time; a device's collected date is the
        // one its ages are judged at, the snapshot's filename stamp, where there is one.
        // Only a source its loader dated: a file that did not read gives no date.
        for (source, date) in facts.judgedAt where facts.collected[source] != nil {
            facts.collected[source] = date
        }
        if let date = facts.judgedAt[.jamfProComputer] { facts.macCollected = date }
        return facts
    }

    private nonisolated static func readJamfPro(
        into facts: inout Facts, dataDir: URL, protect: ProtectDashboardService.Snapshot
    ) {
        let profile = facts.source.workspace
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        let dates = inventory.fileDates
        // The kind the records' patch failure counts come from.
        let patch = dates["patch-device-failures"] != nil
        if let date = dates["computers"] ?? dates["device-compliance"] {
            facts.judgedAt[.jamfProComputer] = date
        }
        let root = ProfileService.workspaceURL(for: profile) ?? dataDir
        facts.macSections = MacSectionFacts.load(dataDir: dataDir)
        var siteWarnings: [String] = []
        let sites = LocationNames.load(dataDir: dataDir, root: root, warnings: &siteWarnings).sites
        let mobile = MobileFleetService.load(dataDir: dataDir, recordingFeed: false)
        // Mobile devices are judged at the file their rows came from, or at a list that read
        // and held none.
        if let date = mobile.inventoryDate { facts.judgedAt[.jamfProMobile] = date }
        jamfProFacts(
            into: &facts, inventory: inventory, patchCollected: patch,
            mobile: mobile, sites: sites, protect: protect)
        // The inventory's own load reports an unreadable names file too, once computers exist.
        facts.readWarnings += siteWarnings.filter { !facts.readWarnings.contains($0) }
    }

    /// The Jamf Pro facts from snapshots already read; the demo passes its own.
    nonisolated static func jamfProFacts(
        into facts: inout Facts, inventory: DeviceInventorySnapshot, patchCollected: Bool,
        mobile: MobileFleetService.Snapshot, sites: [String: String],
        protect: ProtectDashboardService.Snapshot
    ) {
        facts.layerWithheld = layerWithheld(facts)
        facts.macRecords = inventory.devices
        facts.unmanagedKeys = inventory.keys
        facts.macCollected = inventory.generatedDate
        facts.computersDate = inventory.computersDate
        facts.macJudging = inventory.judging
        facts.patchCollected = patchCollected
        if !patchCollected { facts.notCollected[.patchFailures] = .neverCollected }
        let macs = inventory.unreadable
        if let why = inventory.computersUnreadable ?? macs["device-compliance"] {
            facts.unreadable[.jamfProComputer] = why
        }
        // A refusal is also one of the inventory's warnings: the one the unreadable line shows
        // is dropped here, every other file's stays.
        let shown = facts.unreadable[.jamfProComputer]
        facts.readWarnings = inventory.warnings.filter { $0 != shown }
        if let why = inventory.unreadable["patch-device-failures"] {
            facts.notCollected[.patchFailures] = .unreadable(why)
        }
        if mobile.inventoryUnreadable {
            facts.unreadable[.jamfProMobile] = L("The mobile device snapshot could not be read")
        }
        if let date = inventory.generatedDate { facts.collected[.jamfProComputer] = date }

        // The filename stamp where there is one; the loader's date is the same stamp, or the
        // file's modified time when the name has none.
        let collected = facts.judgedAt[.jamfProMobile] ?? mobile.devicesDate ?? Date.distantPast
        // A profiles file that read does not date a device list that did not.
        if let date = mobile.devicesDate,
           mobile.inventoryCollected || !mobile.inventoryUnreadable {
            facts.collected[.jamfProMobile] = date
        }
        var seen = Set<String>()
        for var entry in mobileDevices(mobile, collected: collected, sites: sites) {
            entry.device.key = FleetDevice.unique(entry.device.key, in: &seen)
            facts.mobile.append(entry.device)
            if let findings = entry.findings { facts.mobileFindings[entry.device.key] = findings }
        }
        facts.mobileUDIDs = mobile.richDevices.map { $0.general?.udid }
        let records = facts.macRecords
        attachProtectFacts(&facts, protect: protect) {
            ProtectProCorrelation.build(protect: $0, pro: records)
        }
        // After attachProtectFacts, the one setter of `facts.protect`, which it passes through.
        facts.securityCloud = FleetDeviceConverters.layerCorrelations(
            protect: facts.protect, securityRead: facts.securityCloudRead, macRecords: records,
            mobileUDIDs: facts.mobileUDIDs, school: false, withheld: facts.layerWithheld,
            mobileUnreadable: mobile.inventoryUnreadable
        ).securityCloud
    }

    /// The mobile devices of a snapshot as the converters build them, before `FleetDevice.unique`
    /// suffixes a repeated key, so a caller can count the repeats first. The inventory rows when
    /// there are any, else the light list, which carries no findings.
    nonisolated static func mobileDevices(
        _ mobile: MobileFleetService.Snapshot, collected: Date, sites: [String: String]
    ) -> [(device: FleetDevice, findings: Set<MobileFinding>?)] {
        guard !mobile.richDevices.isEmpty else {
            return mobile.lightDevices.map {
                (FleetDeviceConverters.device(mobileRow: $0, collected: collected), nil)
            }
        }
        let context = MobileFinding.Context(
            latestByFeed: mobile.latestByFeed, staleDays: 0, now: collected,
            updateErrors: mobile.updateErrors)
        let listRows = mobile.lightDevicesByID
        return mobile.richDevices.map {
            let converted = FleetDeviceConverters.device(
                mobile: $0, listRow: $0.mobileDeviceId.flatMap { listRows[$0] },
                collected: collected, context: context, sites: sites)
            return (converted.device, converted.findings)
        }
    }

    private nonisolated static func readSchool(
        into facts: inout Facts, dataDir: URL, protect: ProtectDashboardService.Snapshot
    ) {
        let snapshot = SchoolFleetService.load(dataDir: dataDir)
        // Before `schoolFacts`, which withholds a layer by it.
        if let date = snapshot.devicesDate { facts.judgedAt[.jamfSchool] = date }
        schoolFacts(
            into: &facts, snapshot: snapshot,
            locations: SchoolFleetService.loadLocations(dataDir: dataDir), protect: protect)
    }

    /// The Jamf School facts from a snapshot already read; the demo passes its own.
    nonisolated static func schoolFacts(
        into facts: inout Facts, snapshot: SchoolFleetService.Snapshot,
        locations: [String: String], protect: ProtectDashboardService.Snapshot
    ) {
        facts.layerWithheld = layerWithheld(facts)
        facts.school = schoolDevices(snapshot, locations: locations)
        facts.schoolSources = snapshot.devices
        if let date = snapshot.devicesDate { facts.collected[.jamfSchool] = date }
        if snapshot.unreadable.contains(SchoolFleetService.devicesKind) {
            facts.unreadable[.jamfSchool] = L("The School device snapshot could not be read")
        }
        if snapshot.deviceDetail == nil {
            let reason: NotCollectedReason = snapshot.deviceDetailFailedAt
                .map { .collectFailed($0) } ?? .neverCollected
            for fact in [DeviceFact.enrolType, .battery, .capacity] {
                facts.notCollected[fact] = reason
            }
        }
        let devices = snapshot.devices
        attachProtectFacts(&facts, protect: protect) {
            ProtectProCorrelation.build(protect: $0, school: devices)
        }
        // School devices are not rebuilt when verdicts are derived, so their layers are set here,
        // once, with or without Protect. `layerInputs` leaves Security Cloud out for School.
        FleetDeviceConverters.attachLayers(
            &facts.school, correlations: LayerCorrelations(protect: facts.protect),
            inputs: layerInputs(facts), recordOffset: 0)
    }

    /// The School devices in snapshot order, so a Protect match's record index is the device's.
    nonisolated static func schoolDevices(
        _ snapshot: SchoolFleetService.Snapshot, locations: [String: String]
    ) -> [FleetDevice] {
        var seen = Set<String>()
        return schoolDevicesBeforeUnique(snapshot, locations: locations).map {
            var device = $0
            device.key = FleetDevice.unique(device.key, in: &seen)
            return device
        }
    }

    /// `schoolDevices` before `FleetDevice.unique` suffixes a repeated key, so a caller can count
    /// the repeats first, as `mobileDevices` does for mobile.
    nonisolated static func schoolDevicesBeforeUnique(
        _ snapshot: SchoolFleetService.Snapshot, locations: [String: String]
    ) -> [FleetDevice] {
        let byLocation = FleetDeviceConverters.depLocations(
            snapshot.depDevices, locations: locations)
        let collected = snapshot.devicesDate ?? Date.distantPast
        return snapshot.devices.map {
            FleetDeviceConverters.device(
                school: $0, collected: collected, detail: snapshot.deviceDetail,
                detailFailedAt: snapshot.deviceDetailFailedAt,
                location: $0.serial.isEmpty ? nil : byLocation[$0.serial])
        }
    }

    /// The Protect match for the workspace's inventory; nil, with the reason in
    /// `protectMissing`, when the workspace has no Jamf Protect, its file cannot be read or it
    /// lists no computers. School devices get their facts here; Macs get theirs
    /// when verdicts are derived, since the Mac devices are rebuilt then.
    nonisolated static func attachProtectFacts(
        _ facts: inout Facts, protect: ProtectDashboardService.Snapshot,
        correlation: ([ProtectComputerRow]) -> ProtectProCorrelation
    ) {
        // A School workspace without Jamf Protect lists no Protect facts at all: "needs Jamf
        // Protect" read as a gap on every School list (decision log 2026-12-12, spec section 2).
        if facts.source.school && !facts.source.protect { return }
        if !facts.source.protect {
            facts.protectMissing = .needsProduct(EnvironmentProducts.Product.protect.displayName)
        } else if protect.unreadableKinds.contains("protect-computers") {
            facts.protectMissing = .unreadable(L("The Jamf Protect computer snapshot could not be read"))
        } else if protect.computers.isEmpty {
            facts.protectMissing = .neverCollected
        } else {
            facts.protect = correlation(protect.computers)
            facts.protectHealth = protect.agentHealth
        }
        if facts.protect == nil {
            for fact in [DeviceFact.protectConnection, .protectSignatures, .protectAgent] {
                facts.notCollected[fact] = facts.protectMissing
            }
        }
        if facts.source.school {
            FleetDeviceConverters.attachProtect(
                &facts.school, correlation: facts.protect, health: facts.protectHealth,
                missing: facts.protectMissing)
        }
    }

    /// The limit of each layer whose list is newer than its inventory by more: Protect against
    /// the Mac inventory (Jamf Pro `computers`, Jamf School `school-devices`), Security Cloud
    /// against the computers and the mobile devices, either too old withholding both lines.
    /// Judged on the stamps the facts hold, so a re-derive does not move it.
    nonisolated static func layerWithheld(_ facts: Facts) -> [SecurityLayer: Int] {
        func hours(_ layer: SecurityLayer, against sources: [DeviceSource]) -> Int? {
            sources.lazy.compactMap {
                ReportEngine.inventoryWithheldHours(
                    inventory: facts.judgedAt[$0], layer: facts.layerStamps[layer],
                    maxCacheAgeHours: facts.source.maxCacheAgeHours)
            }.first
        }
        var withheld: [SecurityLayer: Int] = [:]
        if facts.source.protect {
            withheld[.protect] = hours(
                .protect, against: [facts.source.school ? .jamfSchool : .jamfProComputer])
        }
        if facts.source.securityCloud, !facts.source.school {
            withheld[.securityCloud] = hours(
                .securityCloud, against: [.jamfProComputer, .jamfProMobile])
        }
        return withheld
    }

    /// Which layers the workspace has and why a layer's list cannot be used, for
    /// `FleetDeviceConverters.attachLayers`. A layer of a product the workspace lacks is not
    /// present: it has no entry, not a needs-product reason. Security Cloud is not a layer of a
    /// Jamf School workspace (its devices cannot be matched; `SecurityCoverage.countedLayers`
    /// leaves it out too), so no column, filter or device-page line draws for it.
    nonisolated static func layerInputs(_ facts: Facts) -> LayerInputs {
        var inputs = LayerInputs()
        if facts.source.protect {
            inputs.present.insert(.protect)
            if facts.protect == nil {
                inputs.unavailable[.protect] = facts.protectMissing
            } else if let hours = facts.layerWithheld[.protect] {
                inputs.unavailable[.protect] = .inventoryOlderThanSource(hours: hours)
            }
        }
        if facts.source.securityCloud, !facts.source.school {
            inputs.present.insert(.securityCloud)
            switch facts.securityCloudRead {
            case .rows(let rows)?:
                inputs.securityRows = rows
                inputs.unavailable[.securityCloud] = facts.layerWithheld[.securityCloud]
                    .map { .inventoryOlderThanSource(hours: $0) }
                    ?? facts.unreadable[.jamfProMobile].map { _ in .mobileSnapshotUnreadable }
            case .notCollected(let reason)?: inputs.unavailable[.securityCloud] = reason
            case nil: inputs.unavailable[.securityCloud] = .neverCollected
            }
        }
        return inputs
    }

    // MARK: - Verdicts

    /// The day a source's devices are judged at: the demo's reference date, else the Macs'
    /// judging day, else the source's snapshot date, else when the facts were read.
    nonisolated static func judging(_ source: DeviceSource, in facts: Facts) -> JudgingDate {
        if facts.source.demoMode { return .now(DemoData.referenceDate) }
        if source == .jamfProComputer, let judging = facts.macJudging { return judging }
        return .file(facts.judgedAt[source], run: facts.readAt)
    }

    nonisolated static func judgedAt(_ source: DeviceSource, in facts: Facts) -> Date {
        judging(source, in: facts).day
    }

    /// The date certificates and MDM profiles are judged at: they run out on today's date, not
    /// the snapshot's.
    nonisolated static func expiryJudgedAt(_ facts: Facts) -> Date {
        facts.source.demoMode ? DemoData.referenceDate : facts.expiryAt
    }

    /// One Mac's risk rating: the list's level and score, and the device page's factors.
    nonisolated static func macRisk(
        _ record: DeviceInventoryRecord, readings: [SecurityControl: Bool?], facts: Facts,
        rules: DeviceRules, judging: JudgingDate
    ) -> DeviceRisk {
        let agentCheck = rules.securityAgent.flatMap {
            RiskScoringService.agentCheck(
                for: record, lookup: facts.agentLookup, connectedValue: $0.connectedValue)
        }
        return RiskScoringService.risk(
            for: record, readings: readings, agentCheck: agentCheck,
            policy: rules.securityPolicy, staleRule: rules.staleRule, judging: judging)
    }

    /// What the device page shows for a listed Jamf Pro Mac: its record as the list judged it,
    /// its risk, and the certificate window and date its profile expiry is judged at; nil before
    /// a load.
    func macGuidance(sourceID: String) -> MacGuidance? {
        guard let facts, let rules, let raw = macRecord(sourceID: sourceID) else { return nil }
        let record = Self.judged(raw)
        let risk = Self.macRisk(
            record, readings: rules.securityPolicy.readings(of: record), facts: facts,
            rules: rules, judging: Self.judging(.jamfProComputer, in: facts))
        return MacGuidance(record: record, risk: risk, certWarningDays: rules.certWarningDays,
                           now: Self.expiryJudgedAt(facts))
    }

    /// A listed Mac's record by its Jamf Pro ID, the first when IDs repeat.
    func macRecord(sourceID: String) -> DeviceInventoryRecord? {
        let index = macRecordIndex ?? macRecords.indices.reduce(into: [String: Int]()) {
            let id = macRecords[$1].jamfID ?? macRecords[$1].id
            if $0[id] == nil { $0[id] = $1 }
        }
        macRecordIndex = index
        return index[sourceID].map { macRecords[$0] }
    }

    /// Keys of the Macs whose FileVault is off on hardware-encrypted storage that the policy
    /// counts lower, so their FileVault text says so (`SecurityControlPolicy.fileVaultLabel`'s
    /// rule). Their reading stays off, so filters and links still match them.
    func fileVaultNoted() -> Set<String> {
        if let keys = fileVaultNotedKeys { return keys }
        guard let policy = rules?.securityPolicy else { return [] }
        let keys = Set(devices.compactMap { device -> String? in
            guard device.source == .jamfProComputer,
                  device.readings[.fileVault] == .value(FleetDevice.off),
                  let record = macRecord(sourceID: device.sourceID),
                  policy.hardwareRuleLowers(
                      fileVaultReading: policy.readings(of: record)[.fileVault] ?? nil,
                      hardwareEncrypted: record.hardwareEncrypted)
            else { return nil }
            return device.key
        })
        fileVaultNotedKeys = keys
        return keys
    }

    struct MacGuidance {
        let record: DeviceInventoryRecord
        let risk: DeviceRisk
        let certWarningDays: Int
        let now: Date
    }

    /// The Mac record as the store judges it: a check-in day count is dropped when the record
    /// has the date, since the loader counted it against its own clock, so `StaleRule` judges the
    /// date at the snapshot date. A count with no date (jamf-cli's `days_since_contact`) counts
    /// from its own collect and stays.
    nonisolated static func judged(_ record: DeviceInventoryRecord) -> DeviceInventoryRecord {
        guard record.checkInDate != nil else { return record }
        var record = record
        record.daysSinceContact = nil
        record.checkInDaysAsOf = nil
        return record
    }

    /// Every device with its verdicts under `rules`, each source judged at its snapshot date
    /// (`judgedAt`). Macs are converted here because their readings follow the security policy.
    /// Each verdict is the existing function for its source.
    nonisolated static func derive(_ facts: Facts, rules: DeviceRules) -> [FleetDevice] {
        let rule = rules.staleRule
        let order = rules.reasonOrder
        let records = facts.macRecords.map(judged)
        let macDay = judging(.jamfProComputer, in: facts)
        let readings = records.map(rules.securityPolicy.readings(of:))
        var macs = zip(records, readings).map {
            FleetDeviceConverters.device(
                mac: $0, collected: facts.macCollected ?? macDay.day,
                policy: rules.securityPolicy,
                patchCollected: facts.patchCollected, readings: $1)
        }
        if !facts.source.school {
            FleetDeviceConverters.attachProtect(
                &macs, correlation: facts.protect, health: facts.protectHealth,
                missing: facts.protectMissing)
        }
        let layers = layerInputs(facts)
        let correlations = LayerCorrelations(
            protect: facts.protect, securityCloud: facts.securityCloud)
        FleetDeviceConverters.attachLayers(
            &macs, correlations: correlations, inputs: layers, recordOffset: 0)
        let health = ManagementHealth(
            records: records, rule: rule, warningDays: rules.certWarningDays,
            now: Self.expiryJudgedAt(facts), checkInsAsOf: macDay,
            sections: facts.macSections, diskLevels: rules.diskLevels)
        var findings: [String: Set<ManagementHealth.Finding>] = [:]
        for (finding, figure) in health.figures {
            for record in figure.records { findings[record.id, default: []].insert(finding) }
        }
        for index in macs.indices {
            let record = records[index]
            let risk = macRisk(record, readings: readings[index], facts: facts, rules: rules,
                               judging: macDay)
            macs[index].riskLevel = risk.level
            macs[index].riskScore = risk.score
            macs[index].scopeKept = facts.unmanagedKeys.map { $0.keeps(record).isKept }
            macs[index].managementFindings = findings[record.id] ?? []
            macs[index].staleAge =
                record.isBinaryMissing ? nil : record.staleAge(rule, judging: macDay)
            var checks = Set<AttentionReason>()
            if record.isBinaryMissing { checks.insert(.noJamfBinary) }
            if record.isStale(rule, judging: macDay) { checks.insert(.stale) }
            if record.neverInventoried { checks.insert(.neverInventoried) }
            if record.contactGap(
                rule: rule, gapDays: rules.contactGapDays, now: macDay.day) != nil {
                checks.insert(.contactGap)
            }
            macs[index].reasons = AttentionReason.reasons(
                for: macs[index], checks: checks, order: order)
        }
        let mobileJudging = judging(.jamfProMobile, in: facts)
        var mobile = facts.mobile.map { device -> FleetDevice in
            var device = device
            var checks = Set(
                (facts.mobileFindings[device.key] ?? []).compactMap(AttentionReason.init(mobile:)))
            if let seen = device.lastContact?.date {
                device.staleAge = .days(max(0, mobileJudging.wholeDays(since: seen)))
                if MobileSummary.isStale(
                    lastSeen: seen, staleDays: rule.days, now: mobileJudging.day) {
                    checks.insert(.stale)
                }
            }
            device.reasons = AttentionReason.reasons(for: device, checks: checks, order: order)
            return device
        }
        // The light mobile list holds no UDID, so no position names a device.
        FleetDeviceConverters.attachLayers(
            &mobile, correlations: correlations, inputs: layers, recordOffset: macs.count,
            securityCloudJoinGap: facts.mobileUDIDs.isEmpty ? .mobileListWithoutUDID : nil)
        let schoolDay = judgedAt(.jamfSchool, in: facts)
        let school = zip(facts.school, facts.schoolSources).map { device, source -> FleetDevice in
            var device = device
            var checks = Set<AttentionReason>()
            device.staleAge = source.daysSinceCheckin(now: schoolDay).map { .days($0) }
            if source.isStale(atDays: rule.days, now: schoolDay) { checks.insert(.stale) }
            if source.isManaged == false { checks.insert(.unmanaged) }
            device.reasons = AttentionReason.reasons(for: device, checks: checks, order: order)
            return device
        }
        return macs + mobile + school
    }

    // MARK: - Not collected

    /// Why a fact is not collected when a collect skips its kind. A skip with no closer match
    /// is "turned off". Exhaustive, so a new skip reason does not compile until it is mapped.
    nonisolated static func reason(for skip: ReportEngine.CollectSkipReason) -> NotCollectedReason {
        switch skip {
        case .platformOnly, .environmentLevel, .schoolNoPlatform, .platformUnavailable,
             .serverHealthNotOnGateway:
            .needsPlatformAPI
        case .noDevices, .notConfigured, .platformChecksInAudit:
            .neverCollected
        case .settingsSkipExpensive, .collectSkip, .needsJamfCLI, .tierNotSelected, .notDue,
             .repeatedTimeouts, .notPermitted, .notOptedIn:
            .turnedOff
        }
    }
}
