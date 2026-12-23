import SwiftUI
import TipKit

/// Configures the active profile's `notify:` webhook. Scheduled runs already
/// read this block at run time, so the panel only WRITES it; each control
/// persists immediately (write-on-change), matching the Settings AI panel.
/// The URL field is the exception: its binding fires per KEYSTROKE, and each
/// save is a full config.yaml read/decode/re-encode/atomic-rename — so URL edits
/// are debounced (600ms) instead of written per character.
///
/// Shared between `AutomationView` (managed mode) and `SchedulesView` (unmanaged
/// mode, the per-schedule builder) — notifications apply to any scheduled run,
/// hand-built or managed, so both screens render the same card rather than
/// forcing unmanaged-mode operators to hand-edit `config.yaml`.
struct NotificationsCard: View {
    @Environment(WorkspaceStore.self) private var workspace
    let profile: String

    @State private var notifyEnabled = false
    @State private var notifyProvider: NotifyConfig.Provider = .teams
    @State private var notifyURL = ""
    @State private var notifyDetail: NotifyConfig.Detail = .full
    @State private var notifyHeartbeat = false
    /// The `notify:` block the form was built from, and the profile it was read for: a save over
    /// a block another Mac changed since is refused, not written with these older values.
    @State private var notifyBase: ConfigBlockBase?
    @State private var notifyBaseProfile: String?
    /// What a save did not keep (a backup was made), shown while its profile is live.
    @State private var notifySaveNote: ProfileSaveNote?
    /// The form holds an edit no save has written (the last one was refused for a reason other
    /// than another Mac's change, which reloads the form): a test would post it unconfirmed.
    @State private var notifyFormUnsaved = false
    @State private var notifyTestResult: String?
    @State private var notifyTesting = false
    @State private var notifyURLSaveTask: Task<Void, Never>?
    /// The edit `notifyURLSaveTask` will write, captured with its profile at the keystroke.
    @State private var pendingNotifySave: PendingNotifySave?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Notifications").font(.headline)
                Text("Webhook for profile \"\(profile)\".")
                    .font(.callout.weight(.semibold))
                Text("Scheduled runs post digests, failure alerts, metric alerts, and overdue notices to this webhook.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)

                Toggle("Enable notifications", isOn: Binding(
                    get: { notifyEnabled },
                    set: { notifyEnabled = $0; saveNotifyConfig() }))
                    .toggleStyle(.switch)
                TipView(AutomationTips.notifications)
                    .frame(maxWidth: 420, alignment: .leading)

                if notifyEnabled {
                    Picker("Service", selection: Binding(
                        get: { notifyProvider },
                        set: { notifyProvider = $0; saveNotifyConfig() })) {
                        ForEach(NotifyConfig.Provider.allCases, id: \.self) { provider in
                            Text(provider == .teams ? "Microsoft Teams" : "Slack").tag(provider)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 260, alignment: .leading)

                    // The URL is a bearer secret: anyone holding it can post to the channel.
                    SecureField("https://...", text: Binding(
                        get: { notifyURL },
                        set: { notifyURL = $0; scheduleDebouncedNotifySave() }))
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .frame(maxWidth: 420, alignment: .leading)
                        .onSubmit { flushNotifySave() }

                    if NotifyConfigWriter.showsMissingURLWarning(enabled: notifyEnabled, url: notifyURL) {
                        Text("Add the webhook URL. Nothing is sent until then, the heartbeat included.")
                            .font(.footnote).foregroundStyle(Theme.Colors.warn)
                    }
                    if NotifyConfigWriter.showsInsecureURLWarning(enabled: notifyEnabled, url: notifyURL) {
                        Text("URL must start with https:// — notifications will not send.")
                            .font(.footnote).foregroundStyle(Theme.Colors.warn)
                    }

                    Picker("Detail", selection: Binding(
                        get: { notifyDetail },
                        set: { notifyDetail = $0; saveNotifyConfig() })) {
                        Text("Full").tag(NotifyConfig.Detail.full)
                        Text("Minimal").tag(NotifyConfig.Detail.minimal)
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 260, alignment: .leading)
                    Text("Minimal sends event counts only — no metric values, error text, or schedule names.")
                        .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)

                    Toggle("Send a daily heartbeat", isOn: Binding(
                        get: { notifyHeartbeat },
                        set: { notifyHeartbeat = $0; saveNotifyConfig() }))
                        .toggleStyle(.switch)
                    Text("Posts one short card a day while the background item runs, so you can alert on a day without one.")
                        .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)

                    HStack(spacing: 8) {
                        PNPButton(title: L("Send test notification"), icon: "paperplane", size: .sm) {
                            Task { await sendTestNotification() }
                        }
                        .disabled(notifyTesting || !currentNotifyConfig.isUsable)
                        if notifyTesting {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("Sending test notification")
                        }
                    }

                    if let notifyTestResult {
                        Text(notifyTestResult)
                            .font(.caption).foregroundStyle(Theme.Colors.fgMuted)
                    }
                }

                saveStatus
            }
        }
        // Load the active profile's `notify:` block into the form (and reset on a
        // profile switch), mirroring the Settings AI panel's `.task(id: profile)`.
        // A save still pending for the profile just left is written first, while the base is
        // still that profile's.
        .task(id: profile) {
            flushNotifySave()
            loadNotifyConfig()
        }
        // A pending debounced save (in-flight keystroke, not yet flushed) must
        // not be lost if the operator navigates away before it fires.
        .onDisappear { flushNotifySave() }
    }

    @ViewBuilder
    private var saveStatus: some View {
        if let refusal = workspace.notifySaveRefusals[profile] {
            Text(refusal)
                .font(.caption).foregroundStyle(Theme.Colors.warn)
        }
        if let line = notifySaveNote?.line(for: profile) {
            Text(line)
                .font(.caption).foregroundStyle(Theme.Colors.warn)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The form's config as this Mac may send it: held to the pin like every scheduled send, so
    /// a webhook URL another Mac wrote into config.yaml (the secure field hides it) is not posted
    /// to before it is confirmed. A URL typed here is saved first, which confirms it. Nil: nothing
    /// is sent.
    nonisolated static func testSendConfig(
        _ form: NotifyConfig, profile: String, appSupport: URL = AppSupport.directory()
    ) -> NotifyConfig? {
        SharedConfigPin.effectiveNotify(form, profile: profile, appSupport: appSupport)
    }

    /// A `NotifyConfig` built from the CURRENT form values, so the test-send uses
    /// the in-progress URL even before it round-trips to disk.
    private var currentNotifyConfig: NotifyConfig {
        NotifyConfig(
            enabled: notifyEnabled,
            provider: notifyProvider.rawValue,
            url: notifyURL,
            detail: notifyDetail.rawValue,
            heartbeat: notifyHeartbeat
        )
    }

    private func loadNotifyConfig() {
        // Read first, so a change between the two reads makes the next save refuse.
        notifyBase = ConfigService.blockBase(key: "notify", profile: profile)
        notifyBaseProfile = profile
        let config = NotifyConfigLoader.load(profile: profile)
        notifyEnabled = config.isEnabled
        notifyProvider = config.resolvedProvider
        notifyURL = config.resolvedURL
        notifyDetail = config.resolvedDetail
        notifyHeartbeat = config.sendsHeartbeat
        notifySaveNote = nil
        notifyTestResult = nil
        notifyFormUnsaved = false
    }

    /// The form's values and the profile they belong to.
    private var currentEdit: PendingNotifySave {
        PendingNotifySave(
            profile: profile, enabled: notifyEnabled, provider: notifyProvider.rawValue,
            url: notifyURL, detail: notifyDetail.rawValue, heartbeat: notifyHeartbeat)
    }

    private func saveNotifyConfig() {
        save(currentEdit)
    }

    @discardableResult
    private func save(_ edit: PendingNotifySave) -> NotifySaveOutcome {
        // A debounced save can land after a profile switch, whose base is the other one's.
        let forThisProfile = notifyBaseProfile == edit.profile
        let outcome = Self.write(edit, base: forThisProfile ? notifyBase : nil, in: workspace)
        switch outcome {
        case .landed(let block, let note):
            if edit.profile == profile { notifyFormUnsaved = false }
            if forThisProfile { notifyBase = ConfigBlockBase(value: block) }
            // A debounced save can land after a profile switch; its note keeps its own profile.
            if let note { notifySaveNote = note }
        case .refused(let changedOnDisk):
            // The block changed since this card read it: show the file, so the next edit is
            // made on what is there now. The message is the workspace's, so the reload keeps it.
            if changedOnDisk, edit.profile == profile {
                // An edit typed before the reload must not land on what was just read.
                notifyURLSaveTask?.cancel()
                notifyURLSaveTask = nil
                pendingNotifySave = nil
                loadNotifyConfig()
            } else if edit.profile == profile {
                notifyFormUnsaved = true
            }
        }
        return outcome
    }

    /// What one `notify:` save did.
    enum NotifySaveOutcome {
        case landed(block: YAMLCodec.YAMLValue?, note: ProfileSaveNote?)
        /// `changedOnDisk`: another Mac changed the block since the form read it.
        case refused(changedOnDisk: Bool)
    }

    /// Writes `edit` to its profile's config.yaml. A refusal is kept on the workspace under that
    /// profile, not in the card: this also runs as the card reloads for another profile or goes
    /// away, and the card's own state is gone before anyone looks. The next save for that profile
    /// that lands clears it.
    @MainActor
    static func write(
        _ edit: PendingNotifySave, base: ConfigBlockBase?, in workspace: WorkspaceStore
    ) -> NotifySaveOutcome {
        do {
            let written = try NotifyConfigWriter.save(
                enabled: edit.enabled,
                provider: edit.provider,
                url: edit.url,
                detail: edit.detail,
                heartbeat: edit.heartbeat,
                profile: edit.profile,
                ifBlockUnchangedFrom: base
            )
            workspace.notifySaveRefusals[edit.profile] = nil
            return .landed(block: written.block, note: written.report.note(for: edit.profile))
        } catch {
            AppLogger.ui.warning(
                "NotificationsCard: save refused: \(error.englishDescription, privacy: .private)")
            workspace.notifySaveRefusals[edit.profile] =
                L("Couldn't save notification settings: \(error.localizedDescription)")
            if case ConfigService.ConfigError.changedOnDisk = error {
                return .refused(changedOnDisk: true)
            }
            return .refused(changedOnDisk: false)
        }
    }

    /// Debounce URL-keystroke saves: each save is a full config.yaml
    /// read/decode/re-encode/rename, so coalesce rapid typing into one write.
    /// The edit is captured now. A profile switch inside the delay reloads the form, and
    /// reading it when the save fired wrote the next profile's settings, webhook URL
    /// included, into this profile's config.yaml, so its digests posted to that channel.
    private func scheduleDebouncedNotifySave() {
        notifyURLSaveTask?.cancel()
        let edit = currentEdit
        pendingNotifySave = edit
        notifyURLSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            notifyURLSaveTask = nil
            pendingNotifySave = nil
            save(edit)
        }
    }

    /// Write a pending URL edit now (Return pressed, or the card going away).
    /// With nothing pending there is nothing to write: the card used to rewrite
    /// config.yaml, and create one where none existed, whenever it left the screen.
    /// Returns how that write went; nil when nothing was pending.
    @discardableResult
    private func flushNotifySave() -> NotifySaveOutcome? {
        guard let pending = notifyURLSaveTask else { return nil }
        pending.cancel()
        notifyURLSaveTask = nil
        let edit = pendingNotifySave ?? currentEdit
        pendingNotifySave = nil
        return save(edit)
    }

    /// Why a test must not go out after the flush of a typed URL, nil when it may. A refused
    /// flush leaves the form on what the file holds (another Mac changed it) or on a URL that
    /// was never saved, so the test would post to a URL nobody just typed and say Delivered.
    /// `formUnsaved` is the same state after an earlier save (a debounce, Return, a toggle) that
    /// was refused, where this flush found nothing pending.
    static func testSendRefusal(after flushed: NotifySaveOutcome?, formUnsaved: Bool) -> String? {
        let notSaved = L("Not sent: the notification settings could not be saved first.")
        switch flushed {
        case .refused(changedOnDisk: true)?:
            return L("Not sent: another Mac changed the notification settings, so the card now shows what is saved. Check the URL and send again.")
        case .refused(changedOnDisk: false)?: return notSaved
        case .landed?: return nil
        case nil: return formUnsaved ? notSaved : nil
        }
    }

    private func sendTestNotification() async {
        // A URL typed a moment ago is written, and so confirmed, before the test reads the pin.
        if let refusal = Self.testSendRefusal(
            after: flushNotifySave(), formUnsaved: notifyFormUnsaved) {
            notifyTestResult = refusal
            return
        }
        notifyTesting = true
        notifyTestResult = nil
        let profile = profile
        let form = currentNotifyConfig
        guard let notify = await Task.detached(operation: {
            Self.testSendConfig(form, profile: profile)
        }).value else {
            notifyTesting = false
            notifyTestResult = L("Not sent: this Mac has not confirmed the webhook URL in config.yaml. Check Config Doctor, or type the URL here to use a new one.")
            return
        }
        let organization = await Task.detached { WebhookNotifier.organization(profile: profile) }
            .value
        // Webhook cards stay English whatever the app's language.
        let delivered = await WebhookNotifier.send(
            config: notify,
            title: "Test notification",
            facts: [
                .init(label: "Profile", value: profile),
                .init(label: "Status", value: "Test"),
            ],
            organization: organization
        )
        notifyTesting = false
        notifyTestResult = delivered ? L("Delivered") : L("Send failed — check the URL")
    }
}

/// One `notify:` edit and the profile whose config.yaml it goes to.
struct PendingNotifySave: Sendable {
    let profile: String
    let enabled: Bool
    let provider: String
    let url: String
    let detail: String
    let heartbeat: Bool
}
