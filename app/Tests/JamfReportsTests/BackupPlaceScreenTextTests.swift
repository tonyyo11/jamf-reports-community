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

    /// A probe that finds no sync tool, so a temporary folder inside a synced folder cannot
    /// change what these tests read.
    private let noSync = CloudStorage.SyncProbe(
        fileProviderDomain: { _ in nil }, isUbiquitous: { _ in false })

    func testAProviderAndAVolumeKeepTheirEnglishLogText() throws {
        let icloud = try XCTUnwrap(BackupMaintenance.sharedStoragePlace(
            try folder(), profile: "ws", volumeIsLocal: { _ in true },
            syncProbe: .iCloudEverywhere))
        XCTAssertEqual(icloud.log, "on iCloud Desktop & Documents")
        XCTAssertEqual(icloud.screen, "on iCloud Desktop & Documents")
        let network = try XCTUnwrap(BackupMaintenance.sharedStoragePlace(
            try folder(), profile: "ws", volumeIsLocal: { _ in false }, syncProbe: noSync))
        XCTAssertEqual(network.log, "on a network volume")
        XCTAssertEqual(network.screen, "on a network volume")
    }

    /// Under the pseudo-locale every catalog text is marked, so the screen text is told from the
    /// log text: the log never carries the mark, the screen always does.
    func testTheScreenTextIsCatalogTextAndTheLogTextIsNot() throws {
        let url = try folder()
        let marker = "\u{27E6}"
        let network = try XCTUnwrap(Localization.$isPseudo.withValue(true) {
            BackupMaintenance.sharedStoragePlace(
                url, profile: "ws", volumeIsLocal: { _ in false }, syncProbe: noSync)
        })
        XCTAssertFalse(network.log.contains(marker), network.log)
        XCTAssertTrue(network.screen.contains(marker), network.screen)
        let marked = Localization.$isPseudo.withValue(true) {
            [ProBackup.SyncedStorageChoice(place: "on X", setting: .notChosen, screenPlace: L("on X"))]
        }
        XCTAssertEqual(marked.first?.place, "on X")
        XCTAssertTrue(marked.first?.screenPlace.contains(marker) == true)
    }

    /// A choice's sentences on the Doctor screen read the screen text, not the log text.
    func testTheDoctorRowsSayTheScreenPlace() throws {
        let pro = ConfigDoctorService.proSyncedBackupRows(
            ProBackup.SyncedStorageChoice(place: "on X", setting: .notChosen, screenPlace: "auf X"))
        XCTAssertEqual(pro.count, 1)
        XCTAssertTrue(pro.first?.detail.contains("auf X") == true, pro.first?.detail ?? "")
        XCTAssertFalse(pro.first?.detail.contains("on X") == true, pro.first?.detail ?? "")
        let protect = ConfigDoctorService.protectSyncedBackupRows(
            ProtectBackup.SyncedStorageChoice(place: "on X", allowed: false, screenPlace: "auf X"))
        XCTAssertEqual(protect.count, 1)
        XCTAssertTrue(protect.first?.detail.contains("auf X") == true, protect.first?.detail ?? "")
        XCTAssertFalse(protect.first?.detail.contains("on X") == true, protect.first?.detail ?? "")
    }

    func testTheDescriptionIsThePlacesLogText() throws {
        let url = try folder()
        XCTAssertEqual(
            BackupMaintenance.sharedStorageDescription(
                url, profile: "ws", volumeIsLocal: { _ in false }, syncProbe: noSync),
            BackupMaintenance.sharedStoragePlace(
                url, profile: "ws", volumeIsLocal: { _ in false }, syncProbe: noSync)?.log)
        XCTAssertNil(BackupMaintenance.sharedStoragePlace(
            url, profile: "ws", volumeIsLocal: { _ in true }, syncProbe: noSync))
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
            // Any name ending in `Choice`/`choice` (`choice`, `proChoice`, `syncedChoice`), except
            // the one comparison with a stored run reason, which stays English on purpose.
            let reads = text.components(separatedBy: "\n").filter {
                $0.range(of: #"[Cc]hoice\.place\b"#, options: .regularExpression) != nil
                    && !$0.contains("syncedStorageReason(place:")
            }
            XCTAssertTrue(reads.isEmpty, "\(file) puts the English log text into a sentence: \(reads)")
            XCTAssertGreaterThanOrEqual(
                text.components(separatedBy: "choice.screenPlace").count - 1, minimum,
                "\(file) reads the screen text of the place")
        }
    }
}
