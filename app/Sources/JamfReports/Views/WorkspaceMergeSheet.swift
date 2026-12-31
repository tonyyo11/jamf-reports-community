import SwiftUI

/// Merges a Platform API workspace into the current one (P7, R1): pick the source, see what the
/// plan does, merge. The sheet cannot close while the model checks or runs.
struct WorkspaceMergeSheet: View {
    let candidates: [String]
    /// Runs the interrupted merge as soon as the sheet opens (the card's Resume).
    var resumes = false
    /// Called once the merge finished, so the store and the card reload.
    var onFinished: (String) -> Void
    /// Called when a merge stops part way, so the card shows its Resume banner.
    var onFailed: () -> Void = {}
    @State private var model: WorkspaceMergeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        model: WorkspaceMergeModel, candidates: [String], resumes: Bool = false,
        onFinished: @escaping (String) -> Void, onFailed: @escaping () -> Void = {}
    ) {
        self.onFailed = onFailed
        _model = State(initialValue: model)
        self.candidates = candidates
        self.resumes = resumes
        self.onFinished = onFinished
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Merge another workspace into this one"))
                    .font(Theme.Fonts.serif(22, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .accessibilityAddTraits(.isHeader)
                Text(L("Moves a Platform API workspace's history into \(ConfigSchema.displayText(model.target)) and makes its profile this workspace's Platform API profile."))
                    .font(.callout).foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24))
            Divider().background(Theme.Colors.hairlineStrong)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().background(Theme.Colors.hairlineStrong)
            footer.padding(EdgeInsets(top: 12, leading: 24, bottom: 12, trailing: 24))
        }
        .frame(minWidth: 520, minHeight: 440)
        .background(Theme.Colors.winBG)
        .interactiveDismissDisabled(model.isBusy)
        .task { if resumes { await model.resume() } }
        .onChange(of: model.phase) { _, phase in
            if case .finished(let folder) = phase { onFinished(folder) }
            if case .failed = phase { onFailed() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .choose, .refused:
            // A refused resume offers no new merge: the journal it left would refuse that too.
            if !resumes { chooser }
            if case .refused(let text) = model.phase { banner(text, .danger) }
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Checking that both workspaces reach the same Jamf Pro…")).font(.callout)
            }
        case .ready(let plan):
            readyBody(plan)
        case .running(let done, let total):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text(L("Step \(done) of \(total). Keep this window open."))
                    .font(.callout).foregroundStyle(Theme.Text.secondary)
            }
        case .finished(let folder):
            banner(L("The merge finished."), .info)
            Text(L("The source folder moved to \(Self.full(folder)) and was not deleted."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text(L("Any backups it held stay in that folder."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if model.leftBenchmarks {
                let key = "platform.compliance_benchmarks"
                Text(L("These settings differ, and this workspace's values stay: \(key)"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let older = model.olderBackups { olderBackupsNote(older) }
        case .failed(let text):
            banner(text, .danger)
            Text(L("Nothing is lost. Close this sheet, fix what the message names, and choose Resume on the Environment card. If the file is gone or cannot be fixed, choose Start over, then merge again."))
                .font(.callout).foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Where an older build's backup folders ended up. Each count follows a colon, so no
    /// sentence needs a plural form.
    private func olderBackupsNote(_ older: WorkspaceMergeExecutor.OlderBackups) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("An earlier version of the app started this merge."))
            if older.held > 0 { Text(L("Backup folders already in this workspace: \(older.held)")) }
            if older.left > 0 { Text(L("Backup folders left in the moved folder: \(older.left)")) }
            if older.missing > 0 {
                Text(L("Backup folders in neither this workspace nor the moved folder: \(older.missing)"))
            }
            if older.unchecked > 0 {
                Text(L("Backup folders that could not be checked: \(older.unchecked)"))
            }
            if older.halfCopies > 0 {
                Text(L("Unfinished backup copies from the earlier version, hidden in this workspace's backups folder and not deleted: \(older.halfCopies)"))
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Workspace to merge")).font(.subheadline.weight(.semibold))
            ForEach(candidates, id: \.self) { name in
                HStack {
                    Text(ConfigSchema.displayText(name)).font(.callout)
                    Spacer(minLength: 0)
                    PNPButton(title: L("Choose"), style: .ghost, size: .sm) {
                        Task { await model.choose(source: name) }
                    }
                }
            }
        }
    }

    private func readyBody(_ plan: WorkspaceMergePlan) -> some View {
        let counts = plan.counts()
        return VStack(alignment: .leading, spacing: 10) {
            Text(L("What the merge does")).font(.subheadline.weight(.semibold))
            ForEach(WorkspaceMergePlan.Area.allCases, id: \.self) { area in
                if let line = counts[area] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.title(area)).font(.callout.weight(.semibold))
                        Text(Self.phrases(line).joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !plan.differingConfigKeys.isEmpty {
                Text(L("These settings differ, and this workspace's values stay: \(Localization.joined(plan.differingConfigKeys.map(Self.full)))"))
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.droppedConnections, id: \.product) { connection in
                Text(L("\(connection.product) profile '\(ConfigSchema.displayText(connection.profile))' is not carried over; add it to \(ConfigSchema.displayText(plan.target)) after the merge."))
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.outsideSourceFolder, id: \.self) { folder in
                Text(L("\(Self.full(folder)) is read from, not moved."))
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = model.namesNote {
                Text(note)
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L("The source folder moves to \(Self.full(plan.mergedFolder)) and is never deleted."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            switch model.phase {
            case .ready:
                PNPButton(title: L("Cancel"), style: .ghost) { dismiss() }
                PNPButton(title: L("Merge"), icon: "arrow.triangle.merge", style: .gold) {
                    Task { await model.merge() }
                }
            case .finished(let folder):
                PNPButton(title: L("Reveal in Finder"), icon: "folder", style: .ghost) {
                    _ = SystemActions.reveal(URL(fileURLWithPath: folder, isDirectory: true))
                }
                PNPButton(title: L("Done"), style: .gold) { dismiss() }
            case .checking, .running:
                EmptyView()
            default:
                PNPButton(title: L("Close"), style: .ghost) { dismiss() }
            }
        }
    }

    private func banner(_ text: String, _ tone: InlineBannerTone) -> some View {
        InlineBanner(
            icon: tone == .danger ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
            tone: tone, announcement: text
        ) { Text(text) }
    }

    // MARK: Plan wording

    /// File text without displayText's 60-character cut, which would hide the end of a path.
    private static func full(_ text: String) -> String { ConfigSchema.fullDisplayText(text).text }

    static func title(_ area: WorkspaceMergePlan.Area) -> String {
        switch area {
        case .snapshots: L("Snapshots")
        case .state: L("Collect state")
        case .summaries: L("Daily summaries")
        case .chartHistory: L("Chart history")
        case .sofa: L("macOS update feed")
        case .runHistory: L("Run history")
        case .backups: L("Backups")
        case .reports: L("Reports")
        case .config: L("Settings and schedules")
        }
    }

    /// One phrase per action the area has, in a fixed order.
    static func phrases(_ counts: [String: Int]) -> [String] {
        let order = ["copy", "skipIdentical", "fillSummary", "replaceState",
                     "archiveSource", "archiveTarget"]
        return order.compactMap { name in
            guard let n = counts[name], n > 0 else { return nil }
            switch name {
            case "copy": return L("\(n) to copy")
            case "skipIdentical": return L("\(n) already the same")
            case "fillSummary":
                return n == 1 ? L("\(n) summary filled in") : L("\(n) summaries filled in")
            case "replaceState": return L("\(n) replaced by the newer record")
            case "archiveSource":
                return n == 1 ? L("\(n) differing file kept in the archive")
                    : L("\(n) differing files kept in the archive")
            default:
                return n == 1 ? L("\(n) file of this workspace moved to the archive")
                    : L("\(n) files of this workspace moved to the archive")
            }
        }
    }
}

#if DEBUG
@MainActor private func previewModel(
    _ phase: WorkspaceMergeModel.Phase, older: WorkspaceMergeExecutor.OlderBackups? = nil,
    leftBenchmarks: Bool = false, names: (source: Bool, target: Bool) = (false, false)
) -> WorkspaceMergeModel {
    let model = WorkspaceMergeModel(target: "Acme", deps: .init(
        hostVerdict: { _, _ in .same },
        makePlan: { _, _ in throw CancellationError() },
        run: { _, _ in }, pending: { _ in nil }))
    model.phase = phase
    model.olderBackups = older
    model.leftBenchmarks = leftBenchmarks
    model.namesNote = WorkspaceMergeModel.namesNote(
        source: "Acme-Platform", sourceKeeps: names.source, targetKeeps: names.target)
    return model
}

private let previewPlan = WorkspaceMergePlan(
    source: "Acme-Platform", target: "Acme", stamp: "20261105-120000",
    mergedFolder: "/Users/example/Jamf-Reports/_merged/Acme-Platform-20261105-120000",
    steps: [
        .init(area: .snapshots, action: .copy, source: "a", target: "b", archive: nil),
        .init(area: .snapshots, action: .copy, source: "a", target: "b", archive: nil),
        .init(area: .snapshots, action: .skipIdentical, source: "a", target: "b", archive: nil),
        .init(area: .summaries, action: .fillSummary(sourceArchive: "x"), source: "a",
              target: "b", archive: nil),
        .init(area: .runHistory, action: .copy, source: "a", target: "b", archive: nil),
        .init(area: .config, action: .archiveSource, source: "a", target: "b", archive: "c"),
    ],
    differingConfigKeys: ["output", "thresholds"],
    outsideSourceFolder: ["/Volumes/Share/jamf-cli-data"])

#Preview("Merge sheet, ready") {
    WorkspaceMergeSheet(
        model: previewModel(.ready(previewPlan)), candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 560)
        .preferredColorScheme(.dark)
}

#Preview("Merge sheet, ready, only the source keeps names") {
    WorkspaceMergeSheet(
        model: previewModel(.ready(previewPlan), names: (true, false)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 620)
        .preferredColorScheme(.dark)
}

#Preview("Merge sheet, ready, only this workspace keeps names") {
    WorkspaceMergeSheet(
        model: previewModel(.ready(previewPlan), names: (false, true)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 620)
        .preferredColorScheme(.dark)
}

#Preview("Merge sheet, finished") {
    WorkspaceMergeSheet(
        model: previewModel(.finished(mergedFolder: previewPlan.mergedFolder)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 440)
        .preferredColorScheme(.dark)
}

#Preview("Merge sheet, finished without the benchmarks") {
    WorkspaceMergeSheet(
        model: previewModel(
            .finished(mergedFolder: previewPlan.mergedFolder), leftBenchmarks: true),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 440)
        .preferredColorScheme(.dark)
}

/// A merge an older build planned: some backup folders are in this workspace, some stayed, one
/// is gone, two could not be checked, and a crash left hidden half-copies.
#Preview("Merge sheet, finished after an older build's merge") {
    WorkspaceMergeSheet(
        model: previewModel(
            .finished(mergedFolder: previewPlan.mergedFolder),
            older: .init(held: 2, left: 3, missing: 1, halfCopies: 1, unchecked: 2)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 580)
        .preferredColorScheme(.dark)
}

/// The sample text is what a run prints: the executor's own wording for a file that gained a
/// second hard link, named by its path from the workspaces folder.
#Preview("Merge sheet, failed") {
    let file = ProfileService.workspacesRoot().appendingPathComponent(
        "Acme-Platform/jamf-cli-data/computers/c_2026-01-01_000000.json")
    let reason = WorkspaceMergeExecutor.reason(
        of: BoundedFile.Failure.unreadable(EMLINK), reading: file)
    WorkspaceMergeSheet(
        model: previewModel(.failed(
            WorkspaceMergeExecutor.RunError.step(index: 2, reason: reason).localizedDescription)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 440)
        .preferredColorScheme(.dark)
}

#Preview("Merge sheet, refused") {
    WorkspaceMergeSheet(
        model: previewModel(.refused(
            "Acme-Platform reaches other.example.com, not this workspace's Jamf Pro (acme.example.com). Nothing was changed.")),
        candidates: ["Acme-Platform", "Beta-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 440)
        .preferredColorScheme(.dark)
}

/// What a merge into a workspaces folder reached through a link that sits in or leads to shared
/// storage shows: the folder
/// advice of the config save's sentence with the merge's own ending, which is long, inside the
/// refused banner.
#Preview("Merge sheet, refused on a linked folder") {
    let link = URL(fileURLWithPath: "/Library/CloudStorage/OneDrive-Example/Jamf-Reports")
    let target = URL(fileURLWithPath: "/Library/CloudStorage/OneDrive-Example/Team/Jamf-Reports")
    let reason = ConfigService.ConfigError.linkedWorkspacesFolder(link: link, target: target)
        .mergeDescription(stepsDone: false) ?? ""
    WorkspaceMergeSheet(
        model: previewModel(.refused(
            WorkspaceMergeExecutor.RunError.notStarted(reason: reason).localizedDescription)),
        candidates: ["Acme-Platform"], onFinished: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 520)
        .preferredColorScheme(.dark)
}
#endif
