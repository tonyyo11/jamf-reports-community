import AppKit
import SwiftUI

// MARK: - ReauthenticateSheet

/// Sheet presented from SourcesView's Connection Health card to update an
/// EXISTING Jamf Pro profile's jamf-cli credentials — the in-app equivalent of
/// `jamf-cli pro setup`. Needed when a profile was created with placeholder
/// credentials (the CSV-first path), an API client expired, or a secret was
/// rotated.
///
/// Reuses `OnboardingFlow` end to end: the same `registerJamfCLIProfile`
/// (`jamf-cli config add-profile`, which is idempotent for an existing profile
/// name and overwrites its stored credentials) followed by the same
/// `validateRegisteredProfile` (`jamf-cli config validate`) the onboarding
/// Validate step runs. The security model is identical to onboarding and
/// `ProductConnectSheetView`: secrets are delivered via
/// `SecureSecretField.onTextChange` + `onFinalize`, finalization is forced by
/// `NSApp.keyWindow?.makeFirstResponder(nil)` before any async credential read,
/// the secret is passed to jamf-cli over stdin (PTY) and wiped via `defer` in
/// the flow, and failure output is redacted before display. Nothing is
/// persisted by the app: `config add-profile` writes only to jamf-cli's own
/// credential store, not the workspace `config.yaml`.
///
/// On a Jamf School workspace it shows the School form instead and re-runs `jamf-cli school
/// setup` through `OnboardingFlow.registerSchoolProfile`, the onboarding School path.
struct ReauthenticateSheet: View {
    /// The existing profile slug whose credentials are being updated.
    let profileSlug: String
    /// The profile's currently-recorded server URL, if any (cheap prefill).
    var prefillURL: String = ""
    /// The profile's currently-recorded auth method, if any (selects the form).
    var prefillAuthMethod: String = ""
    /// A Jamf School workspace: the School form, never the Jamf Pro connection types.
    var isSchool: Bool = false
    /// What the School profile holds for the Platform API now; nil when the caller cannot say.
    /// `school setup` drops the fields it is not sent, so a profile that has them opens with
    /// the switch on and needs them filled in to save.
    var schoolPlatform: SchoolPlatformRow? = nil
    /// The Data Sources Platform API row opened the sheet: the switch starts on.
    var opensSchoolPlatform: Bool = false
    /// The blueprints check after a School save that sent Platform API fields.
    var onSchoolPlatformCheck: ((SchoolPlatformCheck.Verdict) -> Void)? = nil
    /// Called once when credentials were (re)written, so the caller can re-run
    /// its connection-health probe. Not called on a pure cancel.
    var onSaved: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var flow = OnboardingFlow()
    @State private var didPrefill = false
    /// This attempt wrote the credentials. `flow.profileRegistered` stays true from an earlier one.
    @State private var savedThisAttempt = false

    // MARK: - Pure gating / prefill helpers (unit-tested)

    enum Form: Equatable { case school, oauth2, platformGateway }

    /// The form to show: School for a School workspace whatever its recorded auth method,
    /// else the gateway form for a `platform` profile and OAuth2 for anything else.
    nonisolated static func form(isSchool: Bool, authMethod: String) -> Form {
        if isSchool { return .school }
        return prefersPlatformGateway(authMethod: authMethod) ? .platformGateway : .oauth2
    }

    /// Whether the School "Verify & save" action may run. Mirrors onboarding's School step.
    nonisolated static func canVerifySchool(
        isBusy: Bool, urlValid: Bool, networkID: String, hasKey: Bool,
        platformComplete: Bool = true
    ) -> Bool {
        let idFilled = !networkID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isBusy && urlValid && idFilled && hasKey && platformComplete
    }

    /// Chooses the form to prefill from the profile's recorded auth method.
    /// `platform` (jamf-cli's Platform Gateway auth method, `JamfCLIAuthMethod`) selects the
    /// gateway form; everything else defaults to OAuth2.
    nonisolated static func prefersPlatformGateway(authMethod: String) -> Bool {
        JamfCLIAuthMethod(raw: authMethod)?.isPlatform == true
    }

    /// Whether the OAuth2 "Verify & save" action may run. Mirrors
    /// `OnboardingFlow.canAdvance`'s authenticate/oauth2 branch.
    nonisolated static func canVerifyOAuth2(
        isBusy: Bool, urlValid: Bool, clientID: String, hasSecret: Bool
    ) -> Bool {
        let idFilled = !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isBusy && urlValid && idFilled && hasSecret
    }

    /// Whether the Platform Gateway "Verify & save" action may run. Mirrors
    /// `OnboardingFlow.canAdvance`'s authenticate/platformGateway branch.
    nonisolated static func canVerifyPlatform(
        isBusy: Bool, gatewayURLValid: Bool, scopeID: String, clientID: String, hasSecret: Bool
    ) -> Bool {
        let scopeFilled = ConnectionEnvironments.isUsableID(
            scopeID.trimmingCharacters(in: .whitespacesAndNewlines))
        let idFilled = !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isBusy && gatewayURLValid && scopeFilled && idFilled && hasSecret
    }

    /// Prefills the School form. Re-running `school setup` answers the Platform prompt from
    /// the switch, so it starts on for a profile that has the fields.
    static func prefillSchool(
        _ flow: OnboardingFlow, profile: String, url: String,
        platform: SchoolPlatformRow?, opensPlatform: Bool
    ) {
        flow.schoolProfileName = profile
        flow.schoolURL = url
        flow.schoolPlatformEnabled = opensPlatform || platform?.hasFields == true
    }

    /// The line under a switch that is off while saving would, or could, remove Platform API
    /// access the profile has.
    nonisolated static func platformRemovalWarning(
        platform: SchoolPlatformRow?, enabled: Bool
    ) -> String? {
        guard !enabled, let platform else { return nil }
        if platform.hasFields {
            return L("This profile has Platform API access. Saving with the switch off removes it.")
        }
        if platform == .unknown {
            return L("Could not read whether this profile has Platform API access. If it does, turn the switch on and fill in the fields, or saving removes it.")
        }
        return nil
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Theme.Colors.hairlineStrong)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if isSchool {
                        schoolForm
                        schoolResultSection
                    } else {
                        connectionTypePicker
                        if flow.proConnectionType == .oauth2 {
                            oauth2Form
                        } else {
                            platformGatewayForm
                        }
                        resultSection
                    }
                }
                .padding(20)
            }
            Divider().background(Theme.Colors.hairlineStrong)
            footer
        }
        .frame(minWidth: 520, minHeight: 500)
        .background(Theme.Colors.winBG)
        // Esc dismisses (pure cancel unless credentials were saved). Hidden
        // zero-size button with .cancelAction is the canonical SwiftUI pattern
        // (mirrors ProductConnectSheetView / OverviewView's drill-down dismissal).
        .background {
            Button("", action: { close() })
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onAppear(perform: prefillOnce)
        // Off the main actor, and after the first layout: see `OnboardingFlow.init`.
        .task { await flow.refreshJamfCLIStatus() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "key.horizontal.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.Colors.goldBright)
                Text("Update credentials")
                    .font(Theme.Fonts.serif(22, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .font(.system(size: 18))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            HStack(spacing: 4) {
                Text("Re-register jamf-cli credentials for profile")
                // The login Verify & save writes, set when the sheet opened.
                Text(flow.profileName.isEmpty ? profileSlug : flow.profileName)
                    .foregroundStyle(Theme.Colors.goldBright)
            }
            .font(.callout)
            .foregroundStyle(Theme.Text.tertiary(contrast))
        }
        .padding(EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24))
    }

    // MARK: - Connection type

    private var connectionTypePicker: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(label: L("Connection type"))
                Picker(L("Connection type"), selection: Binding(
                    get: { flow.proConnectionType },
                    set: { flow.proConnectionType = $0 }
                )) {
                    ForEach(OnboardingFlow.ProConnectionType.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .disabled(isBusy)
                .accessibilityLabel("Connection type")
            }
        }
    }

    // MARK: - OAuth2 form

    private var oauth2Form: some View {
        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    FieldLabel(label: L("Jamf Pro URL"))
                    PNPTextField(
                        value: binding(\.jamfURL), label: L("Jamf Pro URL"),
                        placeholder: "https://example.jamfcloud.com")
                    validationLine(
                        ok: flow.isJamfURLValid,
                        text: L("Must use https:// and include a host"))
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("Client ID"))
                        PNPTextField(value: binding(\.clientID), label: L("Client ID"), mono: true)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("Client Secret"))
                        SecureSecretField(
                            label: L("Client Secret"),
                            placeholder: L("OAuth client secret"),
                            holdsSecret: flow.secretFieldHasText,
                            onTextChange: { flow.secretFieldHasText = $0 }
                        ) { data in
                            flow.setClientSecret(data)
                        }
                        .frame(height: 28)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - Platform Gateway form

    private var platformGatewayForm: some View {
        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 14) {
                GatewayRegionPicker(flow: flow)
                    .disabled(isBusy)

                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(label: L("Platform API scope"))
                    SegmentedControl(
                        selection: Binding(
                            get: { flow.platformScope },
                            set: { flow.platformScope = $0 }
                        ),
                        options: OnboardingFlow.PlatformScope.allCases.map {
                            ($0, $0.label, nil)
                        }
                    )
                    Text(OnboardingFlow.PlatformScope.caption)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.fg2)
                    FieldLabel(label: flow.platformScope.idFieldLabel)
                    PNPTextField(
                        value: binding(\.platformScopeID), label: flow.platformScope.idFieldLabel,
                        placeholder: flow.platformScope == .environment
                            ? "your-environment-id" : "your-tenant-id",
                        mono: true
                    )
                    if let problem = flow.platformScopeIDProblem {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.danger)
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("Client ID"))
                        PNPTextField(
                            value: binding(\.platformClientID), label: L("Client ID"), mono: true)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("Client Secret"))
                        SecureSecretField(
                            label: L("Client Secret"),
                            placeholder: L("Platform client secret"),
                            holdsSecret: flow.platformSecretFieldHasText,
                            onTextChange: { flow.platformSecretFieldHasText = $0 }
                        ) { data in
                            flow.setPlatformClientSecret(data)
                        }
                        .frame(height: 28)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - Jamf School form

    private var schoolForm: some View {
        Card(padding: 22) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Find your Network ID at Devices → Enroll Device(s). Generate an API key at Organization → Settings → API.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 5) {
                    FieldLabel(label: L("Jamf School URL"))
                    PNPTextField(
                        value: binding(\.schoolURL), label: L("Jamf School URL"),
                        placeholder: "https://yourorg.jamfcloud.com")
                    validationLine(
                        ok: flow.isSchoolURLValid,
                        text: L("An https:// address with a host; a trailing /api is removed"))
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("Network ID"))
                        PNPTextField(
                            value: binding(\.schoolNetworkID), label: L("Network ID"),
                            placeholder: L("Network ID"),
                            mono: true)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 5) {
                        FieldLabel(label: L("API Key"))
                        SecureSecretField(
                            label: L("API Key"),
                            placeholder: L("School API key"),
                            holdsSecret: flow.schoolAPIKeyFieldHasText,
                            onTextChange: { flow.schoolAPIKeyFieldHasText = $0 }
                        ) { data in
                            flow.setSchoolAPIKey(data)
                        }
                        .frame(height: 28)
                    }
                    .frame(maxWidth: .infinity)
                }

                SchoolPlatformFields(flow: flow)
                if let warning = Self.platformRemovalWarning(
                    platform: schoolPlatform, enabled: flow.schoolPlatformEnabled) {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Saving re-runs jamf-cli's School setup for this profile, which rebuilds it from these fields: enter all of them, Platform API included, or that access is removed.")
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var schoolResultSection: some View {
        if let error = flow.schoolConnectionError {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn, announcement: error
            ) {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if flow.schoolConnected {
            Pill(text: L("CREDENTIALS SAVED"), tone: .teal, icon: "checkmark")
                .announces(
                    [L("CREDENTIALS SAVED"), flow.schoolConfigNote]
                        .compactMap { $0 }.joined(separator: ". "))
            if let note = flow.schoolConfigNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Result / validation output

    /// One announcement for a saved attempt once its check is over: what was saved and what
    /// the banners show, which separate posts would cut off. Nil until then.
    nonisolated static func savedResult(
        saved: Bool, checking: Bool, passed: Bool, details: [String?]
    ) -> String? {
        guard saved, !checking else { return nil }
        let outcome = passed
            ? L("CREDENTIALS VERIFIED & SAVED") : L("SAVED — VALIDATION FAILED, RETRY")
        return ([outcome] + details.compactMap { $0 }).joined(separator: ". ")
    }

    @ViewBuilder
    private var resultSection: some View {
        // The pill below says what a saved attempt came to; the banners then stay quiet.
        let saidByPill = savedThisAttempt
        let spoken = Self.savedResult(
            saved: savedThisAttempt, checking: flow.isValidatingConnection,
            passed: flow.connectionValidated,
            details: [
                flow.lastError,
                flow.connectionCheck?.message(tenantLevel: flow.platformScope == .tenant),
            ])

        if let error = flow.lastError {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                announcement: saidByPill ? nil : error
            ) {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if let check = flow.connectionCheck {
            ConnectionCheckBanner(
                verdict: check, tenantLevel: flow.platformScope == .tenant,
                announced: !saidByPill)
        }

        if flow.connectionValidated {
            Pill(text: L("CREDENTIALS VERIFIED & SAVED"), tone: .teal, icon: "checkmark")
                .announces(spoken)
        } else if flow.profileRegistered {
            // Credentials were written, but validation didn't pass — keep the
            // sheet open so the operator can correct and retry.
            Pill(text: L("SAVED — VALIDATION FAILED, RETRY"), tone: .warn, icon: "exclamationmark")
                .announces(spoken)
        }

        if !flow.validationOutput.isEmpty {
            validationLog
        }
    }

    private var validationLog: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal").foregroundStyle(Theme.Colors.gold)
                        .font(.system(size: 13))
                    Mono(text: "jamf-cli config validate", size: 12, color: Theme.Colors.fg2)
                    Spacer()
                    if let exit = flow.validationExitCode {
                        Pill(text: L("EXIT \(exit)"), tone: exit == 0 ? .teal : .danger)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider().background(Theme.Colors.hairlineStrong)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(flow.validationOutput) { line in
                        Text(line.text)
                            .font(Theme.Fonts.mono(11.5))
                            .foregroundStyle(color(for: line.level))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
            .background(Theme.Colors.codeBG)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            PNPButton(
                title: flow.profileRegistered || flow.schoolConnected ? L("Close") : L("Cancel"),
                style: .neutral,
                size: .md
            ) {
                close()
            }
            .disabled(isBusy)

            Spacer()

            PNPButton(
                title: isBusy ? L("Verifying\u{2026}") : L("Verify & save"),
                icon: isBusy ? "hourglass" : "checkmark.shield",
                style: .gold,
                size: .md
            ) {
                verifyAndSave()
            }
            .disabled(!canVerify)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(isBusy ? L("Verifying") : L("Verify and save credentials"))
        }
        .padding(14)
    }

    // MARK: - State

    private var isBusy: Bool {
        flow.isRegisteringProfile || flow.isValidatingConnection || flow.isConnectingSchool
    }

    private var canVerify: Bool {
        // The Platform API scope default is set when the jamf-cli probe answers.
        guard !flow.isCheckingJamfCLI else { return false }
        if isSchool {
            return Self.canVerifySchool(
                isBusy: isBusy,
                urlValid: flow.isSchoolURLValid,
                networkID: flow.schoolNetworkID,
                hasKey: !flow.schoolAPIKey.isEmpty || flow.schoolAPIKeyFieldHasText,
                platformComplete: !flow.schoolPlatformEnabled || flow.isSchoolPlatformComplete
            )
        }
        switch flow.proConnectionType {
        case .oauth2:
            return Self.canVerifyOAuth2(
                isBusy: isBusy,
                urlValid: flow.isJamfURLValid,
                clientID: flow.clientID,
                hasSecret: !flow.clientSecret.isEmpty || flow.secretFieldHasText
            )
        case .platformGateway:
            return Self.canVerifyPlatform(
                isBusy: isBusy,
                gatewayURLValid: flow.isGatewayURLValid,
                scopeID: flow.platformScopeID,
                clientID: flow.platformClientID,
                hasSecret: !flow.platformClientSecret.isEmpty || flow.platformSecretFieldHasText
            )
        }
    }

    // MARK: - Actions

    private func prefillOnce() {
        guard !didPrefill else { return }
        didPrefill = true
        flow.profileName = profileSlug
        let stored = prefillURL.trimmingCharacters(in: .whitespacesAndNewlines)
        switch Self.form(isSchool: isSchool, authMethod: prefillAuthMethod) {
        case .school:
            Self.prefillSchool(
                flow, profile: profileSlug, url: stored, platform: schoolPlatform,
                opensPlatform: opensSchoolPlatform)
        case .platformGateway:
            flow.proConnectionType = .platformGateway
            if let url = GatewayRegion.startingURL(fromStored: prefillURL) {
                flow.gatewayURL = url
            }
        case .oauth2:
            flow.proConnectionType = .oauth2
            flow.jamfURL = stored
        }
    }

    private func verifyAndSave() {
        // Force finalization of any focused secure field before the async work
        // reads the secret. AppKit processes makeFirstResponder synchronously so
        // controlTextDidEndEditing fires before the Task body runs. (Mirrors the
        // onboarding Authenticate step and ProductConnectSheetView.)
        NSApp.keyWindow?.makeFirstResponder(nil)
        flow.lastError = nil
        // The last attempt's verdict is not this one's.
        flow.connectionCheck = nil
        savedThisAttempt = false
        if isSchool {
            // The School profile is the workspace's own (`connectSchoolAsPrimary`).
            Task {
                await flow.connectSchoolAsPrimary()
                if let check = flow.schoolPlatformCheck { onSchoolPlatformCheck?(check) }
            }
            return
        }
        Task {
            do {
                try await flow.registerJamfCLIProfile()
                savedThisAttempt = true
                // Same validation the onboarding Validate step runs. It sets
                // connectionValidated / validationExitCode / lastError itself.
                await flow.validateRegisteredProfile()
            } catch {
                flow.lastError = error.localizedDescription
            }
        }
    }

    /// Single dismissal path. Notifies the caller to re-probe connection health
    /// only when credentials were actually (re)written. Wipes any typed-but-
    /// unsubmitted secret — the register defer only runs when Verify was
    /// pressed, so a cancel would otherwise release the plaintext un-zeroed.
    private func close() {
        flow.clearAllSecrets()
        if flow.profileRegistered || flow.schoolConnected { onSaved?() }
        dismiss()
    }

    // MARK: - Small helpers

    private func validationLine(ok: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ok ? "checkmark" : "xmark")
                .font(.system(size: 9, weight: .bold))
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(ok ? Theme.Chart.tealLight : Theme.Colors.danger)
    }

    private func color(for level: CLIBridge.LogLevel) -> Color {
        switch level {
        case .info: Theme.Colors.fg2
        case .ok: Theme.Colors.ok
        case .warn: Theme.Colors.warn
        case .fail: Theme.Colors.danger
        }
    }

    private func binding(_ keyPath: ReferenceWritableKeyPath<OnboardingFlow, String>) -> Binding<String> {
        Binding(
            get: { flow[keyPath: keyPath] },
            set: { flow[keyPath: keyPath] = $0 }
        )
    }
}

#if DEBUG
#Preview("Re-authenticate: Jamf Pro") {
    ReauthenticateSheet(profileSlug: "preview").preferredColorScheme(.dark)
}

#Preview("Re-authenticate: Jamf School") {
    ReauthenticateSheet(profileSlug: "preview", isSchool: true).preferredColorScheme(.dark)
}
#endif
