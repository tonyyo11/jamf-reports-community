import XCTest
@testable import JamfReports

/// The Config screen's healed-keys card also lists the lines the reader did not take as written.
@MainActor
final class ConfigViewReaderCardTests: XCTestCase {

    func testRepairedKeysAloneReadAsBefore() {
        let text = ConfigView.readerCardText(keys: ["custom_eas", "security_agents"], notes: [])
        XCTAssertEqual(text.title, "Config auto-healed on load")
        XCTAssertEqual(text.pill, "2 keys")
        XCTAssertEqual(text.summary, "The following YAML keys had malformed sequence items that "
            + "were auto-reattached. The file reads correctly but is still malformed on disk. "
            + "Save from this screen to persist the cleanup.")
        XCTAssertEqual(text.detail, "custom_eas, security_agents")
    }

    /// The notes come from the reader, as `refreshEngineParseStatus` passes them.
    func testParseNotesAreListedOneLineEach() throws {
        let yaml = "output:\n  output_dir: Reports\n  just some words\n"
            + "thresholds:\n\tstale_device_days: 30\n"
        let notes = try YAMLCodec.decode(yaml).parseNotes.map(\.display)
        let text = ConfigView.readerCardText(keys: [], notes: notes)
        XCTAssertEqual(text.title, "Some lines in config.yaml were not read as written")
        XCTAssertEqual(text.pill, "2 lines")
        XCTAssertEqual(text.summary, "The app did not read the lines below as written. "
            + "Correct them in config.yaml.")
        XCTAssertEqual(text.detail, "Line 3: no \"key: value\" on this line, so it was not read\n"
            + "Line 5: a tab in the indentation, which YAML does not allow; read as indented "
            + "0 spaces")
    }

    func testBothKindsShareTheCardAndLongNoteListsEndInACount() {
        let notes = (1...23).map { "Line \($0): no \"key: value\" on this line" }
        let text = ConfigView.readerCardText(keys: ["custom_eas"], notes: notes)
        XCTAssertEqual(text.title, "Config auto-healed on load")
        XCTAssertEqual(text.pill, "1 key · 23 lines")
        XCTAssertTrue(text.summary.hasSuffix("Correct them in config.yaml."))
        let lines = text.detail.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "custom_eas")
        XCTAssertEqual(lines.count, 22)
        XCTAssertEqual(lines.last, "…and 3 more")
    }

    func testASaveThatLeftAListBlockAsTypedSaysWhy() throws {
        XCTAssertNil(ConfigView.saveNotice(changedOnDisk: false, report: ConfigSaveReport()))
        let notice = try XCTUnwrap(ConfigView.saveNotice(
            changedOnDisk: false,
            report: ConfigSaveReport(held: [
                ConfigHeldBlock(block: "custom_eas", keys: ["custom_eas[1].type"]),
                ConfigHeldBlock(block: "security_agents", keys: ["security_agents"]),
            ])))
        XCTAssertEqual(notice.title, "Saved with notes")
        XCTAssertEqual(notice.lines, [
            "Keys in config.yaml the app could not read: custom_eas[1].type. "
                + "custom_eas was left as typed. The Config screen can replace it.",
            "Keys in config.yaml the app could not read: security_agents. "
                + "security_agents was left as typed. The Config screen can replace it.",
        ])
    }

    /// A save that held an edit never reads as a plain save.
    func testTheTitleSaysWhetherAHeldEditWasSaved() throws {
        for (savedEdits, replaced, title) in [
            (true, nil, "Partly saved"), (false, nil, "Not saved"),
            (false, "custom_eas", "Partly saved"),
        ] as [(Bool, String?, String)] {
            let notice = try XCTUnwrap(ConfigView.saveNotice(
                changedOnDisk: false,
                report: ConfigSaveReport(
                    held: [ConfigHeldBlock(block: "output", keys: ["output"], edited: true)],
                    savedEdits: savedEdits, replacedBlock: replaced)))
            XCTAssertEqual(notice.title, title)
            XCTAssertTrue(notice.lines[0].hasSuffix(
                "Your changes to output are not saved. They stay on this screen until you leave "
                    + "Config, and config.yaml keeps its own values."), notice.lines[0])
        }
    }

    func testAReplaceNamesTheBlockAndTheCopy() throws {
        let report = ConfigSaveReport(
            replacedBlock: "output", backupName: "config.yaml.bak-20261002-101500")
        XCTAssertEqual(report.notes, [
            "output now holds what this screen showed. A copy of the file as it was is at "
                + "config.yaml.bak-20261002-101500.",
        ])
    }

    /// The confirmation says what could not be read, what the block becomes and what goes.
    func testTheConfirmationSaysWhatGoes() {
        let end = " Reports use the new values from the next run. If this workspace is shared, "
            + "folders, the file prefix, the logo and the skipped sources change on each Mac, this "
            + "one included, only after someone confirms them in Config Doctor on that Mac. "
            + "A copy of config.yaml is made first."
        let entries = ConfigHeldBlock(
            block: "custom_eas", keys: ["custom_eas[0].type", "custom_eas[2]"])
        XCTAssertEqual(
            ConfigView.replaceText(entries, entriesShown: 2),
            "Keys in config.yaml the app could not read: custom_eas[0].type, custom_eas[2]. "
                + "custom_eas in config.yaml will hold what this screen shows. A key named above "
                + "that the screen does not show goes back to its default, and an entry named "
                + "above is removed. Entries kept: 2. Entries removed: 1." + end)
        XCTAssertEqual(
            ConfigView.replaceText(
                ConfigHeldBlock(block: "jamf_cli", keys: ["jamf_cli"]), entriesShown: nil),
            "Keys in config.yaml the app could not read: jamf_cli. "
                + "jamf_cli in config.yaml will hold only what this screen shows. Everything else "
                + "typed in it is removed. That includes settings from other screens: the login "
                + "(profile), the data folder and the skipped sources." + end)
    }

    /// A Replace removes what the list names, so none is left out of it.
    func testALongKeyListNamesEveryKey() {
        let held = ConfigHeldBlock(
            block: "custom_eas", keys: (0..<23).map { "custom_eas[\($0)].type" })
        let text = ConfigSaveReport(held: [held]).notes[0]
        XCTAssertTrue(text.contains("custom_eas[21].type, custom_eas[22].type."), text)
    }

    /// The EA walkthrough saves too; its message carries the same notes.
    func testTheWalkthroughMessageCarriesTheSaveNotes() {
        let notes = ConfigSaveReport(
            held: [ConfigHeldBlock(block: "custom_eas", keys: ["custom_eas"])]).notes
        XCTAssertEqual(
            CSVEAWalkthroughSheet.adoptionMessage(eas: 0, agents: 0, notes: notes, profile: "p"),
            notes.joined(separator: " "), "nothing was added: no \"already there\" either")
        XCTAssertEqual(
            CSVEAWalkthroughSheet.adoptionMessage(eas: 0, agents: 1, notes: notes, profile: "p"),
            "Added 1 Security Agent to config.yaml for profile p. They appear in the Config tab "
                + "now and in reports after the next generate. " + notes[0])
        XCTAssertEqual(
            CSVEAWalkthroughSheet.adoptionMessage(eas: 0, agents: 0, notes: [], profile: "p"),
            "Those columns are already in config.yaml.")
    }

    func testASaveThatDroppedCommentsNamesTheCopy() throws {
        var report = ConfigSaveReport(droppedComments: true)
        XCTAssertNil(ConfigView.saveNotice(changedOnDisk: false, report: report),
                     "no copy, nothing to point at")
        report.backupName = "config.yaml.bak-20261002-101500"
        let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: false, report: report))
        XCTAssertEqual(notice.lines, [
            "Comments inside the blocks this screen edits are not kept. A copy of the file as "
                + "it was is at config.yaml.bak-20261002-101500.",
        ])
    }

    func testASaveThatDroppedUnreadLinesNamesTheSameCopy() throws {
        let report = ConfigSaveReport(
            droppedComments: true, droppedUnreadLines: true,
            backupName: "config.yaml.bak-20261002-101500")
        let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: false, report: report))
        XCTAssertEqual(notice.lines, [
            "Comments inside the blocks this screen edits are not kept. A copy of the file as "
                + "it was is at config.yaml.bak-20261002-101500.",
            "Lines this screen could not read inside the blocks it edits are not kept. A copy "
                + "of the file as it was is at config.yaml.bak-20261002-101500.",
        ])
    }

    func testARefusedSaveSaysWhyAndWhatReloadDiscards() throws {
        XCTAssertNil(ConfigView.saveNotice(changedOnDisk: false, report: nil))
        let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: true, report: nil))
        XCTAssertEqual(notice.title, "Not saved")
        XCTAssertEqual(notice.lines, [
            "config.yaml changed on disk since this screen loaded it. Reload reads the file "
                + "again and discards the changes you have not saved here.",
        ])
    }
}
