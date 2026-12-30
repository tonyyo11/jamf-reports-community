import SwiftUI
import Charts

/// Browse view for Platform API DDM blueprint and declaration snapshots.
/// Renders a locked empty state until the configured jamf-cli profile
/// reports ``auth-method: platform``. When unlocked and data exists, surfaces
/// blueprint adoption rate, deployment status breakdown, and a
/// per-source declaration table.
struct DDMBlueprintView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: DDMBlueprintService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    @State private var reloads = 0
    @State private var deviceSnapshot: DDMDeviceStatusService.Snapshot = .empty
    /// Worked out from `deviceSnapshot` when it is read, and assigned and cleared with it.
    @State private var aggregates = DDMDeviceStatusService.Aggregates()
    @State private var fleetCounts: (enabled: Int, total: Int)? = (0, 0)
    @State private var scanProgress: DeviceScanPasses.RoundProgress?
    @State private var showAllIdentifiers = false
    @State private var folderRefusal: WorkspacePaths.DataDirRefusal?
    /// What demo mode shows instead of the built-in demo blueprints; a preview passes one to
    /// draw a state demo data lacks.
    private let demoOverride: DDMBlueprintService.Snapshot?
    /// The same for the per-device scan, for the state where only that read failed.
    private let deviceOverride: DDMDeviceStatusService.Snapshot?
    /// The same for the computers file the two inventory counts come from: demo mode draws it
    /// as one that could not be read.
    private let demoInventoryUnreadable: Bool

    init(
        demoSnapshot: DDMBlueprintService.Snapshot? = nil,
        demoDeviceSnapshot: DDMDeviceStatusService.Snapshot? = nil,
        demoInventoryUnreadable: Bool = false
    ) {
        demoOverride = demoSnapshot
        deviceOverride = demoDeviceSnapshot
        self.demoInventoryUnreadable = demoInventoryUnreadable
    }

    /// A Platform API profile, as profile discovery read it from jamf-cli.
    private var platformAvailable: Bool {
        !workspace.demoMode && workspace.environmentProducts.has(.platform)
    }

    /// Lock decision the view's body switches on. `unreadable` is a read that did not happen
    /// (a refused or damaged data folder), told apart from "no snapshots yet" and from the
    /// Platform gate, which the same read would otherwise be counted as.
    enum LockState: Equatable {
        case locked
        case unlockedNoData
        case unlockedWithData
        case unreadable
    }

    var body: some View {
        PageScaffold {
            DDMBlueprintView.header(kicker: showsPlatformSections
                ? "Platform API" : "Declarative Device Management")
            ScopeFootnote(note: wholeFleetNote)
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("declarative device management data"))
            } else {
                if !workspace.demoMode && lockState == .unlockedWithData {
                    CollectNowBanner(source: bannerSource, tiers: [.inventory, .scan])
                    if deviceSnapshot.isDetected {
                        FreshnessChipRow(sourceDates: deviceSnapshot.sourceDates,
                                         expectedKinds: ["ddm-device-status"])
                    }
                }
                content
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .wholeFleetCaption(note: $wholeFleetNote)
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    // MARK: - Lock decision

    /// View state machine. Exposed for unit tests so they can verify the
    /// gating logic without inspecting SwiftUI body output.
    var lockState: LockState {
        DDMBlueprintView.decideLockState(
            isDemoMode: workspace.demoMode,
            platformAvailable: platformAvailable,
            hasPlatformData: snapshot.totalBlueprints > 0 || snapshot.totalDeclarationSources > 0,
            hasDeviceData: !deviceSnapshot.records.isEmpty,
            // An unreadable computers file (nil) unlocks nothing: only a count can.
            ddmEnabledCount: fleetCounts?.enabled ?? 0,
            hasDeviceSnapshot: deviceSnapshot.isDetected,
            deviceUnreadable: Self.deviceDataUnreadable(deviceSnapshot, fleetCounts: fleetCounts),
            platformUnreadable: snapshot.loadError != nil)
    }

    /// The per-device scan or the inventory it counts against could not be read: a `nil`
    /// count is an unreadable computers file or a refused folder, never zero DDM-enabled Macs.
    nonisolated static func deviceDataUnreadable(
        _ snapshot: DDMDeviceStatusService.Snapshot, fleetCounts: (enabled: Int, total: Int)?
    ) -> Bool {
        snapshot.readFailed || fleetCounts == nil
    }

    /// Four inputs can unlock the screen: the Platform blueprint snapshot
    /// (behind the capability probe), the per-device
    /// scan snapshot (any profile), inventory saying DDM is enabled on at
    /// least one Mac (any profile — "the scan has not run yet" is empty, not
    /// locked), and a per-device scan snapshot that ran and found nothing to
    /// report (an empty result is still a result). Locked only when none of
    /// them exists. Data that was read still shows; with none, an unreadable
    /// per-device read, or an unreadable blueprint read on a Platform profile, says so
    /// instead of counting as no snapshot or as the Platform gate.
    nonisolated static func decideLockState(
        isDemoMode: Bool, platformAvailable: Bool,
        hasPlatformData: Bool, hasDeviceData: Bool, ddmEnabledCount: Int,
        hasDeviceSnapshot: Bool, deviceUnreadable: Bool = false, platformUnreadable: Bool = false
    ) -> LockState {
        if isDemoMode { return hasPlatformData ? .unlockedWithData : .unlockedNoData }
        let platformPath = platformAvailable
        if hasDeviceData || (platformPath && hasPlatformData) { return .unlockedWithData }
        if deviceUnreadable || (platformPath && platformUnreadable) { return .unreadable }
        if platformPath || ddmEnabledCount > 0 || hasDeviceSnapshot { return .unlockedNoData }
        return .locked
    }

    // MARK: - Body fragments

    @ViewBuilder
    private var content: some View {
        switch lockState {
        case .locked:
            lockedCard
        case .unlockedNoData:
            unlockedEmptyCard
        case .unreadable:
            unreadableCard
        case .unlockedWithData:
            if platformPath, let failure = snapshot.loadError { partialReadBanner(failure) }
            if deviceSnapshot.readFailed {
                PartialReadBanner(
                    text: L("The per-device DDM scan could not be read, so Reported and Declaration failures are not shown."),
                    retry: { reloads += 1 })
            }
            if let note = Self.inventoryCountsNote(fleetCounts) {
                PartialReadBanner(text: note, retry: { reloads += 1 })
            }
            headerStrip
            if let note = Self.deviceScanNote(deviceSnapshot) {
                Text(note).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
            }
            if !workspace.demoMode, let line = DeviceScanCoverage.line(scanProgress?.ddm) {
                Text(line).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
            }
            if showsPlatformSections {
                // A half that could not be read has its cards left out: "0 blueprints" and
                // "0 sources" would be false.
                let unread = snapshot.unreadableKinds
                if !(unread.contains("blueprint-status") && snapshot.blueprints.isEmpty) {
                    adoptionCard
                    blueprintTableCard
                }
                if !(unread.contains("ddm-status") && snapshot.declarations.isEmpty) {
                    declarationTableCard
                }
            }
            if deviceSnapshot.isDetected {
                deviceDeclarationsCard
                softwareUpdatesCard
            }
        }
    }

    /// A refused data folder refuses the scan's collect too, so its card offers no command.
    @ViewBuilder
    private var unreadableCard: some View {
        if let folderRefusal {
            RefusedFolderCard(refusal: folderRefusal) { reloads += 1 }
        } else {
            DDMUnreadableCard(
                failure: unreadableBlueprintFailure,
                commands: Self.unreadableCommands(
                    for: unreadableBlueprintFailure, profile: workspace.profile),
                retry: { reloads += 1 })
        }
    }

    /// The blueprint read's failure when it, and not the per-device read, is why the screen has
    /// nothing to show: the card then names it. With the device read down too, the card's
    /// one sentence for both causes stands.
    private var unreadableBlueprintFailure: PostureReadFailure? {
        guard platformPath,
              !Self.deviceDataUnreadable(deviceSnapshot, fleetCounts: fleetCounts)
        else { return nil }
        return snapshot.loadError
    }

    private func partialReadBanner(_ failure: PostureReadFailure) -> some View {
        PartialReadBanner(text: DDMBlueprintService.text(for: failure), retry: { reloads += 1 })
    }

    /// Whether the Platform data path is reachable at all — demo mode, or
    /// the capability probe holds. Mirrors the `platformPath` local
    /// `decideLockState` uses to gate `hasPlatformData`.
    private var platformPath: Bool {
        workspace.demoMode || platformAvailable
    }

    /// On-prem profiles never see the Blueprints sections — a snapshot left
    /// over from an earlier Platform profile must not render once the
    /// active profile is not one.
    private var showsPlatformSections: Bool {
        DDMBlueprintView.showsPlatformSections(
            platformPath: platformPath,
            hasPlatformData: snapshot.totalBlueprints > 0 || snapshot.totalDeclarationSources > 0)
    }

    nonisolated static func showsPlatformSections(platformPath: Bool, hasPlatformData: Bool) -> Bool {
        platformPath && hasPlatformData
    }

    /// Fresh when either source is — a profile without the Platform API that has a
    /// fresh per-device scan must not read "never fetched live" just because the (empty,
    /// Platform-only) blueprint snapshot has no date. Each is judged by its own
    /// tier: the weekly scan is not stale two days after it ran.
    private var bannerSource: CacheSource {
        CacheSource.freshest([
            CacheSource.from(snapshotDate: snapshot.snapshotDate, kind: "ddm-status"),
            CacheSource.from(snapshotDate: deviceSnapshot.snapshotDate, kind: "ddm-device-status"),
        ])
    }

    private static func header(kicker: String) -> some View {
        PageHeader(
            kicker: kicker,
            title: L("DDM Blueprints"),
            subtitle: L("Per-device DDM status comes from the weekly device scan (any profile). The Blueprints sections below need a Platform API profile."),
            lastModified: nil
        )
    }

    private var lockedCard: some View {
        Card(padding: 24) {
            VStack(alignment: .leading, spacing: 16) {
                EmptyStateView(
                    systemImage: "lock.shield",
                    title: L("Platform API profile required"),
                    message: DDMBlueprintView.lockReason(),
                    commands: DDMBlueprintView.setupCommands
                )
            }
        }
    }

    private var unlockedEmptyCard: some View {
        Card(padding: 24) {
            VStack(alignment: .leading, spacing: 14) {
                if deviceSnapshot.isDetected && fleetCounts?.enabled == 0 {
                    EmptyStateView(
                        systemImage: "checkmark.circle",
                        title: L("No DDM-enabled Macs"),
                        message: L("The per-device scan ran; no Mac in this inventory has Declarative Device Management enabled."),
                        commands: []
                    )
                } else {
                    EmptyStateView(
                        systemImage: "doc.badge.gearshape",
                        title: L("No DDM snapshots yet"),
                        message: L("Run a collect with the Scan tier (or wait for the weekly managed scan) to populate per-device DDM status. Platform profiles can also run the blueprint reports."),
                        // The scan walks the computers snapshot, so inventory comes too.
                        commands: [EmptyStateView.collectCommand(
                            profile: workspace.profile, kinds: ["computers", "ddm-device-status"])]
                    )
                }
            }
        }
    }

    // MARK: - Unlocked sections

    private var adoptionCard: some View {
        let agg = snapshot.blueprintAggregate
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: L("Blueprint Adoption"),
                              trailing: HtmlSectionFormatters.plural(snapshot.totalBlueprints, "blueprint"))
                HStack(alignment: .top, spacing: 28) {
                    DDMBlueprintView.adoptionDonut(deployed: agg.deployed,
                                                   notDeployed: agg.notDeployed)
                        .frame(width: 200, height: 200)
                    DDMBlueprintView.adoptionLegend(deployed: agg.deployed,
                                                    notDeployed: agg.notDeployed,
                                                    failing: agg.failing,
                                                    pending: agg.pending,
                                                    rate: snapshot.adoptionRate,
                                                    percentFormat: percentFormat,
                                                    contrast: contrast)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var blueprintTableCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Blueprints"), trailing: L("Top 20 by failures, pending, name"))
                ForEach(DDMBlueprintView.sortedBlueprints(snapshot.blueprints).prefix(20)) { blueprint in
                    DDMBlueprintView.blueprintRow(blueprint, contrast: contrast)
                }
                if snapshot.blueprints.count > 20 {
                    // Sheet names come from SheetID so they cannot drift from the workbook
                    // again: both footnotes kept the v2.1.0 names after the sheets were
                    // renamed (#207 G14).
                    Text("Showing the first 20 blueprints. Full data is in the Excel workbook (\"\(SheetID.blueprintStatus.rawValue)\" sheet).")
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private var declarationTableCard: some View {
        let agg = snapshot.declarationAggregate
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Declaration Sources"),
                              trailing: HtmlSectionFormatters.plural(snapshot.totalDeclarationSources, "source"))
                HStack(spacing: 10) {
                    DDMBlueprintView.declarationCounter(label: L("Sources w/ Issues"),
                                                        value: agg.sourcesWithIssues,
                                                        color: Theme.Colors.danger)
                    DDMBlueprintView.declarationCounter(label: L("Unsuccessful"),
                                                        value: agg.unsuccessfulTotal,
                                                        color: Theme.Colors.warn)
                    DDMBlueprintView.declarationCounter(label: L("Sources"),
                                                        value: snapshot.totalDeclarationSources,
                                                        color: Theme.Colors.ok)
                }
                ForEach(DDMBlueprintView.sortedDeclarations(snapshot.declarations).prefix(30)) { entry in
                    DDMBlueprintView.declarationRow(entry, contrast: contrast)
                }
                if snapshot.declarations.count > 30 {
                    Text("Showing the first 30 sources. Full data is in the Excel workbook (\"\(SheetID.ddmStatus.rawValue)\" sheet).")
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    /// The scan's two figures, or neither when its file could not be read or no scan has been
    /// collected: a damaged or missing scan beside readable Platform data is not zero Macs
    /// reported and no failures.
    nonisolated static func deviceCounts(
        _ snapshot: DDMDeviceStatusService.Snapshot, failing: Int? = nil
    ) -> (reported: Int?, failing: Int?) {
        snapshot.readFailed || !snapshot.isDetected
            ? (nil, nil)
            : (snapshot.ddmReportedCount, failing ?? snapshot.failingDeclarationCount)
    }

    /// Why "DDM enabled" and "Macs in inventory" are dashes: the computers file they count could
    /// not be read. Counted zeros need no note.
    nonisolated static func inventoryCountsNote(_ fleetCounts: (enabled: Int, total: Int)?) -> String? {
        fleetCounts == nil
            ? L("The Mac inventory could not be read, so DDM enabled and Macs in inventory are not shown.")
            : nil
    }

    /// Why the two figures are dashes when no scan has been collected; an unreadable scan has its
    /// own banner.
    nonisolated static func deviceScanNote(_ snapshot: DDMDeviceStatusService.Snapshot) -> String? {
        snapshot.isDetected || snapshot.readFailed ? nil
            : L("No per-device DDM scan has been collected yet, so Reported and Declaration failures show a dash.")
    }

    /// The screen the card offers beside Retry. A blueprint failure keeps its own rule; the card for
    /// the per-device read says a snapshot file may be damaged, which collecting again repairs.
    nonisolated static func unreadableRemedy(for failure: PostureReadFailure?) -> Tab? {
        failure.map(\.remedyTab) ?? .sources
    }

    /// The Scan-tier collect that replaces a damaged per-device scan or inventory file, shown with
    /// the card that sends the person to Data Sources. A blueprint failure is not the scan's, so
    /// it has none.
    nonisolated static func unreadableCommands(
        for failure: PostureReadFailure?, profile: String
    ) -> [String] {
        failure == nil
            ? [EmptyStateView.collectCommand(
                profile: profile, kinds: ["computers", "ddm-device-status"])]
            : []
    }

    private var headerStrip: some View {
        let counts = Self.deviceCounts(
            deviceSnapshot, failing: aggregates.failingDeclarationCount)
        return Card(padding: 14) {
            HStack(spacing: 10) {
                DDMBlueprintView.declarationCounter(
                    label: L("DDM enabled"),
                    value: fleetCounts?.enabled, color: Theme.Colors.tealBright)
                    .countHelp(.ddmBucket)
                DDMBlueprintView.declarationCounter(
                    label: L("Macs in inventory"),
                    value: fleetCounts?.total, color: Theme.Colors.fgMuted)
                DDMBlueprintView.declarationCounter(
                    label: L("Reported"), value: counts.reported,
                    color: counts.reported == nil ? Theme.Colors.fgMuted : Theme.Colors.ok)
                    .countHelp(.ddmBucket)
                DDMBlueprintView.declarationCounter(
                    label: L("Declaration failures"),
                    value: counts.failing,
                    color: counts.failing.map { $0 > 0 ? Theme.Colors.danger : Theme.Colors.ok }
                        ?? Theme.Colors.fgMuted)
                    .countHelp(.ddmBucket)
            }
        }
    }

    /// Identifiers shown before "Show all N".
    private static let identifierPreview = 15
    /// Quiet single-device identifiers listed when their group is opened.
    private static let quietListCap = 50

    private var deviceDeclarationsCard: some View {
        let overview = aggregates.overview
        let groups = aggregates.groups
        let shown = showAllIdentifiers ? groups : Array(groups.prefix(Self.identifierPreview))
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: L("Declarations by identifier"),
                    trailing: Self.identifiersSummary(
                        total: overview.totalCount, withFailures: overview.withFailuresCount))
                if overview.totalCount == 0 {
                    Text("No declarations reported by any DDM-enabled Mac yet.")
                        .font(.footnote).foregroundStyle(Theme.Text.tertiary(contrast))
                }
                ForEach(shown) { group in
                    if group.isBlueprint {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(group.entries) { identifierRow($0) }
                            }
                            .padding(.leading, 12)
                            .padding(.vertical, 6)
                        } label: {
                            blueprintLabel(group)
                        }
                    } else if let entry = group.entries.first {
                        identifierRow(entry)
                    }
                }
                if groups.count > Self.identifierPreview {
                    Button(showAllIdentifiers ? "Show fewer"
                           : "Show all \(groups.count)") {
                        showAllIdentifiers.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.footnote)
                }
                if !overview.quietSingles.isEmpty {
                    quietSinglesGroup(overview.quietSingles)
                }
            }
        }
    }

    private func identifierRow(_ entry: DDMDeviceStatusService.IdentifierSummary) -> some View {
        DisclosureGroup {
            DDMBlueprintView.deviceList(entry.devices)
        } label: {
            identifierLabel(entry)
        }
    }

    /// One blueprint's declarations as a single row; opening it lists them.
    private func blueprintLabel(_ group: DDMDeviceStatusService.IdentifierGroup) -> some View {
        HStack(spacing: 8) {
            Mono(text: group.id)
                .lineLimit(1)
            Spacer()
            Pill(text: group.entries.count == 1 ? L("\(group.entries.count) declaration")
                    : L("\(group.entries.count) declarations"), tone: .muted)
            Pill(text: HtmlSectionFormatters.plural(group.deviceCount, "device"), tone: .muted)
            if group.invalid > 0 { Pill(text: L("\(group.invalid) invalid"), tone: .danger) }
        }
    }

    private func identifierLabel(_ entry: DDMDeviceStatusService.IdentifierSummary) -> some View {
        HStack(spacing: 8) {
            // Blueprint names cannot be joined: the blueprint-status snapshot carries no
            // identifier field to join on, and the device snapshot holds only the identifier.
            Mono(text: entry.identifier)
                .lineLimit(1)
            Spacer()
            Pill(text: HtmlSectionFormatters.plural(entry.deviceCount, "device"), tone: .muted)
            if entry.active > 0 { Pill(text: L("\(entry.active) active"), tone: .teal) }
            // Inactive and mixed are states, not failures: only invalid is coloured.
            if entry.inactive > 0 { Pill(text: L("\(entry.inactive) inactive"), tone: .muted) }
            if entry.invalid > 0 { Pill(text: L("\(entry.invalid) invalid"), tone: .danger) }
            if entry.mixed > 0 { Pill(text: L("\(entry.mixed) mixed"), tone: .muted) }
        }
    }

    /// The healthy one-device tail, collapsed: on a 583-Mac fleet it was ~2,200 rows.
    private func quietSinglesGroup(
        _ quiet: [DDMDeviceStatusService.IdentifierSummary]
    ) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    ForEach(quiet.prefix(Self.quietListCap)) { entry in
                        GridRow {
                            Mono(text: entry.identifier, size: 10.5)
                            Text(entry.devices.first?.name ?? "").font(.caption)
                        }
                    }
                }
                if quiet.count > Self.quietListCap {
                    Text("+ \(quiet.count - Self.quietListCap) more \u{2014} full list in the workbook's DDM Device Status sheet.")
                        .font(.caption).foregroundStyle(Theme.Colors.fgMuted)
                }
            }
            .padding(.leading, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(Self.quietSinglesText(quiet.count))
                .font(.footnote.weight(.semibold))
        }
    }

    /// "2,204 identifiers, 3 with invalid declarations" (identifiers, not the header tile's
    /// device-declaration pairs).
    nonisolated static func identifiersSummary(total: Int, withFailures: Int) -> String {
        let identifiers = HtmlSectionFormatters.plural(total, "identifier")
        return L("\(identifiers), \(withFailures) with invalid declarations")
    }

    nonisolated static func quietSinglesText(_ count: Int) -> String {
        let noun = HtmlSectionFormatters.plural(count, "identifier")
        return count == 1
            ? L("\(noun) appears on one device and is healthy")
            : L("\(noun) appear on one device each and are healthy")
    }

    private var softwareUpdatesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Software updates (DDM)"))
                if aggregates.pendingVersions.isEmpty && aggregates.failureReasons.isEmpty {
                    Text("No pending DDM software updates and no failures reported.")
                        .font(.footnote).foregroundStyle(Theme.Text.tertiary(contrast))
                }
                ForEach(aggregates.pendingVersions, id: \.version) { bucket in
                    DisclosureGroup {
                        DDMBlueprintView.deviceList(bucket.devices)
                    } label: {
                        HStack {
                            Text("Pending \(bucket.version)").font(.footnote.weight(.semibold))
                            Spacer()
                            Pill(text: HtmlSectionFormatters.plural(bucket.devices.count, "device"), tone: .gold)
                        }
                    }
                }
                ForEach(aggregates.failureReasons, id: \.reason) { bucket in
                    DisclosureGroup {
                        DDMBlueprintView.deviceList(bucket.devices)
                    } label: {
                        HStack {
                            Text(bucket.reason).font(.footnote.weight(.semibold)).lineLimit(2)
                            Spacer()
                            Pill(text: HtmlSectionFormatters.plural(bucket.devices.count, "device"), tone: .danger)
                        }
                    }
                }
            }
        }
    }

    static func deviceList(_ devices: [DeviceRef]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // A Grid so names line up however wide each ID is.
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(devices.prefix(50)) { d in
                    GridRow { Mono(text: d.id, size: 10.5); Text(d.name).font(.caption) }
                }
            }
            if devices.count > 50 {
                Text("+ \(devices.count - 50) more — full list in the workbook's DDM Device Status sheet.")
                    .font(.caption).foregroundStyle(Theme.Colors.fgMuted)
            }
        }
        .padding(.leading, 12)
        .padding(.vertical, 4)
        // A DisclosureGroup centres content narrower than the card; pin it under the label.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Helpers

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source {
            loadedSource = nil
            snapshot = .empty
            deviceSnapshot = .empty
            aggregates = .init()
            fleetCounts = (0, 0)
            scanProgress = nil
            folderRefusal = nil
        }
        if workspace.demoMode {
            // The demo fleet: DDM on every Mac but the 17 on Monterey, with the
            // per-device scan the blueprint counts come from.
            snapshot = demoOverride ?? DemoData.ddmBlueprintSnapshot
            deviceSnapshot = deviceOverride ?? DemoData.ddmDeviceStatusSnapshot
            aggregates = deviceSnapshot.aggregates
            fleetCounts = demoInventoryUnreadable
                ? nil : (DemoData.ddmFleetMacs.count, DemoData.fleetMacs.count)
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { () -> (DDMBlueprintService.Snapshot, DDMDeviceStatusService.Snapshot,
                           DDMDeviceStatusService.Aggregates, (enabled: Int, total: Int)?,
                           DeviceScanPasses.RoundProgress?, WorkspacePaths.DataDirRefusal?) in
                let devices = DDMDeviceStatusService.load(profile: profile)
                return (DDMBlueprintService.load(profile: profile),
                        devices,
                        devices.aggregates,
                        DDMDeviceStatusService.fleetDDMCounts(profile: profile),
                        DeviceScanPasses.roundProgress(profile: profile),
                        CollectingSignals.refusal(for: profile))
            }
        ) else { return }
        snapshot = loaded.0
        deviceSnapshot = loaded.1
        aggregates = loaded.2
        fleetCounts = loaded.3
        scanProgress = loaded.4
        folderRefusal = loaded.5
        loadedSource = source
    }

    // MARK: - Static rendering helpers (kept static to keep view body type-check cheap)

    private static let setupCommands: [String] = [
        "jamf-cli config add-profile <name> --auth-method platform \\",
        "  --url https://<us|eu|apac>.api.jamfcloud.com --environment-id <id>",
    ]

    private static func lockReason() -> String {
        L("Your active jamf-cli profile does not use auth-method: platform. Connect with a Jamf Account integration (Settings › Add connection, then Platform API) or switch this workspace to a Platform profile.")
    }

    private static func adoptionDonut(deployed: Int, notDeployed: Int) -> some View {
        let slices: [(label: String, value: Int, color: Color)] = [
            (L("Deployed"), deployed, Theme.Colors.ok),
            (L("Not deployed"), notDeployed, Theme.Colors.warn),
        ].filter { $0.value > 0 }
        return Chart(slices, id: \.label) { slice in
            SectorMark(
                angle: .value("Count", slice.value),
                innerRadius: .ratio(0.62),
                angularInset: 1.6
            )
            .foregroundStyle(slice.color)
            .accessibilityLabel(slice.label)
            .accessibilityValue("\(slice.value)")
        }
        .chartLegend(.hidden)
        .accessibilityLabel("Blueprint deployment donut")
    }

    private static func adoptionLegend(deployed: Int,
                                       notDeployed: Int,
                                       failing: Int,
                                       pending: Int,
                                       rate: Double,
                                       percentFormat: PercentFormat,
                                       contrast: ColorSchemeContrast) -> some View {
        // Only the donut's two slices get a swatch; failures and pending, drawn by no slice,
        // read as a line under them.
        let rows: [(label: String, value: Int, color: Color)] = [
            (L("Deployed"), deployed, Theme.Colors.ok),
            (L("Not deployed"), notDeployed, Theme.Colors.warn),
        ]
        let percent = percentFormat.text(rate * 100)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: percent)
                    .font(Theme.Fonts.mono(28, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .monospacedDigit()
                Text("adopted")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            ForEach(rows, id: \.label) { row in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(row.color)
                        .frame(width: 12, height: 12)
                    Text(row.label)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    Spacer()
                    Text("\(row.value)")
                        .font(Theme.Fonts.mono(12, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg2)
                        .monospacedDigit()
                }
            }
            Text(L("With failures: \(failing) · With pending: \(pending)"))
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    static func sortedBlueprints(
        _ blueprints: [DDMBlueprintService.Snapshot.Blueprint]
    ) -> [DDMBlueprintService.Snapshot.Blueprint] {
        blueprints.sorted { lhs, rhs in
            let lf = lhs.failed ?? 0
            let rf = rhs.failed ?? 0
            if lf != rf { return lf > rf }
            let lp = lhs.pending ?? 0
            let rp = rhs.pending ?? 0
            if lp != rp { return lp > rp }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func sortedDeclarations(
        _ declarations: [DDMBlueprintService.Snapshot.Declaration]
    ) -> [DDMBlueprintService.Snapshot.Declaration] {
        declarations.sorted { lhs, rhs in
            if lhs.unsuccessful != rhs.unsuccessful {
                return lhs.unsuccessful > rhs.unsuccessful
            }
            return lhs.source.localizedStandardCompare(rhs.source) == .orderedAscending
        }
    }

    /// "9 ok", or a dash for a figure jamf-cli left out: a blueprint that is not deployed has
    /// no deployment to count, and 0 would say it ran and reached nobody.
    static func countText(_ count: Int?, _ label: String) -> String {
        "\(count.map(String.init) ?? "\u{2014}") \(label)"
    }

    private static func blueprintRow(_ blueprint: DDMBlueprintService.Snapshot.Blueprint,
                                     contrast: ColorSchemeContrast) -> some View {
        let failed = blueprint.failed ?? 0
        let pending = blueprint.pending ?? 0
        let stateColor: Color = blueprint.state.uppercased() == "DEPLOYED"
            ? Theme.Colors.ok : Theme.Colors.warn
        let failColor: Color = failed > 0 ? Theme.Colors.danger : Theme.Colors.fg2
        let pendingColor: Color = pending > 0 ? Theme.Colors.gold : Theme.Colors.fg2
        return HStack(spacing: 12) {
            Text(blueprint.name.isEmpty ? L("(unnamed)") : blueprint.name)
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(blueprint.state.isEmpty ? "—" : ManagementDetail.displayValue(blueprint.state))
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(stateColor)
                .frame(width: 120, alignment: .trailing)
            Text(Self.countText(blueprint.succeeded, "ok")).countHelp(.blueprintRow)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.ok)
                .frame(width: 70, alignment: .trailing)
                .monospacedDigit()
            Text(Self.countText(blueprint.failed, "failed")).countHelp(.blueprintRow)
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(failColor)
                .frame(width: 80, alignment: .trailing)
                .monospacedDigit()
            Text(Self.countText(blueprint.pending, "pending")).countHelp(.blueprintRow)
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(pendingColor)
                .frame(width: 90, alignment: .trailing)
                .monospacedDigit()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(blueprintA11y(blueprint))
    }

    private static func blueprintA11y(_ blueprint: DDMBlueprintService.Snapshot.Blueprint) -> String {
        let name = blueprint.name.isEmpty ? L("Unnamed blueprint") : blueprint.name
        let state = blueprint.state.isEmpty
            ? L("no state") : ManagementDetail.displayValue(blueprint.state)
        let failed = blueprint.failed.map { L("\($0) failed") } ?? L("no failures reported")
        let pending = blueprint.pending.map { L("\($0) pending") } ?? L("no pending")
        let succeeded = blueprint.succeeded.map { L("\($0) succeeded") } ?? L("no deployment counts")
        return "\(name), \(state), \(succeeded), \(failed), \(pending)"
    }

    private static func declarationCounter(label: String, value: Int?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.monospaced().weight(.semibold))
                .tracking(1.0)
                .foregroundStyle(color)
            Text(value.map(String.init) ?? "\u{2014}")
                .font(Theme.Fonts.mono(20, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
                // A dash is read as a punctuation mark, not as a missing figure.
                .accessibilityLabel(value.map(String.init) ?? L("Not available"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.10))
        )
    }

    private static func declarationRow(_ entry: DDMBlueprintService.Snapshot.Declaration,
                                       contrast: ColorSchemeContrast) -> some View {
        let unsuccessfulColor: Color = entry.unsuccessful > 0
            ? Theme.Colors.danger : Theme.Colors.fg2
        return HStack(spacing: 12) {
            Text(entry.source.isEmpty ? L("(no source)") : entry.source)
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(entry.type.isEmpty ? "—" : entry.type)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .frame(width: 100, alignment: .trailing)
            Text(HtmlSectionFormatters.plural(entry.devices, "device"))
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.fg2)
                .frame(width: 90, alignment: .trailing)
                .monospacedDigit()
            Text("\(entry.declarations) decls")
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.fg2)
                .frame(width: 80, alignment: .trailing)
                .monospacedDigit()
            Text("\(entry.successful) ok")
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.ok)
                .frame(width: 70, alignment: .trailing)
                .monospacedDigit()
            Text("\(entry.unsuccessful) bad")
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(unsuccessfulColor)
                .frame(width: 70, alignment: .trailing)
                .monospacedDigit()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(declarationA11y(entry))
    }

    static func declarationA11y(_ entry: DDMBlueprintService.Snapshot.Declaration) -> String {
        let source = entry.source.isEmpty ? L("Unnamed source") : entry.source
        let type = entry.type.isEmpty ? L("unknown type") : entry.type
        let devices = entry.devices == 1
            ? L("\(entry.devices) device") : L("\(entry.devices) devices")
        return L("\(source), \(type), \(devices), \(entry.successful) successful, \(entry.unsuccessful) unsuccessful")
    }
}

/// The scan screens' one neutral line while a scan round is open.
enum DeviceScanCoverage {
    static func line(_ progress: (scanned: Int, total: Int)?) -> String? {
        guard let progress else { return nil }
        let (n, m) = progress
        return m == 1
            ? L("Scan in progress: \(n) of \(m) Mac scanned this round")
            : L("Scan in progress: \(n) of \(m) Macs scanned this round")
    }
}

/// The screen when the per-device DDM read did not happen. One sentence names both causes,
/// since the folder the path rules refuse and a damaged file read the same way here.
private struct DDMUnreadableCard: View {
    /// Set when the blueprint read is the one that failed; nil keeps the one sentence for both.
    var failure: PostureReadFailure?
    var commands: [String] = []
    let retry: @MainActor () -> Void

    var body: some View {
        ReadFailureCard(
            title: L("Couldn't read DDM data"),
            text: failure.map(DDMBlueprintService.text(for:))
                ?? L("The data folder is not used or a snapshot file is damaged, so no DDM status could be shown. See Settings → Logging for the collect warning."),
            remedy: DDMBlueprintView.unreadableRemedy(for: failure), commands: commands, retry: retry)
    }
}

#if DEBUG
/// The card alone, for the state where the per-device read is down too (`.unreadable`).
#Preview("DDM Blueprints: unreadable, card only") {
    pagePreview(DDMUnreadableCard(
        commands: DDMBlueprintView.unreadableCommands(for: nil, profile: "acme"), retry: {})
        .padding(Theme.Metrics.cardPad))
}

/// The note over the header strip when the computers file cannot be read: the two inventory
/// counts are dashes, and this says why.
#Preview("DDM Blueprints: inventory unreadable note") {
    pagePreview(PartialReadBanner(
        text: DDMBlueprintView.inventoryCountsNote(nil) ?? "", retry: {})
        .padding(Theme.Metrics.cardPad))
}

/// The same note on the page it belongs to: DDM enabled and Macs in inventory are dashes under it.
#Preview("DDM Blueprints: inventory unreadable, whole page") {
    pagePreview(DDMBlueprintView(demoInventoryUnreadable: true))
}

/// The blueprint file is damaged and the declaration file reads: the page, as it draws in the
/// unlocked state, with the banner over the declarations that read and no blueprint cards.
#Preview("DDM Blueprints: blueprint file unreadable") {
    let demo = DemoData.ddmBlueprintSnapshot
    var partial = DDMBlueprintService.Snapshot(
        blueprints: [], declarations: demo.declarations, blueprintsSourceFile: nil,
        declarationsSourceFile: demo.declarationsSourceFile, snapshotDate: demo.snapshotDate)
    partial.loadError = .damaged("blueprint-status_2026-12-20.json")
    partial.unreadableKinds = ["blueprint-status"]
    return pagePreview(DDMBlueprintView(demoSnapshot: partial))
}

/// The per-device scan cannot be read and the Platform data reads: the banner, and a dash for
/// Reported and Declaration failures, not zeros in the success colour.
#Preview("DDM Blueprints: device scan unreadable") {
    pagePreview(DDMBlueprintView(demoDeviceSnapshot: .unreadable))
}

/// No per-device scan has been collected and the Platform data reads: dashes with the sentence
/// that says why.
#Preview("DDM Blueprints: no device scan yet") {
    pagePreview(DDMBlueprintView(demoDeviceSnapshot: .empty))
}

#Preview("DDM Blueprints: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(DDMBlueprintView(), workspace: workspace)
}
#endif
