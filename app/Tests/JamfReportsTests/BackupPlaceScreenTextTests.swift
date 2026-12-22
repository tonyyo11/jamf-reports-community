import XCTest
@testable import JamfReports

/// A shared folder's place text is English in a log line and in the run reason a skip is
/// compared against, and the screens say it in the reader's language: a place read from the
/// log string would put English words into a translated sentence.
final class BackupPlaceScreenTextTests: XCTestCase {

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("place-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAProviderAndAVolumeKeepTheirEnglishLogText() throws {
        let icloud = try XCTUnwrap(BackupMaintenance.sharedStoragePlace(
            try folder(), profile: "ws", volumeIsLocal: { _ in true },
            syncProbe: .iCloudEverywhere))
        XCTAssertEqual(icloud.log, "on iCloud Desktop & Documents")
        XCTAssertEqual(icloud.screen, "on iCloud Desktop & Documents")
        let network = try XCTUnwrap(BackupMaintenance.sharedStoragePlace(
            try folder(), profile: "ws", volumeIsLocal: { _ in false }))
        XCTAssertEqual(network.log, "on a network volume")
        XCTAssertEqual(network.screen, "on a network volume")
    }

    func testTheDescriptionIsThePlacesLogText() throws {
        let url = try folder()
        XCTAssertEqual(
            BackupMaintenance.sharedStorageDescription(
                url, profile: "ws", volumeIsLocal: { _ in false }),
            BackupMaintenance.sharedStoragePlace(
                url, profile: "ws", volumeIsLocal: { _ in false })?.log)
        XCTAssertNil(BackupMaintenance.sharedStoragePlace(
            url, profile: "ws", volumeIsLocal: { _ in true }))
    }

    func testAChoiceKeepsBothTextsAndAHandBuiltOneReadsTheSameOnScreen() {
        let both = ProBackup.SyncedStorageChoice(
            place: "on X", setting: .allowed, screenPlace: "auf X")
        XCTAssertEqual(both.place, "on X")
        XCTAssertEqual(both.screenPlace, "auf X")
        XCTAssertEqual(
            ProBackup.SyncedStorageChoice(place: "on X", setting: .allowed).screenPlace, "on X")
        XCTAssertEqual(
            ProtectBackup.SyncedStorageChoice(place: "on X", allowed: true).screenPlace, "on X")
    }
}

/// The screens that put a place into a sentence read `screenPlace`; `place` is the log and
/// run-reason text, and `BackupsView` compares it with a stored reason, so it stays English.
final class BackupPlaceScanTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/\(path)"), encoding: .utf8)
    }

    func testEveryScreenSentenceReadsTheScreenPlace() throws {
        for (file, minimum) in [
            ("Views/BackupsView.swift", 6),
            ("Services/ConfigDoctorService+Products.swift", 2),
            ("Services/ConfigDoctorService+LegacyResidue.swift", 1),
        ] {
            let text = try source(file)
            XCTAssertFalse(
                text.contains("choice.place"), "\(file) puts the English log text into a sentence")
            XCTAssertGreaterThanOrEqual(
                text.components(separatedBy: "choice.screenPlace").count - 1, minimum,
                "\(file) reads the screen text of the place")
        }
    }
}
