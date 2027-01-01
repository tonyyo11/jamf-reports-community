import Foundation

/// The account-name rows' text about merged workspace folders (`SavedCopyFolders`).
extension ConfigDoctorService {

    /// One `.suggest` row while the newest Lost Mode check left mobile snapshots unchecked.
    static func lostModeUncheckedRows(dataDir: URL?) -> [DoctorRow] {
        guard let left = dataDir.flatMap({ ReportEngine.lostModeUnchecked(dataDir: $0) })
        else { return [] }
        return lostModeUncheckedRows(cloud: left.cloud, other: left.other)
    }

    static func lostModeUncheckedRows(cloud: Int, other: Int) -> [DoctorRow] {
        var sentences: [String] = []
        if cloud > 0 {
            sentences.append(cloud == 1
                ? L("""
                    As of the last collect, 1 snapshot stored only in the cloud is not checked \
                    yet. It is checked once it is on the Mac that collects.
                    """)
                : L("""
                    As of the last collect, \(cloud) snapshots stored only in the cloud are not \
                    checked yet. They are checked once they are on the Mac that collects.
                    """))
        }
        if other > 0 {
            sentences.append(other == 1
                ? L("""
                    As of the last collect, 1 snapshot was not reached or could not be used. The \
                    app tries it again after the next collect, and it stays counted until it can \
                    be checked.
                    """)
                : L("""
                    As of the last collect, \(other) snapshots were not reached or could not be \
                    used. The app tries them again after the next collect, and each stays counted \
                    until it can be checked.
                    """))
        }
        guard !sentences.isEmpty else { return [] }
        return [DoctorRow(
            id: "snapshots.lost_mode_unchecked", severity: .suggest,
            title: L("Mobile device snapshots not yet checked for Lost Mode text"),
            detail: sentences.joined(separator: " "), hint: nil)]
    }
    /// The `.warn` row: what `detail` says is left, then why merged folders wait; none when
    /// there is neither. `runs` when another pass can change what `detail` names.
    static func accountNameWarning(
        profile: String, detail: String?, pass: AccountNamePass, runs: Bool
    ) -> [DoctorRow] {
        // Once every folder is checked, another Mac's run holds nothing back.
        let checked = pass.record?.complete == true && pass.merged.waits.allSatisfy {
            if case .peer = $0 { true } else { false }
        }
        let wait = checked ? nil : mergedWaitText(pass.merged.waits)
        let text = [detail, wait?.detail].compactMap { $0 }.joined(separator: " ")
        guard !text.isEmpty else { return [] }
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        return [DoctorRow(
            id: "snapshots.account_names", severity: .warn,
            title: L("Earlier snapshots may still hold account names"), detail: text,
            hint: wait == nil
                ? L("Set \(key) to true only if your own tools read those fields.") : wait?.hint,
            // A wait alone leaves nothing to run.
            action: detail != nil && runs ? .reduceAccountNames(profile: profile) : nil,
            names: (pass.olderPeer.map { [$0] } ?? []) + (wait?.names ?? []))]
    }

    /// What the row says when a finished removal has a folder left to check; `local` when the
    /// next collect checks it.
    static func newFolderText(local: Bool) -> String {
        local
            ? L("""
                A removal of account names finished here, and a merged workspace folder or \
                an earlier snapshot folder of this workspace is waiting to be checked. The \
                next collect checks it, or choose Remove account names to check it now. The \
                removal cannot be undone and does not reach a sync provider's history or a \
                backup.
                """)
            : L("""
                A removal of account names finished here, and a merged workspace folder or \
                an earlier snapshot folder of this workspace is waiting to be checked. \
                Choose Remove account names once every Mac that collects here runs 2.12 or \
                later. The removal changes files other Macs may read, cannot be undone and \
                does not reach the provider's history.
                """)
    }

    /// What a workspace that keeps names says, after its own row's text, about ready merged
    /// folders from workspaces that do not; empty when there is none.
    static func keptMergedSentences(
        _ pass: AccountNamePass, onSharedStorage: () -> Bool
    ) -> String {
        let ready = pass.merged.ready.filter { !$0.keepsNames && !$0.isUsed }.count
        guard ready > 0 else { return "" }
        var sentences = [ready == 1
            ? L("""
                That setting also leaves account names in merged workspace folders. 1 of them \
                came from a workspace that does not keep account names and may still hold them. \
                Moving that folder to the Trash removes them with the backups in it, for good \
                once the Trash is emptied.
                """)
            : L("""
                That setting also leaves account names in merged workspace folders. \(ready) of \
                them came from workspaces that do not keep account names and may still hold them. \
                Moving those folders to the Trash removes them with the backups in them, for \
                good once the Trash is emptied.
                """)]
        if onSharedStorage() || !pass.gateLocal {
            sentences.append(L("Other Macs may use the same folders."))
        }
        return " " + sentences.joined(separator: " ")
    }

    /// One `.suggest` row while ready merged folders keep their names, with a sentence and a
    /// count for each reason.
    static func keptMergedRows(_ merged: SavedCopyFolders.Found) -> [DoctorRow] {
        let kept = merged.ready.compactMap(\.kept)
        guard !kept.isEmpty else { return [] }
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        let own = kept.filter { $0 == .setting }.count
        let unread = kept.filter { $0 == .unknown }.count
        let used = kept.filter { $0 == .workspace }.count
        // The Trash is no advice for a folder a workspace uses.
        let isUsed = merged.ready.contains { $0.keepsNames && $0.isUsed }
        var sentences: [String] = []
        if own > 0 {
            sentences.append(own == 1
                ? L("""
                    1 merged workspace folder kept its account names, because \(key) is true in \
                    that workspace's own settings.
                    """)
                : L("""
                    \(own) merged workspace folders kept their account names, because \(key) is \
                    true in those workspaces' own settings.
                    """))
        }
        if unread > 0 {
            sentences.append(unread == 1
                ? L("""
                    1 merged workspace folder kept its account names, because its settings are \
                    missing, can't be read or don't agree.
                    """)
                : L("""
                    \(unread) merged workspace folders kept their account names, because their \
                    settings are missing, can't be read or don't agree.
                    """))
        }
        if used > 0 {
            sentences.append(used == 1
                ? L("""
                    1 merged workspace folder kept its account names, because a workspace that \
                    keeps account names uses it, or the app could not check whether one does.
                    """)
                : L("""
                    \(used) merged workspace folders kept their account names, because \
                    workspaces that keep account names use them, or the app could not check \
                    whether they do.
                    """))
        }
        return [DoctorRow(
            id: "snapshots.merged_folders_kept", severity: .suggest,
            title: L("Some merged workspace folders kept their account names"),
            detail: sentences.joined(separator: " "),
            hint: isUsed ? nil : L("""
                They are in the merged folder beside your workspaces. Keep them, or move one you \
                no longer need to the Trash.
                """))]
    }

    /// What a row or a toast says about the merged folders that wait.
    struct MergedWaitText {
        let detail: String
        var hint: String?
        var names: [String] = []
    }

    /// The text for the wait that applies first (another Mac, then a merge, then a folder), with
    /// the hint a row shows for it and the names it prints; nil when nothing waits.
    static func mergedWaitText(_ waits: [SavedCopyFolders.Wait]) -> MergedWaitText? {
        func rank(_ wait: SavedCopyFolders.Wait) -> Int {
            switch wait {
            case .peer: 0
            case .merge(_, let beganHere): beganHere ? 1 : 2
            case .record: 3
            case .folder: 4
            }
        }
        guard let wait = waits.min(by: { rank($0) < rank($1) }) else { return nil }
        let card = L("""
            If that workspace's Environment card is not shown, its config.yaml does not load. \
            Fix that file first.
            """)
        switch wait {
        case .peer(let mac):
            return MergedWaitText(detail: L("""
                Merged workspace folders wait while \(mac) is working in this workspaces folder. \
                Try again when it finishes.
                """), names: [mac])
        case .merge(let workspace, let beganHere):
            let name = ConfigSchema.displayText(workspace)
            return MergedWaitText(detail: beganHere
                ? L("""
                    A merged workspace folder waits for an unfinished merge into '\(name)'. \
                    Choose Resume or Start over on its Environment card.
                    """)
                : L("""
                    A merged workspace folder waits for an unfinished merge into '\(name)'. \
                    Finish it on the Mac that began it, or choose Start over here.
                    """),
                    hint: card, names: [name])
        case .record(let workspace):
            let name = ConfigSchema.displayText(workspace)
            return MergedWaitText(detail: L("""
                Merged workspace folders wait: the record of a merge into '\(name)' can't be \
                used. Choose Start over on its Environment card.
                """), hint: card, names: [name])
        case .folder(let folder, let isLink):
            let name = ConfigSchema.displayText(folder)
            return MergedWaitText(detail: isLink
                ? L("""
                    '\(name)' is a link, so merged workspaces in it are not checked. Remove the \
                    link, not what it leads to, then try again.
                    """)
                : L("""
                    '\(name)' can't be read, so merged workspaces in it are not checked. Repair \
                    access to the folder, then try again.
                    """),
                    // `_merged` is the app's own name for the folder, nobody's to hide.
                    names: folder == "_merged" ? [] : [name])
        }
    }
}
