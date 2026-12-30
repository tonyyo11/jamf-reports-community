import XCTest
@testable import JamfReports

/// The shared picker names a kind folder it cannot use, and no other file stands in for it, unless
/// it is a stray entry at a spelling the app no longer collects into. A kind folder that is a
/// link, a plain file or cannot be listed was dropped without a word, so an older flat file (or
/// another spelling's file) read as the current snapshot. The seam's readers say the same for a
/// damaged newest file, and the release dates, read through the seam, keep the layouts the picker
/// offers.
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
        try Data("[]".utf8).write(
            to: elsewhere.appendingPathComponent("\(kind)_20261225T080000.json"))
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

    /// Every kind a reader asks for under several spellings, with the one the app collects into.
    private static let spellings: [(current: String, names: [String])] = [
        ("computers", CoreDashboard.computersKinds),
        ("computers", ["computers-list", "computers_list", "computers"]),
        ("device-compliance", CoreDashboard.complianceKinds),
        ("inventory-summary", CoreDashboard.inventorySummaryKinds),
        ("patch-device-failures", CoreDashboard.patchFailureKinds),
        ("update-device-failures", CoreDashboard.updateFailureKinds),
        ("audit", ["audit-findings", "audit"]),
        ("policies", ["policies", "classic-policies"]),
        ("computer-extension-attributes", ["computer-extension-attributes", "ea-definitions"]),
        ("ea-results", ["ea-results", "ea_results"]),
        ("patch-status", ["patch-status", "patch_status"]),
        ("update-status", ["update-status", "update_status"]),
        ("policy-status", ["policy-status", "policy_status"]),
        ("profile-status", ["profile-status", "profile_status"]),
        ("app-status", ["app-status", "app_status"]),
        ("software-installs", ["software-installs", "software_installs"]),
        ("mobile-devices-list", ["mobile-devices-list", "mobile_devices_list"]),
        ("classic-ios-profiles", [
            "classic-ios-profiles", "classic_ios_profiles", "classic-mobile-config-profiles",
            "mobile-config-profiles",
        ]),
        ("env-stats", ["env-stats", "env_stats"]),
        ("classic-ios-profiles", ["classic-ios-profiles", "ios-profiles"]),
        ("smart-computer-groups", [
            "smart-computer-groups", "computer-smart-groups", "smart-groups",
        ]),
        ("device-enrollment-instances", [
            "device-enrollment-instances", "classic-device-enrollments", "device-enrollments",
        ]),
        ("mobile-device-inventory-details", [
            "mobile-device-inventory-details", "mobile_device_inventory_details",
        ]),
    ] + [
        "devices", "overview", "device-groups", "users", "classes", "apps", "profiles",
        "locations", "dep-devices", "ibeacons",
    ].map { kind in
        let current = "school-\(kind)"
        return (current, [current, current.replacingOccurrences(of: "-", with: "_")])
    }

    /// Every list in `Sources` that names one kind under several spellings is in the table, so a
    /// list added later is tested too. Such a list repeats a name with `-` and `_`, or pairs one
    /// kind the app collects with names it does not.
    func testTheTableHoldsEveryListOfSpellingsInTheSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let literal = try NSRegularExpression(
            pattern: #"\[\s*("[a-z0-9_-]+"(?:\s*,\s*"[a-z0-9_-]+")+)\s*,?\s*\]"#)
        let known = Set(ReportEngine.knownCollectKinds)
        let table = Set(Self.spellings.map { Set($0.names) })
        var found = 0
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let all = NSRange(location: 0, length: text.utf16.count)
            for match in literal.matches(in: text, range: all) {
                let names = (text as NSString).substring(with: match.range(at: 1))
                    .components(separatedBy: ",").map {
                        $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n\t"))
                    }
                let dashed = Set(names.map { $0.replacingOccurrences(of: "_", with: "-") })
                let collected = names.filter(known.contains).count
                // A snapshot kind has a dash in at least one of its spellings; a list of JSON
                // keys or word forms does not.
                guard names.contains(where: { $0.contains("-") }),
                      dashed.count < names.count && collected <= 1 || collected == 1
                else { continue }
                found += 1
                // A reader may leave an old name out.
                XCTAssertTrue(
                    table.contains { $0.isSuperset(of: names) },
                    "\(url.lastPathComponent): \(names) is not in `spellings`")
            }
        }
        XCTAssertGreaterThan(found, 40, "the pattern still finds the lists")
    }

    /// The account-name pass reads every folder a reader takes a kind it reduces from.
    func testTheAccountNamePassReadsEverySpelling() {
        for (kind, folders) in ReportEngine.reduceKinds {
            let read = Self.spellings.filter { $0.current == kind }.flatMap(\.names)
            XCTAssertGreaterThan(Set(read).count, 1, "\(kind) is not in the table")
            XCTAssertEqual(Set(read), Set(folders), kind)
        }
    }

    private func folder(_ kind: String, _ stamp: String) throws {
        let dir = data.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private func plant(_ stray: String, at kind: String) throws {
        if stray == "link" {
            try linkedFolder(kind)
        } else {
            try Data("x".utf8).write(to: data.appendingPathComponent(kind))
        }
    }

    private func emptied(_ body: () throws -> Void) throws {
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
        try body()
    }

    /// A stray link or plain file at an old spelling does not refuse a kind whose current spelling
    /// has a snapshot: that one is read, nothing is reported unread, and the entry is on record.
    func testAStrayEntryAtAnOldSpellingIsPassedOverForEveryKind() throws {
        for (current, names) in Self.spellings {
            XCTAssertEqual(CoreDashboard.currentSpelling(of: names), current)
            for old in names where old != current {
                for stray in ["link", "file"] {
                    try emptied {
                        let why = "a \(stray) at \(old) beside \(current)"
                        try folder(current, "20261219T080000")
                        try plant(stray, at: old)
                        XCTAssertEqual(
                            CoreDashboard.newestSnapshot(names: names, dataDir: data)?
                                .lastPathComponent, "\(current)_20261219T080000.json", why)
                        XCTAssertEqual(BoundedFile.allOtherRefusals, [], why)
                        XCTAssertFalse(BoundedFile.noteSkippedFolder(old), "on record: \(why)")
                        XCTAssertFalse(
                            CoreDashboard.hasUnusableSnapshotFolder(names: names, dataDir: data),
                            why)
                        XCTAssertFalse(
                            FileManager.hasUnreadableSnapshotFolder(kinds: names, in: data), why)
                    }
                }
            }
        }
    }

    /// The other way round no collect can land, so an older spelling's file is not today's.
    func testAnUnusableEntryAtTheCurrentSpellingRefusesEveryKind() throws {
        for (current, names) in Self.spellings {
            for old in names where old != current {
                for stray in ["link", "file"] {
                    try emptied {
                        let why = "a \(stray) at \(current) beside \(old)"
                        try folder(old, "20261219T080000")
                        try plant(stray, at: current)
                        XCTAssertNil(CoreDashboard.newestSnapshot(names: names, dataDir: data), why)
                        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [current], why)
                        XCTAssertTrue(
                            CoreDashboard.hasUnusableSnapshotFolder(names: names, dataDir: data),
                            why)
                        XCTAssertTrue(
                            FileManager.hasUnreadableSnapshotFolder(kinds: names, in: data), why)
                    }
                }
            }
        }
    }

    /// With no snapshot at the current spelling, a link at an old one could hide the only newer
    /// file, so another old spelling does not stand in for it.
    func testALinkAtAnOldSpellingWithNothingAtTheCurrentOneRefusesTheKind() throws {
        try linkedFolder("computers_list")
        try folder("computers-list", "20261201T080000")
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: CoreDashboard.computersKinds, dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers-list"])
    }

    /// A plain file hides no snapshot, so with nothing at the current spelling another old
    /// spelling is still read past it.
    func testAPlainFileAtAnOldSpellingIsPassedOverForAnotherOldOne() throws {
        try plant("file", at: "computers_list")
        try folder("computers-list", "20261201T080000")
        XCTAssertEqual(
            CoreDashboard.newestSnapshot(names: CoreDashboard.computersKinds, dataDir: data)?
                .lastPathComponent, "computers-list_20261201T080000.json")
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
    }

    /// A pick a screen makes for itself leaves the report run's record alone, refused or passed
    /// over, and picks the same file.
    func testAPickThatDoesNotRecordLeavesNoRefusalAndNoSkippedName() throws {
        try plant("link", at: "computers")
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: ["computers"], dataDir: data, recording: false))
        XCTAssertEqual(BoundedFile.allOtherRefusals, [])
        try emptied {
            try folder("computers", "20261219T080000")
            try plant("link", at: "computers-list")
            XCTAssertNotNil(CoreDashboard.newestSnapshot(
                names: CoreDashboard.computersKinds, dataDir: data, recording: false))
            XCTAssertTrue(BoundedFile.noteSkippedFolder("computers-list"), "not yet on record")
        }
    }

    /// An entry that is not a file, in an old folder and older than the file that is read, makes
    /// nothing unread.
    func testAnOlderEntryThatIsNoFileInAnOldFolderMakesNothingUnread() throws {
        try folder("computers", "20261219T080000")
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("computers-list/computers-list_20261201T080000.json"),
            withIntermediateDirectories: true)
        XCTAssertFalse(FileManager.hasUnreadableSnapshotFolder(
            kinds: CoreDashboard.computersKinds, in: data))
    }

    /// A folder at an old spelling that cannot be listed is a read that failed, not a stray entry.
    func testAnOldSpellingThatCannotBeListedStillRefusesTheKind() throws {
        try folder("computers", "20261219T080000")
        let locked = data.appendingPathComponent("computers-list", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: locked.path)
        }
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: CoreDashboard.computersKinds, dataDir: data))
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), ["computers-list"])
    }

    /// A stray link does not hide a newest entry that is not a file in the folder that is read.
    func testANewestEntryThatIsNoFileIsStillUnreadableBesideAStrayLink() throws {
        try linkedFolder("computers-list")
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("computers/computers_20261219T080000.json"),
            withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.hasUnreadableSnapshotFolder(
            kinds: CoreDashboard.computersKinds, in: data))
    }

    /// A plain file named like another spelling of the kind hides no snapshot, so the spelling
    /// that has a usable folder is still picked and nothing is left out.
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
