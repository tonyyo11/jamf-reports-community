import Foundation

extension ConfigDoctorService {

    /// One `.warn` row when a shared workspace's config.yaml differs from the values this Mac
    /// pinned (`SharedConfigPin`), with a Confirm button per changed key. Never `.fail`: the
    /// run it describes already used the safe values, and a scheduled run must not turn red
    /// for it. A pin that cannot be read has no per-key answer, so it gets one Confirm all.
    /// A config.yaml that cannot be read has no row of drifts: nothing can be confirmed, and the
    /// `config.parse` row says why. That row is the caller's when its own load failed
    /// (`parseRowShown`); when its load read the file and the pin's read then failed (the file
    /// changed in between), this gives it, so the run shows a row, not nothing.
    static func sharedConfigRows(
        profile: String, appSupport: URL = AppSupport.directory(), parseRowShown: Bool = true
    ) -> [DoctorRow] {
        let check = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        if let reason = check.unreadableConfig {
            guard !parseRowShown else { return [] }
            let text = parseText(for: reason)
            return [parseRow(detail: text.detail, hint: text.hint)]
        }
        return driftRows(check) + firstSightReviewRows(check)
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
        return [pinnedHereRow()]
    }

    /// The row for a pin on a folder the app does not see as shared.
    static func pinnedHereRow() -> DoctorRow {
        DoctorRow(
            id: "shared_config.pinned_here",
            severity: .pass,
            title: L("Pinned on this Mac, though the folder is not seen as shared"),
            detail: L("This Mac pins this workspace's config.yaml, so a changed value that matters waits for your Confirm. The app does not see the folder as shared: the pin came from treating it as shared, or from a time it looked shared. It stays pinned on this Mac."),
            hint: nil)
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
            hint: L("It stays pinned on this Mac once saved. config.yaml is not changed and nothing is confirmed; a changed value waits for your Confirm."),
            action: .treatAsShared(profile: profile, shown))
    }

    /// What saving would hold, then what it keeps in use, each key with its value and where a
    /// folder lands, in the words of the drift and review rows.
    static func treatAsSharedLines(
        _ shown: SharedConfigPin.TreatAsShared, workspace: URL
    ) -> [String] {
        let held = shown.held.map {
            ([$0.key.rawValue, L("  in config.yaml: \(sharedConfigValue($0.current))")]
                + landsLine(of: $0.key, current: $0.current, workspace: workspace))
                .joined(separator: "\n")
        }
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
        return lines.isEmpty ? [L("Nothing in config.yaml is held now.")] : lines
    }

    private static func driftRows(_ check: SharedConfigPin.Check) -> [DoctorRow] {
        guard !check.drifts.isEmpty, check.unreadableConfig == nil else { return [] }
        let unreadable = check.pinned == nil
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
            title: L("Shared config changed since this Mac pinned it"),
            detail: items.map(\.text).joined(separator: "\n\n"),
            hint: L("A Mac sharing this workspace edited config.yaml, or it was edited here. Until you confirm, every screen, report and run on this Mac uses the safe value for each key (workspace Generated Reports folder, archive instead of delete, no webhook send, no Protect collection, no Platform API collection, no logo, the history file beside the report, no report timestamp, account names removed from saved snapshots, the product this Mac pinned)."),
            action: unreadable ? .confirmSharedConfig(check.drifts) : nil,
            items: items
        )]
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
            title: L("First-sight values to review on this Mac"),
            detail: items.map(\.text).joined(separator: "\n\n"),
            hint: L("""
                These values were in this workspace's config.yaml when this Mac first saw it, \
                and runs on this Mac use them now. Confirm keeps them in use and clears this \
                row; change one you do not expect in the app first. A value that changes later \
                shows as a changed key.
                """),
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
