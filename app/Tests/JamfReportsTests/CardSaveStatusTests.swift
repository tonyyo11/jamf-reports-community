import SwiftUI
import XCTest
@testable import JamfReports

/// What a card tells the person about a save once the reload, the profile switch or the screen
/// it was made on has gone: a refusal or a partial save is theirs to read, for the profile it
/// was made for, and a failed read is not a new value.
@MainActor
final class CardSaveStatusTests: XCTestCase {
    private let profile = "card-status"
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-card-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func configURL() -> URL {
        root.appendingPathComponent(profile).appendingPathComponent("config.yaml")
    }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL(), atomically: true, encoding: .utf8)
    }

    private struct Refused: LocalizedError { var errorDescription: String? { "refused" } }

    // MARK: Customize: a partial save's banner belongs to its profile

    /// Apply made for one profile can fail after the profile was switched; its banner is read
    /// for that profile only, as the save note is, and does not describe another workspace.
    func testAPartialApplyBannerIsReadOnlyForTheProfileItWasMadeFor() {
        let partial = CustomizeView.PartialApply(htmlKept: true, underlying: Refused())
        let store = WorkspaceStore(demoMode: true)
        let options = ChartsOptions(savePNGs: false, perMajorCharts: true, story: .annotated)
        let banner = CustomizeView.failureBanner(
            partial, profile: "a", options: options, in: store)
        XCTAssertEqual(banner.line(for: "a"), partial.errorDescription)
        XCTAssertNil(banner.line(for: "b"))
        XCTAssertEqual(store.chartStory, .annotated, "what a partial Apply wrote is adopted")
    }

    func testABannerForAnApplyThatSavedNothingLeadsWithSaveFailedAndAdoptsNothing() {
        let store = WorkspaceStore(demoMode: true)
        let story = store.chartStory
        let banner = CustomizeView.failureBanner(
            Refused(), profile: "a",
            options: ChartsOptions(savePNGs: false, perMajorCharts: true, story: .annotated),
            in: store)
        XCTAssertEqual(banner.line(for: "a"), "Save failed: refused")
        XCTAssertEqual(store.chartStory, story)
    }

    /// The screen's own calls cannot be driven (private state behind a detached read), so the
    /// lines that carry the behaviour are held in the text, as `ScopeNoteStateClearedTests` does.
    func testCustomizeReadsItsBannerByProfileKeepsItsNoteThroughAReloadAndScopesTheFailure() throws {
        let text = try code("CustomizeView.swift")
        XCTAssertTrue(
            text.contains("saveError?.line(for: workspace.profile)"),
            "the banner is read for the live profile only")
        XCTAssertTrue(
            text.contains("error, profile: profile, options: chartOptions, in: workspace)"),
            "a failure is stored under the profile the Apply captured, not the live one")
        let load = try body(of: "private func loadOptions()", in: text)
        XCTAssertFalse(
            load.contains("saveNote"),
            "a reload after a changed block keeps the note about what the Apply saved")
        XCTAssertTrue(
            text.contains(
                "if case ConfigService.ConfigError.changedOnDisk = cause { loadOptions() }"))
    }

    // MARK: Customize: a failed read of the number format is not one decimal

    /// After a partial Apply the screens adopt the display format as the file holds it now.
    /// A file that does not load holds no format to adopt, so this workspace's last good one
    /// stays; before, it flipped to one decimal though no display write had been made.
    func testAPartialApplyWhoseDisplayReadFailsKeepsThisWorkspacesFormat() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        // The block says one decimal, so a format salvaged from it would also change the screens.
        try write("display:\n  percent_decimals: 1\noutput: \"not a mapping\"\n")
        XCTAssertThrowsError(try ConfigLoader.load(from: configURL()), "the file does not load")
        _ = CustomizeView.settle(
            CustomizeView.PartialApply(htmlKept: true, underlying: Refused()),
            options: .defaults, in: store)
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// The converse, and the tie from `settle` to the reload: a file that loads is adopted.
    func testAPartialApplyAdoptsTheFormatOfAFileThatLoads() throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        store.percentFormat = .standard
        _ = CustomizeView.settle(
            CustomizeView.PartialApply(htmlKept: true, underlying: Refused()),
            options: .defaults, in: store)
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// The reload that reads the whole config (the Config screen, a peer's change) keeps this
    /// workspace's last good format when the file stops loading, and does not hand it to
    /// another workspace whose file does not load either.
    func testAReloadThatCannotReadKeepsThisWorkspacesFormatButNotAnotherOnes() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole)

        try write("display:\n  percent_decimals: 1\noutput: \"not a mapping\"\n")
        _ = try? await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole, "this workspace's last good format stays")

        let other = "card-status-other-format"
        let folder = root.appendingPathComponent(other, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "output: \"not a mapping\"\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        store.profile = other
        _ = try? await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .standard, "another workspace does not inherit it")
    }

    /// A workspace whose file stops loading keeps the format it showed even when another
    /// workspace whose file does not load was shown in between: each keeps its own.
    func testAnUnreadableWorkspaceKeepsItsFormatAfterAnotherUnreadableOneWasShown() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole)

        let other = "card-status-other-format"
        let folder = root.appendingPathComponent(other, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "output: \"not a mapping\"\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        store.profile = other
        _ = try? await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .standard, "another workspace does not inherit it")

        try write("display:\n  percent_decimals: 1\noutput: \"not a mapping\"\n")
        store.profile = profile
        _ = try? await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole, "this workspace's last good format stays")
        XCTAssertEqual(store.rememberedPercentFormat(for: profile), .whole)
        XCTAssertEqual(store.rememberedPercentFormat(for: other), .standard)
    }

    /// A demo workspace under a real workspace's name shows the demo's format after a switch
    /// inside the demo, and the real one's format is there again when the demo ends.
    func testADemoWorkspaceDoesNotTakeTheFormatOfARealOneWithItsName() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole)

        store.demoMode = true
        store.setProfile("card-status-demo-other")
        store.setProfile(profile)
        XCTAssertEqual(store.profile, profile)
        XCTAssertEqual(store.percentFormat, .standard)
        XCTAssertEqual(
            CustomizeView.shownDecimals(read: nil, profile: profile, in: store),
            PercentFormat.standard.decimals)

        store.demoMode = false
        XCTAssertEqual(store.rememberedPercentFormat(for: profile), .whole)
    }

    /// The picker shows what the screens show for its own workspace when the file does not load,
    /// not the format the store still holds from the last workspace, and a switch clears what an
    /// Apply said about the last workspace; the screen's state is private, so the text holds
    /// both.
    func testCustomizeShowsTheLiveFormatForAnUnreadableFileAndClearsItsNotesAtASwitch() throws {
        let text = try code("CustomizeView.swift")
        let load = try body(of: "private func loadOptions()", in: text)
        XCTAssertTrue(load.contains("readPercentFormat(profile: profile)?.decimals"))
        XCTAssertTrue(
            load.contains("shownDecimals(read: decimals, profile: profile, in: workspace)"))
        XCTAssertFalse(
            load.contains("workspace.percentFormat"), "the live format may be the last one's")
        let onSwitch = try body(
            of: ".onChange(of: chartSource) {", in: text, closing: "\n        }\n")
        XCTAssertTrue(onSwitch.contains("saveError = nil") && onSwitch.contains("saveNote = nil"))
    }

    /// A link with nothing at its end is something at the name, not an absent file: it does not
    /// load, so the format the screens have stays.
    func testADanglingConfigLinkIsNotAnAbsentFile() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        try FileManager.default.removeItem(at: configURL())
        try FileManager.default.createSymbolicLink(
            at: configURL(), withDestinationURL: root.appendingPathComponent("missing.yaml"))
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// An unreadable file keeps this workspace's format even when the live one is the last
    /// workspace's, which it is between a switch and the load that follows it.
    func testAnUnreadableFileKeepsTheRememberedFormatNotTheLiveOne() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        store.percentFormat = .standard
        try write("display:\n  percent_decimals: 1\noutput: \"not a mapping\"\n")
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// What a Customize Apply saved is what an unreadable file keeps afterwards, not the format
    /// the last full load saw.
    func testAFormatAReloadAdoptedIsWhatAnUnreadableFileKeepsAfterwards() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        try write("display:\n  percent_decimals: 1\n")
        store.reloadPercentFormat()
        XCTAssertEqual(store.rememberedPercentFormat(for: profile), .standard)
        try write("display:\n  percent_decimals: 0\noutput: \"not a mapping\"\n")
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .standard)
    }

    /// Demo has a format of its own and writes none to the memory, so leaving it does not lose
    /// what a real workspace had.
    func testDemoModeLeavesWhatARealWorkspaceRememberedAlone() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        store.demoMode = true
        try await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .standard)
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .standard)
        store.demoMode = false
        store.profile = profile
        try write("display:\n  percent_decimals: 0\noutput: \"not a mapping\"\n")
        _ = try? await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// The screens show the workspace just switched to its own format at once, not the last
    /// one's until its load lands.
    func testASwitchShowsTheNewWorkspacesFormatAtOnce() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        XCTAssertEqual(store.percentFormat, .whole)
        store.setProfile("card-status-switched-to")
        XCTAssertEqual(store.percentFormat, .standard)
        store.setProfile(profile)
        XCTAssertEqual(store.percentFormat, .whole)
    }

    /// The picker shows its own workspace's remembered format when the file does not load, and
    /// the file's value when it does.
    func testThePickerShowsTheRememberedFormatNotTheLiveOne() async throws {
        try write("display:\n  percent_decimals: 0\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try await store.loadConfig()
        store.percentFormat = .standard
        XCTAssertEqual(CustomizeView.shownDecimals(read: nil, profile: profile, in: store), 0)
        XCTAssertEqual(CustomizeView.shownDecimals(read: 1, profile: profile, in: store), 1)
        let never = "card-status-never-loaded"
        XCTAssertEqual(CustomizeView.shownDecimals(read: nil, profile: never, in: store), 1)
    }

    func testAReadableFileSetsTheLiveFormatAndAnAbsentOneIsTheDefault() throws {
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        try write("display:\n  percent_decimals: 0\n")
        store.reloadPercentFormat()
        XCTAssertEqual(store.percentFormat, .whole)

        try FileManager.default.removeItem(at: configURL())
        store.reloadPercentFormat()
        XCTAssertEqual(
            store.percentFormat, .standard, "no config.yaml is the default, not a failure")
    }

    // MARK: Notifications: a refused save keeps its message

    private func edit(_ forProfile: String, url: String) -> PendingNotifySave {
        PendingNotifySave(
            profile: forProfile, enabled: true, provider: "slack", url: url, detail: "full",
            heartbeat: false)
    }

    /// A save made while the card reloads or goes away (a profile switch, leaving the screen) is
    /// refused after the card's own state is gone, so the workspace keeps the message for that
    /// profile. Another profile does not show it, and a save that lands clears it.
    func testARefusedNotifySaveLeavesItsMessageOnTheWorkspaceForItsProfile() throws {
        try write("notify:\n  enabled: false\n")
        let store = WorkspaceStore(demoMode: true)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        try write("notify:\n  enabled: false\n  url: https://hooks.example.com/peer\n")

        guard case .refused(let changedOnDisk) = NotificationsCard.write(
            edit(profile, url: "https://hooks.example.com/mine"), base: base, in: store)
        else { return XCTFail("a block a peer changed must be refused") }
        XCTAssertTrue(changedOnDisk)
        XCTAssertTrue(
            try XCTUnwrap(store.notifySaveRefusals[profile])
                .hasPrefix("Couldn't save notification settings"))
        XCTAssertNil(store.notifySaveRefusals["another-profile"])

        // A save that lands for another profile leaves this profile's message alone.
        let other = "card-status-other"
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(other), withIntermediateDirectories: true)
        guard case .landed = NotificationsCard.write(
            edit(other, url: "https://hooks.example.com/other"),
            base: ConfigService.blockBase(key: "notify", profile: other), in: store)
        else { return XCTFail("a save for a profile with no file must land") }
        XCTAssertNotNil(store.notifySaveRefusals[profile])
        XCTAssertNil(store.notifySaveRefusals[other])

        let fresh = ConfigService.blockBase(key: "notify", profile: profile)
        guard case .landed = NotificationsCard.write(
            edit(profile, url: "https://hooks.example.com/mine"), base: fresh, in: store)
        else { return XCTFail("a save on the block as it is must land") }
        XCTAssertNil(store.notifySaveRefusals[profile])
    }

    /// A refusal that is not a changed block is kept too, and does not ask the card to reload.
    func testAnyOtherRefusedNotifySaveIsKeptAndDoesNotAskForAReload() {
        let store = WorkspaceStore(demoMode: true)
        guard case .refused(let changedOnDisk) = NotificationsCard.write(
            edit("", url: "https://hooks.example.com/mine"), base: nil, in: store)
        else { return XCTFail("an empty profile name must be refused") }
        XCTAssertFalse(changedOnDisk)
        XCTAssertNotNil(store.notifySaveRefusals[""])
    }

    /// The reload that follows a flush must not clear the message the flush just left, and the
    /// card shows the message for its own profile; the card's state is private, so the text holds
    /// both.
    func testTheCardsReloadKeepsTheRefusalAndItsStatusReadsItByProfile() throws {
        let text = try code("NotificationsCard.swift")
        let load = try body(of: "private func loadNotifyConfig()", in: text)
        XCTAssertFalse(load.contains("notifySaveRefusals"), "a reload clears no refusal")
        XCTAssertTrue(text.contains("workspace.notifySaveRefusals[profile]"))
    }

    // MARK: Cards: a save failure belongs to its profile

    private func binding<Value>(_ box: Box<Value?>) -> Binding<Value?> {
        Binding(get: { box.value }, set: { box.value = $0 })
    }

    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    func testASecurityPolicyFailureIsReadOnlyForTheProfileItWasMadeFor() throws {
        let failure = Box<SecurityPolicyCard.SaveFailure?>(nil)
        let note = Box<ProfileSaveNote?>(nil)
        SecurityPolicyCard.persist(binding(failure), note: binding(note), profile: "a") {
            throw Refused()
        }
        let stored = try XCTUnwrap(failure.value)
        XCTAssertEqual(stored.line(for: "a"), "Couldn't save the security policy: refused")
        XCTAssertNil(stored.line(for: "b"))
    }

    func testAScoreFactorsFailureIsReadOnlyForTheProfileItWasMadeFor() throws {
        try write("output: \"not a mapping\"\n")
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        let failure = Box<ProfileSaveNote?>(nil)
        let note = Box<ProfileSaveNote?>(nil)
        ScoreFactorsCard.save(
            SecurityScoreFactor.nativeDefaults, in: store,
            failure: binding(failure), note: binding(note))
        let line = try XCTUnwrap(failure.value?.line(for: profile))
        XCTAssertTrue(line.hasPrefix("Couldn't save the score factors"), line)
        XCTAssertNil(failure.value?.line(for: "another-profile"))
    }

    /// A name that is not a workspace is refused before any file is touched.
    func testABackupChoiceFailureIsReadOnlyForTheProfileItWasMadeFor() throws {
        let bad = " not-a-workspace"
        let note = try XCTUnwrap(BackupsView.saveBackupChoice(.protect, on: true, profile: bad))
        XCTAssertTrue(
            try XCTUnwrap(note.line(for: bad)).hasPrefix("Couldn't save the backup setting"))
        XCTAssertNil(note.line(for: profile))
    }

    /// The EDR picker and the list's own save end in the same two statics, so each stores for
    /// the workspace it was made for and a save that lands clears the failure.
    func testAScoreFactorSaveThatLandsClearsTheFailureAndKeepsItsStatusForTheProfile() {
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        let failure = Box<ProfileSaveNote?>(ProfileSaveNote(profile: profile, line: "earlier"))
        let note = Box<ProfileSaveNote?>(nil)
        ScoreFactorsCard.saved(
            ConfigSaveReport(droppedComments: true, backupName: "config.yaml.bak"), in: store,
            failure: binding(failure), note: binding(note))
        XCTAssertNil(failure.value)
        XCTAssertEqual(note.value?.profile, profile)
        XCTAssertNotNil(note.value?.line(for: profile))
    }

    func testAScoreFactorFailureIsStoredForTheWorkspaceThatMadeIt() {
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        let failure = Box<ProfileSaveNote?>(nil)
        ScoreFactorsCard.failed("could not", in: store, failure: binding(failure))
        XCTAssertEqual(failure.value?.profile, profile)
        XCTAssertEqual(failure.value?.line, "could not")
    }

    /// The security card's four writers each pass the live profile; a literal or a stale one
    /// would store the failure where the card would not draw it.
    func testTheSecurityCardsWritersStoreTheirFailureForTheLiveProfile() {
        let bad = " not-a-workspace"
        let store = WorkspaceStore(demoMode: false)
        store.profile = bad
        let failure = Box<SecurityPolicyCard.SaveFailure?>(nil)
        let note = Box<ProfileSaveNote?>(nil)
        func assertStored(_ what: String) {
            XCTAssertNotNil(failure.value?.line(for: bad), what)
            XCTAssertNil(failure.value?.line(for: profile), what)
            failure.value = nil
        }
        SecurityPolicyCard.levelBinding(
            .fileVault, in: store, failure: binding(failure), note: binding(note)
        ).wrappedValue = .warning
        assertStored("levelBinding")
        SecurityPolicyCard.hardwareBinding(
            in: store, failure: binding(failure), note: binding(note)
        ).wrappedValue = .warning
        assertStored("hardwareBinding")
        SecurityPolicyCard.writeAppliedLevel(
            .fileVault, in: store, failure: binding(failure), note: binding(note))
        assertStored("writeAppliedLevel")
        SecurityPolicyCard.writeAppliedHardwareLevel(
            in: store, failure: binding(failure), note: binding(note))
        assertStored("writeAppliedHardwareLevel")
    }

    /// A flushed save that was refused leaves the form on what the file holds or on a URL that
    /// was never saved; the test send stops there instead of posting and saying Delivered.
    func testTheTestSendStopsAfterARefusedFlushAndSaysWhy() throws {
        XCTAssertNil(
            NotificationsCard.testSendRefusal(after: nil, form: .saved), "nothing was pending")
        XCTAssertNil(NotificationsCard.testSendRefusal(
            after: .landed(block: nil, note: nil), form: .saved))
        let changed = try XCTUnwrap(NotificationsCard.testSendRefusal(
            after: .refused(changedOnDisk: true), form: .saved))
        let failed = try XCTUnwrap(NotificationsCard.testSendRefusal(
            after: .refused(changedOnDisk: false), form: .saved))
        // An earlier save (a debounce, Return, a toggle) that was refused leaves the form unsaved
        // with nothing pending for the flush; a flush that landed after it has written the form.
        XCTAssertEqual(NotificationsCard.testSendRefusal(after: nil, form: .unsaved), failed)
        XCTAssertNil(NotificationsCard.testSendRefusal(
            after: .landed(block: nil, note: nil), form: .unsaved))
        // The same for a save refused because another Mac changed the block: the card has
        // reloaded the file's values by the time the test is pressed, with nothing pending.
        XCTAssertEqual(
            NotificationsCard.testSendRefusal(after: nil, form: .reloadedAfterChange), changed)
        XCTAssertNil(NotificationsCard.testSendRefusal(
            after: .landed(block: nil, note: nil), form: .reloadedAfterChange))
        XCTAssertTrue(changed.hasPrefix("Not sent:") && changed.contains("another Mac"), changed)
        XCTAssertTrue(failed.hasPrefix("Not sent:") && failed.contains("could not be saved"), failed)
    }

    /// What a save left the form as: the state the test send reads on its next press.
    func testTheFormStateFollowsTheLastSave() {
        XCTAssertEqual(
            NotificationsCard.formState(after: .landed(block: nil, note: nil)), .saved)
        XCTAssertEqual(
            NotificationsCard.formState(after: .refused(changedOnDisk: false)), .unsaved)
        XCTAssertEqual(
            NotificationsCard.formState(after: .refused(changedOnDisk: true)),
            .reloadedAfterChange, "the reload forgets the refusal unless it is kept")
    }

    func testTheCardKeepsTheFormStateThroughTheReloadAndClearsItWhenSaid() throws {
        let text = try code("NotificationsCard.swift")
        let save = try body(of: "private func save(_ edit: PendingNotifySave) -> NotifySaveOutcome", in: text)
        let reload = try XCTUnwrap(save.range(of: "loadNotifyConfig()"))
        let kept = try XCTUnwrap(save.range(of: "notifyFormState = Self.formState(after: outcome)"))
        XCTAssertLessThan(reload.lowerBound, kept.lowerBound, "set after the reload clears it")
        let flush = try body(of: "private func flushNotifySave() -> NotifySaveOutcome?", in: text)
        XCTAssertTrue(flush.contains("return save(edit)"))
        let send = try body(of: "private func sendTestNotification() async", in: text)
        XCTAssertTrue(send.contains("form: notifyFormState"))
        XCTAssertTrue(send.contains("ProfileSaveNote(profile: profile, line: refusal)"))
        let stop = try XCTUnwrap(send.range(of: "return\n"))
        let said = try XCTUnwrap(send.range(
            of: "if notifyFormState == .reloadedAfterChange { notifyFormState = .saved }"))
        XCTAssertLessThan(said.lowerBound, stop.lowerBound, "said once, or no test is ever sent")
        let post = try XCTUnwrap(send.range(of: "currentNotifyConfig"))
        XCTAssertLessThan(stop.lowerBound, post.lowerBound, "the stop comes before the form is read")
    }

    /// The form is read again from the file, so a line about the values it held before (another
    /// profile's visit, or an edit the reload replaced) does not stand beside the new ones.
    func testTheCardsReloadDropsWhatItSaidAboutTheFormItReplaces() throws {
        let load = try body(
            of: "private func loadNotifyConfig()", in: try code("NotificationsCard.swift"))
        XCTAssertTrue(load.contains("notifySaveNote = nil"))
        XCTAssertTrue(load.contains("notifyTestResult = nil"))
    }

    // MARK: Source text

    private func code(_ file: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/\(file)"),
            encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The text of the member that starts at `signature`, up to the brace that closes it at the
    /// member's own indent.
    private func body(
        of signature: String, in text: String, closing: String = "\n    }\n"
    ) throws -> String {
        let start = try XCTUnwrap(text.range(of: signature), "no \(signature)")
        let rest = String(text[start.upperBound...])
        return try XCTUnwrap(rest.components(separatedBy: closing).first)
    }

    /// The Config screen stays when the workspace changes; its marks belong to one workspace.
    func testAConfigSaveIsShownOnlyForItsOwnWorkspace() throws {
        for status in [ConfigView.SaveStatus.saving, .saved, .error("no room")] {
            let kept = ConfigView.ProfileSaveStatus(profile: "acme", status: status)
            XCTAssertEqual(kept.shown(for: "acme"), status)
            XCTAssertEqual(kept.shown(for: "other"), .idle)
        }
        XCTAssertEqual(ConfigView.ProfileSaveStatus().shown(for: "acme"), .idle)
        // The screen reads it only through the workspace that is open.
        let view = try code("ConfigView.swift")
        XCTAssertFalse(view.contains("saveStatus.status"))
        XCTAssertFalse(view.contains("switch saveStatus"))
        XCTAssertFalse(view.contains("&& saveStatus =="))
        XCTAssertTrue(view.contains("saveStatus.shown(for: workspace.profile)"))
    }

}
