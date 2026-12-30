import SwiftUI

/// The Health Audit's "Mobile Devices" findings (mobile spec 5), computed from the newest
/// `mobile-devices-list` snapshot through `MobileFinding`, the rules `MobileSummary` counts
/// with, so each count equals the Mobile Devices filter it opens. A finding no device reports
/// the field for is left out (never "0 affected"), and the list is empty when the snapshot has
/// no mobile devices. OK when no device shows the condition. `previous` is the newest daily
/// summary before the snapshot's day that carries mobile figures; its count gives the change.
/// `snapshot` is the devices the scope counts (`Snapshot.scoped(by:)`). The Audit lists what is
/// wrong with the fleet, the left-out devices included, and the kept devices hold no unmanaged
/// one (a zero would read as an improvement), so under a scope the "Not managed" finding counts
/// over `whole`, the snapshot before the scope; it has no change figure, since the earlier day
/// counted kept devices. With every mobile device left out that finding is the whole list.
/// Internal for tests.
func mobileDevicesFindings(
    _ snapshot: MobileFleetService.Snapshot, context: MobileFinding.Context,
    previous: (date: String, mobile: MobileSummary)? = nil,
    deviceCap: Int = mobileFindingDeviceCap, scope: FleetScope = .whole,
    whole: MobileFleetService.Snapshot? = nil
) -> [AuditFinding] {
    let leftOutSource = scope.excludesUnmanaged ? whole : nil
    guard snapshot.totalDevices > 0 || (leftOutSource?.totalDevices ?? 0) > 0 else { return [] }
    let members = snapshot.totalDevices > 0 ? snapshot.findingMembers(context) : [:]
    let leftOutMembers = leftOutSource?.findingMembers(context)
    return MobileFinding.allCases.compactMap { finding -> AuditFinding? in
        let countsLeftOut = scope.excludesUnmanaged && finding == .unmanaged
        guard let source = countsLeftOut ? leftOutSource : snapshot,
              let positions = (countsLeftOut ? leftOutMembers : members)?[finding]
        else { return nil }
        let count = positions.count
        let names = deviceNames(source, at: positions)
        let shown = Array(names.prefix(deviceCap))
        let more = names.count - shown.count
        return AuditFinding(
            name: finding.name(staleDays: context.staleDays),
            affected: count,
            category: MobileFinding.category,
            recommendation: finding.recommendation(staleDays: context.staleDays),
            severity: count == 0 ? "OK" : finding.severity,
            devices: shown,
            moreDevices: more,
            deviceNoun: L("Devices"),
            mobileFilter: finding.rawValue,
            change: countsLeftOut ? nil : previous.flatMap { earlier in
                finding.count(in: earlier.mobile).map {
                    MobileFinding.changeText(current: count, previous: $0, since: IssuesBlockText.day(earlier.date))
                }
            })
    }
}

/// "Name (serial)" of the devices at `positions` in `richDevices`, sorted by name.
private func deviceNames(_ snapshot: MobileFleetService.Snapshot, at positions: [Int]) -> [String] {
    guard !positions.isEmpty else { return [] }
    let listRows = snapshot.lightDevicesByID
    let names: [String] = positions.map { snapshot.richDevices[$0] }.map { device in
        let serial = MobileFleetService.serialNumber(
            of: device, listRow: device.mobileDeviceId.flatMap { listRows[$0] })
        return "\(device.general?.displayName ?? L("Untitled Device")) (\(serial ?? L("no serial")))"
    }
    return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// Devices a finding's popover lists before it says how many more the Mobile Devices list holds.
let mobileFindingDeviceCap = 200

extension MobileFinding {
    /// The newest summary dated before `day` (yyyy-MM-dd) that carries mobile figures counted
    /// over the same devices (`basis`, a `DailySummary.scopeBasis` value for the mobile reach),
    /// from summaries in date order.
    static func previous(
        in summaries: [DailySummary], before day: String, basis: String = ""
    ) -> (date: String, mobile: MobileSummary)? {
        let reach = TrendSeries.Metric.mobileManaged.scopeReach
        return summaries.last { $0.date < day && $0.mobile != nil && $0.scopeBasis(reach) == basis }
            .flatMap { summary in summary.mobile.map { (summary.date, $0) } }
    }
}

/// The findings for `profile`, read off the main actor.
///
/// `listUnreadable` is a mobile device file on disk that no device could be read from, which the
/// card says in place of the findings it cannot make. A refused data folder is not one: the
/// screen's own warning names it, and collecting again would refuse the same folder.
func mobileDevicesFindings(
    profile: String, staleDays: Int, now: Date, scope: FleetScope = .whole
) -> (findings: [AuditFinding], scopeNote: FleetScopeNote?, listUnreadable: Bool) {
    let loaded = MobileFleetService.load(profile: profile)
    let (snapshot, leftOut) = loaded.scoped(by: scope)
    let note = FleetScopeNote.mobileList(
        leftOut: leftOut, unknown: loaded.unknownManagedState(by: scope), scope: scope)
    guard snapshot.totalDevices > 0 || (scope.excludesUnmanaged && loaded.totalDevices > 0)
    else {
        return ([], note, loaded.inventoryUnreadable
            && (try? WorkspacePaths.dataDir(for: profile)) != nil)
    }
    // The change is read against a day counted over the same devices: the summaries' mobile
    // basis is "" for the whole fleet, the marker's key for kept devices, and "uncounted" when
    // the scope could not be applied.
    let basis = !scope.excludesUnmanaged ? ""
        : (leftOut != nil ? RecordedFleetScope.unmanagedOut : DailySummary.uncountedScope)
    // Devices with no date have no earlier day to compare against: today is not one.
    let previous = snapshot.devicesDate.flatMap {
        MobileFinding.previous(
            in: TrendStore.readSummaries(profile: profile),
            before: SummaryJSONParser.dateFormatter.string(from: $0), basis: basis)
    }
    return (mobileDevicesFindings(
        // Ages at the devices' file date, as the Devices list judges them.
        snapshot, context: snapshot.findingContext(
            staleDays: staleDays, now: JudgingDate.file(loaded.inventoryDate, run: now).day),
        previous: previous, scope: scope, whole: loaded), note, false)
}

/// The "Mobile Devices" card on the Audit screen: one row per finding with its device count
/// (a button that opens Mobile Devices filtered to those devices), the change since the
/// previous summary, and a popover with the recommendation and the devices. Draws nothing
/// without findings.
struct MobileDevicesSection: View {
    /// The card's scroll id, and the `.navigateToTab` value of `userInfoKey` that asks the
    /// Audit screen to scroll to it.
    static let anchorID = "mobileDevices"
    static let userInfoKey = "auditSection"

    let findings: [AuditFinding]
    /// What the fleet scope left out of these findings; nil with the switch off.
    var scopeNote: FleetScopeNote?
    /// The mobile device list could not be read: the card says so when it has no findings.
    var listUnreadable = false

    static var unreadableText: String {
        L("""
            The mobile device list could not be read, so no findings are shown. \
            Collect again to replace it.
            """)
    }

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(WorkspaceStore.self) private var workspace
    @State private var selected: AuditFinding?

    var body: some View {
        if findings.isEmpty, listUnreadable {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: L("Mobile Devices"))
                    Text(Self.unreadableText)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.secondary)
                }
            }
        } else if !findings.isEmpty {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionHeader(title: L("Mobile Devices"))
                        ScopeFootnote(note: scopeNote)
                    }
                    .padding(16)
                    Divider().background(Theme.Colors.hairline)
                    ForEach(findings) { finding in row(finding) }
                }
            }
        }
    }

    private func row(_ finding: AuditFinding) -> some View {
        HStack(spacing: 10) {
            Pill(text: ManagementDetail.severityValue(finding.severity), tone: finding.pillTone)
                .frame(width: PageTableMetrics.pillColumn(
                    ManagementDetail.findingSeverityLabels, floor: 86, glyph: differentiate),
                       alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                if let change = finding.change {
                    Text(change)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            Spacer()
            countView(finding)
            Button { selected = finding } label: { Image(systemName: "info.circle") }
                .buttonStyle(.plain)
                .accessibilityLabel("Details for \(finding.name)")
                .help("Recommendation and the devices behind this finding.")
                .popover(isPresented: Binding(
                    get: { selected?.id == finding.id },
                    set: { if !$0 { selected = nil } }
                )) {
                    FindingDetailPopover(finding: finding, tone: finding.pillTone)
                }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// The devices behind a mobile finding's count; nil for none or with no device list.
    static func countQuery(
        _ finding: AuditFinding, isSchool: Bool, opensDeviceList: Bool
    ) -> DeviceQuery? {
        guard finding.affected > 0, opensDeviceList,
              let mobile = finding.mobileFilter.flatMap(MobileFinding.init(rawValue:))
        else { return nil }
        return mobile.query(shown: finding.affected, isSchool: isSchool)
    }

    @ViewBuilder
    private func countView(_ finding: AuditFinding) -> some View {
        if let query = Self.countQuery(
            finding, isSchool: workspace.isSchoolWorkspace,
            opensDeviceList: workspace.opensDeviceList) {
            Button {
                query.open()
            } label: {
                Text(finding.affectedDisplay).font(.footnote.monospacedDigit()).underline()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "\(finding.affectedDisplay) devices: \(finding.name). Open Devices.")
            .help("Open Devices filtered to these devices.")
        } else {
            Text(finding.affectedDisplay).font(.footnote.monospacedDigit())
        }
    }
}

#if DEBUG
#Preview("Mobile Devices: unmanaged left out") {
    pagePreview(
        MobileDevicesSection(
            findings: DemoData.mobileAuditFindings(scope: FleetScope(excludesUnmanaged: true)),
            scopeNote: FleetScopeNote.mobileList(
                leftOut: 2, unknown: 0, scope: FleetScope(excludesUnmanaged: true)))
            .padding())
}

#Preview("Mobile Devices: switch off") {
    pagePreview(
        MobileDevicesSection(findings: DemoData.mobileAuditFindings(scope: .whole)).padding())
}

#Preview("Mobile Devices: list could not be read") {
    pagePreview(MobileDevicesSection(findings: [], listUnreadable: true).padding())
}
#endif
