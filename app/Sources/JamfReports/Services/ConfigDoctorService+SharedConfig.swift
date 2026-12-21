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
