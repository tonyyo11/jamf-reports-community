import Foundation

/// Why a posture screen (Security or Compliance) could not read its newest snapshot. A case, not
/// the sentence: the error card offers "Re-run collection" by the case, and the sentence is each
/// service's own `text(for:)`, so a reworded or translated sentence cannot change what the card
/// does.
enum PostureReadFailure: Equatable, Sendable {
    /// config.yaml could not be read, so `jamf_cli.data_dir` is not known.
    case configUnreadable
    /// The data folder, or the `security` folder in it, is refused by a path rule or is a link.
    case folderNotUsed
    /// The newest file did not decode; the detail is one cleaned line naming it.
    case damaged(String)
    /// The read failed for a reason the loader does not name.
    case unreadable

    init(_ refusal: WorkspacePaths.DataDirRefusal) {
        switch refusal {
        case .configUnreadable: self = .configUnreadable
        case .folderNotUsed: self = .folderNotUsed
        }
    }

    /// Re-running collection fixes a damaged or unreadable file; it cannot make the app use a
    /// folder it refuses or read a config.yaml that collecting needs too.
    var rerunCollectionHelps: Bool {
        switch self {
        case .damaged, .unreadable: true
        case .configUnreadable, .folderNotUsed: false
        }
    }

    /// The commands under an error card for this failure: the repair a person can do, if any.
    var errorCommands: [String] {
        rerunCollectionHelps ? [L("Re-run collection from Data Sources, then Refresh.")] : []
    }
}
