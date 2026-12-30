import Foundation
import XCTest
@testable import JamfReports

/// The account-name pass's reducer table (`ReportEngine.accountNameReducer(forKind:)`): the
/// same reduction `saveCollectedPayload` applies at `keepAccountNames: false`, written with
/// sorted keys so a repeated pass gives the same bytes.
final class AccountNameReducerTableTests: XCTestCase {

    private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reducer-table-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir("account-names/\(name)"))
    }

    /// Captured payloads (jamf-cli-data) and the small key-layout inputs, by the kind the
    /// collect chain saves them under.
    private func inputs() throws -> [(kind: String, chainKind: String, data: Data)] {
        let mobile = MobileFleetService.deviceKind
        return [
            ("computers", "computers", try fixture("computers.input.json")),
            ("computers", "computers", try Data(contentsOf: TestFixtures.dir(
                "jamf-cli-data/computers-v4/computers-v4.json"))),
            (mobile, mobile, try fixture("mobile.input.json")),
            (mobile, mobile, try Data(contentsOf: TestFixtures.dir(
                "jamf-cli-data/mobile-devices-list/mobile-devices-list.json"))),
            // The retired kind holds the same record; collect saves it no more, so its chain
            // is the mobile list's.
            (MobileFleetService.legacyInventoryKind, mobile, try Data(contentsOf: TestFixtures.dir(
                "jamf-cli-data/mobile-device-inventory-details/"
                    + "mobile-device-inventory-details.json"))),
            ("profile-status", "profile-status", try fixture("status.input.json")),
            ("app-status", "app-status", try fixture("status.input.json")),
            (ReportEngine.enrollmentInstancesKind, ReportEngine.enrollmentInstancesKind,
             try fixture("enrollment.input.json")),
        ]
    }

    private func chain(kind: String, _ data: Data) throws -> Data {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let result = try ReportEngine.saveCollectedPayload(
            kind: kind, data: data, outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: false,
            keepAccountNames: false, stateStore: nil, collectStart: Date(), onLine: { _ in })
        XCTAssertTrue(result.saved, kind)
        let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" })
        return try Data(contentsOf: file)
    }

    private func parsed(_ data: Data) throws -> NSObject {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            as? NSObject)
    }

    func testTheTableMatchesTheCollectChain() throws {
        for input in try inputs() {
            let reducer = try XCTUnwrap(ReportEngine.accountNameReducer(forKind: input.kind))
            XCTAssertTrue(reducer.prefilter(input.data), input.kind)
            let reduced = try XCTUnwrap(reducer.reduce(input.data), input.kind)
            let saved = try chain(kind: input.chainKind, input.data)
            XCTAssertEqual(try parsed(reduced), try parsed(saved), input.kind)
        }
    }

    /// The flat rows collected before the list had sections hold the phone number at the top.
    func testAFlatMobileRowLosesThePhoneNumberAndNothingElse() throws {
        func rows(_ data: Data) throws -> [NSDictionary] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [NSDictionary])
        }
        let flat = try Data(contentsOf: TestFixtures.dir(
            "jamf-cli-data/mobile-devices-list/mobile-devices-list.json"))
        let reducer = try XCTUnwrap(
            ReportEngine.accountNameReducer(forKind: MobileFleetService.deviceKind))
        let reduced = try rows(try XCTUnwrap(reducer.reduce(flat)))
        XCTAssertEqual(reduced.count, 105)
        XCTAssertEqual(Set(reduced.flatMap { $0.allKeys.compactMap { $0 as? String } }), [
            "id", "name", "model", "modelIdentifier", "serialNumber", "udid", "wifiMacAddress",
            "username", "type", "softwareUpdateDeviceId", "managementId",
        ])
        XCTAssertEqual(reduced, try rows(flat).map { row in
            let kept = NSMutableDictionary(dictionary: row)
            kept.removeObject(forKey: "phoneNumber")
            return kept
        })
    }

    /// Older computer rows nest the user under `location`; the Devices list reads four keys there.
    func testAComputerRowsLocationKeepsWhatTheDevicesListReads() throws {
        let row = #"""
            [{"id":"1","location":{"username":"u","emailAddress":"e","department":"d",
              "building":"b","realName":"n","position":"p","room":"r","phoneNumber":"t"}}]
            """#
        let reducer = try XCTUnwrap(ReportEngine.accountNameReducer(forKind: "computers"))
        let reduced = try XCTUnwrap(reducer.reduce(Data(row.utf8)))
        let rows = try XCTUnwrap(
            JSONSerialization.jsonObject(with: reduced) as? [[String: Any]])
        XCTAssertEqual(rows.first?["location"] as? [String: String], [
            "username": "u", "emailAddress": "e", "department": "d", "building": "b",
        ])
    }

    func testReducingAReducedFileGivesTheSameBytes() throws {
        for input in try inputs() {
            let reducer = try XCTUnwrap(ReportEngine.accountNameReducer(forKind: input.kind))
            let once = try XCTUnwrap(reducer.reduce(input.data))
            XCTAssertEqual(reducer.reduce(once), once, input.kind)
        }
        for (name, mobile) in [("device-detail-flat", false), ("device-detail-mobile", true)] {
            let reducer = ReportEngine.deviceCacheReducer(mobile: mobile)
            let once = try XCTUnwrap(reducer.reduce(try fixture("\(name).input.json")))
            XCTAssertEqual(reducer.reduce(once), once, name)
        }
    }

    /// The bytes are pinned, so a crash between the manifest stamp and the write is repaired by
    /// the next pass on any Mac (the risk a formatter change would bring back).
    func testEachReducersSortedOutputMatchesTheCommittedFixture() throws {
        let cases: [(String, ReportEngine.AccountNameReducer)] = [
            ("computers", try XCTUnwrap(ReportEngine.accountNameReducer(forKind: "computers"))),
            ("mobile", try XCTUnwrap(
                ReportEngine.accountNameReducer(forKind: MobileFleetService.deviceKind))),
            ("status", try XCTUnwrap(ReportEngine.accountNameReducer(forKind: "app-status"))),
            ("enrollment", try XCTUnwrap(ReportEngine.accountNameReducer(
                forKind: ReportEngine.enrollmentInstancesKind))),
            ("device-detail-flat", ReportEngine.deviceCacheReducer(mobile: false)),
            ("device-detail-mobile", ReportEngine.deviceCacheReducer(mobile: true)),
        ]
        for (name, reducer) in cases {
            let reduced = try XCTUnwrap(reducer.reduce(try fixture("\(name).input.json")), name)
            XCTAssertEqual(reduced, try fixture("\(name).reduced.json"), name)
        }
    }

    func testAFileWithNothingToRemoveComesBackUnchanged() throws {
        let clean: [(String, String)] = [
            ("computers", #"[{"id":"1","general":{"name":"Mac-A"},"purchasing":{"poDate":"x"}}]"#),
            (MobileFleetService.deviceKind, #"[{"id":"7","security":{"lostModeEnabled":false}}]"#),
            ("profile-status", #"[{"device_failures":[{"name":"Mac-A"}]}]"#),
            (ReportEngine.enrollmentInstancesKind, #"[{"id":"1","name":"Placeholder ADE"}]"#),
        ]
        for (kind, text) in clean {
            let data = Data(text.utf8)
            XCTAssertEqual(ReportEngine.accountNameReducer(forKind: kind)?.reduce(data), data, kind)
        }
        XCTAssertNil(ReportEngine.accountNameReducer(forKind: "policies"))
    }

    /// An allow-list reducer removes what is not listed, so a file whose only residue is such a
    /// key still passes the pre-filter and is reduced.
    func testAFileHoldingOnlyAllowListResidueIsReduced() throws {
        let residue: [(ReportEngine.AccountNameReducer?, String, String)] = [
            (ReportEngine.accountNameReducer(forKind: "computers"),
             #"[{"id":"1","purchasing":{"poDate":"x","vendor":"Example Vendor"}}]"#,
             "Example Vendor"),
            (ReportEngine.accountNameReducer(forKind: MobileFleetService.deviceKind),
             #"[{"id":"7","purchasing":{"vendor":"Example Vendor"}}]"#, "Example Vendor"),
            (ReportEngine.accountNameReducer(forKind: ReportEngine.enrollmentInstancesKind),
             #"[{"id":"1","orgEmail":"org@example.com"}]"#, "org@example.com"),
            (ReportEngine.deviceCacheReducer(mobile: false),
             #"[{"section":"User & Location","resource":"Room","value":"Room 12"}]"#, "Room 12"),
        ]
        for (reducer, text, gone) in residue {
            let reducer = try XCTUnwrap(reducer)
            let data = Data(text.utf8)
            XCTAssertTrue(reducer.prefilter(data), text)
            let reduced = try XCTUnwrap(reducer.reduce(data), text)
            XCTAssertFalse(String(decoding: reduced, as: UTF8.self).contains(gone), text)
        }
    }

    /// The key pre-filters skip a file holding no listed key, so it is never read further.
    func testAKeyPrefilterSkipsAFileWithNoListedKey() throws {
        let clean = Data(#"[{"id":"1","general":{"name":"Mac-A"}}]"#.utf8)
        for kind in ["computers", MobileFleetService.deviceKind, "profile-status"] {
            XCTAssertFalse(try XCTUnwrap(
                ReportEngine.accountNameReducer(forKind: kind)).prefilter(clean), kind)
        }
    }
}
