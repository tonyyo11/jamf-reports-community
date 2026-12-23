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
