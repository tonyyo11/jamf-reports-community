import AppKit
import SwiftUI
import XCTest

@testable import JamfReports

/// "Treat this workspace as shared on this Mac": a folder other people reach in a way the app
/// cannot see (File Sharing from this Mac, a sync tool with no marker) looks local, so nothing
/// is pinned there. The action saves the first pin a shared workspace gets, after listing what
/// it holds; it confirms nothing and writes nothing to config.yaml.
final class SharedConfigTreatAsSharedTests: XCTestCase {

    private typealias Key = SharedConfigPin.Key
    private let fileManager = FileManager.default
    private let profile = "treat"
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    /// A folder under home, outside the workspace and not a reserved one (the temp folder is).
    private var away: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-treat-\(UUID().uuidString.prefix(8))", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        away = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "jrc-treat-away-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: away, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: root)
        try? fileManager.removeItem(at: away)
    }

    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func logo() throws -> String {
        let png = away.appendingPathComponent("logo.png")
        try pngBytes.write(to: png)
        return png.path
    }

    private func proConfig() throws -> String {
        """
        branding:
          logo_path: "\(try logo())"
        notify:
          url: "https://hooks.example.com/a"
        """
    }

    private func preview() throws -> SharedConfigPin.TreatAsShared? {
        try SharedConfigPin.previewTreatAsShared(profile: profile, appSupport: appSupport)
    }

    private var storeExists: Bool {
        SharedConfigPin.hasPin(profile: profile, appSupport: appSupport)
    }

    // MARK: - The listing

    func testAWorkspaceThatLooksLocalHasNoPinAndTheListingWritesNothing() throws {
        try write(try proConfig())
        XCTAssertTrue(SharedConfigPin.check(profile: profile, appSupport: appSupport).isLocal)
        let shown = try XCTUnwrap(preview())
        XCTAssertEqual(shown.held.map(\.key), [.brandingLogoPath])
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        XCTAssertFalse(storeExists, "listing what would be held saves nothing")
    }

    func testAWorkspaceWithNothingToHoldStillListsAnEmptyAnswer() throws {
        try write("")
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty)
        XCTAssertTrue(shown.review.isEmpty)
    }

    // MARK: - The save

    func testSavingPinsTheWorkspaceHoldsTheLogoAndConfirmsNothing() throws {
        try write(try proConfig())
        let before = try Data(contentsOf: configURL)
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        XCTAssertTrue(storeExists)
        let after = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertFalse(after.isLocal, "the pin applies from now on")
        XCTAssertEqual(after.drifts.map(\.key), [.brandingLogoPath], "held, not confirmed")
        XCTAssertEqual(after.pinned?.unconfirmed, [Key.brandingLogoPath.rawValue])
        XCTAssertEqual(after.review.map(\.key), [.notifyDetail, .notifyURL])
        XCTAssertEqual(try Data(contentsOf: configURL), before, "config.yaml is not written")
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertNil(ReportLogo.load(from: config, profile: profile, warn: { _ in }),
                     "a held logo path reads as no logo")
    }

    func testAValueChangedBetweenShowingAndSavingIsRefusedAndNothingIsSaved() throws {
        try write(try proConfig())
        let shown = try XCTUnwrap(preview())
        try write(try proConfig().replacingOccurrences(
            of: "hooks.example.com/a", with: "hooks.example.com/other"))
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertFalse(storeExists)
    }

    func testAValueTheListsDoNotShowChangedBetweenShowingAndSavingIsRefusedToo() throws {
        try write("output:\n  file_prefix: \"team\"\n")
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty && shown.review.isEmpty, "nothing listed for this key")
        try write("output:\n  file_prefix: \"other\"\n")
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertFalse(storeExists)
    }

    func testAWorkspaceThisMacAlreadyPinsHasNothingToTreat() throws {
        try write("shared_workspace:\n  enabled: true\n")
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertTrue(storeExists)
        XCTAssertNil(try preview())
        XCTAssertThrowsError(try SharedConfigPin.treatAsShared(
            profile: profile, shown: .init(held: [], review: []), appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .alreadyPinned)
        }
    }

    func testAConfigThatCannotBeReadIsRefusedWithItsReasonAndNothingIsSaved() throws {
        XCTAssertThrowsError(try preview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable)
        }
        try fileManager.createSymbolicLink(at: configURL, withDestinationURL: away)
        XCTAssertThrowsError(try preview())
        XCTAssertFalse(storeExists)
    }

    // MARK: - The Config Doctor rows

    private func rows() -> [DoctorRow] {
        ConfigDoctorService.sharedConfigRows(profile: profile, appSupport: appSupport)
    }

    func testALocalWorkspaceGetsOnePassRowThatListsWhatItWouldHoldAndCarriesTheAction() throws {
        try write(try proConfig())
        let row = try XCTUnwrap(rows().first { $0.id == "shared_config.treat_as_shared" })
        XCTAssertEqual(row.severity, .pass, "a pass row stays out of check --json and the warn count")
        XCTAssertTrue(row.detail.contains(Key.brandingLogoPath.rawValue))
        XCTAssertTrue(row.detail.contains(Key.notifyURL.rawValue))
        XCTAssertFalse(row.detail.contains("hooks.example.com/a"), "the webhook is never shown")
        guard case .treatAsShared(let named, let shown)? = row.action else {
            return XCTFail("no action")
        }
        XCTAssertEqual(named, profile, "the action names the workspace the row was built for")
        XCTAssertEqual(shown.held.map(\.key), [.brandingLogoPath])
        XCTAssertFalse(storeExists, "showing the row saves nothing")
    }

    func testAConfigThatCannotBeReadGetsNoTreatRow() {
        XCTAssertNil(rows().first { $0.id == "shared_config.treat_as_shared" })
    }

    func testAfterSavingTheRowSaysItStaysPinnedOnThisMac() throws {
        try write(try proConfig())
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        let after = rows()
        XCTAssertNil(after.first { $0.id == "shared_config.treat_as_shared" })
        let row = try XCTUnwrap(after.first { $0.id == "shared_config.pinned_here" })
        XCTAssertEqual(row.severity, .pass)
        XCTAssertTrue(row.detail.contains("stays pinned on this Mac until you stop"))
        XCTAssertNotNil(after.first { $0.id == "shared_config.drift" }, "the held logo still waits")
    }

    func testAWorkspaceThatSaysItIsSharedHasNeitherRow() throws {
        try write("shared_workspace:\n  enabled: true\n")
        let all = rows()
        XCTAssertNil(all.first { $0.id == "shared_config.treat_as_shared" })
        XCTAssertNil(all.first { $0.id == "shared_config.pinned_here" })
    }

    // MARK: - The CLI command

    func testTheCommandListsWithoutApplyAndSavesWithIt() throws {
        try write(try proConfig())
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: false, appSupport: appSupport), 0)
        XCTAssertFalse(storeExists)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0)
        XCTAssertTrue(storeExists)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0,
                       "already pinned is not an error")
    }

    func testTheCommandSaysAPinItCannotReadIsNotAlreadyPinned() throws {
        try write(try proConfig())
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try fileManager.createDirectory(
            at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a pin".utf8).write(to: store)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 1)
        XCTAssertEqual(try Data(contentsOf: store), Data("not a pin".utf8), "left as it was")
    }

    /// A pin that reads is "already pinned" whatever state config.yaml is in; only a pin file that
    /// cannot be read is the pin's fault.
    func testTheCommandDoesNotBlameThePinForAConfigThatCannotBeRead() throws {
        try write(try proConfig())
        try treat()
        try fileManager.removeItem(at: configURL)
        try fileManager.createSymbolicLink(at: configURL, withDestinationURL: away)
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0,
                       "already pinned, as the stored pin says")
        XCTAssertTrue(storeExists)
    }

    func testTheCommandRefusesAConfigThatCannotBeReadAndSavesNothing() {
        XCTAssertEqual(runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 1)
        XCTAssertFalse(storeExists)
    }

    // MARK: - The consent text

    /// Every consequence a pin has on this Mac, in the row, the confirmation and the printed plan.
    private let consequences = [
        "On this Mac only", "Scheduled runs", "Jamf Pro backup is held back",
        "Jamf Protect backup is skipped", "pruning deletes only backups this Mac wrote",
        "no longer removed automatically", "stop treating it as shared",
    ]

    func testTheRowTheConfirmationAndThePrintedPlanNameEveryConsequence() throws {
        try write(try proConfig())
        let shown = try XCTUnwrap(preview())
        let row = try XCTUnwrap(rows().first { $0.id == "shared_config.treat_as_shared" })
        let plan = ConfigDoctorService.treatAsSharedLines(shown, workspace: workspace)
            .joined(separator: "\n")
        let dialog = AuditView.treatAsSharedMessage(shown)
        for text in consequences {
            XCTAssertTrue(row.detail.contains(text), "row: \(text)")
            XCTAssertTrue(plan.contains(text), "printed plan: \(text)")
            XCTAssertTrue(dialog.contains(text), "confirmation: \(text)")
        }
        XCTAssertFalse(dialog.contains("no way back"))
    }

    /// Each sentence of the consent that states a figure or a condition says the one the code
    /// uses (the account-name pass and the pruning count are tested in
    /// `AccountNameReduceTests` and `BackupMaintenanceHostScopeTests`).
    func testTheConsentStatesTheLimitsAndConditionsTheCodeHas() {
        let treat = ConfigDoctorService.treatAsSharedConsequences().joined(separator: "\n")
        XCTAssertTrue(treat.contains(
            "makes no choice for it and a backup schedule already ran here, up to "
            + "\(BackupMaintenance.graceRunsBeforeAsking) scheduled or command-line backups"), treat)
        XCTAssertFalse(treat.contains("a few more runs"), treat)
        XCTAssertTrue(treat.contains(
            "Account names and purchasing details in this workspace's saved snapshots, such as "
            + "those saved before 2.12, are no longer removed automatically after a collect on "
            + "this Mac. Config Doctor's Remove account names still removes them when you choose "
            + "it, unless something holds the removal back."), treat)
        XCTAssertFalse(treat.contains("is refused for this workspace"), treat)

        let stop = ConfigDoctorService.stopTreatingAsSharedEffects().joined(separator: "\n")
        XCTAssertTrue(stop.contains("beyond the newest \(BackupMaintenance.defaultKeepCount)"), stop)
        XCTAssertFalse(stop.contains("keep count"), stop)
        XCTAssertTrue(stop.contains(
            "From the next collect on this Mac, account names and purchasing details in this "
            + "workspace's saved snapshots, such as those saved before 2.12, and in merged "
            + "workspace folders can be removed automatically again when the folders involved "
            + "are local, unless something else holds the removal back. The removal cannot be "
            + "undone. To keep those in this workspace, set jamf_cli.keep_account_names to true "
            + "first."), stop)
    }

    /// The text above is only true while these hold, so the test drives each one through the
    /// code that applies it: backups are held and pruning is scoped while a pin exists, the
    /// account-name pass refuses, and all of it goes when the pin does.
    func testWhatTheConsentSaysIsHeldWhileThePinExistsAndReleasedWithIt() throws {
        try write(try proConfig())
        func backupsPlace() -> String? {
            BackupMaintenance.sharedStorageDescription(
                workspace.appendingPathComponent("backups"), profile: profile,
                volumeIsLocal: { _ in true }, pinnedIsShared: true, appSupport: appSupport)
        }
        func accountNames() -> AccountNameReduceGate.Storage {
            var probes = AccountNameReduceGate.Probes()
            probes.volumeIsLocal = { _ in true }
            probes.home = root
            let name = profile
            let support = appSupport!
            probes.hasPin = { SharedConfigPin.hasPin(profile: $0, appSupport: support) }
            return AccountNameReduceGate.storage(
                workspace: WorkspaceID(name)!, workspaceURL: workspace,
                configText: "shared_workspace:\n  enabled: false\n",
                folders: [], probes: probes)
        }
        XCTAssertNil(backupsPlace())
        XCTAssertEqual(accountNames(), .local)
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
        XCTAssertEqual(backupsPlace(), "in a shared workspace")
        XCTAssertEqual(accountNames(), .shared("this Mac pins its shared config"))
        // The grace the consent states: no choice in config.yaml, scheduled backups already
        // ran here, so the Jamf Pro backup goes on for the limit and then waits.
        func proPlan(used: Int) -> ProBackup.Plan {
            ProBackup.plan(
                setting: SharedConfigPin.proBackupSetting(
                    nil, profile: profile, appSupport: appSupport, persist: false),
                place: backupsPlace(), hasScheduledHistory: { true }, graceRunsUsed: { used })
        }
        XCTAssertEqual(proPlan(used: 0), .runWhileAsking(
            place: "in a shared workspace", runsLeft: BackupMaintenance.graceRunsBeforeAsking))
        guard case .skip(_, .asking) = proPlan(used: BackupMaintenance.graceRunsBeforeAsking)
        else { return XCTFail("the grace did not end") }

        try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: try XCTUnwrap(stopPreview()), appSupport: appSupport)
        XCTAssertNil(backupsPlace())
        XCTAssertEqual(accountNames(), .local)
    }

    // MARK: - Stopping

    private func stopPreview() throws -> SharedConfigPin.StopTreatingAsShared? {
        try SharedConfigPin.previewStopTreatingAsShared(profile: profile, appSupport: appSupport)
    }

    private func treat() throws {
        try SharedConfigPin.treatAsShared(
            profile: profile, shown: try XCTUnwrap(preview()), appSupport: appSupport)
    }

    func testStoppingRemovesThePinAndReleasesTheHeldValuesFromConfigYaml() throws {
        try write(try proConfig())
        let before = try Data(contentsOf: configURL)
        try treat()
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertNil(ReportLogo.load(from: config, profile: profile, warn: { _ in }), "held")
        let shown = try XCTUnwrap(stopPreview())
        XCTAssertEqual(shown.released.map(\.key), [.brandingLogoPath], "what resumes is listed")

        try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: shown, appSupport: appSupport)

        XCTAssertFalse(storeExists)
        XCTAssertTrue(SharedConfigPin.check(profile: profile, appSupport: appSupport).isLocal)
        XCTAssertNotNil(ReportLogo.load(from: config, profile: profile, warn: { _ in }),
                        "the logo path takes effect from config.yaml")
        XCTAssertEqual(try Data(contentsOf: configURL), before, "config.yaml is not written")
        XCTAssertNotNil(try preview(), "and it can be treated as shared again")
    }

    func testStoppingNeedsAPinThatCanBeReadAndAConfigThatCanBeRead() throws {
        try write(try proConfig())
        XCTAssertNil(try stopPreview(), "no pin, nothing to stop")
        try treat()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let good = try Data(contentsOf: store)
        let shown = try XCTUnwrap(stopPreview())
        try fileManager.removeItem(at: store)
        XCTAssertThrowsError(try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .notPinned)
        }
        try good.write(to: store)
        try Data("not a pin".utf8).write(to: store)
        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .pinUnreadable)
        }
        XCTAssertEqual(try Data(contentsOf: store), Data("not a pin".utf8), "left as it was")
        try good.write(to: store)
        try fileManager.removeItem(at: configURL)
        try fileManager.createSymbolicLink(at: configURL, withDestinationURL: away)
        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .configUnreadable)
        }
        XCTAssertTrue(storeExists)
    }

    /// A folder the app sees as shared gets its pin back at the next look, so removing it would
    /// only hide it for a moment; the pin there is not this Mac's to drop.
    func testAFolderTheAppSeesAsSharedKeepsItsPin() throws {
        try write("shared_workspace:\n  enabled: true\n")
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertTrue(storeExists)
        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .seenAsShared)
        }
        let pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertThrowsError(try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: .init(released: [], pin: pin),
            appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .seenAsShared)
        }
        XCTAssertTrue(storeExists)
        XCTAssertNil(rows().first { $0.id == "shared_config.pinned_here" })
    }

    /// The file the app does not see as shared names a product the pin holds; a peer then makes
    /// `profiles` a block that names none (and no key the pin holds). No drift lists it (the pinned product stays in
    /// force), but stopping drops the pin and this Mac moves to the file's own product: the
    /// preview lists it as released.
    func testStoppingListsAPinnedProductThatConfigYamlNoLongerNames() throws {
        try write("profiles:\n  jamf_school: \(profile)\n")
        try treat()
        let pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertEqual(pin.product, "jamf_school", "set up: the pin holds the product")
        try write("profiles:\n  other: x\n")
        let before = try Data(contentsOf: configURL)
        XCTAssertEqual(SharedConfigPin.check(
            profile: profile, appSupport: appSupport, persist: false).drifts, [],
            "set up: no drift lists the product")

        let shown = try XCTUnwrap(stopPreview())

        XCTAssertEqual(shown.released.map(\.key), [.product])
        XCTAssertTrue(shown.released.first?.pinned.contains("School") == true,
                      "what the pin holds is shown: \(String(describing: shown.released.first))")
        try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: shown, appSupport: appSupport)
        XCTAssertFalse(storeExists)
        XCTAssertEqual(try Data(contentsOf: configURL), before, "config.yaml is not written")
    }

    /// A sync marker the app reads makes the folder shared whatever the switch says, so the
    /// pin there is not this Mac's to drop; neither the pin nor config.yaml changes.
    func testAFolderWithASyncMarkerAndNoSwitchKeepsItsPin() throws {
        try write("")
        try treat()
        try fileManager.createDirectory(
            at: workspace.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        let pinBefore = try Data(contentsOf: store)
        let configBefore = try Data(contentsOf: configURL)

        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .seenAsShared)
        }
        XCTAssertEqual(try Data(contentsOf: store), pinBefore)
        XCTAssertEqual(try Data(contentsOf: configURL), configBefore)
    }

    /// The command passes its flags on as typed: dropping `undo` would make `--undo --apply` pin.
    func testTheCommandPassesUndoOnToThePlan() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/CLI/UtilityCommands.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(
            "runTreatAsShared(profile: profile, apply: apply, undo: undo)"))
    }

    func testAChangeBetweenShowingAndStoppingIsRefusedAndTheFileIsKept() throws {
        try write(try proConfig())
        try treat()
        let shown = try XCTUnwrap(stopPreview())
        try write(try proConfig().replacingOccurrences(
            of: "hooks.example.com/a", with: "hooks.example.com/other"))
        XCTAssertThrowsError(try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: shown, appSupport: appSupport)) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .changedSinceShown)
        }
        XCTAssertTrue(storeExists)
    }

    func testThePinnedHereRowCarriesTheStopActionAndSaysWhatResumes() throws {
        try write(try proConfig())
        try treat()
        let row = try XCTUnwrap(rows().first { $0.id == "shared_config.pinned_here" })
        guard case .stopTreatingAsShared(let named, let plan)? = row.action else {
            return XCTFail("no action")
        }
        XCTAssertEqual(named, profile)
        XCTAssertEqual(plan.released.map(\.key), [.brandingLogoPath])
        let lines = ConfigDoctorService.stopTreatingAsSharedLines(plan, workspace: workspace)
            .joined(separator: "\n")
        for text in ["Stopping releases", "branding.logo_path", "pruning deletes the oldest",
                     "removed automatically again", "no other Mac or person writes"] {
            XCTAssertTrue(lines.contains(text), text)
            XCTAssertTrue(AuditView.stopTreatingAsSharedMessage(plan).contains(text), text)
        }
        XCTAssertTrue(row.detail.contains("no other Mac or person writes"))
    }

    func testTheCommandPrintsTheStopWithoutApplyAndRemovesThePinWithIt() throws {
        try write("notify:\n  url: \"https://hooks.example.com/a\"\n")
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: true, appSupport: appSupport), 0)
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: false, undo: true, appSupport: appSupport), 0)
        XCTAssertTrue(storeExists, "the list alone removes nothing")
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: true, undo: true, appSupport: appSupport), 0)
        XCTAssertFalse(storeExists)
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: true, undo: true, appSupport: appSupport), 0,
            "nothing pinned is not an error")
    }

    /// A one-shot `--undo --apply` would release values nobody read first, and the people it
    /// protects against can edit them: the command stops only when nothing would take effect.
    func testTheCommandWillNotReleaseAHeldValueInOneStep() throws {
        try write(try proConfig())
        try treat()
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: false, undo: true, appSupport: appSupport), 0,
            "the list itself still prints")
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: true, undo: true, appSupport: appSupport), 1)
        XCTAssertTrue(storeExists, "the held logo path stays held")
    }

    /// The row lists a value as shown, and a confirmation would release it unread: a value that
    /// cannot be shown whole is refused here as it is on a row's Confirm.
    func testStoppingRefusesAReleasedValueThatCannotBeShownWhole() throws {
        try write(try proConfig())
        try treat()
        try write(try proConfig().replacingOccurrences(
            of: try logo(), with: try logo() + "/" + String(repeating: "a", count: 1100)))
        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .notShownWhole(.brandingLogoPath))
        }
        XCTAssertTrue(storeExists)
    }

    /// A peer who turns `shared_workspace.enabled` off makes the folder look local, which would
    /// let a stop release everything held since: that change is confirmed first.
    func testStoppingWaitsForAPeersSwitchOffOfTheSharedSwitch() throws {
        let shared = "shared_workspace:\n  enabled: true\n"
        try write(shared + (try proConfig()))
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertTrue(storeExists)
        try write("shared_workspace:\n  enabled: false\n" + (try proConfig()))
        XCTAssertThrowsError(try stopPreview()) {
            XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .sharedSwitchChanged)
        }
        XCTAssertTrue(storeExists)

        let drift = try XCTUnwrap(SharedConfigPin.check(
            profile: profile, appSupport: appSupport).drifts.first { $0.key == .sharedEnabled })
        try SharedConfigPin.confirmShown(
            profile: profile, drifts: [drift], appSupport: appSupport)
        let plan = try XCTUnwrap(stopPreview(), "once the switch change is confirmed")
        XCTAssertFalse(plan.released.contains { $0.key == .sharedEnabled })
    }

    func testTheCommandWillNotStopAFolderTheAppSeesAsShared() throws {
        try write("shared_workspace:\n  enabled: true\n")
        _ = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        XCTAssertEqual(
            runTreatAsShared(profile: profile, apply: true, undo: true, appSupport: appSupport), 1)
        XCTAssertTrue(storeExists)
    }

    // MARK: - One test per product where the config shape differs

    func testAJamfSchoolWorkspaceListsItsWebhook() throws {
        try write("""
        profiles:
          jamf_school: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        let shown = try XCTUnwrap(preview())
        XCTAssertTrue(shown.held.isEmpty)
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
        XCTAssertTrue(storeExists)
    }

    func testAProtectOnlyWorkspaceHoldsItsLoginAndListsItsWebhook() throws {
        try write("""
        profiles:
          protect: \(profile)
        notify:
          url: "https://hooks.example.com/a"
        """)
        let shown = try XCTUnwrap(preview())
        XCTAssertEqual(shown.held.map(\.key), [.protectProfile])
        XCTAssertEqual(shown.review.map(\.key), [.notifyDetail, .notifyURL])
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key),
            [.protectProfile])
    }

    /// VoiceOver steps through the sheet's texts, so each consequence is one of its own.
    func testTheSheetShowsEachConsequenceAsItsOwnParagraph() {
        let message = AuditView.treatAsSharedMessage(.init(held: [], review: []))
        let paragraphs = SharedWorkspaceSheet.paragraphs(message)
        for consequence in ConfigDoctorService.treatAsSharedConsequences() {
            XCTAssertTrue(paragraphs.contains(consequence), consequence)
        }
        XCTAssertEqual(paragraphs.joined(separator: "\n\n"), message)
    }

    func testTheStopSheetShowsEachSentenceAsItsOwnParagraph() throws {
        let pin = try XCTUnwrap(SharedConfigPin.current(fromYAML: "", profile: nil))
        let nothing = SharedConfigPin.StopTreatingAsShared(released: [], pin: pin)
        XCTAssertEqual(
            SharedWorkspaceSheet.paragraphs(AuditView.stopTreatingAsSharedMessage(nothing)),
            ConfigDoctorService.stopTreatingAsSharedLines(nothing, workspace: workspace))

        let one = SharedConfigPin.StopTreatingAsShared(
            released: [SharedConfigPin.Drift(key: .notifyURL, pinned: "a", current: "b")], pin: pin)
        let message = AuditView.stopTreatingAsSharedMessage(one)
        let paragraphs = SharedWorkspaceSheet.paragraphs(message)
        XCTAssertEqual(paragraphs.first, ConfigDoctorService.stopTreatingAsSharedLines(
            one, workspace: workspace).first)
        XCTAssertTrue(paragraphs[1].hasSuffix("notify.url"), paragraphs[1])
        XCTAssertEqual(
            Array(paragraphs.dropFirst(2)), ConfigDoctorService.stopTreatingAsSharedEffects())
        XCTAssertEqual(paragraphs.joined(separator: "\n\n"), message)
    }

    /// The held keys read as a sentence's list, in the app's language.
    func testTheDialogJoinsTheHeldKeysAsAList() {
        let held = [SharedConfigPin.Key.notifyURL, .notifyDetail].map {
            SharedConfigPin.Drift(key: $0, pinned: "a", current: "b")
        }
        let dialog = AuditView.treatAsSharedMessage(.init(held: held, review: []))
        XCTAssertTrue(dialog.contains("notify.url and notify.detail"), dialog)
    }

}

@MainActor
final class SharedWorkspaceSheetTests: XCTestCase {

    /// Stopping is destructive, so Return does not press its button; treating keeps the default.
    func testOnlyTheStopSheetsConfirmIsDestructive() throws {
        let pin = try XCTUnwrap(SharedConfigPin.current(fromYAML: "", profile: nil))
        let stop = SharedWorkspaceSheet.stopping(.init(released: [], pin: pin), onConfirm: {})
        XCTAssertTrue(stop.isDestructive)
        XCTAssertEqual(stop.confirmTitle, "Stop treating as shared")
        XCTAssertEqual(stop.title, "Stop treating this workspace as shared on this Mac?")
        let treat = SharedWorkspaceSheet.treating(.init(held: [], review: []), onConfirm: {})
        XCTAssertFalse(treat.isDestructive)
        XCTAssertEqual(treat.confirmTitle, "Treat as shared")
        XCTAssertEqual(treat.title, "Treat this workspace as shared on this Mac?")
    }

    func testSpaceScrollsOnePageAndIsLeftAloneWhenTheTextFits() {
        func target(shift: Bool, offset: CGFloat, end: CGFloat) -> CGFloat? {
            SharedWorkspaceSheet.scrollTarget(
                .space, shift: shift, offset: offset, visible: 300, end: end)
        }
        XCTAssertEqual(target(shift: false, offset: 0, end: 500), 260)
        XCTAssertEqual(target(shift: false, offset: 400, end: 500), 500)
        XCTAssertEqual(target(shift: true, offset: 500, end: 500), 240)
        XCTAssertEqual(target(shift: true, offset: 100, end: 500), 0)
        XCTAssertNil(target(shift: false, offset: 0, end: 0))
        XCTAssertNil(target(shift: true, offset: 0, end: 0))
    }

    // MARK: Keys, through a presented sheet

    private struct Presenter: View {
        let sheet: SharedWorkspaceSheet
        @State private var isPresented = true

        var body: some View {
            Color.clear.sheet(isPresented: $isPresented) { sheet }
        }
    }

    func testReturnRunsTheTreatActionOnceAndSpaceScrollsItsText() async throws {
        let keys = SharedConfigPin.Key.allCases
        var runs = 0
        let (window, sheet) = try await present(.treating(
            .init(
                held: keys.dropLast(3).map { .init(key: $0, pinned: "", current: "x") },
                review: keys.suffix(3).map { .init(key: $0, current: "x", currentToken: "x") }),
            onConfirm: { runs += 1 }))
        defer { close(window) }

        try await scrollWithSpace(sheet)
        try press("\r", code: 36, in: sheet)
        try await waitUntil("Return closes the sheet") { window.attachedSheet == nil }
        XCTAssertEqual(runs, 1)
    }

    func testReturnLeavesTheStopSheetUpAndSpaceScrollsItsText() async throws {
        let pin = try XCTUnwrap(SharedConfigPin.current(fromYAML: "", profile: nil))
        let released = SharedConfigPin.Key.allCases.map {
            SharedConfigPin.Drift(key: $0, pinned: "", current: "x")
        }
        var runs = 0
        let (window, sheet) = try await present(
            .stopping(.init(released: released, pin: pin), onConfirm: { runs += 1 }))
        defer { close(window) }

        try await scrollWithSpace(sheet)
        try press("\r", code: 36, in: sheet)
        // Long enough for a sheet that Return closed to have left the window.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(runs, 0, "Return does not run the stop action")
        XCTAssertTrue(window.attachedSheet === sheet, "the sheet stays presented")

        // Escape reaches the same sheet, so the keys above were delivered to it.
        try press("\u{1B}", code: 53, in: sheet)
        try await waitUntil("Escape closes the sheet") { window.attachedSheet == nil }
        XCTAssertEqual(runs, 0)
    }

    /// A window with `sheet` presented on it the way a screen presents it. The caller closes the
    /// window; when no sheet is presented on it, it is closed here.
    private func present(_ sheet: SharedWorkspaceSheet) async throws -> (NSWindow, NSWindow) {
        try XCTSkipIf(NSScreen.screens.isEmpty, "no window server: a sheet cannot be presented")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Presenter(sheet: sheet))
        // A sheet is presented only on a window that is ordered in; neither needs to be seen.
        window.alphaValue = 0
        window.orderFront(nil)
        do {
            try await waitUntil("the sheet is presented") { window.attachedSheet != nil }
            let presented = try XCTUnwrap(window.attachedSheet)
            presented.alphaValue = 0
            return (window, presented)
        } catch {
            close(window)
            throw error
        }
    }

    private func close(_ window: NSWindow) {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.orderOut(nil)
        window.contentView = nil
    }

    /// Waits for the text to have focus, then presses Space until it has moved. The text can get
    /// focus some time after the sheet appears, and Space before that presses Cancel. Down does
    /// nothing on a button, so the text moving on Down shows it has the keys.
    private func scrollWithSpace(_ sheet: NSWindow) async throws {
        try await waitUntil("the text is taller than its view") {
            guard let scroll = Self.scrollView(in: sheet.contentView),
                  let text = scroll.documentView else { return false }
            return text.frame.height > scroll.contentView.bounds.height + 1
        }
        let scroll = try XCTUnwrap(Self.scrollView(in: sheet.contentView))
        let top = scroll.contentView.bounds.minY
        try await waitUntil("Down scrolls the focused text") {
            if scroll.contentView.bounds.minY > top + 1 { return true }
            try press("\u{F701}", code: 125, in: sheet)
            return false
        }
        try press("\u{F729}", code: 115, in: sheet)
        try await waitUntil("Home returns to the top") {
            scroll.contentView.bounds.minY <= top + 1
        }
        try await waitUntil("Space scrolls the text") {
            if scroll.contentView.bounds.minY > top + 1 { return true }
            try press(" ", code: 49, in: sheet)
            return false
        }
    }

    private static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        return view as? NSScrollView
            ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// A key as the app delivers it: offered as a key equivalent, then to the focused view.
    private func press(_ characters: String, code: UInt16, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    private func waitUntil(_ what: String, _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while try !condition() {
            guard Date() < deadline else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
