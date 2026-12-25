import SwiftUI

/// What a device page shows: a device of the list, or a Jamf Pro record looked up on the server
/// by ID (spec section 9).
enum DevicePageInput: Sendable {
    case device(FleetDevice)
    case lookedUp(DeviceDetail, DeviceSource, staleSince: Date?)
}

/// One device's page, opened inside the Devices screen; Back returns to the list as it was.
/// It replaces the Computers side panel, the mobile inline card and Device Lookup's result.
struct DevicePageView: View {
    @Environment(WorkspaceStore.self) var workspace
    let input: DevicePageInput
    let onBack: () -> Void

    /// The server's answer to Refresh from server, shown in place of nothing until asked.
    @State var live: LiveFetch?
    @State var refreshing = false
    /// The device scan's snapshots for a Jamf Pro Mac; nil until read, and in demo mode.
    @State var scan: (owner: String, snapshots: ScanSnapshots)?
    /// Nil until the workspace's Jamf Pro gate has been asked; then the refusal, or "" for none.
    @State var refusal: String?
    @State var refreshTask: Task<Void, Never>?
    /// The device's change log Timeline; nil until read and for a workspace with no log.
    @State var timeline: TimelineResult?
    @State var showAllTimeline = false

    var body: some View {
        PageScaffold(spacing: 14) {
            backButton
            switch input {
            case .device(let device):
                deviceHeader(device)
                deviceSections(device)
            case .lookedUp(let detail, let source, let staleSince):
                lookedUpHeader(detail, source: source)
                if let staleSince { StaleDataBanner(source: .stale(at: staleSince)) }
                Card(padding: 18) {
                    DeviceDetailSections(detail: detail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task(id: workspace.overviewHealthLoadKey) {
            // Only a listed Jamf Pro device offers Refresh, so only it needs the gate.
            guard case .device(let device) = input, device.source != .jamfSchool else { return }
            refusal = await Self.gate(profile: workspace.profile, demoMode: workspace.demoMode)
        }
        .task(id: timelineLoadKey) {
            if case .device(let device) = input { await loadTimeline(for: device) }
        }
        .task(id: scanLoadKey) {
            if case .device(let device) = input { await loadScan(for: device) }
        }
        .onDisappear { refreshTask?.cancel() }
    }

    /// A new device, a workspace switch, a collect or a Refresh reads the scan again.
    private var scanLoadKey: String {
        guard case .device(let device) = input else { return "" }
        return "\(device.key)|\(workspace.overviewHealthLoadKey)|\(workspace.demoMode)"
    }

    private var backButton: some View {
        Button(action: onBack) {
            Label(L("Devices"), systemImage: "chevron.left")
        }
        .buttonStyle(.link)
        .accessibilityLabel(L("Back to Devices"))
        // Cmd-[ is the View menu's Previous Tab, which goes back from a device page first.
    }

    // MARK: - Decisions, each testable on its own

    enum LiveAction: Equatable {
        case hidden
        case disabled(String)
        case enabled
    }

    /// Refresh from server and Look up on the server: Jamf Pro devices only, never in demo mode,
    /// and only when the workspace's gate allows a Jamf Pro command. Unasked is disabled.
    nonisolated static func liveAction(
        source: DeviceSource, demoMode: Bool, refusal: String?
    ) -> LiveAction {
        guard source != .jamfSchool else { return .hidden }
        if demoMode { return .disabled(DemoData.liveOnlyHelp) }
        guard let refusal else { return .disabled(L("Checking the Jamf Pro connection…")) }
        return refusal.isEmpty ? .enabled : .disabled(refusal)
    }

    /// Refresh from server: `liveAction`, and a device with no Jamf Pro ID has nothing to ask.
    nonisolated static func refreshAction(
        _ device: FleetDevice, demoMode: Bool, refusal: String?
    ) -> LiveAction {
        let action = liveAction(source: device.source, demoMode: demoMode, refusal: refusal)
        guard action == .enabled, device.sourceID.isEmpty else { return action }
        return .disabled(L("This device has no Jamf Pro ID"))
    }

    /// The refusal `CLIBridge` would give a device detail call, or "" when it would run.
    static func gate(profile: String, demoMode: Bool) async -> String {
        guard !demoMode else { return DemoData.liveOnlyHelp }
        return await CLIBridge.refusesProCommand(
            profile: profile, operation: "Device lookup", onLine: nil) ?? ""
    }

    /// The console record of a Jamf Pro device; Jamf School has no Jamf Pro record.
    static func consoleURL(source: DeviceSource, id: String, in workspace: WorkspaceStore) -> URL? {
        switch source {
        case .jamfProComputer: workspace.consoleURL(forComputerID: id)
        case .jamfProMobile: workspace.consoleURL(forMobileDeviceID: id)
        case .jamfSchool: nil
        }
    }

    struct NowRow: Equatable {
        let title: String
        let state: String
        let source: String
        /// Nil when the reading comes from a snapshot whose date the store does not keep.
        let collected: Date?
    }

    /// Each reading the device's platform has, with what it said, where it came from and when.
    /// Jamf Protect and patch readings come from their own snapshots, so they carry no date here.
    nonisolated static func nowRows(
        _ device: FleetDevice, collected: [DeviceSource: Date], fileVaultNoted: Bool = false
    ) -> [NowRow] {
        let protect: Set<DeviceFact> = [.protectConnection, .protectSignatures, .protectAgent]
        return DeviceFact.allCases.filter { device.readings[$0] != nil }.map { fact in
            let own = !protect.contains(fact) && fact != .patchFailures
            return NowRow(
                title: fact.title,
                state: Self.state(
                    device.readings[fact], fact, of: device, fileVaultNoted: fileVaultNoted),
                source: protect.contains(fact) ? "Jamf Protect"
                    : fact == .patchFailures ? L("Patch status")
                    : DeviceListText.sourceName(device.source),
                collected: own ? collected[device.source] ?? device.collected : nil)
        }
    }

    /// Where a reading came from, "Jamf Pro computers, collected Dec 13".
    nonisolated static func nowCaption(_ row: NowRow) -> String {
        row.collected.map { L("\(row.source), collected \(DeviceListText.day($0))") } ?? row.source
    }

    /// Consecutive rows with the same source line, so the line is shown once above them.
    nonisolated static func nowGroups(_ rows: [NowRow]) -> [(caption: String, rows: [NowRow])] {
        var groups: [(caption: String, rows: [NowRow])] = []
        for row in rows {
            let caption = nowCaption(row)
            if groups.last?.caption == caption { groups[groups.count - 1].rows.append(row) }
            else { groups.append((caption, [row])) }
        }
        return groups
    }

    /// A reading in words; a fact not collected says why, as its list cell's tooltip does.
    nonisolated static func state(
        _ reading: Reading<String>?, _ fact: DeviceFact, of device: FleetDevice,
        fileVaultNoted: Bool = false
    ) -> String {
        if case .notCollected(let reason)? = reading {
            return L("Not collected: \(DeviceListText.reasonText(reason))")
        }
        return DeviceColumns.text(.fact(fact), of: device, fileVaultNoted: fileVaultNoted)
    }

    /// Department, building, site and location, where set.
    nonisolated static func groupRows(_ groups: DeviceGroups) -> [(title: String, value: String)] {
        let fields: [(DeviceGroupField, String?)] = [
            (.department, groups.department), (.building, groups.building),
            (.site, groups.site), (.location, groups.location),
        ]
        return fields.compactMap { field, value in
            guard let value, !value.isEmpty else { return nil }
            return (DeviceListText.groupFieldTitle(field), value)
        }
    }

    /// What the page draws for a security layer.
    enum LayerSection: Equatable {
        case securityCloud(SecurityCloudFacts, collected: Date?)
        case line(SecurityLayer, String)
    }

    /// The Security Cloud section when the device has a row, else one line for a layer whose
    /// state is not a record (a withheld layer reads its reason); nothing for a layer the
    /// workspace lacks. A record of Jamf Protect has its own section (`protectSection`).
    nonisolated static func layerSections(
        for device: FleetDevice, collected: [SecurityLayer: Date]
    ) -> [LayerSection] {
        [SecurityLayer.protect, .securityCloud].compactMap { layer in
            if layer == .securityCloud, let facts = device.securityCloud {
                return .securityCloud(facts, collected: collected[layer])
            }
            return device.layers[layer].flatMap { DeviceListText.layerLine(layer, $0) }
                .map { .line(layer, $0) }
        }
    }

    /// The Security Cloud row's fields as Jamf reports them; an absent one is "Not reported".
    nonisolated static func securityCloudRows(
        _ facts: SecurityCloudFacts
    ) -> [(title: String, value: String)] {
        func text(_ value: String?) -> String {
            value.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                ?? L("Not reported")
        }
        return [
            (L("Risk category"), text(facts.riskCategory)), (L("Status"), text(facts.status)),
            (L("Connector state"), text(facts.connectorState)),
            (L("Deployment state"), text(facts.deploymentState)),
            (L("Last DNS traffic"), facts.lastDnsTraffic.map {
                $0.formatted(date: .abbreviated, time: .omitted)
            } ?? L("Not reported")),
        ]
    }

    /// A looked-up record's name, from the first naming row it has; its lookup ID otherwise.
    nonisolated static func title(of detail: DeviceDetail) -> String {
        let names = ["name", "computer name", "device name", "host name", "hostname",
                     "display name"]
        for section in detail.sections {
            for item in section.items
            where names.contains(item.label.lowercased()) && !item.value.isEmpty {
                return item.value
            }
        }
        return detail.lookupID
    }

    /// Jamf Pro numbers its devices, so only digits are worth asking the server about.
    nonisolated static func isServerID(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }

    /// The page to show after the store reloads: the open device as it now is, or none when it
    /// has gone; a looked-up record stays.
    nonisolated static func reopened(
        _ page: DevicePageInput?, in devices: [FleetDevice]
    ) -> DevicePageInput? {
        guard case .device(let device)? = page else { return page }
        return devices.first { $0.key == device.key }.map(DevicePageInput.device)
    }

    /// What a failed call says: jamf-cli's own failure line without its `[error]` marker, else
    /// the command that shows it.
    nonisolated static func failureText(
        _ line: String?, profile: String, command: String
    ) -> String {
        if let line {
            let text = line.hasPrefix("[error] ") ? String(line.dropFirst("[error] ".count)) : line
            if !text.isEmpty {
                let cause = plainCause(text)
                return cause == text ? text : cause + "\n" + text
            }
        }
        return L("jamf-cli could not load this device on profile `\(profile)`. Run `\(command)` in a terminal for the underlying error.")
    }

    /// A failure in plain words when it names an authentication or network cause, else the
    /// line as jamf-cli wrote it. The page has jamf-cli's line only, no exit code, so it reads
    /// the line with `FailureCause`'s text matchers.
    nonisolated static func plainCause(_ message: String) -> String {
        let signals = ConnectionSignals().reading(message: message)
        if signals.rejectedSignIn {
            return L("Authentication failed — check your jamf-cli profile token.")
        }
        if signals.isOutage || FailureCause.mentionsTimeout(message) {
            return L("Network unreachable — check your connection to Jamf Pro.")
        }
        return message
    }

    /// The command that shows the underlying error, for a failure message. The ID is quoted like
    /// the profile, and `--` ends the flags ahead of one that starts with a dash.
    nonisolated static func cliCommand(
        source: DeviceSource, profile: String, id: String
    ) -> String {
        let word = ProfileName.shellWord(profile)
        let target = (id.hasPrefix("-") ? "-- " : "") + ProfileName.shellWord(id)
        return source == .jamfProMobile
            ? "jamf-cli -p \(word) pro mobile-devices get \(target)"
            : "jamf-cli -p \(word) pro device \(target)"
    }

    // MARK: - The server

    enum LiveFetch: Sendable {
        case loaded(DeviceDetail, staleSince: Date?)
        case failed(String)
    }

    /// One Jamf Pro detail call. A nil from the bridge (a refusal, a failed login, a failed call
    /// with no cached copy) says what jamf-cli said, else the command to run for it.
    static func fetch(_ source: DeviceSource, id: String, profile: String) async -> LiveFetch {
        let collector = FailLineCollector()
        let bridge = CLIBridge()
        let result = source == .jamfProMobile
            ? await bridge.mobileDeviceDetailWithProvenance(
                profile: profile, deviceID: id, onLine: { collector.capture($0) })
            : await bridge.deviceDetailWithProvenance(
                profile: profile, deviceID: id, onLine: { collector.capture($0) })
        guard let result else {
            let command = cliCommand(source: source, profile: profile, id: id)
            return .failed(failureText(collector.firstFail(), profile: profile, command: command))
        }
        guard let detail = try? DeviceDetail.decode(from: result.data, lookupID: id) else {
            return .failed(
                L("Could not decode jamf-cli response for \(id) on profile `\(profile)`."))
        }
        let staleSince = result.fromCache ? freshnessTimestamp(for: result.cacheURL) : nil
        return .loaded(detail, staleSince: staleSince)
    }

    /// Look up on the server: the text as a Jamf Pro ID, a computer first, then a mobile device;
    /// the first failure is the one shown. `fetch` is `fetch(_:id:profile:)` outside tests.
    static func lookUp(
        using fetch: (DeviceSource) async -> LiveFetch
    ) async -> (DevicePageInput?, String?) {
        var failure: String?
        for source in [DeviceSource.jamfProComputer, .jamfProMobile] {
            switch await fetch(source) {
            case .loaded(let detail, let staleSince):
                return (.lookedUp(detail, source, staleSince: staleSince), nil)
            case .failed(let message):
                failure = failure ?? message
            }
        }
        return (nil, failure)
    }

    func refresh(_ device: FleetDevice) {
        let action = Self.refreshAction(device, demoMode: workspace.demoMode, refusal: refusal)
        guard action == .enabled, !refreshing else { return }
        let profile = workspace.profile
        refreshing = true
        refreshTask = Task {
            let answer = await Self.fetch(device.source, id: device.sourceID, profile: profile)
            refreshing = false
            // Left the page, or switched workspace, while the call ran: drop the answer.
            guard !Task.isCancelled, profile == workspace.profile else { return }
            live = answer
            if case .failed(let message) = answer {
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }
}

/// "Look up <text> on the server", under a search that matched nothing in a Jamf Pro
/// workspace: the text as a Jamf Pro ID (Device Lookup's ID fallback). Disabled in demo mode.
struct ServerLookup: View {
    @Environment(WorkspaceStore.self) var workspace
    let term: String
    let onFound: (DevicePageInput) -> Void

    @State private var refusal: String?
    @State private var looking = false
    @State private var failure: String?
    @State private var running: Task<Void, Never>?

    var body: some View {
        let action = DevicePageView.liveAction(
            source: .jamfProComputer, demoMode: workspace.demoMode, refusal: refusal)
        VStack(alignment: .leading, spacing: 6) {
            let title = looking ? L("Looking up…") : L("Look up “\(term)” on the server")
            PNPButton(title: title, icon: "magnifyingglass", style: .neutral, size: .sm) {
                lookUp()
            }
            .disabled(action != .enabled || looking)
            .help(DevicePageView.help(action))
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(Theme.Colors.warn)
                    .textSelection(.enabled)
                    .announces(failure)
            }
        }
        .task(id: workspace.overviewHealthLoadKey) {
            refusal = await DevicePageView.gate(
                profile: workspace.profile, demoMode: workspace.demoMode)
        }
        // A new search drops the old one's answer, even if the same text comes back.
        .onChange(of: term) {
            running?.cancel()
            running = nil
            looking = false
            failure = nil
        }
        .onDisappear { running?.cancel() }
    }

    private func lookUp() {
        let action = DevicePageView.liveAction(
            source: .jamfProComputer, demoMode: workspace.demoMode, refusal: refusal)
        guard action == .enabled, !looking else { return }
        let profile = workspace.profile
        let asked = term
        looking = true
        failure = nil
        running = Task {
            let (found, message) = await DevicePageView.lookUp { source in
                await DevicePageView.fetch(source, id: asked, profile: profile)
            }
            guard !Task.isCancelled, profile == workspace.profile else { return }
            looking = false
            if let found { onFound(found) } else { failure = message }
        }
    }
}

/// Returns the freshness timestamp for a device-detail cache URL (T-15 fix).
///
/// Prefers the per-cache `.meta` sidecar written by `CLIBridge.writeDeviceDetailFreshnessSidecar`
/// (which holds `generated_at` as an ISO-8601 UTC string) over the filesystem mtime.
/// The sidecar is app-written on every live-data refresh; an attacker who can only run
/// `touch -t` cannot forge it without also crafting valid JSON content.
///
/// Falls back to `contentModificationDate` when the sidecar is absent (caches predating
/// this change) or unparseable (truncated/corrupted write).
///
/// Internal access allows `@testable import` in DeviceDetailProvenanceTests.
internal func freshnessTimestamp(for cacheURL: URL?) -> Date? {
    guard let cacheURL else { return nil }
    let sidecar = cacheURL.appendingPathExtension("meta")
    if let raw = BoundedFile.readLogged(sidecar, limit: BoundedFile.documentLimit),
       let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: String],
       let isoString = obj["generated_at"] {
        if let date = ISO8601Time.parse(isoString) {
            return date
        }
    }
    // Sidecar absent or unparseable — fall back to filesystem mtime.
    let values = try? cacheURL.resourceValues(forKeys: [.contentModificationDateKey])
    return values?.contentModificationDate
}

#if DEBUG
/// A demo device's page: the first device of the demo workspace, loaded the way the list loads it.
/// It starts on a hand-built device because a modifier on an empty view draws nothing, so a
/// page waiting for its device rendered as a blank 1 x 32 image before the load returned.
private struct DevicePagePreviewHost: View {
    let profile: String?
    @State private var workspace = WorkspaceStore(demoMode: true)
    @State private var device: FleetDevice

    init(profile: String?) {
        self.profile = profile
        let school = profile != nil
        _device = State(initialValue: FleetDevice(
            key: "preview", source: school ? .jamfSchool : .jamfProComputer,
            platform: school ? .iPadOS : .macOS, name: "Preview device", serial: "C02PREVIEW1",
            osVersion: school ? "18.2" : "15.2", sourceID: "1", collected: DemoData.referenceDate))
    }

    var body: some View {
        DevicePageView(input: .device(device), onBack: {})
            .environment(workspace)
            .task {
                if let profile { workspace.setProfile(profile) }
                await workspace.loadFleetDevices()
                if let first = workspace.fleetDevices.devices.first { device = first }
            }
    }
}

#Preview("Device page") {
    DevicePagePreviewHost(profile: nil)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Device page: School device") {
    DevicePagePreviewHost(profile: DemoData.schoolWorkspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
