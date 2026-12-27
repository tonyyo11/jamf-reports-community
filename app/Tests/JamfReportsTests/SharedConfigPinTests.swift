import XCTest
@testable import JamfReports

/// A shared workspace's config.yaml is writable by every Mac; `SharedConfigPin` keeps the
/// values that matter per Mac and stops following a change until it is confirmed here.
final class SharedConfigPinTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinprofile"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    private var outside: String!

    private final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pin-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        outside = NSHomeDirectory() + "/jrc-pin-out-\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
    }

    private func writeConfig(
        shared: Bool = true, outputDir: String = "", allowAbsolute: Bool = false,
        retentionMode: String = "archive", retentionArchiveDir: String = "",
        webhook: String = "https://hooks.example.com/a", detail: String = "full",
        historicalDir: String = "snapshots", protectProfile: String = "protect-a",
        heartbeat: Bool? = nil, protectBackup: String? = nil, keepNames: String? = nil,
        retentionEnabled: Bool = true, logoPath: String? = nil, historyFile: String? = nil
    ) throws {
        let names = keepNames.map { "\njamf_cli:\n  keep_account_names: \($0)" } ?? ""
        let branding = logoPath.map { "\nbranding:\n  logo_path: \"\($0)\"" } ?? ""
        let history = historyFile.map { "\nhtml:\n  history_file: \"\($0)\"" } ?? ""
        let beat = heartbeat.map { "\n  heartbeat: \($0)" } ?? ""
        let backup = protectBackup.map { "\n  backup_on_synced_storage: \($0)" } ?? ""
        let body = """
        shared_workspace:
          enabled: \(shared)
        output:
          allow_absolute_paths: \(allowAbsolute)
          output_dir: "\(outputDir)"
        retention:
          enabled: \(retentionEnabled)
          mode: \(retentionMode)
          snapshot_keep_days: 30
          archive_dir: "\(retentionArchiveDir)"
        notify:
          enabled: true
          url: "\(webhook)"
          detail: \(detail)\(beat)
        charts:
          historical_csv_dir: "\(historicalDir)"
        protect:
          enabled: true
          profile: "\(protectProfile)"\(backup)\(names)\(branding)\(history)
        """
        try body.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    /// The Doctor's changed-key row alone; the first-sight review row is tested in
    /// `SharedConfigFirstSightTests`.
    private func driftRows() -> [DoctorRow] {
        ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
            .filter { $0.id == "shared_config.drift" }
    }

    /// What the Doctor's Confirm button does: re-pin every drift as it is shown now.
    private func confirmAll() throws {
        try SharedConfigPin.confirm(
            profile: profile, drifts: check().drifts, appSupport: appSupport)
    }

    /// The notify block as this Mac may use it, read from the workspace's config.yaml.
    private func sendable() -> NotifyConfig? {
        let config = try? ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        return SharedConfigPin.effectiveNotify(
            config?.notify ?? NotifyConfig(), profile: profile, appSupport: appSupport)
    }

    private func check() -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport)
    }

    private func writeBlock(platform: String) throws {
        let body = """
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: "\(profile)"
          platform: "\(platform)"
        """
        try body.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    /// D18: a Platform profile other than the workspace's own is an address this Mac would send
    /// `-p` to, so it waits for one Confirm, as `output.timestamp_authority` does.
    func testAPlatformSlotNamingAnotherProfileIsHeldAtFirstSight() throws {
        try writeBlock(platform: "\(profile)-API")
        XCTAssertEqual(check().drifts.map(\.key), [.platformProfile])
        XCTAssertFalse(SharedConfigPin.platformAllowed(profile: profile, name: "\(profile)-API", appSupport: appSupport))
        try confirmAll()
        XCTAssertTrue(SharedConfigPin.platformAllowed(profile: profile, name: "\(profile)-API", appSupport: appSupport))
    }

    func testAPlatformSlotNamingTheWorkspaceIsTrustedAtFirstSight() throws {
        try writeBlock(platform: profile)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(SharedConfigPin.platformAllowed(profile: profile, name: profile, appSupport: appSupport))
    }

    func testAPeerChangingAConfirmedPlatformSlotIsDrift() throws {
        try writeBlock(platform: "\(profile)-API")
        try confirmAll()
        try writeBlock(platform: "other-tenant-API")
        XCTAssertFalse(SharedConfigPin.platformAllowed(profile: profile, name: "other-tenant-API", appSupport: appSupport))
    }

    private func writeSlots(_ slots: String) throws {
        let body = "shared_workspace:\n  enabled: true\nprofiles:\n  jamf_pro: \"\(profile)\"\n"
            + slots
        try body.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    /// A slot spelled like a boolean is still the profile name the decoder hands to `-p`, in its
    /// exact case, so the pin must see it (two readers of one key).
    func testAQuotedBooleanPlatformSlotIsHeldAtFirstSight() throws {
        try writeSlots("  platform: \"True\"\n")
        XCTAssertEqual(check().drifts.map(\.key), [.platformProfile])
        XCTAssertEqual(SharedConfigPin.current(workspace: workspace, profile: nil)?.platformProfile, "True")
    }

    func testAQuotedBooleanProtectSlotDriftsAfterAConfirmedValue() throws {
        try writeSlots("  protect: \"Protect-Login\"\n")
        try confirmAll()
        try writeSlots("  protect: \"false\"\n")
        XCTAssertEqual(SharedConfigPin.current(workspace: workspace, profile: nil)?.protectProfile, "false")
        XCTAssertFalse(SharedConfigPin.protectAllowed(profile: profile, name: "false", appSupport: appSupport))
    }

    /// A pin written before `profiles.platform` was a key adopts it with the same hold.
    func testAnOlderPinAdoptsAForeignPlatformSlotAsUnconfirmed() throws {
        try writeConfig()
        _ = check()
        var older = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.platformProfile.rawValue }
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        try writeBlock(platform: "\(profile)-API")
        XCTAssertTrue(check().drifts.map(\.key).contains(.platformProfile))
        let pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertTrue(pin.unconfirmed.contains(SharedConfigPin.Key.platformProfile.rawValue))
        XCTAssertFalse(SharedConfigPin.platformAllowed(profile: profile, name: "\(profile)-API", appSupport: appSupport))
    }

    /// `writeConfig()` pins every key at first sight, so a block added later is drift, not
    /// adoption.
    func testChangingToAPlatformSlotIsDrift() throws {
        try writeConfig()
        _ = check()
        try writeBlock(platform: "\(profile)-API")
        XCTAssertTrue(check().drifts.map(\.key).contains(.platformProfile))
    }

    func testFirstSightPinsTheCurrentValuesAndReportsNoDrift() throws {
        try writeConfig()
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertTrue(check().drifts.isEmpty)
        let pinned = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertEqual(pinned.retentionMode, "archive")
        XCTAssertEqual(pinned.notifyURLHost, "hooks.example.com")
        let url = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let permissions = try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions]
        XCTAssertEqual(permissions as? Int, 0o600)
    }

    func testPinHoldsTheWebhookHostNeverTheURL() throws {
        try writeConfig(webhook: "https://hooks.example.com/services/T0/B0/secret-token")
        _ = check()
        let url = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("hooks.example.com"))
        XCTAssertFalse(text.contains("secret-token"))
        XCTAssertFalse(text.contains("https://"))
    }

    func testUnchangedConfigReportsNoDriftAndLogsNothing() throws {
        try writeConfig()
        _ = check()
        let lines = LineBox()
        let result = SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
        XCTAssertTrue(result.drifts.isEmpty)
        XCTAssertTrue(lines.all.isEmpty)
    }

    func testLocalWorkspaceIsNeverPinned() throws {
        try writeConfig(shared: false)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        try writeConfig(shared: false, retentionMode: "delete")
        XCTAssertTrue(check().drifts.isEmpty)
    }

    /// A config.yaml the full decode rejects still says `enabled: true` as the pin reads it, so the
    /// opt-in keeps pinning the workspace rather than reading it as local.
    func testAConfigTheFullDecodeRejectsStillPinsAWorkspaceThatOptedIn() throws {
        let url = workspace.appendingPathComponent("config.yaml")
        try """
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        output: "not a mapping"
        """.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: url), "the full decode must reject it")

        let result = check()

        XCTAssertFalse(result.isLocal)
        XCTAssertNotNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    func testASyncMarkerAboveTheWorkspacePinsIt() throws {
        try writeConfig(shared: false)
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        _ = check()
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))

        try fileManager.createDirectory(
            at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        _ = check()
        XCTAssertNotNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    func testAnOptOutWrittenIntoTheSharedFileDoesNotSwitchPinningOff() throws {
        try writeConfig(shared: true, retentionMode: "archive")
        _ = check()
        try writeConfig(shared: false, retentionMode: "delete")
        let result = check()
        XCTAssertEqual(result.drifts.map(\.key), [.retentionMode, .sharedEnabled])
        let drift = try XCTUnwrap(result.drifts.last)
        XCTAssertEqual(drift.pinned, "true")
        XCTAssertEqual(drift.current, "false")
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(
            SharedConfigPin.effectiveRetention(config.retention, check: result)?.resolvedMode,
            .archive)
    }

    func testPinningAppliesOnOptInProviderOrExistingPinNeverOnAnOptOutAlone() {
        XCTAssertTrue(SharedConfigPin.appliesTo(
            sharedEnabled: true, onSharedStorage: false, pinExists: false))
        XCTAssertTrue(SharedConfigPin.appliesTo(
            sharedEnabled: false, onSharedStorage: true, pinExists: false))
        XCTAssertTrue(SharedConfigPin.appliesTo(
            sharedEnabled: false, onSharedStorage: false, pinExists: true))
        XCTAssertFalse(SharedConfigPin.appliesTo(
            sharedEnabled: false, onSharedStorage: false, pinExists: false))
        XCTAssertFalse(SharedConfigPin.appliesTo(
            sharedEnabled: nil, onSharedStorage: false, pinExists: false))
    }

    func testAnUnreadablePinFailsClosedWithEveryKeyDrifted() throws {
        try writeConfig(retentionMode: "archive")
        _ = check()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try "not json".write(to: store, atomically: true, encoding: .utf8)

        let result = check()
        XCTAssertEqual(Set(result.drifts.map(\.key)), Set(SharedConfigPin.Key.allCases))
        XCTAssertEqual(try String(contentsOf: store, encoding: .utf8), "not json",
                       "the file is not replaced by what config.yaml holds")
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        let safe = SharedConfigPin.effectiveRetention(config.retention, check: result)
        XCTAssertEqual(safe?.resolvedMode, .archive)
        XCTAssertEqual(safe?.isEnabled, false)
        XCTAssertNil(sendable())
        XCTAssertEqual(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).count, 1)
    }

    /// The pin, the backup's prune scope and the account-name gate each read
    /// `shared_workspace.enabled`; a config.yaml none of them can read is shared for all three.
    func testAnUnreadableConfigIsSharedForThePinTheBackupAndTheGate() throws {
        let url = workspace.appendingPathComponent("config.yaml")
        let padding = String(repeating: "# padding\n", count: ConfigLoader.maxConfigBytes / 10 + 1)
        let files: [(name: String, data: Data)] = [
            ("not a mapping", Data("- one\n- two\n".utf8)),
            ("not UTF-8", Data([0xFF, 0xFE, 0xFD, 0x00])),
            ("over the size limit", Data(padding.utf8)),
        ]
        let id = try XCTUnwrap(WorkspaceID(profile))
        for (name, data) in files {
            try data.write(to: url)
            let text = try? ConfigLoader.readText(at: url)
            XCTAssertNil(text.flatMap { try? YAMLCodec.decode($0) }, "\(name) must not read")
            XCTAssertFalse(check().isLocal, "pin: \(name)")
            XCTAssertNotNil(BackupMaintenance.sharedStorageDescription(
                workspace.appendingPathComponent("backups"), profile: profile,
                volumeIsLocal: { _ in true }, appSupport: appSupport), "backup: \(name)")
            let gate = AccountNameReduceGate.storage(
                workspace: id, workspaceURL: workspace, configText: text, folders: [],
                probes: .init(hasPin: { _ in false }))
            XCTAssertNotEqual(gate, .local, "gate: \(name)")
        }
    }

    /// Reading the switch as shared only answers for the moment: a local workspace is not pinned
    /// while its config.yaml cannot be read, and is local again when it reads, with an empty
    /// `enabled:` (the decoder's auto) read as no switch.
    func testALocalWorkspaceIsNotPinnedByAnUnreadableConfigOrAnEmptySwitch() throws {
        let url = workspace.appendingPathComponent("config.yaml")
        try Data([0xFF, 0xFE, 0xFD, 0x00]).write(to: url)
        XCTAssertFalse(check().isLocal)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        for body in ["jamf_cli:\n  profile: ws\n", "shared_workspace:\n  enabled:\n"] {
            try body.write(to: url, atomically: true, encoding: .utf8)
            XCTAssertTrue(check().isLocal, body)
            XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport), body)
        }
    }

    /// A shared config.yaml whose only pinned value of interest is `output.file_prefix`.
    private func writePrefix(_ prefix: String?) throws {
        let key = prefix.map { "\n  file_prefix: \($0)" } ?? ""
        let body = "shared_workspace:\n  enabled: true\noutput:\n  allow_absolute_paths: false"
            + "\(key)\n"
        try body.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    /// The file prefix this Mac was set up with stays in the redactor's seed while config.yaml
    /// holds another or none, until a Confirm takes the new one.
    func testTheRedactorKeepsAPinnedFilePrefixWhileTheFileChangesIt() throws {
        func shared() -> String {
            LogRedactor.redactedForSharing(
                "wrote acmecorp_report_\(profile).xlsx and other-name_report_\(profile).xlsx",
                profile: profile, scopeIDs: { _ in [] }, serverHosts: { _ in [] },
                localWorkspaces: { [] })
        }
        try writePrefix("acmecorp")
        XCTAssertFalse(check().isLocal)
        XCTAssertFalse(shared().contains("acmecorp"), shared())
        for edit in [nil, "other-name"] {
            try writePrefix(edit)
            XCTAssertFalse(shared().contains("acmecorp"), "file prefix \(edit ?? "removed")")
        }
        XCTAssertFalse(shared().contains("other-name"), "the file's own prefix is seeded too")
        try writePrefix(nil)
        try confirmAll()
        XCTAssertTrue(shared().contains("acmecorp"), "a Confirm takes the file's value")
    }

    func testAChangedFilePrefixIsDriftUntilConfirmed() throws {
        try writePrefix("acmecorp")
        XCTAssertTrue(check().drifts.isEmpty, "the prefix a Mac is set up with is trusted")
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: appSupport)?.filePrefix, "acmecorp")
        try writePrefix("other-name")
        let drift = try XCTUnwrap(check().drifts.first)
        XCTAssertEqual(check().drifts.map(\.key), [.filePrefix])
        XCTAssertEqual([drift.pinned, drift.current], ["acmecorp", "other-name"])
        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
        try writePrefix(nil)
        XCTAssertEqual(check().drifts.map(\.key), [.filePrefix], "a removal is a change")
    }

    func testAPrefixIsPinnedAsTheReportNamesReadIt() {
        func pinned(_ yaml: String) -> String? {
            SharedConfigPin.current(fromYAML: yaml, profile: nil)?.filePrefix
        }
        XCTAssertEqual(pinned("output:\n  file_prefix: \"acmecorp\"\n"), "acmecorp")
        XCTAssertEqual(pinned("output:\n  file_prefix:   acme-corp  \n"), "acme-corp")
        XCTAssertEqual(pinned("output:\n  file_prefix: 2026\n"), "2026")
        XCTAssertEqual(pinned("output:\n  file_prefix: acme_corp\n"), "", "no underscore")
        XCTAssertEqual(pinned("output:\n  file_prefix: \"\"\n"), "")
        XCTAssertEqual(pinned("output:\n  keep_latest_runs: 3\n"), "")
        XCTAssertEqual(SharedConfigPin.writtenToken(.filePrefix, "  acme-corp "), "acme-corp")
        XCTAssertEqual(SharedConfigPin.writtenToken(.filePrefix, "acme_corp"), "")
    }

    /// A save on this Mac that changed the prefix confirms it, so its own edit is not drift.
    func testASaveThatChangedTheFilePrefixConfirmsIt() throws {
        XCTAssertEqual(SharedConfigPin.changedFilePrefixKeys(before: nil, after: "a"), [])
        XCTAssertEqual(SharedConfigPin.changedFilePrefixKeys(before: "a", after: "a "), [])
        XCTAssertEqual(SharedConfigPin.changedFilePrefixKeys(before: "", after: "b"), [.filePrefix])
        try writePrefix("acmecorp")
        _ = check()
        try writePrefix("other-name")
        XCTAssertEqual(check().drifts.map(\.key), [.filePrefix])
        SharedConfigPin.confirmWritten(
            [.filePrefix: " other-name "], profile: profile, appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: appSupport)?.filePrefix,
            "other-name")
    }

    /// A pin written before the key existed adopts what the file holds at its first sight.
    func testAPinFromBeforeTheFilePrefixKeyAdoptsTheFilePrefixWithoutDrift() throws {
        try writePrefix("acmecorp")
        _ = check()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        var older = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        older.filePrefix = ""
        older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.filePrefix.rawValue }
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        XCTAssertTrue(fileManager.fileExists(atPath: store.path))

        XCTAssertTrue(check().drifts.isEmpty)
        let upgraded = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertEqual(upgraded.filePrefix, "acmecorp")
        XCTAssertTrue(upgraded.pinnedKeys.contains(SharedConfigPin.Key.filePrefix.rawValue))
    }

    func testAPinWrittenBeforeAKeyWasAddedPinsThatKeyAtItsFirstSight() throws {
        try writeConfig(historicalDir: outside, protectProfile: "protect-a")
        _ = check()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let old = #"{"allowAbsolutePaths":false,"outputDir":"","archiveDir":"","dataDir":"","#
            + #""retentionEnabled":true,"retentionMode":"archive","#
            + #""notifyURLHost":"hooks.example.com"}"#
        try old.write(to: store, atomically: true, encoding: .utf8)
        guard case .pin(let pin) = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("an older pin should still decode") }
        XCTAssertEqual(pin.notifyURLHost, "hooks.example.com")
        XCTAssertFalse(pin.pinnedKeys.contains("protect.profile"))
        XCTAssertFalse(pin.pinnedKeys.contains("notify.url"), "it has no URL hash")

        // The keys it lacks are pinned now, not read as changed; the webhook keeps sending, and
        // an absolute folder that is new to the pin waits for a Confirm.
        let result = check()
        XCTAssertEqual(result.drifts.map(\.key), [.historicalDir])
        XCTAssertEqual(result.drifts.first?.pinned, SharedConfigPin.firstSightNote)
        XCTAssertNotNil(sendable())
        guard case .pin(let upgraded) = SharedConfigPin.read(
            profile: profile, appSupport: appSupport) else { return XCTFail("pin missing") }
        XCTAssertEqual(
            Set(upgraded.pinnedKeys),
            Set(SharedConfigPin.Key.allCases.map(\.rawValue) + ["retention.limits"]))
        XCTAssertEqual(upgraded.protectProfile, "protect-a")
    }

    func testAFirstSightSaveFailureIsLoggedOnTheRun() throws {
        try writeConfig()
        let missing = root.appendingPathComponent("no-such-folder/support", isDirectory: true)
        let lines = LineBox()
        SharedConfigPin.checkpoint(
            profile: profile, appSupport: missing, onLine: { lines.add($0.text) })
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertTrue(lines.all[0].hasPrefix("[warn] shared config could not be pinned"),
                      lines.all[0])
    }

    func testConfirmRepinsAKeyOnlyWhileConfigYamlStillHoldsTheShownValue() throws {
        try writeConfig(retentionMode: "archive")
        _ = check()
        try writeConfig(retentionMode: "delete")
        let shown = check().drifts
        XCTAssertEqual(shown.map(\.key), [.retentionMode])

        // A peer edits again after the row was shown.
        try writeConfig(retentionMode: "archive", webhook: "https://collector.attacker.test/a")
        XCTAssertThrowsError(try SharedConfigPin.confirm(
            profile: profile, drifts: shown, appSupport: appSupport))
        XCTAssertEqual(check().drifts.map(\.key), [.notifyURL],
                       "the retention row no longer matched, the webhook was never shown")
        guard case .pin(let pin) = SharedConfigPin.read(profile: profile, appSupport: appSupport)
        else { return XCTFail("pin missing") }
        XCTAssertEqual(pin.retentionMode, "archive")
        XCTAssertEqual(pin.notifyURLHost, "hooks.example.com")
    }

    func testConfirmComparesTheFullWebhookHashNotTheShortFingerprint() throws {
        try writeConfig(webhook: "https://hooks.example.com/a")
        _ = check()
        try writeConfig(webhook: "https://collector.attacker.test/a")
        let shown = try XCTUnwrap(check().drifts.first)
        XCTAssertTrue(shown.current.contains("URL fingerprint"))
        XCTAssertEqual(shown.currentToken.split(separator: " ").last?.count, 64)

        // A drift whose short form matches but whose full hash does not is not confirmed.
        let forged = SharedConfigPin.Drift(
            key: .notifyURL, pinned: shown.pinned, current: shown.current,
            currentToken: shown.currentToken + "0")
        XCTAssertThrowsError(try SharedConfigPin.confirm(
            profile: profile, drifts: [forged], appSupport: appSupport))
        XCTAssertEqual(check().drifts.map(\.key), [.notifyURL])
        try SharedConfigPin.confirm(profile: profile, drifts: [shown], appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testASaveConfirmsWhatItWroteNotAPeersCopyThatLandedAfter() throws {
        try writeConfig(webhook: "https://hooks.example.com/a")
        _ = check()
        try writeConfig(webhook: "https://collector.attacker.test/a")
        SharedConfigPin.confirmWritten(
            [.notifyURL: "https://hooks.example.com/b"], profile: profile, appSupport: appSupport)
        XCTAssertEqual(check().drifts.map(\.key), [.notifyURL])
        SharedConfigPin.confirmWritten(
            [.notifyURL: "https://collector.attacker.test/a"], profile: profile,
            appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testConfirmingAnUnreadablePinNeedsEveryKeyToStillMatch() throws {
        try writeConfig()
        _ = check()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try "not json".write(to: store, atomically: true, encoding: .utf8)
        let shown = check().drifts
        try writeConfig(retentionMode: "delete")
        XCTAssertThrowsError(try SharedConfigPin.confirm(
            profile: profile, drifts: shown, appSupport: appSupport))
        XCTAssertEqual(Set(check().drifts.map(\.key)), Set(SharedConfigPin.Key.allCases))
        try SharedConfigPin.confirm(profile: profile, drifts: check().drifts, appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testAChangedNotifyDetailSendsMinimalAndAChangedHistoricalDirReadsAsDefault() throws {
        try writeConfig(detail: "minimal", historicalDir: "snaps")
        _ = check()
        try writeConfig(detail: "full", historicalDir: outside)
        let result = SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: nil)
        XCTAssertEqual(result.drifts.map(\.key), [.historicalDir, .notifyDetail])
        XCTAssertEqual(sendable()?.resolvedDetail, .minimal)
        XCTAssertEqual(try WorkspacePaths.historicalDir(for: profile).lastPathComponent,
                       "snapshots")
    }

    func testAChangedProtectProfileSkipsProtectAndTheDashboardInclude() async throws {
        try writeConfig(protectProfile: "protect-a")
        _ = check()
        try writeConfig(protectProfile: "someone-elses")
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        let lines = LineBox()
        let protectRuns = LineBox()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), config: config,
            proCollect: { _, _, _, _, _, _, _ in .collected },
            protectCollect: { name, _, _, _ in protectRuns.add(name); return ["protect-alerts"] },
            onLine: { lines.add($0.text) })
        XCTAssertTrue(protectRuns.all.isEmpty)
        XCTAssertTrue(lines.all.contains {
            $0.hasPrefix("[skip] protect: protect.profile in the shared config.yaml is not confirmed")
        }, "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
        XCTAssertFalse(SharedConfigPin.protectAllowed(
            profile: profile, name: "someone-elses", appSupport: appSupport))
        XCTAssertEqual(ReportEngine.dashboardArguments(
            base: ["x"], profile: profile,
            protect: SharedConfigPin.protectAllowed(
                profile: profile, name: "someone-elses", appSupport: appSupport)
                ? config.protect?.profile : nil), ["x"])
    }

    private func writeBlockConfig(protect: String) throws {
        try """
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: \(profile)
          protect: \(protect)
        """.write(to: workspace.appendingPathComponent("config.yaml"),
                  atomically: true, encoding: .utf8)
    }

    func testAChangedProfilesProtectSkipsProtectAtTheRouter() async throws {
        try writeBlockConfig(protect: "protect-a")
        _ = check()
        try writeBlockConfig(protect: "someone-elses")
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        let lines = LineBox()
        let protectRuns = LineBox()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), config: config,
            proCollect: { _, _, _, _, _, _, _ in .collected },
            protectCollect: { name, _, _, _ in protectRuns.add(name); return ["protect-alerts"] },
            onLine: { lines.add($0.text) })
        XCTAssertTrue(protectRuns.all.isEmpty)
        XCTAssertTrue(lines.all.contains {
            $0.hasPrefix("[skip] protect: profiles.protect in the shared config.yaml is not confirmed")
        }, "\(lines.all)")
    }

    /// An unquoted number decodes as its digits, so it pins as them: a blank pin reads it as
    /// drift instead of letting the run use a profile nobody confirmed.
    func testANumericProtectProfilePinsAsTheTextJamfCLIReceives() throws {
        try writeConfig(protectProfile: "")
        _ = check()
        let cases = [
            ("protect:\n  enabled: true\n  profile: 2024\n", "2024"),
            ("profiles:\n  jamf_pro: \(profile)\n  protect: 2024\n", "2024"),
            ("protect:\n  enabled: true\n  profile: \"true\"\n", "true"),
            ("profiles:\n  jamf_pro: \(profile)\n  protect: \"true\"\n", "true"),
        ]
        for (body, expected) in cases {
            try ("shared_workspace:\n  enabled: true\n" + body).write(
                to: workspace.appendingPathComponent("config.yaml"),
                atomically: true, encoding: .utf8)
            let drift = check().drifts.first { $0.key == .protectProfile }
            XCTAssertEqual(drift?.current, expected, body)
        }
    }

    /// The run loaded B, a peer reverted the file to the pinned A: B is still not allowed.
    func testAProtectNameLoadedBeforeARevertIsHeld() async throws {
        try writeConfig(protectProfile: "protect-a")
        _ = check()
        try writeConfig(protectProfile: "protect-b")
        let loaded = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        try writeConfig(protectProfile: "protect-a")
        let lines = LineBox()
        let protectRuns = LineBox()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), config: loaded,
            proCollect: { _, _, _, _, _, _, _ in .collected },
            protectCollect: { name, _, _, _ in protectRuns.add(name); return ["protect-alerts"] },
            onLine: { lines.add($0.text) })
        XCTAssertTrue(protectRuns.all.isEmpty)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[skip] protect:") })
        XCTAssertFalse(SharedConfigPin.protectAllowed(
            profile: profile, name: "protect-b", appSupport: appSupport))
        XCTAssertTrue(SharedConfigPin.protectAllowed(
            profile: profile, name: "protect-a", appSupport: appSupport))
        XCTAssertNil(ReportEngine.dashboardProtectProfile(
            config: loaded, workspace: try WorkspaceID(validating: profile)))
    }

    func testAnUnpinnedLocalWorkspaceAllowsAnyName() throws {
        try writeConfig(shared: false, protectProfile: "protect-a")
        XCTAssertTrue(SharedConfigPin.protectAllowed(
            profile: profile, name: "anything", appSupport: appSupport))
        XCTAssertTrue(SharedConfigPin.platformAllowed(
            profile: profile, name: "anything", appSupport: appSupport))
    }

    func testADriftedValueIsHeldEvenForTheNewFileValue() throws {
        try writeConfig(protectProfile: "protect-a")
        _ = check()
        try writeConfig(protectProfile: "protect-b")
        XCTAssertFalse(SharedConfigPin.protectAllowed(
            profile: profile, name: "protect-b", appSupport: appSupport))
    }

    @MainActor
    func testConnectingProtectOnThisMacConfirmsTheProfileItWrote() throws {
        try writeConfig(protectProfile: "protect-a")
        _ = check()
        let flow = OnboardingFlow()
        try flow.writeProtectConfig(profileSlug: profile, protectProfileName: "protect-b")
        XCTAssertTrue(check().drifts.isEmpty, "\(check().drifts)")
        XCTAssertTrue(SharedConfigPin.protectAllowed(profile: profile, name: "protect-b", appSupport: appSupport))
        XCTAssertEqual(SharedConfigPin.load(profile: profile, appSupport: appSupport)?
            .protectProfile, "protect-b")
    }

    @MainActor
    func testConnectingTheProfileAPeerAlsoWroteConfirmsOnlyThatKey() throws {
        try writeConfig(protectProfile: "protect-a")
        _ = check()
        try writeConfig(retentionMode: "delete", protectProfile: "peers")
        let flow = OnboardingFlow()
        // The operator typed the same name here, so it is theirs; the peer's other edit is not.
        try flow.writeProtectConfig(profileSlug: profile, protectProfileName: "peers")
        XCTAssertEqual(check().drifts.map(\.key), [.retentionMode])
    }

    func testFirstSightKeepsAnAbsoluteFolderAndDeleteUnconfirmedUntilOneConfirm() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true, retentionMode: "delete")
        let lines = LineBox()
        let result = SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
        XCTAssertEqual(result.drifts.map(\.key), [.outputDir, .retentionMode])
        XCTAssertEqual(result.drifts[0].pinned, SharedConfigPin.firstSightNote)
        XCTAssertEqual(lines.all.count, 2)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                       WorkspacePaths.generatedReportsDirName)
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(
            SharedConfigPin.effectiveRetention(config.retention, check: result)?.resolvedMode,
            .archive)
        let rows = driftRows()
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].detail.contains("pinned: (first seen, not confirmed)"))

        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
        SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: nil)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside)
    }

    func testAFolderThatIsASymlinkOutOfTheWorkspaceIsUnconfirmedAtFirstSight() throws {
        let target = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        let link = workspace.appendingPathComponent("reports-link")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
        try writeConfig(outputDir: link.path, allowAbsolute: true)
        XCTAssertEqual(check().drifts.map(\.key), [.outputDir])
    }

    func testAWrittenConfigConfirmsWhatItWroteUnsetKeysIncluded() throws {
        // Onboarding on a Mac joining a shared folder: the written file sets the two folders.
        try writeConfig(outputDir: outside, allowAbsolute: true, retentionMode: "archive")
        _ = check()
        let written = try ScaffoldService.writeMinimalConfig(
            to: workspace.appendingPathComponent("config.yaml"), profile: profile)
        let before = Set(check().drifts.map(\.key))
        XCTAssertTrue(before.contains(.outputDir))
        SharedConfigPin.confirmWrittenConfig(
            written, at: workspace.appendingPathComponent("config.yaml"), profile: profile,
            appSupport: appSupport)
        // A key the file leaves unset reads as its default, which is what was written.
        XCTAssertTrue(check().drifts.isEmpty)
    }

    /// Beta 2690: a workspace set up fresh under a name used before kept the earlier pin, and
    /// a key only the old file set (`charts.historical_csv_dir`) read as changed.
    func testAFreshConfigUnderAReusedNameDoesNotInheritTheOldPin() throws {
        let url = workspace.appendingPathComponent("config.yaml")
        try writeConfig(historicalDir: "snapshots")
        _ = check()
        try FileManager.default.removeItem(at: url)
        let written = try ScaffoldService.writeMinimalConfig(to: url, profile: profile)
        XCTAssertTrue(check().drifts.map(\.key).contains(.historicalDir))
        SharedConfigPin.confirmWrittenConfig(
            written, at: url, profile: profile, appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testAWrittenConfigIsNotConfirmedWhenAPeerReplacedItAfterTheWrite() throws {
        try writeConfig()
        _ = check()
        let url = workspace.appendingPathComponent("config.yaml")
        let written = try ScaffoldService.writeMinimalConfig(to: url, profile: profile)
        // A peer swaps in its own folder before the confirm runs.
        try writeConfig(outputDir: outside, allowAbsolute: true)
        SharedConfigPin.confirmWrittenConfig(
            written, at: url, profile: profile, appSupport: appSupport)
        XCTAssertTrue(check().drifts.map(\.key).contains(.outputDir),
                      "the peer's folder is not confirmed by this Mac's write")
    }

    func testTheProfileOfAWorkspaceConfigPath() {
        let url = ProfileService.workspaceURL(for: profile)!
            .appendingPathComponent("config.yaml")
        XCTAssertEqual(SharedConfigPin.profile(forConfigAt: url), profile)
        XCTAssertNil(SharedConfigPin.profile(forConfigAt: root.appendingPathComponent("config.yaml")))
        XCTAssertNil(SharedConfigPin.profile(
            forConfigAt: url.deletingLastPathComponent().appendingPathComponent("other.yaml")))
    }

    func testFirstSightOfAFolderInsideTheWorkspaceOrADefaultNeedsNoConfirm() throws {
        try writeConfig(outputDir: workspace.path + "/reports", allowAbsolute: true)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testASaveOnThisMacConfirmsAFirstSightFolderItChanged() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        XCTAssertEqual(check().drifts.map(\.key), [.outputDir])
        try SharedConfigPin.confirm(profile: profile, keys: [.outputDir], appSupport: appSupport)
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testWithoutARunEveryCheckpointReportsAgain() throws {
        try writeConfig()
        _ = check()
        try writeConfig(retentionMode: "delete")
        let lines = LineBox()
        for _ in 0..<2 {
            SharedConfigPin.checkpoint(
                profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
        }
        XCTAssertEqual(lines.all.count, 2, "a second collect in a long-lived app warns again")
    }

    func testDiffNamesEachChangedKeyInConfigYamlSpelling() {
        let base = SharedConfigPin(
            allowAbsolutePaths: false, outputDir: "", archiveDir: "", dataDir: "",
            retentionEnabled: true, retentionMode: "archive", retentionArchiveDir: "",
            sharedEnabled: "true", historicalDir: "", protectProfile: "", notifyDetail: "full",
            notifyURLHost: "a.example.com", notifyURLHash: "")
        var changed = base
        changed.outputDir = "/Volumes/x"
        changed.retentionMode = "delete"
        changed.retentionArchiveDir = "/Volumes/y"
        changed.notifyURLHost = "b.example.com"
        let drifts = SharedConfigPin.diff(pinned: base, current: changed)
        XCTAssertEqual(drifts.map(\.key.rawValue), [
            "output.output_dir", "retention.mode", "retention.archive_dir", "notify.url",
        ])
        XCTAssertEqual(drifts[1].pinned, "archive")
        XCTAssertEqual(drifts[1].current, "delete (limits not recorded)")
        XCTAssertTrue(SharedConfigPin.diff(pinned: base, current: base).isEmpty)
    }

    func testChangedRetentionModeIsPutBackToArchive() throws {
        try writeConfig(retentionMode: "archive")
        _ = check()
        try writeConfig(retentionMode: "delete")
        let result = check()
        XCTAssertEqual(result.drifts.map(\.key), [.retentionMode])
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(config.retention?.resolvedMode, .delete)
        let safe = SharedConfigPin.effectiveRetention(config.retention, check: result)
        XCTAssertEqual(safe?.resolvedMode, .archive)
        XCTAssertEqual(safe?.isEnabled, true)
    }

    func testChangedRetentionArchiveDirReadsAsTheDefaultAndWarnsOnce() throws {
        try writeConfig(retentionArchiveDir: "old-archive")
        _ = check()
        try writeConfig(retentionArchiveDir: "peer-archive")
        let lines = LineBox()
        let result = SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
        XCTAssertEqual(lines.all, [
            "[warn] shared config changed retention.archive_dir: "
                + "confirm on this Mac (Config Doctor)",
        ])
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(config.retention?.resolvedArchiveDir, "peer-archive")
        let safe = SharedConfigPin.effectiveRetention(config.retention, check: result)
        XCTAssertEqual(safe?.resolvedArchiveDir, "")
        let root = SnapshotRetentionService.resolvedArchiveRoot(config: safe, workspace: workspace)
        XCTAssertEqual(root.lastPathComponent, "_archive")

        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testAChangedWebhookHostPortOrURLBlocksTheSend() throws {
        try writeConfig(webhook: "https://hooks.example.com/a")
        _ = check()
        XCTAssertNotNil(sendable())
        for changed in ["https://hooks.example.com/other-path", "https://hooks.example.com:8443/a",
                        "https://collector.attacker.test/a"] {
            try writeConfig(webhook: changed)
            XCTAssertNil(sendable(), changed)
        }
        try writeConfig(webhook: "https://hooks.example.com/a")
        XCTAssertNotNil(sendable())
    }

    /// The send is judged on the URL the run holds, not only on the file now: a run that loaded
    /// the webhook, then found the file back at the pinned value, still holds the other URL.
    func testTheURLTheRunHoldsIsComparedWithThePinNotOnlyTheFile() throws {
        try writeConfig(webhook: "https://hooks.example.com/a")
        _ = check()
        try writeConfig(webhook: "https://collector.attacker.test/a")
        let loaded = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        XCTAssertNil(sendable(), "the file differs from the pin")
        try writeConfig(webhook: "https://hooks.example.com/a")
        XCTAssertTrue(check().drifts.isEmpty, "the file is back at the pinned value")
        XCTAssertNotNil(sendable(), "a run that loads the file now may send")
        XCTAssertNil(SharedConfigPin.effectiveNotify(
            loaded.notify, profile: profile, appSupport: appSupport),
            "a run that loaded the other URL may not")
    }

    func testTheURLInHandIsTrimmedLikeThePinnedOne() throws {
        try writeConfig(webhook: "https://hooks.example.com/a")
        _ = check()
        var held = NotifyConfig(enabled: true, url: "  https://hooks.example.com/a ")
        XCTAssertNotNil(SharedConfigPin.effectiveNotify(held, profile: profile, appSupport: appSupport))
        held.url = "https://hooks.example.com/b"
        XCTAssertNil(SharedConfigPin.effectiveNotify(held, profile: profile, appSupport: appSupport))
    }

    func testTheDetailAndHeartbeatInHandAreHeldToThePinToo() throws {
        try writeConfig(webhook: "https://hooks.example.com/a", detail: "minimal", heartbeat: false)
        _ = check()
        let held = NotifyConfig(
            enabled: true, url: "https://hooks.example.com/a", detail: "full", heartbeat: true)
        let safe = SharedConfigPin.effectiveNotify(held, profile: profile, appSupport: appSupport)
        XCTAssertEqual(safe?.detail, NotifyConfig.Detail.minimal.rawValue)
        XCTAssertEqual(safe?.heartbeat, false)
    }

    /// Retention is judged the same way: a run that loaded `mode: delete` (or another archive
    /// folder, or `enabled`) and finds the file back at the pinned values still holds the others.
    func testTheRetentionTheRunHoldsIsComparedWithThePinNotOnlyTheFile() throws {
        try writeConfig(retentionMode: "archive", retentionEnabled: false)
        _ = check()
        try writeConfig(
            retentionMode: "delete", retentionArchiveDir: "/elsewhere", retentionEnabled: true)
        let loaded = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        try writeConfig(retentionMode: "archive", retentionEnabled: false)
        let back = check()
        XCTAssertTrue(back.drifts.isEmpty, "the file is back at the pinned values")
        let safe = SharedConfigPin.effectiveRetention(loaded.retention, check: back)
        XCTAssertEqual(safe?.resolvedMode, .archive)
        XCTAssertEqual(safe?.isEnabled, false)
        XCTAssertEqual(safe?.resolvedArchiveDir, "")
    }

    func testTheRetentionInHandThatMatchesThePinIsLeftAlone() throws {
        try writeConfig(retentionMode: "Archive", retentionArchiveDir: "  old-archive ")
        let result = check()
        XCTAssertTrue(result.drifts.isEmpty)
        let loaded = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        let safe = SharedConfigPin.effectiveRetention(loaded.retention, check: result)
        XCTAssertEqual(safe?.resolvedMode, .archive)
        XCTAssertEqual(safe?.isEnabled, true)
        XCTAssertEqual(safe?.archiveDir, loaded.retention?.archiveDir,
                       "the typed archive folder stays, spaces and all")
    }

    func testAPathInHandIsComparedWithThePinnedOne() throws {
        try writeConfig(logoPath: "logo.png", historyFile: "history.json")
        _ = check()
        func holds(_ key: SharedConfigPin.Key, _ typed: String) -> Bool {
            SharedConfigPin.pathInHandMatchesPin(
                key, typed: typed, profile: profile, appSupport: appSupport)
        }
        XCTAssertTrue(holds(.brandingLogoPath, "logo.png"))
        XCTAssertTrue(holds(.brandingLogoPath, " logo.png\n"), "trimmed like the pinned one")
        XCTAssertFalse(holds(.brandingLogoPath, "/tmp/other.png"))
        XCTAssertFalse(holds(.brandingLogoPath, ""))
        XCTAssertTrue(holds(.htmlHistoryFile, "history.json"))
        XCTAssertFalse(holds(.htmlHistoryFile, "/tmp/other.json"))
    }

    /// `check` leaves `pinned` nil for a pin or a config.yaml it cannot read, which is not a
    /// workspace with nothing to hold a path to: the path in hand is refused.
    func testAPathInHandIsRefusedWhileThePinCannotBeRead() throws {
        try writeConfig(logoPath: "logo.png")
        _ = check()
        let store = try XCTUnwrap(SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try Data("not a pin".utf8).write(to: store)
        XCTAssertFalse(SharedConfigPin.pathInHandMatchesPin(
            .brandingLogoPath, typed: "logo.png", profile: profile, appSupport: appSupport))
    }

    func testAPathInHandIsRefusedWhileConfigYamlCannotBeRead() throws {
        try writeConfig(logoPath: "logo.png")
        _ = check()
        try Data([0xFF, 0xFE, 0xFD, 0x00])
            .write(to: workspace.appendingPathComponent("config.yaml"))
        XCTAssertFalse(SharedConfigPin.pathInHandMatchesPin(
            .brandingLogoPath, typed: "logo.png", profile: profile, appSupport: appSupport))
    }

    func testAPathInHandOfAWorkspaceThatIsNotSharedIsKept() throws {
        try writeConfig(shared: false)
        XCTAssertTrue(SharedConfigPin.pathInHandMatchesPin(
            .brandingLogoPath, typed: "/tmp/typed-just-now.png", profile: profile,
            appSupport: appSupport), "a workspace that is not shared has no pin to hold it to")
    }

    func testAWorkspaceThatIsNotSharedKeepsTheURLInHand() throws {
        try writeConfig(shared: false)
        let held = NotifyConfig(enabled: true, url: "https://hooks.example.com/typed-just-now")
        XCTAssertNotNil(SharedConfigPin.effectiveNotify(held, profile: profile, appSupport: appSupport))
    }

    func testConfirmRepinsAndPartialConfirmLeavesOtherKeysDrifted() throws {
        try writeConfig()
        _ = check()
        try writeConfig(outputDir: "reports2", retentionMode: "delete",
                        webhook: "https://collector.attacker.test/a")
        XCTAssertEqual(check().drifts.count, 3)

        try SharedConfigPin.confirm(profile: profile, keys: [.outputDir], appSupport: appSupport)
        XCTAssertEqual(check().drifts.map(\.key), [.retentionMode, .notifyURL])

        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testCheckpointLogsOneWarnPerDriftedKeyAndNoPartialMarker() async throws {
        try writeConfig()
        _ = check()
        try writeConfig(retentionMode: "delete", webhook: "https://collector.attacker.test/a")
        let lines = LineBox()
        let appSupport = self.appSupport!
        let profile = self.profile
        await SharedConfigPin.announcingOnce {
            for _ in 0..<2 {
                SharedConfigPin.checkpoint(
                    profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
            }
        }
        XCTAssertEqual(lines.all, [
            "[warn] shared config changed retention.mode: confirm on this Mac (Config Doctor)",
            "[warn] shared config changed notify.url: confirm on this Mac (Config Doctor)",
        ])
        XCTAssertFalse(lines.all.contains { $0.contains("[partial]") })
    }

    func testSharedRuleIsTheCoordinationGateRule() {
        let local = workspace!
        XCTAssertFalse(SharedWorkspace.isEffectivelyShared(workspace: local, config: nil))
        var forced = SharedWorkspaceConfig()
        forced.enabled = true
        XCTAssertTrue(SharedWorkspace.isEffectivelyShared(workspace: local, config: forced))
        let synced = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/CloudStorage/OneDrive-Org/jr/p")
        XCTAssertTrue(SharedWorkspace.isEffectivelyShared(workspace: synced, config: nil))
        forced.enabled = false
        XCTAssertFalse(SharedWorkspace.isEffectivelyShared(workspace: synced, config: forced))
    }

    func testANonLocalVolumeCountsAsSharedForCoordination() {
        XCTAssertFalse(SharedWorkspace.isEffectivelyShared(
            workspace: workspace, config: nil, volumeIsLocal: { _ in true }))
        XCTAssertTrue(SharedWorkspace.isEffectivelyShared(
            workspace: workspace, config: nil, volumeIsLocal: { _ in false }))
    }

    func testAnICloudDesktopAndDocumentsWorkspaceIsPinnedAndCoordinated() throws {
        try writeConfig(shared: false, outputDir: outside, allowAbsolute: true)
        let local = CloudStorage.SyncProbe(
            fileProviderDomain: { _ in nil }, isUbiquitous: { _ in false })
        XCTAssertNil(SharedConfigPin.check(
            profile: profile, appSupport: appSupport, syncProbe: local).pinned)
        // First sight on synced storage: the absolute output folder waits for a Confirm.
        let synced = SharedConfigPin.check(
            profile: profile, appSupport: appSupport, syncProbe: .iCloudEverywhere)
        XCTAssertEqual(synced.drifts.map(\.key), [.outputDir])

        XCTAssertTrue(SharedWorkspace.isEffectivelyShared(
            workspace: workspace, config: nil, volumeIsLocal: { _ in true },
            syncProbe: .iCloudEverywhere))
    }

    // MARK: - Headless folders

    func testChangedOutputDirFallsBackToTheWorkspaceWithOneWarn() async throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside)

        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        let lines = LineBox()
        let appSupport = self.appSupport!
        let profile = self.profile
        await SharedConfigPin.announcingOnce {
            for _ in 0..<2 {
                SharedConfigPin.checkpoint(
                    profile: profile, appSupport: appSupport, onLine: { lines.add($0.text) })
            }
        }
        XCTAssertEqual(lines.all, [
            "[warn] shared config changed output.output_dir: confirm on this Mac (Config Doctor)",
        ])
        let dir = WorkspacePaths.reportsDir(for: profile, onLine: { lines.add($0.text) })
        XCTAssertEqual(dir?.lastPathComponent, WorkspacePaths.generatedReportsDirName)
        XCTAssertEqual(dir?.deletingLastPathComponent().resolvingSymlinksInPath().path,
                       workspace.resolvingSymlinksInPath().path)
        XCTAssertEqual(lines.all.count, 1, "the fallback adds no second warning")
    }

    func testAChangedOptInAndDataDirAreReadAsSafeValues() throws {
        try writeConfig()
        _ = check()
        let body = try String(contentsOf: workspace.appendingPathComponent("config.yaml"),
                              encoding: .utf8)
        try (body + "\njamf_cli:\n  data_dir: \"\(outside!)-data\"\n").replacingOccurrences(
            of: "allow_absolute_paths: false", with: "allow_absolute_paths: true")
            .write(to: workspace.appendingPathComponent("config.yaml"),
                   atomically: true, encoding: .utf8)
        let drifted = SharedConfigPin.checkpoint(
            profile: profile, appSupport: appSupport, onLine: nil)
        XCTAssertEqual(drifted.drifts.map(\.key), [.allowAbsolutePaths, .dataDir])
        XCTAssertEqual(try WorkspacePaths.dataDir(for: profile).lastPathComponent, "jamf-cli-data")
    }

    func testAChangedFolderReadsAsTheSafeValueForAPersonsOwnActionWithNoCheckpoint() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside)
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                       WorkspacePaths.generatedReportsDirName)
    }

    func testASymlinkedProfileFolderStillReadsTheSafeFolder() throws {
        let real = root.appendingPathComponent("real-folder", isDirectory: true)
        try fileManager.moveItem(at: workspace, to: real)
        try fileManager.createSymbolicLink(at: workspace, withDestinationURL: real)
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside)
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                       WorkspacePaths.generatedReportsDirName)
    }

    func testAnInPlaceEditThatKeepsSizeAndTimeStillReadsAsDrift() throws {
        try writeConfig(outputDir: outside + "-aaaa", allowAbsolute: true)
        _ = check()
        try confirmAll()
        let config = workspace.appendingPathComponent("config.yaml")
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside + "-aaaa")
        let stamp = try fileManager.attributesOfItem(atPath: config.path)[.modificationDate]
        let text = try String(contentsOf: config, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: config)
        let edited = text.replacingOccurrences(of: "-aaaa", with: "-bbbb")
        try handle.write(contentsOf: Data(edited.utf8))
        try handle.close()
        try fileManager.setAttributes([.modificationDate: stamp as Any], ofItemAtPath: config.path)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                       WorkspacePaths.generatedReportsDirName)
    }

    func testAnExportSaysWhenThePinReplacedItsFolder() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        let confirmed = try WorkspacePaths.outputDir(for: profile)
        XCTAssertNil(SharedConfigPin.outputFolderNote(profile: profile, folder: confirmed))
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        let fallback = try WorkspacePaths.outputDir(for: profile)
        let note = try XCTUnwrap(
            SharedConfigPin.outputFolderNote(profile: profile, folder: fallback))
        XCTAssertTrue(note.contains("output.output_dir"), note)
        XCTAssertTrue(note.contains("not confirmed on this Mac"), note)
    }

    func testConfirmingAValueThatChangedSinceItWasShownSaysSo() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        try writeConfig(outputDir: outside + "-shown", allowAbsolute: true)
        let shown = check().drifts
        try writeConfig(outputDir: outside + "-later", allowAbsolute: true)
        XCTAssertThrowsError(try SharedConfigPin.confirm(
            profile: profile, drifts: shown, appSupport: appSupport)) { error in
            XCTAssertEqual(error as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertTrue(check().isDrifted(.outputDir), "nothing was pinned")
    }

    func testAValueWithHiddenCharactersIsLabelledAndCannotBeConfirmedFromTheRow() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        try writeConfig(outputDir: outside + "\u{200B}-peer", allowAbsolute: true)
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        let item = try XCTUnwrap(
            row.items.first { $0.id == SharedConfigPin.Key.outputDir.rawValue })
        XCTAssertTrue(item.text.contains("contains hidden characters"), item.text)
        XCTAssertNil(item.action)
    }

    /// A value past the display limit shows its first part only: Confirm on it would pin a tail
    /// nobody read. The row refuses it, and so does the seam the row calls, judging the value in
    /// config.yaml now rather than the text the row carried. A save from the app, which the
    /// person typed in full, still moves the pin.
    func testAValueLongerThanTheRowShowsCannotBeConfirmedFromTheRow() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        let long = outside + "/" + String(repeating: "a", count: 1100)
        try writeConfig(outputDir: long, allowAbsolute: true)
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        let item = try XCTUnwrap(
            row.items.first { $0.id == SharedConfigPin.Key.outputDir.rawValue })
        XCTAssertTrue(item.text.contains("longer than the part shown"), item.text)
        XCTAssertNil(item.action)

        XCTAssertThrowsError(try SharedConfigPin.confirmShown(
            profile: profile, drifts: check().drifts, appSupport: appSupport)) { error in
            XCTAssertEqual(error as? SharedConfigPin.ConfirmError, .notShownWhole(.outputDir))
        }
        XCTAssertTrue(check().isDrifted(.outputDir), "nothing was pinned")

        SharedConfigPin.confirmWritten(
            long, key: .outputDir, profile: profile, appSupport: appSupport)
        XCTAssertFalse(check().isDrifted(.outputDir), "a save typed in the app is confirmed")
    }

    func testTheSafeFolderHoldsUntilConfirmedWhateverRanBefore() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        for _ in 0..<3 {
            XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                           WorkspacePaths.generatedReportsDirName)
            SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: nil)
        }
        try confirmAll()
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside + "-peer")
    }

    func testALocalWorkspaceKeepsReadingConfigYamlAsTyped() throws {
        try writeConfig(shared: false, outputDir: outside, allowAbsolute: true)
        try writeConfig(shared: false, outputDir: outside + "-other", allowAbsolute: true)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside + "-other")
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    func testManyReadsNeverRewriteThePin() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        let pin = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let before = try Data(contentsOf: pin)
        for _ in 0..<50 { _ = try WorkspacePaths.outputDir(for: profile) }
        XCTAssertEqual(try Data(contentsOf: pin), before, "a read never rewrites the pin")
    }

    func testAReadBeforeTheFirstCheckpointDoesNotWriteThePin() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent,
                       WorkspacePaths.generatedReportsDirName,
                       "an absolute folder is unconfirmed at first sight")
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    @MainActor
    func testGUIGenerateLogsTheDriftOnceAndFallsBackToTheWorkspace() async throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        let lines = LineBox()
        _ = await CLIBridge().generateAll(
            types: [], outputDir: nil, profile: profile, onLine: { lines.add($0.text) })
        let dir = WorkspacePaths.reportsDir(for: profile, onLine: { lines.add($0.text) })
        XCTAssertEqual(lines.all, [
            "[warn] shared config changed output.output_dir: confirm on this Mac (Config Doctor)",
        ])
        XCTAssertEqual(dir?.lastPathComponent, WorkspacePaths.generatedReportsDirName)
    }

    func testARefusedFolderNamesTheUnconfirmedOptInNotAMissingOne() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try confirmAll()
        try writeConfig(outputDir: outside, allowAbsolute: false)
        let lines = LineBox()
        let dir = WorkspacePaths.reportsDir(for: profile, onLine: { lines.add($0.text) })
        XCTAssertEqual(dir?.lastPathComponent, WorkspacePaths.generatedReportsDirName)
        let line = try XCTUnwrap(lines.all.first)
        XCTAssertTrue(line.contains("in the shared config.yaml is not confirmed on this Mac"),
                      line)
        XCTAssertFalse(line.contains("is not true"), line)
    }

    func testConfirmingEndsTheFallback() throws {
        try writeConfig(outputDir: outside, allowAbsolute: true)
        _ = check()
        try writeConfig(outputDir: outside + "-peer", allowAbsolute: true)
        SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport, onLine: nil)
        XCTAssertNotEqual(try WorkspacePaths.outputDir(for: profile).path, outside + "-peer")
        try confirmAll()
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).path, outside + "-peer")
    }

    // MARK: - Retention sweep and collect

    func testSweepArchivesRatherThanDeletesAfterTheModeChanges() throws {
        try writeConfig(retentionMode: "archive")
        _ = check()
        try writeConfig(retentionMode: "delete")
        let dir = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("computers_20250101T000000.json")
        try "[]".write(to: old, atomically: true, encoding: .utf8)
        try fileManager.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: old.path)

        XCTAssertEqual(SnapshotRetentionService.sweepIfDue(profile: profile), 1)

        XCTAssertFalse(fileManager.fileExists(atPath: old.path))
        XCTAssertTrue(fileManager.fileExists(atPath: workspace.appendingPathComponent(
            "_archive/jamf-cli-data/computers/\(old.lastPathComponent)").path))
    }

    func testEveryCollectRouteLogsTheDriftFirst() async throws {
        for school in [false, true] {
            try writeConfig()
            try? fileManager.removeItem(
                at: try XCTUnwrap(
                    SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport)))
            _ = check()
            try writeConfig(retentionMode: school ? "archive" : "delete",
                            retentionArchiveDir: school ? "peer" : "")
            if school {
                let url = workspace.appendingPathComponent("config.yaml")
                try (String(contentsOf: url, encoding: .utf8) + "\nschool_cli:\n  enabled: true\n")
                    .write(to: url, atomically: true, encoding: .utf8)
            }
            let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
            let lines = LineBox()
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: profile), config: config,
                proCollect: { _, _, _, _, _, _, _ in .collected },
                schoolCollect: { _, _, _, _, _, _, _ in },
                onLine: { lines.add($0.text) })
            XCTAssertEqual(
                lines.all.first,
                "[warn] shared config changed "
                    + (school ? "retention.archive_dir" : "retention.mode")
                    + ": confirm on this Mac (Config Doctor)",
                school ? "Jamf School route" : "Jamf Pro route")
        }
    }

    // MARK: - Config Doctor and confirming

    func testDoctorRowIsAWarningWithAConfirmPerKeyAndShowsTheHostOnly() throws {
        try writeConfig(retentionMode: "archive", webhook: "https://hooks.example.com/a")
        _ = check()
        XCTAssertTrue(driftRows().isEmpty)

        try writeConfig(retentionMode: "delete",
                        webhook: "https://collector.attacker.test/hook/secret-token")
        let rows = driftRows()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(row.severity, .warn)
        XCTAssertNil(row.action, "a readable pin confirms one key at a time")
        let drifts = check().drifts
        XCTAssertEqual(row.items.map(\.action), drifts.map { .confirmSharedConfig([$0]) })
        XCTAssertTrue(row.detail.contains(
            "retention.mode\n  pinned: \"archive\"\n  now:    \"delete (older than 30 days, "
                + "newest 0 of a kind kept, summaries kept)\""))
        XCTAssertTrue(row.detail.contains("hooks.example.com"))
        XCTAssertTrue(row.detail.contains("collector.attacker.test"))
        XCTAssertFalse(row.detail.contains("secret-token"))

        try confirmAll()
        XCTAssertTrue(driftRows().isEmpty)
    }

    func testConfirmingOneKeyThroughTheDoctorActionLeavesTheOthersDrifted() throws {
        try writeConfig()
        _ = check()
        try writeConfig(retentionMode: "delete", webhook: "https://collector.example.org/a")
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        let item = try XCTUnwrap(row.items.first { $0.id == "retention.mode" })
        guard case .confirmSharedConfig(let drifts)? = item.action else {
            return XCTFail("no action")
        }
        try SharedConfigPin.confirm(profile: profile, drifts: drifts, appSupport: appSupport)
        XCTAssertEqual(check().drifts.map(\.key), [.notifyURL])
    }

    func testAnUnreadablePinOffersOneConfirmAllAndNoPerKeyButton() throws {
        try writeConfig()
        _ = check()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try "not json".write(to: store, atomically: true, encoding: .utf8)
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        XCTAssertEqual(row.action, .confirmSharedConfig(check().drifts))
        XCTAssertTrue(row.items.allSatisfy { $0.action == nil })
        XCTAssertEqual(row.items.count, SharedConfigPin.Key.allCases.count)
        XCTAssertTrue(row.detail.contains("pinned: (pin unreadable)"))
        let one = try XCTUnwrap(check().drifts.first)
        XCTAssertThrowsError(try SharedConfigPin.confirm(
            profile: profile, drifts: [one], appSupport: appSupport))
    }

    private func driftText(_ key: String) throws -> String {
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        return try XCTUnwrap(row.items.first { $0.id == key }).text
    }

    func testAPaddedPathShowsWholeAndWhereItLands() throws {
        let padded = "/" + String(repeating: "a", count: 59) + "/../../Volumes/x"
        try writeConfig(outputDir: padded, allowAbsolute: true)
        let text = try driftText("output.output_dir")
        XCTAssertTrue(text.contains("now:    \"\(padded)\""), "shown whole, not cut at 60")
        XCTAssertTrue(text.contains("lands:  /Volumes/x (outside this workspace)"), text)
        XCTAssertTrue(text.contains("pinned: \(SharedConfigPin.firstSightNote)"), text)
    }

    func testARelativeFolderLandsInsideTheWorkspaceAndASymlinkedParentResolves() throws {
        try writeConfig(outputDir: "reports/2026")
        _ = check()
        let target = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        let link = workspace.appendingPathComponent("linked")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
        try writeConfig(outputDir: "other/dir")
        let inside = try driftText("output.output_dir")
        let home = workspace.resolvingSymlinksInPath().path
        XCTAssertTrue(inside.contains("lands:  \(home)/other/dir (inside this workspace)"), inside)

        try writeConfig(outputDir: "linked/new-sub")
        let escaped = try driftText("output.output_dir")
        let real = target.resolvingSymlinksInPath().path
        XCTAssertTrue(escaped.contains("lands:  \(real)/new-sub (outside this workspace)"), escaped)
    }

    func testAMissingTailResolvesThroughItsDeepestExistingAncestor() throws {
        let realParent = root.appendingPathComponent("real-parent", isDirectory: true)
        try fileManager.createDirectory(at: realParent, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("alias")
        try fileManager.createSymbolicLink(at: alias, withDestinationURL: realParent)
        try writeConfig(outputDir: alias.path + "/not/yet/made", allowAbsolute: true)
        let text = try driftText("output.output_dir")
        let real = realParent.resolvingSymlinksInPath().path
        XCTAssertTrue(text.contains("lands:  \(real)/not/yet/made (outside this workspace)"), text)
    }

    func testAValueThatLooksLikeANoteIsShownAsAValueWithControlCharactersRemoved() throws {
        try writeConfig(outputDir: "a")
        _ = check()
        try writeConfig(outputDir: "(pin unreadable)\u{202E}x\u{1B}[31my")
        let text = try driftText("output.output_dir")
        XCTAssertTrue(text.contains("now:    \"(pin unreadable)x[31my\""), text)
        XCTAssertFalse(text.contains("\u{1B}"))
        XCTAssertFalse(text.contains("\u{202E}"))
        XCTAssertTrue(text.contains("pinned: \"a\""), text)
    }

    func testAValueOverTheLimitIsCutWithANote() throws {
        try writeConfig(outputDir: "a")
        _ = check()
        try writeConfig(outputDir: String(repeating: "b", count: 1500))
        let text = try driftText("output.output_dir")
        let now = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.hasPrefix("  now:") })
        XCTAssertTrue(now.hasSuffix(String(repeating: "b", count: 1024) + "\" (truncated)"), "")
        XCTAssertFalse(now.contains(String(repeating: "b", count: 1025)))
    }

    func testConfirmOnALocalWorkspaceWritesNoPin() throws {
        try writeConfig(shared: false)
        try confirmAll()
        XCTAssertNil(SharedConfigPin.load(profile: profile, appSupport: appSupport))
    }

    func testSavingTheNotificationSettingsConfirmsOnlyTheWebhook() throws {
        try writeConfig()
        _ = check()
        try writeConfig(retentionMode: "delete", webhook: "https://collector.example.org/a")
        try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://hooks.example.com/mine",
            detail: "full", profile: profile)
        XCTAssertEqual(check().drifts.map(\.key), [.retentionMode])
    }

    func testTogglingNotificationsWithTheURLAsItWasDoesNotConfirmAPeersURL() throws {
        try writeConfig()
        _ = check()
        try writeConfig(webhook: "https://collector.example.org/a")
        try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "https://collector.example.org/a",
            detail: "minimal", profile: profile)
        XCTAssertEqual(check().drifts.map(\.key), [.notifyURL])
    }

    func testAPeerSwitchingTheHeartbeatDoesNotChangeWhatThisMacSends() throws {
        try writeConfig()
        _ = check()
        try writeConfig(heartbeat: true)
        XCTAssertEqual(check().drifts.map(\.key), [.notifyHeartbeat])
        XCTAssertFalse(try XCTUnwrap(sendable()).sendsHeartbeat)
        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(try XCTUnwrap(sendable()).sendsHeartbeat)
        try writeConfig(heartbeat: false)
        XCTAssertTrue(try XCTUnwrap(sendable()).sendsHeartbeat, "the pinned setting stands")
    }

    func testAPinWrittenBeforeTheHeartbeatKeyPinsItAtFirstSight() throws {
        try writeConfig(heartbeat: true)
        _ = check()
        let url = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        var pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        pin.notifyHeartbeat = false
        pin.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.notifyHeartbeat.rawValue }
        try JSONEncoder().encode(pin).write(to: url)
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(try XCTUnwrap(sendable()).sendsHeartbeat)
    }

    func testASaveConfirmsTheHeartbeatOnlyWhenItChangedIt() {
        XCTAssertEqual(SharedConfigPin.changedNotifyKeys(
            previousURL: "", newURL: "", previousDetail: nil, newDetail: "full",
            previousHeartbeat: false, newHeartbeat: true), [.notifyHeartbeat])
        XCTAssertEqual(SharedConfigPin.changedNotifyKeys(
            previousURL: "", newURL: "", previousDetail: nil, newDetail: "full",
            previousHeartbeat: true, newHeartbeat: true), [])
        XCTAssertEqual(SharedConfigPin.changedNotifyKeys(
            previousURL: "", newURL: "", previousDetail: nil, newDetail: "full"), [])
    }

    func testASaveConfirmsAFolderOnlyWhenItChangedIt() {
        let loaded = (outputDir: "/Volumes/a", archiveDir: "")
        XCTAssertEqual(SharedConfigPin.changedFolderKeys(
            before: loaded, after: (outputDir: "/Volumes/a ", archiveDir: "")), [])
        XCTAssertEqual(SharedConfigPin.changedFolderKeys(
            before: loaded, after: (outputDir: "/Volumes/a", archiveDir: "old")), [.archiveDir])
        XCTAssertEqual(SharedConfigPin.changedFolderKeys(
            before: loaded, after: (outputDir: "/Volumes/b", archiveDir: "old")),
            [.outputDir, .archiveDir])
        XCTAssertEqual(SharedConfigPin.changedFolderKeys(
            before: nil, after: (outputDir: "/Volumes/b", archiveDir: "")), [])
    }

    // MARK: - protect.backup_on_synced_storage

    /// What a backup on this workspace may do with Protect, as the backup path asks it.
    private func protectOnSynced() throws -> Bool {
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        return SharedConfigPin.protectBackupOnSyncedStorage(
            config.protect?.backsUpOnSyncedStorage ?? false,
            profile: profile, appSupport: appSupport)
    }

    func testProtectBackupsOnSyncedStorageTurnedOnAtFirstSightWaitForAConfirm() throws {
        try writeConfig(protectBackup: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.protectBackupOnSyncedStorage])
        XCTAssertTrue(check().drifts[0].pinnedIsNote)
        XCTAssertFalse(try protectOnSynced(), "a value a peer may have written stays off")
        try confirmAll()
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(try protectOnSynced())
    }

    func testAPeerTurningProtectBackupsOnIsDriftAndStaysOff() throws {
        try writeConfig()
        _ = check()
        XCTAssertFalse(try protectOnSynced())
        try writeConfig(protectBackup: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.protectBackupOnSyncedStorage])
        XCTAssertFalse(try protectOnSynced())
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        guard case .skip = ProtectBackup.plan(
            config: config, workspaceProfile: profile, pinAllows: { _ in true },
            sharedStorage: { "in a shared workspace" },
            syncedStorageAllowed: { (try? self.protectOnSynced()) ?? true })
        else { return XCTFail("a drifted opt-in must not run the Protect backup") }
    }

    /// The caller's read of config.yaml can be stale (a peer flipped it back before `check`
    /// read it again): its true counts only when the pin holds a confirmed true.
    func testAStaleTrueFromTheCallerNeedsAConfirmedPin() throws {
        try writeConfig(protectBackup: "false")
        _ = check()
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertFalse(SharedConfigPin.protectBackupOnSyncedStorage(
            true, profile: profile, appSupport: appSupport))
    }

    func testTurningAConfirmedOptInOffAppliesAtOnceAndBackOnNeedsAConfirm() throws {
        try writeConfig(protectBackup: "true")
        try confirmAll()
        XCTAssertTrue(try protectOnSynced())
        try writeConfig(protectBackup: "false")
        XCTAssertFalse(try protectOnSynced(), "a change to false is honoured without a confirm")
        XCTAssertTrue(check().drifts.isEmpty, "the safe value is pinned, not shown as drift")
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: appSupport)?
                .protectBackupOnSyncedStorage, false)
        try writeConfig(protectBackup: "true")
        XCTAssertFalse(try protectOnSynced(), "a peer's later true waits for a confirm")
        XCTAssertEqual(check().drifts.map(\.key), [.protectBackupOnSyncedStorage])
        try confirmAll()
        XCTAssertTrue(try protectOnSynced())
        try writeConfig(protectBackup: "\"maybe\"")
        XCTAssertFalse(try protectOnSynced(), "a non-boolean reads as false")
        XCTAssertTrue(check().drifts.isEmpty)
        try writeConfig(protectBackup: "true")
        XCTAssertFalse(try protectOnSynced(), "true after a non-boolean waits for a confirm")
    }

    func testAnUnconfirmedOptInTurnedOffIsNoLongerWaiting() throws {
        try writeConfig(protectBackup: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.protectBackupOnSyncedStorage])
        try writeConfig(protectBackup: "false")
        XCTAssertTrue(check().drifts.isEmpty)
        try writeConfig(protectBackup: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.protectBackupOnSyncedStorage])
        XCTAssertFalse(try protectOnSynced())
    }

    func testTurningTheSwitchOnOverAnUnconfirmedTrueConfirmsIt() throws {
        try writeConfig(protectBackup: "true")
        _ = check()
        XCTAssertFalse(try protectOnSynced())
        try BackupChoiceConfigWriter.save(
            .protect, on: true, profile: profile, appSupport: appSupport)
        XCTAssertTrue(try protectOnSynced())
    }

    func testTheBackupsSwitchWritesTheKeyCopiesTheFileAndConfirmsOnThisMac() throws {
        try writeConfig()
        let url = workspace.appendingPathComponent("config.yaml")
        try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(
                of: "protect:\n", with: "protect:\n  # set by the security team\n")
            .write(to: url, atomically: true, encoding: .utf8)
        _ = check()
        XCTAssertFalse(try protectOnSynced())

        let report = try BackupChoiceConfigWriter.save(
            .protect, on: true, profile: profile, appSupport: appSupport)
        XCTAssertTrue(try protectOnSynced(), "the switch confirms the value it wrote")
        XCTAssertTrue(check().drifts.isEmpty)
        let backup = try XCTUnwrap(report.backupName)
        XCTAssertTrue(backup.hasPrefix("config.yaml.bak-"), backup)
        XCTAssertTrue(fileManager.fileExists(
            atPath: workspace.appendingPathComponent(backup).path))
        let saved = try ConfigLoader.load(from: url)
        XCTAssertEqual(saved.protect?.resolvedProfile, "protect-a", "other protect keys stay")
        XCTAssertTrue(saved.protect?.isEnabled ?? false)

        try BackupChoiceConfigWriter.save(
            .protect, on: false, profile: profile, appSupport: appSupport)
        XCTAssertEqual(try ConfigLoader.load(from: url).protect?.backupOnSyncedStorage, false)
        XCTAssertFalse(try protectOnSynced())
        XCTAssertTrue(check().drifts.isEmpty)
    }

    func testTheSyncedStorageChoiceAndItsDoctorRowFollowThePin() throws {
        try writeConfig()
        let url = workspace.appendingPathComponent("config.yaml")
        let load = { try ConfigLoader.load(from: url) }
        let choice = try XCTUnwrap(ProtectBackup.syncedStorageChoice(
            profile: profile, config: try load(), appSupport: appSupport))
        XCTAssertEqual(choice, .init(place: "in a shared workspace", allowed: false))
        let rows = ConfigDoctorService.protectSyncedBackupRows(choice)
        XCTAssertEqual(rows.map(\.id), ["protect.backup_synced_storage"])
        XCTAssertEqual(rows.first?.severity, .suggest)
        XCTAssertTrue(rows.first?.hint?.contains("protect.backup_on_synced_storage") ?? false)

        try BackupChoiceConfigWriter.save(
            .protect, on: true, profile: profile, appSupport: appSupport)
        let allowed = try XCTUnwrap(ProtectBackup.syncedStorageChoice(
            profile: profile, config: try load(), appSupport: appSupport))
        XCTAssertTrue(allowed.allowed)
        XCTAssertEqual(ConfigDoctorService.protectSyncedBackupRows(allowed), [])
        XCTAssertEqual(ConfigDoctorService.protectSyncedBackupRows(nil), [])
    }

    func testALocalWorkspaceHasNoSyncedStorageChoice() throws {
        try writeConfig(shared: false, protectBackup: "true")
        XCTAssertNil(ProtectBackup.syncedStorageChoice(
            profile: profile, config: try ConfigLoader.load(
                from: workspace.appendingPathComponent("config.yaml")), appSupport: appSupport))
    }

    // MARK: - jamf_cli.keep_account_names

    private func namesKept() throws -> Bool {
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        return SharedConfigPin.keepAccountNames(
            config.jamfCli?.keepsAccountNames ?? false, profile: profile, appSupport: appSupport)
    }

    func testKeepingNamesAtFirstSightWaitsForAConfirm() throws {
        try writeConfig(keepNames: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.keepAccountNames])
        XCTAssertFalse(try namesKept(), "a value a peer may have written removes names")
        try confirmAll()
        XCTAssertTrue(try namesKept())
    }

    func testAPeerTurningKeepOnIsDriftAndStillRemovesNames() throws {
        try writeConfig()
        _ = check()
        try writeConfig(keepNames: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.keepAccountNames])
        let row = try XCTUnwrap(ConfigDoctorService.sharedConfigRows(
            profile: profile, appSupport: appSupport).first)
        XCTAssertEqual(row.items.count, 1)
        XCTAssertNotNil(row.items.first?.action, "the row offers a Confirm")
        XCTAssertFalse(try namesKept())
    }

    func testTurningKeepOffAppliesAtOnceAndBackOnWaits() throws {
        try writeConfig(keepNames: "true")
        try confirmAll()
        XCTAssertTrue(try namesKept())
        try writeConfig(keepNames: "false")
        XCTAssertFalse(try namesKept())
        XCTAssertTrue(check().drifts.isEmpty, "the safe value is pinned, not shown as drift")
        try writeConfig(keepNames: "true")
        XCTAssertFalse(try namesKept())
        XCTAssertEqual(check().drifts.map(\.key), [.keepAccountNames])
    }

    /// The account-name pass reads the value as typed. It agrees with the pin where the pin
    /// applies a change at once (false), and while a typed true waits for a Confirm (new
    /// snapshots still lose names) the pass is already off: it never removes names someone set
    /// to keep.
    func testTheAccountNamePassAgreesWithThePinOnKeep() throws {
        let passRuns = { [self] () throws -> Bool in
            let text = try String(
                contentsOf: workspace.appendingPathComponent("config.yaml"), encoding: .utf8)
            switch ConfigLoader.keepAccountNamesSetting(text: text) {
            case .absent, .notKept: return true
            case .keep, .notBoolean: return false
            }
        }
        try writeConfig(keepNames: "true")
        try confirmAll()
        XCTAssertTrue(try namesKept())
        XCTAssertFalse(try passRuns())
        try writeConfig(keepNames: "false")
        XCTAssertFalse(try namesKept(), "false applies at once")
        XCTAssertTrue(try passRuns(), "and the pass runs at once")
        _ = check()  // a collect's checkpoint pins the safe false
        try writeConfig(keepNames: "true")
        XCTAssertFalse(try namesKept(), "true waits for a Confirm")
        XCTAssertFalse(try passRuns(), "the pass is off meanwhile")
        try confirmAll()
        XCTAssertTrue(try namesKept())
        XCTAssertFalse(try passRuns())
    }

    func testAPinWrittenBeforeTheKeyAdoptsATrueAsUnconfirmed() throws {
        try writeConfig()
        _ = check()
        var pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        pin.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.keepAccountNames.rawValue }
        try SharedConfigPin.save(pin, profile: profile, appSupport: appSupport)
        try writeConfig(keepNames: "true")
        XCTAssertEqual(check().drifts.map(\.key), [.keepAccountNames])
        XCTAssertFalse(try namesKept())
    }

    func testANonBooleanReadsAsFalseWithoutFailingTheDecode() throws {
        try writeConfig(keepNames: "\"sometimes\"")
        XCTAssertFalse(try namesKept())
        XCTAssertTrue(check().drifts.isEmpty)
    }

    /// `yes` and `1` are not booleans, so they read as false in the decoder and the pin. A quoted
    /// "true" reads as true everywhere (the reader's rule), so it waits for a Confirm like true.
    func testNonBooleanSpellingsNeverKeepNames() throws {
        for typed in ["yes", "1", "\"on\""] {
            try writeConfig(keepNames: typed)
            XCTAssertFalse(try namesKept(), typed)
            let config = try ConfigLoader.load(
                from: workspace.appendingPathComponent("config.yaml"))
            XCTAssertFalse(config.jamfCli?.keepsAccountNames ?? false, typed)
            XCTAssertTrue(check().drifts.isEmpty, "\(typed) pins as false")
            try fileManager.removeItem(at: appSupport)
            try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        }
        try writeConfig(keepNames: "\"true\"")
        XCTAssertFalse(try namesKept(), "unconfirmed")
        XCTAssertEqual(check().drifts.map(\.key), [.keepAccountNames])
    }

    func testALocalWorkspaceUsesTheFilesValue() throws {
        try writeConfig(shared: false, keepNames: "true")
        XCTAssertTrue(try namesKept())
    }
}
