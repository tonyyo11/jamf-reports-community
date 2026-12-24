import XCTest
@testable import JamfReports

/// `Snapshot.inventoryUnreadable`: a mobile device file of either kind is on disk and nothing
/// could be read from it, which is not the same as a tenant with no mobile devices.
@MainActor
final class MobileListUnreadableTests: XCTestCase {
    private let kinds = [MobileFleetService.deviceKind, MobileFleetService.legacyInventoryKind]

    private func dataDir(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-MobileUnreadable-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (kind, text) in files {
            let dir = root.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("\(kind)_20261101T060000.json")
            try Data(text.utf8).write(to: file)
        }
        return root
    }

    func testAnUnreadableFileOfEitherKindIsFlagged() throws {
        for kind in kinds {
            let snapshot = MobileFleetService.load(dataDir: try dataDir([kind: "not json"]))
            XCTAssertTrue(snapshot.inventoryUnreadable, kind)
            XCTAssertTrue(snapshot.richDevices.isEmpty, kind)
        }
    }

    /// One mistyped value: the list reader refuses the file, and the inventory reader takes no
    /// field a list row lacks, so neither read it.
    func testAListNeitherReaderUsesIsNotReadAsNoDevices() throws {
        let flat = #"[{"id":1,"name":"A","serialNumber":"S1","type":"iPad"},"#
            + #"{"id":"2","name":"B","serialNumber":"S2","type":"iPad"}]"#
        let typed = #"[{"id":1,"deviceType":"iOS"},{"id":"2","name":"B","deviceType":"iOS"}]"#
        for text in [flat, typed] {
            let root = try dataDir(["mobile-devices-list": text])
            let snapshot = MobileFleetService.load(dataDir: root)
            XCTAssertTrue(snapshot.inventoryUnreadable, text)
            XCTAssertFalse(snapshot.inventoryCollected, text)
            XCTAssertEqual(snapshot.totalDevices, 0, text)
        }
        let empty = MobileFleetService.load(dataDir: try dataDir(["mobile-devices-list": "[]"]))
        XCTAssertFalse(empty.inventoryUnreadable, "an empty list was read")
    }

    func testAReadableFileOrNoFileIsNotFlagged() throws {
        for kind in kinds {
            XCTAssertFalse(
                MobileFleetService.load(dataDir: try dataDir([kind: "[]"])).inventoryUnreadable,
                kind)
        }
        XCTAssertFalse(MobileFleetService.load(dataDir: try dataDir([:])).inventoryUnreadable)
    }

    /// A link at the newest stamp is dropped by the picker, so with nothing else on disk the
    /// kind would read as never collected, and beside an older file the older one would stand in
    /// without a word. Every other reader asks `ServerHealth.newestIsPlanted` first.
    func testALinkAtTheNewestStampIsFlaggedNotReadAsNoDevices() throws {
        for kind in kinds {
            let alone = try dataDir([:])
            try plantLink(kind: kind, stamp: "20261101T060000", in: alone)
            XCTAssertTrue(MobileFleetService.load(dataDir: alone).inventoryUnreadable, kind)

            let older = try dataDir([kind: "[]"])
            try plantLink(kind: kind, stamp: "20261102T060000", in: older)
            XCTAssertTrue(MobileFleetService.load(dataDir: older).inventoryUnreadable, kind)
        }
    }

    /// Rows read from one kind stay a read inventory whatever sits at the other kind's newest
    /// stamp, as `testRowsReadFromTheOtherKindMeanTheInventoryWasRead` pins for a corrupt file.
    func testALinkInTheKindTheRowsDidNotComeFromDoesNotFlagTheInventory() throws {
        for (read, other) in [(kinds[0], kinds[1]), (kinds[1], kinds[0])] {
            let root = try dataDir([read: "[]"])
            try plantLink(kind: other, stamp: "20261102T060000", in: root)
            XCTAssertFalse(MobileFleetService.load(dataDir: root).inventoryUnreadable, read)
        }
    }

    private func plantLink(kind: String, stamp: String, in root: URL) throws {
        let dir = root.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("\(kind)_\(stamp).json"),
            withDestinationURL: root.appendingPathComponent("elsewhere.json"))
    }

    func testRowsReadFromTheOtherKindMeanTheInventoryWasRead() throws {
        let rows = #"[{"mobileDeviceId":"1","deviceType":"iOS","general":{"udid":"U1"}}]"#
        let snapshot = MobileFleetService.load(dataDir: try dataDir([
            MobileFleetService.deviceKind: "not json",
            MobileFleetService.legacyInventoryKind: rows,
        ]))
        XCTAssertFalse(snapshot.inventoryUnreadable)
        XCTAssertEqual(snapshot.richDevices.count, 1)
    }
}
