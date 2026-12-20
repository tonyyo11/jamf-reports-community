import SwiftUI

/// The row above the Security parts: how many Macs (and mobile devices) have each security layer,
/// with the match behind each layer, the dates and the caption on when a device lost a layer.
/// It words nothing itself (`SecurityCoverageText`), draws the figures `SecurityCoverage`
/// computed, and links each count to the Devices list it counts. A nil `coverage` is the store
/// still loading.
struct SecurityCoverageRow: View {
    let coverage: SecurityCoverage.Result?
    /// The Jamf School line under the row, when the workspace has one.
    let notice: SecurityCoverage.Notice?

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.percentFormat) private var format

    var body: some View {
        if let coverage {
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeader(title: L("Security coverage"))
                    if let macs = coverage.macs { lineView(macs) }
                    if let mobile = coverage.mobile { lineView(mobile) }
                    footer(coverage)
                }
            }
        } else {
            ScreenLoadingCard(what: L("security coverage"))
        }
    }

    // MARK: - A line

    private func lineView(_ line: SecurityCoverage.Line) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SecurityCoverageText.leadText(line))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
            figureRow(SecurityCoverageText.lineTitle(line.kind), line.devices)
            figureRow(
                line.leftOut == nil
                    ? SecurityCoverageText.managedLabel : SecurityCoverageText.leftOutLabel,
                line.leftOut?.figure ?? line.managed,
                note: line.managedNotReported > 0
                    ? SecurityCoverageText.notReportedText(line.managedNotReported) : nil,
                leftOut: line.leftOut)
            if let leftOut = line.leftOut,
               let text = SecurityCoverageText.leftOutCaption(
                leftOut, linked: workspace.opensDeviceList) {
                caption(text)
            }
            // A line the scope left no kept device has nothing to count layers over.
            if line.devices.count > 0 {
                ForEach(line.layers, id: \.layer) { layer in layerRow(layer) }
                figureRow(SecurityCoverageText.everyLayerLabel, line.everyLayer)
                figureRow(SecurityCoverageText.missingLabel, line.missing)
                figureRow(
                    SecurityCoverageText.noIdentifierLabel, line.noIdentifierOrAmbiguous,
                    help: SecurityCoverageText.noIdentifierHelp)
            }
        }
    }

    @ViewBuilder
    private func layerRow(_ layer: SecurityCoverage.LayerFigure) -> some View {
        let name = DeviceListText.listedInName(layer.layer)
        switch layer.result {
        case .figure(let figure):
            figureRow(name, figure)
        case .notCollected, .withheld:
            textRow(name, SecurityCoverageText.unavailableText(layer.result) ?? "—")
        }
    }

    /// A figure's row: a link while it opens Devices, plain text without one. A missing figure
    /// reads as a dash.
    @ViewBuilder
    private func figureRow(
        _ title: String, _ figure: SecurityCoverage.Figure?, note: String? = nil,
        help: String? = nil, leftOut: SecurityCoverage.LeftOut? = nil
    ) -> some View {
        if let figure {
            if workspace.opensDeviceList,
               SecurityCoverageText.rowOpensDevices(figure, leftOut: leftOut) {
                Button { figure.query.open() } label: {
                    rowContent(title, SecurityCoverageText.valueText(figure, format: format),
                               note: note, linked: true)
                }
                .buttonStyle(.plain)
                .help(help ?? L("Open Devices filtered to these devices."))
                .accessibilityHint(L("Opens Devices filtered to these devices."))
            } else {
                rowContent(title, SecurityCoverageText.valueText(figure, format: format),
                           note: note, linked: false)
                    .help(help ?? "")
            }
        } else {
            textRow(title, "—")
        }
    }

    private func textRow(_ title: String, _ value: String) -> some View {
        rowContent(title, value, note: nil, linked: false)
    }

    private func rowContent(
        _ title: String, _ value: String, note: String?, linked: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            Spacer()
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.Colors.fg)
                .multilineTextAlignment(.trailing)
            if linked {
                Image(systemName: "chevron.right")
                    .font(.caption2).foregroundStyle(Theme.Text.tertiary(contrast))
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Beside the counts

    @ViewBuilder
    private func footer(_ coverage: SecurityCoverage.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SecurityCoverageText.matchLines(coverage), id: \.self) { caption($0) }
            ForEach(SecurityCoverageText.lowMatchLines(coverage), id: \.self) { warning($0) }
            if let dates = SecurityCoverageText.datesLine(coverage) { caption(dates) }
            if coverage.differentDays { warning(SecurityCoverageText.differentDaysLine) }
            if let since = coverage.sinceWhen {
                caption(SecurityCoverageText.sinceWhenLine(since))
            }
            if let notice { caption(notice.text) }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.Text.tertiary(contrast))
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            StatusMark(tone: .warn, word: StatusMark.word(for: .warn))
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.Colors.fg)
        }
    }
}

#if DEBUG
/// The demo Security page with its coverage row, dark, at the minimum page width.
@MainActor
func securityCoveragePreview() -> some View {
    PartHostView(selection: .constant(.securityPosture))
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 1200)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The row when the scope left every Mac and mobile device out: a sentence, a zero and the
/// left-out counts, at the page's own side padding.
@MainActor
func securityCoverageAllLeftOutPreview() -> some View {
    func device(_ key: String, _ platform: DevicePlatform) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: key, sourceID: key, collected: Date())
        device.readings[.managed] = FleetDevice.onOff(false)
        device.layers[.securityCloud] = .record
        return device
    }
    let coverage = SecurityCoverage.compute(
        devices: [device("m1", .macOS), device("m2", .macOS), device("i1", .iOS)],
        counted: [.securityCloud], inventory: .jamfPro, protect: nil, securityCloud: nil,
        withheld: [:], dates: .init(), layerHistory: [], scope: FleetScope(excludesUnmanaged: true))
    return SecurityCoverageRow(coverage: coverage, notice: nil)
        .environment(WorkspaceStore(demoMode: true))
        .padding(.horizontal, Theme.Metrics.pagePadH)
        .padding(.vertical)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The row when the keys leave a Mac out under a blank flag and keep another under one that says
/// unmanaged, so the left-out figure and the list it opens differ and the caption shows.
@MainActor
func securityCoverageLeftOutCaptionPreview(blankFlagMacs: Int = 2) -> some View {
    func mac(_ key: String, flag: Bool?, kept: Bool) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: .jamfProComputer, platform: .macOS, name: key, sourceID: key,
            collected: Date())
        device.readings[.managed] = FleetDevice.onOff(flag)
        device.scopeKept = kept
        device.layers[.securityCloud] = .record
        return device
    }
    let coverage = SecurityCoverage.compute(
        devices: [
            mac("m1", flag: true, kept: true), mac("m2", flag: false, kept: true),
            mac("m3", flag: nil, kept: false), mac("m4", flag: nil, kept: false),
        ].prefix(2 + blankFlagMacs).map { $0 },
        counted: [.securityCloud], inventory: .jamfPro, protect: nil, securityCloud: nil,
        withheld: [:], dates: .init(), layerHistory: [], scope: FleetScope(excludesUnmanaged: true))
    return SecurityCoverageRow(coverage: coverage, notice: nil)
        .environment(WorkspaceStore(demoMode: true))
        .padding(.horizontal, Theme.Metrics.pagePadH)
        .padding(.vertical)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Security coverage, every device left out") { securityCoverageAllLeftOutPreview() }
#Preview("Security coverage, left-out figure and list differ") {
    securityCoverageLeftOutCaptionPreview()
}
#Preview("Security coverage, equal counts of different devices") {
    securityCoverageLeftOutCaptionPreview(blankFlagMacs: 1)
}
#Preview("Security coverage, none left out, one kept Mac flagged unmanaged") {
    securityCoverageLeftOutCaptionPreview(blankFlagMacs: 0)
}
#Preview("Security coverage") { securityCoveragePreview() }
#endif
