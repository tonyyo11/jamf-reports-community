import Foundation

/// Why the account-name removal is held back, as Config Doctor's row and the refusal of Remove
/// account names both show it.
extension ConfigDoctorService {

    /// This workspace's own keep value cannot be told.
    static func keepValueNotToldText() -> String {
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        return L("""
            The pass that removes account names from snapshots saved before 2.12 is off while \
            the app cannot tell from config.yaml whether \(key) is true or false.
            """)
    }

    /// Another workspace holds it back. No `default`, so a new `Why` does not compile until it
    /// has a text.
    static func heldBackReason(_ veto: ReportEngine.AccountNameReduceVeto) -> String {
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        let name = veto.workspace.map { ConfigSchema.displayText($0) } ?? ""
        let reason: String = switch veto.why {
        case .keeps:
            L("""
                Workspace '\(name)' shares a snapshot folder with this workspace, and \(key) is \
                true in its config.yaml. If that is set to false, the app can remove the names \
                from the saved snapshots of both workspaces.
                """)
        case .notBoolean:
            L("""
                Workspace '\(name)' shares a snapshot folder with this workspace, and the app \
                cannot tell from its config.yaml whether \(key) is true or false. Correct that \
                file, including any line the app cannot read: true keeps the names, false or a \
                missing key lets the app remove them.
                """)
        case .unreadable:
            L("""
                The app cannot use the config.yaml of workspace '\(name)', so it cannot tell \
                whether that workspace keeps account names in the same folders. Repair that \
                file. If its names must stay, set \(key) to true in the repaired file.
                """)
        case .noDataFolder:
            L("""
                The app cannot use the data folder of workspace '\(name)', so it cannot tell \
                whether that workspace uses the same folders. Check that folder and \
                jamf_cli.data_dir in its config.yaml.
                """)
        case .mistypedArchive:
            L("""
                Workspace '\(name)' may keep account names, and the app cannot read \
                retention.archive_dir in its config.yaml, so it does not know where that \
                workspace archives snapshots. Correct that setting.
                """)
        case .rootUnlistable:
            L("""
                The app cannot list the workspaces folder, so it cannot check whether another \
                workspace keeps account names in the same folders. Check that your account can \
                read that folder.
                """)
        }
        return reason + " " + L("""
            Until that changes, the pass that removes account names from snapshots saved before \
            2.12 removes nothing here. A removal cannot be undone.
            """)
    }
}
