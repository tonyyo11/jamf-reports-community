import Foundation

extension ConfigDoctorService {

    /// One `.warn` row when the workspace's `automation` folder is a link
    /// (`WorkspacePaths.confinedFolder` refuses it). Metric-alert and overdue de-duplication
    /// move to this Mac (`AutomationStateFile`); run logs are not written through the link.
    static func automationFolderRows(workspace: URL?) -> [DoctorRow] {
        guard let workspace, AutomationStateFile.isRefused(in: workspace) else { return [] }
        return [DoctorRow(
            id: "automation.folder_refused",
            severity: .warn,
            title: L("The automation folder is a link"),
            detail: L("The automation folder is a link; alert de-duplication is kept on this Mac instead. Run History records are not written until the link is removed."),
            hint: L("Replace the link with a real folder. Alerts, the overdue digest and self-remediation keep working from this Mac's own record meanwhile.")
        )]
    }

    /// A failure where a schedule on this Mac promises a Jamf Pro backup, as Needs attention
    /// says it: none can be kept while it stands, and none that is there can be seen.
    static func backupsFolderRows(
        profile: String, config: ReportConfig?, schedules: [Schedule]? = nil
    ) -> [DoctorRow] {
        guard BackupMaintenance.backupsFolder(for: profile) == .unusable else { return [] }
        let isSchool = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        let login = JamfCLIProfile(
            name: profile, url: "", schedules: 0, status: .ok,
            product: isSchool ? .school : .unknown)
        let item = BackupFreshness.item(
            profile: profile, logins: .init([login]), schedules: schedules)
        guard item?.code == .backupsFolderUnread else { return [] }
        return [DoctorRow(
            id: "backups.folder_unusable", severity: .fail,
            title: L("The backups folder cannot be read"),
            detail: BackupLibrary.folderUnusableText,
            hint: L("Open the workspace folder in Finder and look at the item named backups.")
        )]
    }

    /// A `.warn` row for each linked folder a run warns about (`WorkspacePaths.linkedRunWarning`):
    /// the workspace's own inside a shared folder, or a link on the workspaces folder's path that
    /// sits in or leads to shared storage.
    static func linkedFolderRows(workspace: URL?, root: URL) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        if let workspace, WorkspacePaths.isLinkedSharedFolder(workspace) {
            rows.append(DoctorRow(
                id: "workspace.linked_folder",
                severity: .warn,
                title: L("The workspace folder is a link"),
                detail: L("It is a link inside a shared folder, so another Mac could change where this Mac writes."),
                hint: L("Replace the link with a real folder, or change the workspaces folder in Settings › Workspace.")
            ))
        }
        if ConfigService.linkedWorkspacesFolderEnd(under: root) != nil {
            rows.append(DoctorRow(
                id: "workspace.linked_root",
                severity: .warn,
                title: L("The workspaces folder is reached through a link"),
                detail: L("The link sits in or leads to shared storage, so another Mac could change where this Mac writes."),
                hint: L("Point Settings › Workspace at the folder it leads to.")
            ))
        }
        return rows
    }
}
