import Foundation
import Synchronization

/// The kinds each product landed in one routed run, filled by the collects and read by
/// `CollectRouter` for `finalizeEnvironmentSummary`.
final class LandedSources: Sendable {
    private let kinds = Mutex<[EnvironmentProducts.Product: Set<String>]>([:])

    func record(_ product: EnvironmentProducts.Product, _ landed: some Collection<String>) {
        guard !landed.isEmpty else { return }
        kinds.withLock { $0[product, default: []].formUnion(landed) }
    }

    var all: [EnvironmentProducts.Product: Set<String>] { kinds.withLock { $0 } }

    private let keys = Mutex<UnmanagedKeys?>(nil)
    /// The unmanaged Macs the day's summary resolved (switch on, a source read), so the matched
    /// shares finalize adds leave out the same Macs, whatever the newest files say by then.
    var scopeKeys: UnmanagedKeys? {
        get { keys.withLock { $0 } }
        set { keys.withLock { $0 = newValue } }
    }

    private let devices = Mutex<Data?>(nil)
    /// The `school-devices` bytes this run saved: the Jamf School device scan's input, never a
    /// re-read of the newest file, which on a shared folder could be a peer's.
    var schoolDevices: Data? {
        get { devices.withLock { $0 } }
        set { devices.withLock { $0 = newValue } }
    }

    private let scanPlan = Mutex<ReportEngine.SchoolDeviceScanPlan?>(nil)
    /// The School device scan's plan, decided once by the router for the collect and the scan.
    var schoolScanPlan: ReportEngine.SchoolDeviceScanPlan? {
        get { scanPlan.withLock { $0 } }
        set { scanPlan.withLock { $0 = newValue } }
    }

    /// The `computers` snapshot this run saved (wave B2), decoded once when the change
    /// counts are built.
    struct LandedComputers: Sendable {
        let stamp: String
        let date: Date
        let snapshot: ComputerSnapshot
    }

    /// Where that snapshot was saved; the collect does not decode it again on the hot path.
    struct LandedFile: Sendable {
        let stamp: String
        let date: Date
        let url: URL
    }

    private let computers = Mutex<LandedFile?>(nil)
    var computerFile: LandedFile? {
        get { computers.withLock { $0 } }
        set { computers.withLock { $0 = newValue } }
    }

    private let rulesStamp = Mutex<Date?>(nil)
    /// The stamp of the `compliance-rules` snapshot this run saved.
    var complianceRulesStamp: Date? {
        get { rulesStamp.withLock { $0 } }
        set { rulesStamp.withLock { $0 = newValue } }
    }

    private let patchStamp = Mutex<Date?>(nil)
    /// The stamp of the `patch-device-failures` scan this run saved.
    var patchFailuresStamp: Date? {
        get { patchStamp.withLock { $0 } }
        set { patchStamp.withLock { $0 = newValue } }
    }

    /// Records what the change counts need from a snapshot this run saved.
    func noteSaved(kind: String, file: URL) {
        guard let date = CloudStorage.trustedSnapshotTimestamp(of: file) else { return }
        switch kind {
        case "computers":
            guard let stamp = PatchReleaseDateService.snapshotStamp(of: file) else { return }
            computerFile = LandedFile(stamp: stamp, date: date, url: file)
        case "compliance-rules":
            complianceRulesStamp = date
        case PatchFailureDrift.kind:
            patchFailuresStamp = date
        default:
            break
        }
    }

    private let unwritten = Mutex(false)
    /// The MDM step logged `summaryNotWrittenMarker` this run.
    var mdmSummaryUnwritten: Bool {
        get { unwritten.withLock { $0 } }
        set { unwritten.withLock { $0 = newValue } }
    }
}

extension ReportEngine {
    /// Bound by `CollectRouter` around a run; nil for a collect started on its own.
    @TaskLocal static var landedSources: LandedSources?

    /// The Protect figures a daily summary records (P9-R2) from the newest snapshots, never from
    /// device names. Each group is read only when `landed` says this run landed its kind, so an
    /// older snapshot never stands in for a failed fetch; nil when neither group qualifies. The
    /// match goes through `ProtectProCorrelation.load`, the Protect screen's own calculator,
    /// against Jamf School devices only when `school` is set; it is left out of a Protect-only
    /// environment (`hasInventory` false) and against an inventory snapshot past
    /// `max_cache_age_hours`, the summary builder's own rule; in that case the figures say it
    /// was withheld, so the day's earlier share stands. `computers` is the read of the newest
    /// `computers` snapshot the caller made for every match of the run, so the file is parsed
    /// once; without one the match reads it.
    static func protectSummaryFigures(
        dataDir: URL, workspace: WorkspaceID, landed: Set<String>, school: Bool = false,
        hasInventory: Bool = true, maxCacheAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        now: Date,
        scope: FleetScope = .whole, keys: UnmanagedKeys?, withheldReason: String?,
        computers: DeviceInventoryService.ComputerRecordsRead? = nil,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> ProtectSummaryFigures? {
        func readable(_ kind: String) -> Bool {
            landed.contains(kind)
                && FileManager.newestJSONFile(in: dataDir.appendingPathComponent(kind)) != nil
        }
        let snapshot = ProtectDashboardService.load(dataDir: dataDir)
        var figures = ProtectSummaryFigures()
        if readable("protect-computers"), !snapshot.unreadableKinds.contains("protect-computers") {
            let stale = hasInventory ? staleInventoryKind(
                dataDir: dataDir, kinds: [school ? "school-devices" : "computers"],
                maxCacheAgeHours: maxCacheAgeHours, now: now) : nil
            if let stale {
                logMatchLeftOut("Jamf Protect", kind: stale, hours: maxCacheAgeHours, onLine)
            } else if hasInventory, let withheldReason {
                logMatchLeftOut("Jamf Protect", reason: withheldReason, onLine)
            }
            var withheld = stale != nil || (hasInventory && withheldReason != nil)
            // A School device list that is there and cannot be read is no inventory to match,
            // as a `computers` file that cannot be: the share the day has stands.
            let schoolSnapshot = school && hasInventory && !withheld
                ? SchoolFleetService.load(profile: workspace.name) : nil
            if schoolSnapshot?.unreadable.contains(SchoolFleetService.devicesKind) == true {
                logMatchLeftOut(
                    "Jamf Protect", reason: "the school-devices file could not be read", onLine)
                withheld = true
            }
            let matched = hasInventory && !withheld
                ? ProtectProCorrelation.load(
                    protect: snapshot.computers, profile: workspace.name, demoMode: false,
                    school: school, scope: scope, keys: keys, computers: computers,
                    schoolSnapshot: schoolSnapshot)?.matchedShare
                : nil
            figures.computers = .init(
                count: snapshot.computers.count, matched: matched, matchWithheld: withheld)
        }
        if readable("protect-alerts"), !snapshot.unreadableKinds.contains("protect-alerts") {
            figures.alerts = protectAlertFigures(snapshot.alerts)
        }
        figures.agent = protectAgentFigures(snapshot, landed: landed)
        return figures.computers == nil && figures.alerts == nil && figures.agent == nil
            ? nil : figures
    }

    /// The agent findings this run measured: disconnected whenever `protect-computers` landed,
    /// signatures and agent only when their own baseline landed too and could be read.
    static func protectAgentFigures(
        _ snapshot: ProtectDashboardService.Snapshot, landed: Set<String>
    ) -> ProtectSummaryFigures.Agent? {
        let computers = "protect-computers"
        guard landed.contains(computers), !snapshot.unreadableKinds.contains(computers)
        else { return nil }
        // A landed empty list is a measured zero Macs: every finding is absent, never the
        // earlier day's share beside a count of 0.
        guard let health = snapshot.agentHealth else {
            return snapshot.computers.isEmpty
                ? .init(signaturesBehind: .init(nil), agentBehind: .init(nil),
                        disconnected: .init(nil))
                : nil
        }
        func measured(_ kind: String, _ finding: ProtectAgentHealth.Finding)
            -> ProtectSummaryFigures.Measured? {
            landed.contains(kind) && !snapshot.unreadableKinds.contains(kind)
                ? .init(finding.share) : nil
        }
        return .init(
            signaturesBehind: measured(protectSignatureVersionsKind, health.signaturesBehind),
            agentBehind: measured(protectInstallerKind, health.agentBehind),
            disconnected: .init(health.disconnected.share))
    }

    /// The open alerts, counted by lowercased severity; the demo summary counts its alerts here.
    static func protectAlertFigures(_ alerts: [ProtectAlertRow]) -> ProtectSummaryFigures.Alerts {
        let open = alerts.filter(\.isOpen)
        let bySeverity = Dictionary(
            grouping: open.compactMap { $0.severity?.lowercased() }, by: { $0 }
        ).mapValues(\.count)
        return .init(open: open.count, counts: bySeverity.isEmpty ? nil : bySeverity)
    }

    /// Whether a match of this run reads the `computers` file: Protect's only when
    /// `protect-computers` landed, Security Cloud's only when `security-risk` did, the sources
    /// their calculators read. Another landed kind (Protect alerts or plans) makes no match.
    static func matchesReadComputers(
        protectKinds: Set<String>, securityCloudKinds: Set<String>
    ) -> Bool {
        protectKinds.contains("protect-computers") || securityCloudKinds.contains(securityRiskKind)
    }

    /// The keys the matches count the Macs left out under, why the matches cannot be trusted this
    /// run (nil: they can), and the one read of `computers` every match of the run counts. A run
    /// that built the day's summary holds the keys (`scopeKeys`). One that kept it, or whose
    /// rebuild did not land, holds none and derives them from the newest `computers` and
    /// `device-compliance` files, which the summary builder did not read (it applies
    /// `max_cache_age_hours` and the sources turned off, and the files may be newer). They stand
    /// for the day only when they reproduce what its marker recorded
    /// (`RecordedFleetScope.describes`). A `computers` file that is there and cannot be read is no
    /// inventory to match, whether the run holds the keys or not. Either way the matches are
    /// withheld and the day's earlier shares stand; a match with no earlier share stays nil as
    /// before. Read only when a match will use it.
    private static func matchInputs(
        _ held: UnmanagedKeys?, recorded: RecordedFleetScope?, scope: FleetScope,
        workspace: WorkspaceID, reads: Bool
    ) -> (keys: UnmanagedKeys?, withheldReason: String?,
          computers: DeviceInventoryService.ComputerRecordsRead?) {
        guard reads else { return (held, nil, nil) }
        let read = DeviceInventoryService.readComputerRecordsSplit(
            profile: workspace.name, scope: scope, keys: held)
        switch read {
        case .absent: return (held, nil, read)
        case .unreadable: return (held, "the computers file could not be read", read)
        case .read(_, _, let derived):
            guard held == nil else { return (held, nil, read) }
            guard let derived, let recorded else { return (derived, nil, read) }
            return recorded.describes(derived)
                ? (derived, nil, read)
                : (nil, "the files now count a different number of Macs than the day", read)
        }
    }

    /// The first of `kinds` whose newest snapshot exists and is past the age limit; nil when
    /// none is. An absent or unreadable one is left to the match's own loader, which returns
    /// nil for it.
    private static func staleInventoryKind(
        dataDir: URL, kinds: [String], maxCacheAgeHours: Int, now: Date
    ) -> String? {
        for kind in kinds {
            do {
                _ = try latestSnapshotURL(
                    kind: kind, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now)
            } catch is SnapshotCacheExpired {
                return kind
            } catch {}
        }
        return nil
    }

    /// The hours a layer's list is allowed to be newer than its inventory, when it is newer by
    /// more: the summary's rule (`staleInventoryKind`) read from two stamps, so the device store
    /// judges a match from the stamps its facts are cached on, not from the clock. Nil when
    /// either stamp is missing, the limit is 0 or less (no limit) or the list is not too new.
    static func inventoryWithheldHours(
        inventory: Date?, layer: Date?, maxCacheAgeHours: Int
    ) -> Int? {
        guard let inventory, let layer, maxCacheAgeHours > 0,
              wholeHours(from: inventory, to: layer) > maxCacheAgeHours
        else { return nil }
        return maxCacheAgeHours
    }

    /// One `[info]` line, never `[partial]`: a match left out for old inventory is not a failure.
    private static func logMatchLeftOut(
        _ product: String, kind: String, hours: Int,
        _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        logMatchLeftOut(product, reason: "\(kind) is older than \(hours) hours", onLine)
    }

    private static func logMatchLeftOut(
        _ product: String, reason: String, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        onLine(.init(timestamp: Date(), level: .info, text:
            "[info] \(product) match left out: \(reason)"))
    }

    /// The Security Cloud figures (P12), read only when `landed` has `security-risk` and its
    /// newest snapshot reads; nil otherwise. The match uses `SecurityCloudCorrelation`, the one
    /// calculator, against the Jamf Pro computers and mobile devices, and is left out when
    /// either snapshot is past `max_cache_age_hours` or the mobile list is on disk and could
    /// not be read (the day keeps its earlier share). A Jamf School environment gets no match:
    /// School devices reach Security Cloud by management ID, not UDID (Security Cloud spec,
    /// "Identity keys"), and the reduced rows keep no management ID, so a UDID match would read
    /// near 0 of N.
    static func securityCloudSummaryFigures(
        dataDir: URL, workspace: WorkspaceID, landed: Set<String>, school: Bool = false,
        hasInventory: Bool = true, maxCacheAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        now: Date,
        scope: FleetScope = .whole, mobileScope: FleetScope = .whole, keys: UnmanagedKeys?,
        withheldReason: String?, recordedMobile: RecordedFleetScope?,
        computers: DeviceInventoryService.ComputerRecordsRead? = nil,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> SecurityCloudSummaryFigures? {
        guard landed.contains(securityRiskKind),
              let rows = SecurityRiskRow.load(dataDir: dataDir) else { return nil }
        var correlation: SecurityCloudCorrelation?
        var withheld = false
        if hasInventory, !school {
            // The mobile rows come from whichever kind the reader picks (it can be the legacy one).
            let mobile = MobileFleetService.load(dataDir: dataDir)
            let kinds = ["computers"] + [mobile.inventoryKind].compactMap { $0 }
            if let stale = staleInventoryKind(
                dataDir: dataDir, kinds: kinds, maxCacheAgeHours: maxCacheAgeHours,
                now: now) {
                logMatchLeftOut("Security Cloud", kind: stale, hours: maxCacheAgeHours, onLine)
                withheld = true
            } else if mobile.inventoryUnreadable {
                // Not the mobile rows' absence: a read that failed, so the day keeps its share.
                logMatchLeftOut(
                    "Security Cloud", reason: "the mobile device snapshot could not be read",
                    onLine)
                withheld = true
            } else if let withheldReason {
                logMatchLeftOut("Security Cloud", reason: withheldReason, onLine)
                withheld = true
            } else if let recordedMobile, mobileScope.excludesUnmanaged,
                      !recordedMobile.describesMobile(mobile.richDevices, under: mobileScope) {
                logMatchLeftOut(
                    "Security Cloud",
                    reason: "the mobile list now leaves out other devices than the day", onLine)
                withheld = true
            } else {
                correlation = SecurityCloudCorrelation.load(
                    rows: rows, profile: workspace.name, mobile: mobile, scope: scope,
                    mobileScope: mobileScope, keys: keys, computers: computers)
            }
        }
        return .init(rows: rows, correlation: correlation, matchWithheld: withheld)
    }

    /// Adds `products` and the Protect figures to today's summary (P9-R1, R2, R4). Creates a
    /// summary only for a Protect-only environment; an MDM environment whose MDM wrote none
    /// gets nothing, so a failed MDM collect never reads as a Trends day.
    @discardableResult
    static func finalizeEnvironmentSummary(
        summariesDir: URL, dataDir: URL, environment: EnvironmentProfiles,
        workspace: WorkspaceID, landed: [EnvironmentProducts.Product: Set<String>],
        day: Date, announcesWrite: Bool = true,
        maxCacheAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        deploymentLevels: DeploymentHealth.Levels = .defaults,
        thresholds: ThresholdsConfig = ThresholdsConfig(),
        scopeKeys: UnmanagedKeys?,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) -> SummaryEmitOutcome {
        let date = SummaryJSONParser.dateFormatter.string(from: day)
        let file = summariesDir.appendingPathComponent("summary_\(date).json")
        let protectKinds = landed[.protect] ?? []
        // A Protect-only day needs a source reports are built on, not only the version metadata.
        let protectReportLanded = protectKinds.contains(where: protectReportKinds.contains)
        var summary: DailySummary
        var creates = false
        if let data = try? BoundedFile.read(
            file, limit: SummaryJSONParser.maxSummaryFileBytes, followSymlinks: false),
           let existing = try? SummaryJSONParser.decode(data) {
            summary = existing
        } else if environment.isProtectOnly, protectReportLanded {
            do {
                try FileManager.default.createDirectory(
                    at: summariesDir, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            } catch {
                let msg = "\(summaryNotWrittenMarker) the summaries directory could not be created"
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
                return .directoryUnavailable
            }
            summary = protectOnlySummary(
                date: date, collectionSources: [:],
                collectedByHost: collectingHostLabel(dataDir: dataDir))
            creates = true
        } else {
            return .nothingToSummarize
        }
        if environment.isProtectOnly, protectReportLanded {
            summary.collectionSources = mergedSources(
                existing: summary.collectionSources,
                fresh: Dictionary(uniqueKeysWithValues: protectKinds.map { ($0, "live") }))
        }
        let slots = landed.filter { !$0.value.isEmpty }.map(\.key.slotName)
        // The matched shares count the inventory the day's own marker counted: read from the
        // summary, so a day recorded whole fleet stays whole under a later setting.
        let macScope = FleetScope(excludesUnmanaged: summary.fleetScope?.scopesMacs == true)
        let mobileScope = FleetScope(excludesUnmanaged: summary.fleetScope?.scopesMobile == true)
        // A `computers` snapshot past the cache limit is read by no match, so it is not read.
        let (keys, withheldReason, computers) = matchInputs(
            scopeKeys, recorded: summary.fleetScope, scope: macScope, workspace: workspace,
            reads: environment.mdm != nil && !environment.isSchool
                && matchesReadComputers(
                    protectKinds: protectKinds, securityCloudKinds: landed[.securityCloud] ?? [])
                && staleInventoryKind(
                    dataDir: dataDir, kinds: ["computers"], maxCacheAgeHours: maxCacheAgeHours,
                    now: day) == nil)
        let figures = protectKinds.isEmpty
            ? nil : protectSummaryFigures(
                dataDir: dataDir, workspace: workspace, landed: protectKinds,
                school: environment.isSchool, hasInventory: environment.mdm != nil,
                maxCacheAgeHours: maxCacheAgeHours, now: day, scope: macScope, keys: keys,
                withheldReason: withheldReason, computers: computers, onLine: onLine)
        let securityFigures = securityCloudSummaryFigures(
            dataDir: dataDir, workspace: workspace, landed: landed[.securityCloud] ?? [],
            school: environment.isSchool, hasInventory: environment.mdm != nil,
            maxCacheAgeHours: maxCacheAgeHours, now: day, scope: macScope,
            mobileScope: mobileScope, keys: keys, withheldReason: withheldReason,
            recordedMobile: scopeKeys == nil ? summary.fleetScope : nil, computers: computers,
            onLine: onLine)
        // Server health is a Jamf Pro matrix source: School and Protect-only environments run none.
        let serverFigures = environment.jamfPro == nil ? nil : serverHealthSummaryFigures(
            dataDir: dataDir, landed: landed[.jamfPro] ?? [],
            maxCacheAgeHours: maxCacheAgeHours, now: day)
        let deploymentFigures = environment.jamfPro == nil ? nil : deploymentSummaryFigures(
            dataDir: dataDir, landed: landed[.jamfPro] ?? [], levels: deploymentLevels, now: day)
        // The per-Mac section counts are Jamf Pro inventory: a School day has none.
        let managementFigures = environment.jamfPro == nil ? nil : managementSummaryFigures(
            dataDir: dataDir, thresholds: thresholds, landed: landed[.jamfPro] ?? [],
            maxCacheAgeHours: maxCacheAgeHours, now: day, onLine: onLine)
        guard !slots.isEmpty || figures != nil || serverFigures != nil
            || deploymentFigures != nil || managementFigures != nil else {
            return .keptExisting
        }
        summary = summary.withEnvironment(
            products: slots.isEmpty ? nil : slots, protect: figures, securityCloud: securityFigures,
            serverHealth: serverFigures, deployments: deploymentFigures,
            management: managementFigures)
        // After a run whose MDM summary was not written, `writeSummaryFile`'s "will reflect this
        // run" line would contradict the [partial] line already logged: drop its [ok] line. A
        // rewrite of a summary already there drops it too: the [info] line below says what it
        // added, and the MDM collect has announced its own write.
        let write: @Sendable (CLIBridge.LogLine) -> Void = { [creates] in
            if (announcesWrite && creates) || $0.level != .ok { onLine($0) }
        }
        guard writeSummaryFile(summary, to: file, onLine: write) else { return .writeFailed }
        onLine(.init(timestamp: Date(), level: .info, text:
            "[info] \(file.lastPathComponent)\(environmentFieldsAddedInfix)products "
                + (summary.products ?? []).joined(separator: ", ")))
        return .wrote
    }
}
