import XCTest
@testable import JamfReports

/// The shared picker names a kind folder it cannot use, and no other file stands in for it. A kind
/// folder that is a link, a plain file or cannot be listed was dropped without a word, so an older
/// flat file (or another spelling's file) read as the current snapshot. The seam's readers say the
/// same for a damaged newest file, and the release dates, read through the seam, keep the layouts
/// the picker offers.
final class PickerFolderRefusalTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    override func setUp() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-picker-folder-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDown() {
        BoundedFile.resetSizeRefusals()
        // A folder a test made unlistable must be readable to be removed.
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: data.appendingPathComponent("locked").path)
        try? FileManager.default.removeItem(at: root)
    }

    private func flat(_ kind: String, _ stamp: String, _ json: String = "[]") throws {
        try Data(json.utf8).write(to: data.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private func linkedFolder(_ kind: String) throws {
        let elsewhere = root.appendingPathComponent("elsewhere-\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: elsewhere.appendingPathComponent("\(kind)_20261225T080000.json"))
        try FileManager.default.createSymbolicLink(
            at: data.appendingPathComponent(kind), withDestinationURL: elsewhere)
    }

    // MARK: - The picker

    /// `computers/` is a link to a folder outside and a flat older computers file sits beside it:
    /// the kind is refused and named, and the older flat file does not stand in as current.
    func testALinkedKindFolderRefusesTheKindInsteadOfLettingAnOlderFlatFileStandIn() throws {
        try linkedFolder("computers")
        try flat("computers", "20261201T080000")
        XCTAssertNil(CoreDashboard.newestSnapshot(names: ["computers"], dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers"])
        XCTAssertNotNil(BoundedFile.refusalSentence(forAnyOf: ["computers"]))
    }

    func testAPlainFileWhereTheKindFolderShouldBeRefusesTheKind() throws {
        try Data("x".utf8).write(to: data.appendingPathComponent("computers"))
        try flat("computers", "20261201T080000")
        XCTAssertNil(CoreDashboard.newestSnapshot(names: ["computers"], dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers"])
    }

    func testAKindFolderThatCannotBeListedRefusesTheKind() throws {
        let locked = data.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: locked.appendingPathComponent("locked_20261225T080000.json"))
        try flat("locked", "20261201T080000")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: locked.path)
        XCTAssertNil(CoreDashboard.newestSnapshot(names: ["locked"], dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["locked"])
    }

    /// One unusable spelling refuses the pick: a file under another spelling of the report's name
    /// is no more the current one than an older flat file is.
    func testAnUnusableSpellingRefusesThePickAcrossSpellings() throws {
        try linkedFolder("update-failures")
        let good = data.appendingPathComponent("update-device-failures", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try Data("[]".utf8).write(
            to: good.appendingPathComponent("update-device-failures_20261201T080000.json"))
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: ["update-device-failures", "update-failures"], dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["update-failures"])
    }

    /// A plain file named like another spelling of the kind hides no snapshot, so the spelling
    /// that has a usable folder is still picked and nothing is left out. (A link or a folder
    /// that cannot be listed could hide files: those still refuse the pick, above.)
    func testAPlainFileUnderAnotherSpellingDoesNotRefuseTheUsableOne() throws {
        try Data("x".utf8).write(to: data.appendingPathComponent("computers_list"))
        let good = data.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: good.appendingPathComponent("computers_20261219T080000.json"))
        XCTAssertEqual(
            CoreDashboard.newestSnapshot(names: CoreDashboard.computersKinds, dataDir: data)?
                .lastPathComponent,
            "computers_20261219T080000.json")
        XCTAssertEqual(BoundedFile.allOtherRefusals, [], "data was read: nothing is left out")
        XCTAssertFalse(CoreDashboard.hasUnusableSnapshotFolder(
            names: CoreDashboard.computersKinds, dataDir: data))
        XCTAssertFalse(FileManager.hasUnreadableSnapshotFolder(
            kinds: CoreDashboard.computersKinds, in: data))
    }

    /// The plain file stands for its own spelling only: an older flat file of that spelling is no
    /// more current than the folder it cannot be written into, and with no other spelling in use
    /// the kind is not read, never "never collected".
    func testAPlainFileSpellingKeepsItsOwnOlderFlatFileOutAndAloneIsNotRead() throws {
        try Data("x".utf8).write(to: data.appendingPathComponent("computers_list"))
        try flat("computers_list", "20261201T080000")
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: CoreDashboard.computersKinds, dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers-list"])
        XCTAssertTrue(CoreDashboard.hasUnusableSnapshotFolder(
            names: CoreDashboard.computersKinds, dataDir: data))
    }

    /// A kind never collected into (no folder at all) is not a refusal, and the flat layout the
    /// picker has always offered still works.
    func testAMissingKindFolderIsNotARefusalAndTheFlatLayoutStillPicks() throws {
        try flat("computers", "20261201T080000")
        XCTAssertEqual(
            CoreDashboard.newestSnapshot(names: ["computers"], dataDir: data)?.lastPathComponent,
            "computers_20261201T080000.json")
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }

    // MARK: - The release dates through the seam

    /// The loader picks as the shared picker does, so a flat newest file is still read.
    func testAFlatNewestReleaseDatesFileIsStillRead() throws {
        try flat(
            "patch-release-dates", "20261219T080000",
            #"[{"title_id":"1","title":"T","latest_version":"2","release_date":"2026-01-01"}]"#)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data).map(\.titleId), ["1"])
    }

    private let releaseDate =
        #"[{"title_id":"1","title":"T","latest_version":"2","release_date":"2026-01-01"}]"#

    /// The check that a picked file is usable asks about the file the picker SELECTED: a link or
    /// folder at an older stamp in the kind's folder, passed over for a newer flat file, refuses
    /// nothing.
    func testANonRegularOlderEntryInTheKindFolderDoesNotStopTheFlatFileThePickChose() throws {
        let older = data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261101T080000.json")
        try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
        try flat("patch-release-dates", "20261219T080000", releaseDate)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data).map(\.titleId), ["1"])
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }

    /// A picked file that is itself not regular is still refused, and by name.
    func testANonRegularPickedFileIsStillRefused() throws {
        let newest = data.appendingPathComponent(
            "patch-release-dates/patch-release-dates_20261219T080000.json")
        try FileManager.default.createDirectory(at: newest, withIntermediateDirectories: true)
        try flat("patch-release-dates", "20261101T080000", releaseDate)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertNil(SnapshotKindRow.patchReleaseDates
            .readNewest(PatchReleaseDateService.Row.self, in: data).file)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["patch-release-dates"])
    }

    /// The layout comes from where the picked file is, not from the data folder's own name: a
    /// data folder named like the kind holds the kind's flat files directly.
    func testADataFolderNamedLikeTheKindStillReadsItsFlatFiles() throws {
        let named = root.appendingPathComponent("patch-release-dates", isDirectory: true)
        try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        try Data(releaseDate.utf8).write(
            to: named.appendingPathComponent("patch-release-dates_20261219T080000.json"))
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: named).map(\.titleId), ["1"])
    }

    /// A newest file that is not a list is recorded under its kind, as a refused one is, so the
    /// section that reads release dates says so instead of reading as none.
    func testADamagedNewestReleaseDatesFileIsRecordedUnderItsKind() throws {
        let folder = data.appendingPathComponent("patch-release-dates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"not":"a list"}"#.utf8).write(
            to: folder.appendingPathComponent("patch-release-dates_20261219T080000.json"))
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["patch-release-dates"])
    }

    /// `null` stays no rows, not damage: the release dates file has always read it as empty.
    func testANullNewestReleaseDatesFileIsNoRowsNotARefusal() throws {
        let folder = data.appendingPathComponent("patch-release-dates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("null".utf8).write(
            to: folder.appendingPathComponent("patch-release-dates_20261219T080000.json"))
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data), [])
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }
}
