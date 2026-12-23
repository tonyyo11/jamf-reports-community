import XCTest
@testable import JamfReports

/// A first look whose pin cannot be saved holds every key (`SharedConfigPinUnsavedFirstSightTests`).
/// The folder, logo, product and login readers look at the pin without writing it
/// (`persist: false`), so they have to read the same hold while that look's failure stands, not a
/// clean first sight of whatever the shared config.yaml says now.
final class SharedConfigPinUnsavedHoldReadersTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinhold"
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!
    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pinhold-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        // The app's own folder under a test root: most readers here take no other.
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let root = root!
        let support = appSupport!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            // Before any test sets the flag, so a test that fails half way still clears it: nothing
            // can remove an immutable folder that is left behind.
            _ = chflags(support.path, 0)
            var info = stat()
            XCTAssertEqual(lstat(support.path, &info), 0)
            XCTAssertEqual(info.st_flags & UInt32(UF_IMMUTABLE), 0, "the lock is gone")
            try? FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "and so is the root")
        }
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try png.write(to: workspace.appendingPathComponent("logo.png"))
        try write(redirected: false)
    }

    /// The shared config with every folder key in the workspace and, when `redirected`, a
    /// different folder for each than the first look saw.
    private func write(
        redirected: Bool, product: String = "jamf_pro", skipping: String? = nil,
        sharing: Bool = true
    ) throws {
        let folder = redirected ? "elsewhere" : "ReportsHere"
        let skip = skipping.map { "\n  collect_skip:\n    - \($0)" } ?? ""
        try """
        shared_workspace:
          enabled: \(sharing)
        profiles:
          \(product): \(profile)
        output:
          output_dir: "\(folder)"
          archive_dir: "\(folder)-archive"
        jamf_cli:
          data_dir: "\(folder)-data"\(skip)
        charts:
          historical_csv_dir: "\(folder)-history"
        html:
          history_file: "\(folder)-history.json"
        branding:
          logo_path: "logo.png"
        protect:
          enabled: true
          profile: "\(profile)-protect"
        """.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// Immutable, not read-only: every call to `AppSupport.directory()` sets this folder's mode
    /// again, one from another class's leftover work included, and that undoes a mode.
    private func lock() throws {
        XCTAssertEqual(chflags(appSupport.path, UInt32(UF_IMMUTABLE)), 0)
        // Root, or a filesystem that ignores the mode, writes anyway: nothing to test there.
        try XCTSkipIf(
            fileManager.isWritableFile(atPath: appSupport.path), "the folder stayed writable")
    }

    private func unlock() throws {
        XCTAssertEqual(chflags(appSupport.path, 0), 0)
    }

    private func check(persist: Bool = true) -> SharedConfigPin.Check {
        SharedConfigPin.check(profile: profile, appSupport: appSupport, persist: persist)
    }

    /// The persisting look that cannot write, as a scheduled run or the app's refresh makes it.
    @discardableResult
    private func failTheFirstSave() throws -> SharedConfigPin.Check {
        try lock()
        let failed = check()
        XCTAssertNil(failed.pinned)
        XCTAssertEqual(failed.drifts.count, SharedConfigPin.Key.allCases.count)
        return failed
    }

    private func heldAsNotSaved(_ drift: SharedConfigPin.Drift) -> Bool {
        drift.pinned == SharedConfigPin.pinNotSavedNote && drift.pinnedIsNote
    }

    // MARK: - The look itself

    func testALookThatWritesNothingReadsTheHoldTheFailedLookLeft() throws {
        try failTheFirstSave()
        let reading = check(persist: false)
        XCTAssertNil(reading.pinned)
        XCTAssertEqual(reading.drifts.map(\.key), SharedConfigPin.Key.allCases)
        XCTAssertTrue(reading.drifts.allSatisfy(heldAsNotSaved), "\(reading.drifts)")
        XCTAssertTrue(SharedConfigPin.Key.allCases.allSatisfy(reading.awaitsConfirm))
    }

    /// `shared_workspace.enabled: false` does not opt out of a pin, since a peer can write it;
    /// it does not opt out of a first sight this Mac could not save either.
    func testTurningTheSharingSwitchOffAfterAFailedFirstSaveReleasesNothing() throws {
        try failTheFirstSave()
        try write(redirected: true, sharing: false)
        let reading = check(persist: false)
        XCTAssertFalse(reading.isLocal)
        XCTAssertEqual(reading.drifts.map(\.key), SharedConfigPin.Key.allCases)
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).outputDir)
        XCTAssertTrue(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    /// Every read after the first answers from the product cache, which holds no unsaved look.
    func testTheProductOfAFailedFirstLookIsReadEveryTime() throws {
        try failTheFirstSave()
        try write(redirected: true, product: "jamf_school")
        for read in 1...3 {
            XCTAssertEqual(
                SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport), .jamfPro,
                "read \(read)")
        }
    }

    /// A key a later look adopted and could not save is remembered beside the stored pin. A stop
    /// that kept it would leave the workspace held with no pin on disk to stop again.
    func testStoppingForgetsAnAdoptionThatWasNotSaved() throws {
        try write(redirected: false, sharing: false)
        try SharedConfigPin.treatAsShared(
            profile: profile,
            shown: try XCTUnwrap(SharedConfigPin.previewTreatAsShared(
                profile: profile, appSupport: appSupport)),
            appSupport: appSupport)
        var older = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.notifyDetail.rawValue }
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        try lock()
        XCTAssertTrue(
            check().drifts.contains { $0.key == .notifyDetail && heldAsNotSaved($0) }, "set up")
        try unlock()

        try SharedConfigPin.stopTreatingAsShared(
            profile: profile,
            shown: try XCTUnwrap(SharedConfigPin.previewStopTreatingAsShared(
                profile: profile, appSupport: appSupport)),
            appSupport: appSupport)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        XCTAssertTrue(check(persist: false).isLocal)
    }

    // MARK: - The folder and file readers

    func testEveryFolderKeyReadsItsSafeValueAfterAFailedFirstSave() throws {
        try failTheFirstSave()
        try write(redirected: true)
        let safe = { (section: String, key: String) in
            SharedConfigPin.safePathValue(workspace: self.workspace, section: section, key: key)
        }
        XCTAssertEqual(safe("output", "output_dir") as? String, "")
        XCTAssertEqual(safe("output", "archive_dir") as? String, "")
        XCTAssertEqual(safe("jamf_cli", "data_dir") as? String, "")
        XCTAssertEqual(safe("charts", "historical_csv_dir") as? String, "")
        XCTAssertEqual(safe("html", "history_file") as? String, "")
        XCTAssertEqual(safe("branding", "logo_path") as? String, "")
        XCTAssertEqual(safe("output", "allow_absolute_paths") as? Bool, false)
    }

    func testTheReportsFolderIsTheDefaultOneNotTheSharedFilesAfterAFailedFirstSave() throws {
        try failTheFirstSave()
        try write(redirected: true)
        let folder = try WorkspacePaths.outputDir(for: profile)
        XCTAssertEqual(folder.lastPathComponent, WorkspacePaths.generatedReportsDirName)
    }

    func testTheLogoIsNotEmbeddedAfterAFailedFirstSave() throws {
        try failTheFirstSave()
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertNil(ReportLogo.load(from: config, profile: profile, warn: { _ in }))
    }

    func testAValueARunHoldsIsNotTheOnePinnedAfterAFailedFirstSave() throws {
        try failTheFirstSave()
        XCTAssertFalse(SharedConfigPin.pathInHandMatchesPin(
            .outputDir, typed: "ReportsHere", profile: profile, appSupport: appSupport))
        XCTAssertFalse(SharedConfigPin.pathInHandMatchesPin(
            .htmlHistoryFile, typed: "ReportsHere-history.json", profile: profile,
            appSupport: appSupport))
    }

    func testAnOverrideAnswerGivenBeforeTheFailureIsNotKeptAcrossIt() throws {
        // A clean first look answers "no overrides" and the answer is cached by config digest.
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).isEmpty)
        try failTheFirstSave()
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).outputDir)
    }

    // MARK: - The login, opt-in and product readers

    func testALoginStaysHeldForALookThatWritesNothing() throws {
        try failTheFirstSave()
        XCTAssertFalse(SharedConfigPin.protectAllowed(
            profile: profile, name: "\(profile)-protect", appSupport: appSupport, persist: false))
    }

    func testTheProductStaysTheOneTheFirstLookSawAfterAFailedFirstSave() throws {
        try failTheFirstSave()
        try write(redirected: false, product: "jamf_school")
        let environment = EnvironmentProfiles.resolve(
            config: try ConfigLoader.load(from: configURL), workspace: profile,
            appSupport: appSupport)
        XCTAssertFalse(environment.isSchool, "the product the failed first look saw stands")
        XCTAssertNotNil(environment.jamfPro)
    }

    // MARK: - The skip list

    /// The base applied the file's list; the hold must not turn every source on. Skipping only
    /// narrows what is collected, so the first sight's list stands while the pin cannot be saved.
    func testASourceTheFileTurnsOffStaysOffWhileThePinCannotBeSaved() throws {
        try write(redirected: false, skipping: "sofa")
        try lock()
        let list = SharedConfigPin.collectSkipList(
            configured: ["sofa"], profile: profile, appSupport: appSupport)
        XCTAssertEqual(list.effective, ["sofa"])
        XCTAssertTrue(list.drifted, "still held: nothing is pinned")
    }

    /// The same for a pin from before the key: the list the upgrade adopted stands while it
    /// cannot be saved, with config.yaml readable or not.
    func testASourceStaysOffWhileAnOlderPinCannotTakeTheList() throws {
        try write(redirected: false, skipping: "sofa")
        var older = try XCTUnwrap(check(persist: false).pinned)
        older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.collectSkip.rawValue }
        older.collectSkip = ""
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        try lock()
        for broken in [false, true] {
            if broken { try "output: [".write(to: configURL, atomically: true, encoding: .utf8) }
            let list = SharedConfigPin.collectSkipList(
                configured: ["sofa"], profile: profile, appSupport: appSupport)
            XCTAssertEqual(list.effective, ["sofa"], "config.yaml broken: \(broken)")
        }
    }

    /// The same while config.yaml itself cannot be read (half synced, or broken by a peer).
    func testASourceTurnedOffStaysOffWhenTheFileBreaksToo() throws {
        try write(redirected: false, skipping: "sofa")
        try failTheFirstSave()
        try "output: [".write(to: configURL, atomically: true, encoding: .utf8)
        let list = SharedConfigPin.collectSkipList(
            configured: [], profile: profile, appSupport: appSupport)
        XCTAssertEqual(list.effective, ["sofa"])
    }

    /// A pin file that cannot be read has no first sight to fall back on: it turns nothing off,
    /// as documented on `collectSkipList`.
    func testAnUnreadablePinStillTurnsNothingOff() throws {
        try write(redirected: false, skipping: "sofa")
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try Data("not json".utf8).write(to: store)
        let list = SharedConfigPin.collectSkipList(
            configured: ["sofa"], profile: profile, appSupport: appSupport)
        XCTAssertEqual(list.effective, [])
    }

    /// A first look at a config that names no product holds none: no reader gets a default one.
    /// The file's product applies as it does for a saved pin with none, and the look that saves
    /// the pin takes it as a first sight, listed for review and not as a change.
    func testAFirstLookThatSawNoProductHoldsNone() throws {
        try writeNamingNoProduct()
        try failTheFirstSave()
        XCTAssertNil(SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport))
        XCTAssertEqual(try resolved().product, nil)

        try write(redirected: false, product: "jamf_school")
        XCTAssertNil(SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport))
        XCTAssertTrue(try resolved().isSchool)

        try unlock()
        let saved = check()
        XCTAssertFalse(saved.isDrifted(.product), "\(saved.drifts.map(\.key))")
        XCTAssertTrue(saved.review.contains { $0.key == .product })
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport), .jamfSchool)
    }

    private func writeNamingNoProduct() throws {
        try """
        shared_workspace:
          enabled: true
        profiles:
          platform: "\(profile)-platform"
        """.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func resolved() throws -> EnvironmentProfiles {
        EnvironmentProfiles.resolve(
            config: try ConfigLoader.load(from: configURL), workspace: profile,
            appSupport: appSupport)
    }

    // MARK: - A pin that could not take a new key

    /// The other failed save: a pin exists and lacks a key this build learned.
    func testALookThatWritesNothingHoldsTheKeyAFailedUpgradeAdopted() throws {
        var older = try XCTUnwrap(check(persist: false).pinned)
        older.pinnedKeys.removeAll { $0 == SharedConfigPin.Key.htmlHistoryFile.rawValue }
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        XCTAssertFalse(SharedConfigPin.pathOverrides(workspace: workspace).historyFile)
        try lock()
        XCTAssertEqual(check().drifts.map(\.key), [.htmlHistoryFile])

        let reading = check(persist: false)
        XCTAssertEqual(reading.drifts.map(\.key), [.htmlHistoryFile])
        XCTAssertTrue(reading.drifts.allSatisfy(heldAsNotSaved), "\(reading.drifts)")
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).historyFile)

        try unlock()
        XCTAssertTrue(check().drifts.isEmpty)
        XCTAssertTrue(check(persist: false).drifts.isEmpty)
        XCTAssertFalse(SharedConfigPin.pathOverrides(workspace: workspace).historyFile)
    }

    /// What a peer writes between the failed upgrade and the save that lands reads as a change,
    /// and the product the first look adopted is the one in force meanwhile.
    func testAFailedUpgradeKeepsTheValuesItSaw() throws {
        var older = try XCTUnwrap(check(persist: false).pinned)
        let learned: [SharedConfigPin.Key] = [.htmlHistoryFile, .product]
        older.pinnedKeys.removeAll { name in learned.contains { $0.rawValue == name } }
        older.product = ""
        try SharedConfigPin.save(older, profile: profile, appSupport: appSupport)
        try lock()
        XCTAssertEqual(Set(check().drifts.map(\.key)), Set(learned))
        try write(redirected: true, product: "jamf_school")
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport), .jamfPro)
        try unlock()
        let saved = check()
        XCTAssertTrue(saved.isDrifted(.product))
        XCTAssertTrue(saved.isDrifted(.htmlHistoryFile))
        XCTAssertEqual(saved.pinned?.htmlHistoryFile, "ReportsHere-history.json")
    }

    // MARK: - The hold ends

    func testTheHoldEndsWhenASaveLands() throws {
        try failTheFirstSave()
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).outputDir)
        try unlock()
        let saved = check()
        XCTAssertNotNil(saved.pinned)
        XCTAssertTrue(saved.drifts.isEmpty)
        let reading = check(persist: false)
        XCTAssertNotNil(reading.pinned)
        XCTAssertTrue(reading.drifts.isEmpty)
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).isEmpty)
    }

    /// A Confirm saves the pin and ends the hold for every reader, not only for the next look.
    func testAConfirmThatSavesEndsTheHoldForEveryReader() throws {
        let shown = try failTheFirstSave().drifts
        try unlock()
        try SharedConfigPin.confirm(profile: profile, drifts: shown, appSupport: appSupport)
        XCTAssertTrue(check(persist: false).drifts.isEmpty)
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).isEmpty)
    }

    /// Another process (the scheduled run) saves the pin: the look kept here has nothing left to
    /// hold, so when that pin is removed later nothing brings the first look back.
    func testAPinAnotherProcessSavedEndsTheRememberedLook() throws {
        let seen = try XCTUnwrap(check(persist: false).pinned)
        try failTheFirstSave()
        try unlock()
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport))
        try JSONEncoder().encode(seen).write(to: store)
        XCTAssertTrue(check(persist: false).drifts.isEmpty)
        try fileManager.removeItem(at: store)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    /// A save made in the app confirms the key it wrote. When it is what creates the pin, the
    /// other keys are the first look's, not what a peer wrote since.
    func testASaveInTheAppDoesNotPinAPeersEditMadeWhileNothingCouldBeSaved() throws {
        try failTheFirstSave()
        try write(redirected: true)
        try unlock()
        SharedConfigPin.confirmWritten(
            [.brandingLogoPath: "logo.png"], profile: profile, appSupport: appSupport)
        let pin = try XCTUnwrap(SharedConfigPin.load(profile: profile, appSupport: appSupport))
        XCTAssertEqual(pin.outputDir, "ReportsHere")
        let after = check()
        XCTAssertTrue(after.isDrifted(.outputDir))
        XCTAssertFalse(after.isDrifted(.brandingLogoPath))
    }

    /// The pin that is saved in the end is the first look's, so what a peer wrote while no pin
    /// could be saved reads as a change and not as the first sight.
    func testAChangeMadeBeforeTheSaveLandsReadsAsAChange() throws {
        try failTheFirstSave()
        try write(redirected: true)
        try unlock()
        let saved = check()
        XCTAssertEqual(saved.pinned?.outputDir, "ReportsHere")
        XCTAssertTrue(saved.isDrifted(.outputDir))
        XCTAssertFalse(saved.isDrifted(.brandingLogoPath), "unchanged, so nothing to confirm")
        XCTAssertEqual(
            SharedConfigPin.load(profile: profile, appSupport: appSupport)?.outputDir,
            "ReportsHere")
    }

    /// A second look that cannot save either does not take the place of the first.
    func testASecondFailedLookKeepsWhatTheFirstOneSaw() throws {
        try write(redirected: false, skipping: "sofa")
        try failTheFirstSave()
        try write(redirected: true, product: "jamf_school", skipping: "patch-status")
        XCTAssertNil(check().pinned)
        XCTAssertEqual(
            SharedConfigPin.pinnedProduct(profile: profile, appSupport: appSupport), .jamfPro)
        XCTAssertEqual(
            SharedConfigPin.collectSkipList(
                configured: ["patch-status"], profile: profile, appSupport: appSupport).effective,
            ["sofa"])
    }

    /// No failed look in this process, so there is nothing to remember: a look that persists
    /// nothing is still a clean first sight (`SharedConfigPinUnsavedFirstSightTests`).
    func testALookThatWritesNothingInAProcessWithNoFailedLookIsStillACleanFirstSight() throws {
        try lock()
        let reading = check(persist: false)
        XCTAssertNotNil(reading.pinned)
        XCTAssertTrue(reading.drifts.isEmpty)
    }
}
