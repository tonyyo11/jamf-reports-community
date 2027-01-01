import Foundation

extension ConfigDoctorService {

    /// One `.warn` row when a shared workspace's config.yaml differs from the values this Mac
    /// pinned (`SharedConfigPin`), with a Confirm button per changed key. Never `.fail`: the
    /// run it describes already used the safe values, and a scheduled run must not turn red
    /// for it. A pin that cannot be read, or that this Mac could not save, has no per-key answer,
    /// so it gets one Confirm all.
    /// A config.yaml that cannot be read has no row of drifts: nothing can be confirmed, and the
    /// `config.parse` row says why. That row is the caller's when its own load failed
    /// (`parseRowShown`); when its load read the file and the pin's read then failed (the file
    /// changed in between), this gives it, so the run shows a row, not nothing.
    static func sharedConfigRows(
        profile: String, appSupport: URL = AppSupport.directory(), parseRowShown: Bool = true
    ) -> [DoctorRow] {
        let check = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        var folderRow: [DoctorRow] = []
        if SharedConfigPin.folderUnlisted(check) {
            let text = parseText(for: .folderNotListed)
            folderRow = [parseRow(
                detail: text.detail, hint: text.hint,
                title: L("The workspace's folder cannot be listed"), id: "shared.folder")]
            guard check.unreadableConfig == nil else { return folderRow }
        }
        if let reason = check.unreadableConfig {
            guard !parseRowShown else { return [] }
            let text = parseText(for: reason)
            return [parseRow(detail: text.detail, hint: text.hint)]
        }
        return folderRow + driftRows(check) + firstSightReviewRows(check)
            + treatAsSharedRows(check, profile: profile, appSupport: appSupport)
    }

    /// A workspace the app does not see as shared and this Mac holds no pin for gets one `.pass`
    /// row that lists what "Treat this workspace as shared on this Mac" would hold and carries
    /// the button; a `.pass` row keeps it out of `check --json` and the warning count. Once saved,
    /// a pin on a folder the app still does not see as shared gets a row saying it stays pinned
    /// on this Mac, so the state is not invisible.
    private static func treatAsSharedRows(
        _ check: SharedConfigPin.Check, profile: String, appSupport: URL
    ) -> [DoctorRow] {
        guard let workspace = check.workspace, check.unreadableConfig == nil else { return [] }
        if check.isLocal {
            guard let shown = try? SharedConfigPin.previewTreatAsShared(
                profile: profile, appSupport: appSupport) else { return [] }
            return [treatAsSharedRow(shown, profile: profile, workspace: workspace)]
        }
        guard check.pinned != nil,
              !CloudStorage.isSharedStorage(workspace),
              ConfigLoader.sharedWorkspaceSwitch(workspace: workspace) != .enabled
        else { return [] }
        let release = try? SharedConfigPin.previewStopTreatingAsShared(
            profile: profile, appSupport: appSupport)
        return [pinnedHereRow(profile: profile, release: release, workspace: workspace)]
    }

    /// The row for a pin on a folder the app does not see as shared, with the button that stops
    /// treating it as shared and the list of what that releases. No button without `release`.
    static func pinnedHereRow(
        profile: String, release: SharedConfigPin.StopTreatingAsShared?, workspace: URL
    ) -> DoctorRow {
        DoctorRow(
            id: "shared_config.pinned_here",
            severity: .pass,
            title: L("Pinned on this Mac, though the folder is not seen as shared"),
            detail: ([L("This Mac pins this workspace's config.yaml, so a changed value that matters waits for your Confirm. The app does not see the folder as shared: the pin came from treating it as shared, or from a time it looked shared. It stays pinned on this Mac until you stop treating it as shared here.")]
                + (release.map { stopTreatingAsSharedLines($0, workspace: workspace) } ?? []))
                .joined(separator: "\n\n"),
            hint: nil,
            action: release.map { DoctorAction.stopTreatingAsShared(profile: profile, $0) })
    }

    /// The row for a workspace this Mac does not pin and the app does not see as shared.
    static func treatAsSharedRow(
        _ shown: SharedConfigPin.TreatAsShared, profile: String, workspace: URL
    ) -> DoctorRow {
        DoctorRow(
            id: "shared_config.treat_as_shared",
            severity: .pass,
            title: L("Optional: treat this workspace as shared on this Mac"),
            detail: ([L("The app does not see this folder as shared, so a change to config.yaml by someone else takes effect on the next run. If other people write to it in a way the app cannot detect (File Sharing from this Mac, a sync tool that leaves no marker), treat it as shared: this Mac then keeps its own copy of the values that matter and asks you to Confirm a change before using it.")]
                + treatAsSharedLines(shown, workspace: workspace)).joined(separator: "\n\n"),
            hint: L("It stays pinned on this Mac until you stop treating it as shared. A changed value waits for your Confirm."),
            action: .treatAsShared(profile: profile, shown))
    }

    /// What saving would hold, then what it keeps in use, each key with its value and where a
    /// folder lands, in the words of the drift and review rows.
    static func treatAsSharedLines(
        _ shown: SharedConfigPin.TreatAsShared, workspace: URL
    ) -> [String] {
        let held = shown.held.map { heldItem($0, workspace: workspace) }
        let review = shown.review.map { reviewText($0, workspace: workspace) }
        var lines: [String] = []
        if !held.isEmpty {
            lines.append(L("Held until you Confirm. Until then every screen, report and run on this Mac uses the safe value for the key (the workspace's Generated Reports folder, archive instead of delete, no webhook send, no Protect collection, no logo, and so on):"))
            lines += held
        }
        if !review.isEmpty {
            lines.append(L("Kept in use, and listed once for you to review:"))
            lines += review
        }
        return (lines.isEmpty ? [L("Nothing in config.yaml is held now.")] : lines)
            + treatAsSharedConsequences()
    }

    /// One held key as its row lists it: the key, its value in config.yaml, where a folder lands.
    private static func heldItem(_ drift: SharedConfigPin.Drift, workspace: URL?) -> String {
        ([drift.key.rawValue, L("  in config.yaml: \(sharedConfigValue(drift.current))")]
            + landsLine(of: drift.key, current: drift.current, workspace: workspace))
            .joined(separator: "\n")
    }

    /// Everything a pin changes on this Mac besides the held values, said wherever a person is
    /// asked to accept it: the row, the confirmation and the command's printed plan. Each line
    /// is true only while the code it names holds (`SharedConfigTreatAsSharedTests` drives them).
    static func treatAsSharedConsequences() -> [String] {
        let keepNames = SharedConfigPin.Key.keepAccountNames.rawValue
        return [
            L("On this Mac only: other Macs and config.yaml are not changed, and nothing is confirmed."),
            L("Scheduled runs and the command line on this Mac follow the same pin as the app: a held value uses its safe value there too."),
            L("A Jamf Pro workspace's Jamf Pro backup is held back until you allow it in Backups, because it can hold LDAP, SMTP and API-client secrets. From jamf-cli 1.40 it also holds the action log, with names. Where config.yaml makes no choice for it and a backup schedule already ran here, up to \(BackupMaintenance.graceRunsBeforeAsking) scheduled or command-line backups still run while you decide."),
            L("The Jamf Protect backup is skipped until you allow it in Backups, where Jamf Protect is connected."),
            L("Backup pruning deletes only backups this Mac wrote; other Macs' backups are kept."),
            L("Account names and purchasing details in this workspace's saved snapshots, such as those saved before 2.12, are no longer removed automatically after a collect on this Mac. Config Doctor's Remove account names still removes them when you choose it, unless \(keepNames) is set to anything but false, another workspace on this Mac is set to keep account names and shares a snapshot folder with this workspace, or the app cannot check all other workspaces."),
            L("To undo this, stop treating it as shared in Config Doctor, or run \(JamfReportsCLI.startedName) treat-as-shared --undo."),
        ]
    }

    /// What stopping releases, then what changes with it, for the row, the confirmation and the
    /// command's printed plan.
    static func stopTreatingAsSharedLines(
        _ plan: SharedConfigPin.StopTreatingAsShared, workspace: URL
    ) -> [String] {
        var lines = [L("Stopping releases this Mac's pin. config.yaml and other Macs are not changed.")]
        if plan.released.isEmpty {
            lines.append(L("No value is waiting for a Confirm."))
        } else {
            lines.append(L("Waiting for your Confirm now; each takes effect from config.yaml, in the app, in scheduled runs and in the command line:"))
            lines += plan.released.map { heldItem($0, workspace: workspace) }
        }
        return lines + stopTreatingAsSharedEffects()
    }

    /// What changes once the pin is gone, whatever was waiting.
    static func stopTreatingAsSharedEffects() -> [String] {
        let keepNames = SharedConfigPin.Key.keepAccountNames.rawValue
        return [
            L("Backups run here as for a local workspace: the Jamf Pro and Jamf Protect backups run without asking, and pruning deletes the oldest scheduled backups beyond the newest \(BackupMaintenance.defaultKeepCount), whoever wrote them."),
            L("From the next collect on this Mac, account names and purchasing details in this workspace's saved snapshots, such as those saved before 2.12, and in merged workspace folders can be removed again when the folders involved are local, \(keepNames) is absent or false, no other workspace on this Mac that is set to keep account names shares a snapshot folder with this workspace, and the app can check all other workspaces. The removal cannot be undone."),
            L("Only stop if no other Mac or person writes to this folder: a later change to config.yaml by anyone then takes effect with no Confirm."),
        ]
    }

    private static func driftRows(_ check: SharedConfigPin.Check) -> [DoctorRow] {
        guard !check.drifts.isEmpty, check.unreadableConfig == nil else { return [] }
        let unreadable = check.pinned == nil
        // Nothing changed: this Mac could not write the pin it first took, so it says that.
        let notSaved = check.drifts.allSatisfy {
            $0.pinnedIsNote && $0.pinned == SharedConfigPin.pinNotSavedNote
        }
        let items = check.drifts.map { drift in
            // Hidden characters or a value past the display limit make the shown text differ from
            // what Confirm would pin.
            let hidden = ConfigSchema.hasHiddenCharacters(drift.current)
            let whole = SharedConfigPin.canBeShownWhole(drift.current)
            return DoctorRowItem(
                id: drift.key.rawValue,
                text: sharedConfigText(drift, workspace: check.workspace)
                    + (hidden
                        ? L("\n  contains hidden characters: fix it in config.yaml; it cannot be confirmed here")
                        : whole ? "" : L("\n  is longer than the part shown; retype it in the app to confirm it")),
                action: unreadable || !whole ? nil : .confirmSharedConfig([drift]))
        }
        return [DoctorRow(
            id: "shared_config.drift",
            severity: .warn,
            title: check.pinUnreadable
                ? L("This Mac cannot read its record of the shared settings it accepted")
                : notSaved
                ? L("This Mac could not save its first look at the shared config")
                : check.drifts.contains { !$0.pinnedIsNote }
                ? L("Shared config changed since this Mac pinned it")
                : L("Shared settings that this Mac has not confirmed"),
            detail: items.map(\.text).joined(separator: "\n\n"),
            hint: check.pinUnreadable ? Self.pinUnreadableHint
                : notSaved ? Self.pinNotSavedHint : L("Each key below waits for a Confirm: config.yaml was edited on a Mac sharing this workspace or here, or a run on this Mac saw the key first. Until you confirm, every screen, report and run on this Mac uses the safe value for each key (workspace Generated Reports folder, archive instead of delete, no webhook send, no Protect collection, no Platform API collection, no logo, the history file beside the report, no report timestamp, account names removed from saved snapshots, the product this Mac pinned)."),
            action: unreadable ? .confirmSharedConfig(check.drifts) : nil,
            items: items
        )]
    }

    /// What the drift row says when this Mac's record is there and does not read: nobody knows of
    /// a change, and a Confirm replaces the record.
    static var pinUnreadableHint: String {
        L("""
            Nothing is known to have changed. Until you confirm, the settings a shared file could \
            redirect stay at their safe values on this Mac, and the product follows config.yaml. \
            Check the values config.yaml holds now, then confirm: that replaces the record.
            """)
    }

    /// What the drift row says when this Mac could not write the pin it first took: the settings
    /// are held until it can, and a Confirm tries the write again.
    static var pinNotSavedHint: String {
        L("""
            This Mac could not write the pin that records what config.yaml held when it first \
            looked at this workspace, so the settings a shared file could redirect (where files \
            go, which webhook is used, what is backed up or collected) stay at their safe values \
            on this Mac until a pin can be saved. Fix the folder this Mac saves its settings in \
            if it is read-only or full, then confirm: the values shown are what config.yaml \
            holds now.
            """)
    }

    static var firstSightReviewTitle: String { L("First-sight values to review on this Mac") }

    /// "The first time this Mac read each of them": a peer can add a product's section later, and
    /// that value is taken at its own first sight. Only a value shown whole is confirmed, so the
    /// hint says a value with a note stays (`unanswerableNote`).
    static var firstSightReviewHint: String {
        L("""
            These values were in this workspace's config.yaml the first time this Mac read each \
            of them, and runs on this Mac use them now. Confirm keeps the values shown whole in \
            use and clears them from this row; a value with a note under it stays until you \
            retype it in the app. Change one you do not expect in the app first. A value that \
            changes later shows as a changed key.
            """)
    }

    /// One `.suggest` row for the values this Mac took from config.yaml at first sight and still
    /// uses (they work, so it is not a warning), with one Confirm for all of them
    /// (`SharedConfigPin.acknowledgeFirstSightReview`). A value that cannot be shown whole and
    /// as typed (hidden characters, past the display limit) is listed but left out of the
    /// Confirm, since the value shown would differ from the one confirmed.
    private static func firstSightReviewRows(_ check: SharedConfigPin.Check) -> [DoctorRow] {
        guard !check.review.isEmpty else { return [] }
        let answerable = check.review.filter(\.isShownWhole)
        let items = check.review.map { entry in
            DoctorRowItem(
                id: entry.key.rawValue,
                text: reviewText(entry, workspace: check.workspace)
                    + (answerable.contains(entry) ? "" : unanswerableNote(entry)))
        }
        return [DoctorRow(
            id: "shared_config.first_sight_review",
            severity: .suggest,
            title: firstSightReviewTitle,
            detail: items.map(\.text).joined(separator: "\n\n"),
            hint: firstSightReviewHint,
            action: answerable.isEmpty ? nil : .acknowledgeFirstSightReview(answerable),
            items: items
        )]
    }

    /// The key, the value pinned and the value now, each as typed (control characters removed,
    /// nothing cut short before the 1024-character limit), and for a folder where it lands.
    /// The webhook and the timestamp authority show their host and a short fingerprint, never
    /// the URL.
    private static func sharedConfigText(
        _ drift: SharedConfigPin.Drift, workspace: URL?
    ) -> String {
        var lines = [
            drift.key.rawValue,
            L("  pinned: \(drift.pinnedIsNote ? drift.pinned : sharedConfigValue(drift.pinned))"),
            L("  now:    \(sharedConfigValue(drift.current))"),
        ]
        lines += landsLine(of: drift.key, current: drift.current, workspace: workspace)
        return lines.joined(separator: "\n")
    }

    private static func unanswerableNote(_ entry: SharedConfigPin.ReviewEntry) -> String {
        ConfigSchema.hasHiddenCharacters(entry.current)
            ? L("\n  has hidden characters; retype it in the app to confirm it")
            : L("\n  is longer than the part shown; retype it in the app to confirm it")
    }

    private static func reviewText(
        _ entry: SharedConfigPin.ReviewEntry, workspace: URL?
    ) -> String {
        ([entry.key.rawValue, L("  in use: \(sharedConfigValue(entry.current))")]
            + landsLine(of: entry.key, current: entry.current, workspace: workspace))
            .joined(separator: "\n")
    }

    /// For a folder or file key, where its value lands.
    private static func landsLine(
        of key: SharedConfigPin.Key, current: String, workspace: URL?
    ) -> [String] {
        guard key.isFolder, let workspace, !current.isEmpty else { return [] }
        let destination = WorkspacePaths.destination(of: current, workspace: workspace)
        let path = ConfigSchema.fullDisplayText(destination.path)
        let text = path.truncated ? L("\(path.text) (truncated)") : path.text
        return [destination.insideWorkspace
            ? L("  lands:  \(text) (inside this workspace)")
            : L("  lands:  \(text) (outside this workspace)")]
    }

    private static func sharedConfigValue(_ value: String) -> String {
        guard !value.isEmpty else { return L("(not set)") }
        let shown = ConfigSchema.fullDisplayText(value)
        return shown.truncated ? L("\"\(shown.text)\" (truncated)") : "\"\(shown.text)\""
    }
}
