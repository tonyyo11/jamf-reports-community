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

    func testAReadableFileOrNoFileIsNotFlagged() throws {
        for kind in kinds {
            XCTAssertFalse(
                MobileFleetService.load(dataDir: try dataDir([kind: "[]"])).inventoryUnreadable,
                kind)
        }
        XCTAssertFalse(MobileFleetService.load(dataDir: try dataDir([:])).inventoryUnreadable)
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
