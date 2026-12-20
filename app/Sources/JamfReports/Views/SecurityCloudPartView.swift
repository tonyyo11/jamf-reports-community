import SwiftUI

/// The Jamf Security Cloud part: the risk list as Jamf writes it, how much of it matches a
/// device, and the last two risk levels as the risk card's footer with a link to Trends. It
/// reads the device store's risk list and match, which `PartHostView` loads; what it draws is
/// `SecurityCloudPartModel`.
struct SecurityCloudPartView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    /// What the plan and the pin say about the source, for `dataSource`.
    @State private var gate: SecurityCloudPartModel.Gate?
    /// The `dataSource` `gate` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    /// The part for `modelKey`, built off the main actor: `make` walks every risk row and every
    /// device, which a render must not.
    @State private var model: SecurityCloudPartModel?
    @State private var reloads = 0
    #if DEBUG
    /// A finished part drawn as it is, for a preview of a state the demo cannot reach.
    private let previewModel: SecurityCloudPartModel?

    init(previewModel: SecurityCloudPartModel? = nil) { self.previewModel = previewModel }
    #endif

    /// The part to draw: nil while the gate or the model is still loading.
    private var shown: SecurityCloudPartModel? {
        #if DEBUG
        if let previewModel { return previewModel }
        #endif
        return loadedSource == dataSource ? model : nil
    }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Security"), title: L("Jamf Security Cloud"),
                subtitle: shown?.coversLine,
                // The demo dataset is fixed; an age measured from today would grow.
                lastModified: workspace.demoMode ? nil : collected)
            if let shown {
                content(shown)
            } else {
                ScreenLoadingCard(what: L("Jamf Security Cloud data"))
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await loadGate() }
        .task(id: modelKey) { await loadModel() }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(_ model: SecurityCloudPartModel) -> some View {
        switch model.state {
        case .data:
            dataCards(model)
        case .loading:
            ScreenLoadingCard(what: L("Jamf Security Cloud data"))
        case .unreadable:
            Card(padding: 24) {
                ErrorStateView(
                    title: L("Couldn't read Jamf Security Cloud data"),
                    message: SecurityCloudPartModel.stateText(model.state),
                    retry: { reloads += 1 })
            }
        case .neverCollected:
            stateCard(model.state, action: workspace.collectEmptyAction(tiers: [.refresh]))
        case .heldUntilConfirm, .skipped, .empty:
            stateCard(model.state)
        }
    }

    private func stateCard(
        _ state: SecurityCloudPartModel.State, action: EmptyStateAction? = nil
    ) -> some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "cloud", title: L("Jamf Security Cloud"),
                message: SecurityCloudPartModel.stateText(state), primaryAction: action)
        }
    }

    @ViewBuilder
    private func dataCards(_ model: SecurityCloudPartModel) -> some View {
        riskCard(model)
        let lines = SecurityCloudPartModel.matchLines(model.match)
        if !lines.isEmpty { matchCard(lines) }
        ScopeFootnote(note: model.scopeNote)
        otherFieldsCard(model.otherFields)
    }

    // MARK: - Risk category

    private func riskCard(_ model: SecurityCloudPartModel) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Risk category"))
                ForEach(model.categories, id: \.key) { category in
                    categoryRow(category, total: model.totalRows)
                }
                if model.noCategory > 0 {
                    Text(SecurityCloudPartModel.noCategoryText(model.noCategory))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                if let overTime = model.overTime { overTimeLine(overTime) }
            }
        }
    }

    private func categoryRow(
        _ category: SecurityCloudPartModel.Category, total: Int
    ) -> some View {
        HStack(spacing: 8) {
            if let tone = Self.tone(of: category.key) { StatusMark(tone: tone) }
            Text(verbatim: category.label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            Spacer()
            Text(SecurityCloudPartModel.rowsText(category.rows, of: total))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.Colors.fg)
            matched(category)
        }
        .accessibilityElement(children: .contain)
    }

    /// The matched-device figure: a link while it opens Devices, plain text without one, and
    /// nothing where no device can carry a record.
    @ViewBuilder
    private func matched(_ category: SecurityCloudPartModel.Category) -> some View {
        if let count = category.matchedDevices {
            if let query = category.query {
                Button { query.open() } label: {
                    HStack(spacing: 4) {
                        Text(SecurityCloudPartModel.devicesText(count))
                        Image(systemName: "chevron.right").font(.caption2)
                            .accessibilityHidden(true)
                    }
                    .font(.footnote.monospacedDigit())
                }
                .buttonStyle(.plain)
                .help(L("Open Devices filtered to these devices."))
                .accessibilityHint(L("Opens Devices filtered to these devices."))
            } else {
                Text(SecurityCloudPartModel.devicesText(count))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    /// High and Medium carry a status mark beside their word; no other category does.
    nonisolated static func tone(of key: String) -> Pill.Tone? {
        switch key {
        case "high": .danger
        case "medium": .warn
        default: nil
        }
    }

    // MARK: - Match, over time, other fields

    private func matchCard(_ lines: [String]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: L("Security Cloud match"))
                ForEach(Array(lines.enumerated()), id: \.offset) { position, line in
                    Text(line)
                        .font(position == 0 ? .footnote : .caption)
                        .foregroundStyle(position == 0
                            ? Theme.Colors.fg : Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private func overTimeLine(_ line: SecurityCloudPartModel.OverTime) -> some View {
        HStack {
            Text(SecurityCloudPartModel.overTimeText(line))
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
            Spacer()
            Button {
                NotificationCenter.default.post(
                    name: .navigateToTab, object: nil, userInfo: ["tab": line.opens.rawValue])
            } label: {
                Text(L("Open Trends")).font(.footnote)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.Colors.goldBright)
            .accessibilityHint(L("Opens Trends."))
        }
    }

    private func otherFieldsCard(_ rows: [SecurityCloudPartModel.FieldRow]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: L("Other fields as Jamf reports them"))
                ForEach(rows, id: \.id) { row in
                    HStack {
                        Text(verbatim: "\(row.field) · \(row.value)")
                            .font(.footnote.monospaced())
                            .foregroundStyle(Theme.Colors.fg)
                        Spacer()
                        Text(verbatim: "\(row.rows)")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Theme.Colors.fg)
                    }
                }
                Text(L("Counts Security Cloud rows, some of which match no device."))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    // MARK: - Data

    private var collected: Date? { workspace.fleetDevices.layerDates[.securityCloud] }

    /// Changes when the workspace does, when the store lands different devices or when the
    /// gate answers, so a rebuild follows each input the model is made from.
    private var modelKey: String {
        let store = workspace.fleetDevices
        return "\(dataSource)|\(loadedSource ?? "")|\(store.revision)|\(store.state == .loaded)"
            + "|\(gate?.confirmed ?? true)|\(gate?.skipReason ?? "")"
            + "|\(workspace.environmentProducts.has(.jamfPro))|\(workspace.opensDeviceList)"
    }

    /// Builds the part off the main actor. A refresh keeps the last part on screen until the
    /// new one lands; a profile or demo-mode change clears it first.
    private func loadModel() async {
        guard loadedSource == dataSource else { model = nil; return }
        let store = workspace.fleetDevices
        let inputs = (
            read: store.securityCloudRead, correlation: store.securityCloudCorrelation,
            profile: workspace.profile, demoMode: workspace.demoMode,
            devices: store.devices, withheld: store.layerWithheld[.securityCloud],
            skip: gate?.skipReason, confirmed: gate?.confirmed ?? true, collected: collected,
            // Only a Jamf Pro inventory matches: a School inventory exists and cannot.
            matchable: workspace.environmentProducts.has(.jamfPro),
            opens: workspace.opensDeviceList, scope: store.fleetScope,
            mobileUnreadable: store.unreadable[.jamfProMobile] != nil)
        let key = modelKey
        guard let made = await ScreenLoad.paint(
            stillCurrent: { key == modelKey },
            read: {
                // With the switch on, the match the summary records, over the kept devices.
                let scoped = SecurityCloudPartModel.correlationUnderScope(
                    read: inputs.read, profile: inputs.profile, demoMode: inputs.demoMode,
                    scope: inputs.scope)
                return SecurityCloudPartModel.make(
                    read: inputs.read, correlation: scoped ?? inputs.correlation,
                    devices: inputs.devices, withheldHours: inputs.withheld,
                    skipReason: inputs.skip, confirmed: inputs.confirmed,
                    collected: inputs.collected, matchable: inputs.matchable,
                    opensDeviceList: inputs.opens, scope: inputs.scope,
                    matchIsScoped: scoped != nil, mobileUnreadable: inputs.mobileUnreadable)
            }
        ) else { return }
        model = made
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    private func loadGate() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; gate = nil }
        let (profile, demo) = (workspace.profile, workspace.demoMode)
        let version = workspace.jamfCLIVersion
        let skipExpensive = UserDefaults.standard.bool(forKey: "skipExpensiveCollections")
        guard let read = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: {
                SecurityCloudPartModel.gate(demoMode: demo) {
                    Self.readGate(profile: profile, version: version, skipExpensive: skipExpensive)
                }
            }
        ) else { return }
        gate = read
        loadedSource = source
    }

    /// The plan Data Sources shows says whether the `security-risk` source runs; the pin says
    /// whether this Mac may collect with the profile the config names.
    nonisolated static func readGate(
        profile: String, version: String?, skipExpensive: Bool
    ) -> SecurityCloudPartModel.Gate {
        let (config, unreadable) = ConfigLoader.read(profile: profile)
        if unreadable {
            return .init(
                confirmed: true, skipReason: CollectSourcesPlanAssembly.unreadableConfigText)
        }
        let assembled = CollectSourcesPlanAssembly.build(
            profile: profile, config: config, installedVersion: version,
            skipExpensive: skipExpensive,
            authResolver: { ProfileAuthMethod.resolve(profile: $0) },
            advisoryCauses: { StateFileStore.advisoryCauses(profile: $0) },
            fleetState: { FleetState.load(dataDir: try? WorkspacePaths.dataDir(for: profile)) })
        let confirmed = assembled.environment.securityCloud.map {
            SharedConfigPin.securityCloudAllowed(profile: profile, name: $0)
        } ?? true
        return .init(
            confirmed: confirmed,
            skipReason: assembled.plan.sources
                .first { $0.kind == ReportEngine.securityRiskKind }?.skipReason)
    }
}

extension SecurityCloudPartModel.FieldRow: Identifiable {
    var id: String { "\(field)|\(value)" }
}

#if DEBUG
/// The demo part, dark, at the minimum page width.
@MainActor
func securityCloudPartPreview(
    unmanagedLeftOut: Bool = false, model: SecurityCloudPartModel? = nil
) -> some View {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = unmanagedLeftOut
    return Group {
        if let model {
            SecurityCloudPartView(previewModel: model)
        } else {
            PartHostView(selection: .constant(.securityCloud))
        }
    }
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 1000)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Jamf Security Cloud") { securityCloudPartPreview() }
#Preview("Jamf Security Cloud: unmanaged left out") {
    securityCloudPartPreview(unmanagedLeftOut: true)
}
#Preview("Jamf Security Cloud: mobile list unreadable") {
    securityCloudPartPreview(model: SecurityCloudPartModel.make(
        read: .rows(DemoData.securityRiskRows), correlation: nil, devices: [],
        withheldHours: nil, skipReason: nil, confirmed: true, collected: DemoData.referenceDate,
        matchable: true, opensDeviceList: true, mobileUnreadable: true))
}
#endif
