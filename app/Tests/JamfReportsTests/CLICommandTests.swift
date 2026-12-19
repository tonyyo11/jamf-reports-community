import Foundation
import XCTest
@testable import JamfReports

/// Argv-shape and `snapshotKind` tests for `CLICommand`.
///
/// These are pure value tests — no `Process`, no fixtures. Adding a new
/// `CLICommand` case should add a corresponding test here.
final class CLICommandTests: XCTestCase {

    // MARK: - argv

    func testProHelpArgv() {
        XCTAssertEqual(CLICommand.proHelp.argv, ["pro", "--help"])
    }

    func testProHelpProfileIsEmpty() {
        XCTAssertEqual(CLICommand.proHelp.profile, "")
    }

    func testProHelpSnapshotKindIsNil() {
        XCTAssertNil(CLICommand.proHelp.snapshotKind)
    }

    func testProAuthTokenArgv() {
        let command = CLICommand.proAuthToken(profile: "lighthouse")
        XCTAssertEqual(
            command.argv,
            ["-p", "lighthouse", "pro", "auth", "token", "--output", "json", "--no-input"]
        )
    }

    func testSchoolDepDevicesListArgv() {
        let command = CLICommand.schoolDepDevicesList(profile: "school-prod")
        XCTAssertEqual(
            command.argv,
            ["-p", "school-prod", "school", "dep-devices", "list", "--output", "json"]
        )
    }

    func testSchoolIBeaconsListArgv() {
        let command = CLICommand.schoolIBeaconsList(profile: "dummy")
        XCTAssertEqual(
            command.argv,
            ["-p", "dummy", "school", "ibeacons", "list", "--output", "json"]
        )
    }

    func testArgvAlwaysStartsWithProfileFlag() {
        let cases: [CLICommand] = [
            .proAuthToken(profile: "p1"),
            .schoolDepDevicesList(profile: "p2"),
            .schoolIBeaconsList(profile: "p3"),
        ]
        for command in cases {
            XCTAssertEqual(command.argv.first, "-p", "argv must lead with -p for \(command)")
            XCTAssertTrue(command.argv.contains("--output"), "expected JSON output flag for \(command)")
        }
    }

    func testProfileAccessor() {
        XCTAssertEqual(CLICommand.proAuthToken(profile: "alpha").profile, "alpha")
        XCTAssertEqual(CLICommand.schoolDepDevicesList(profile: "beta").profile, "beta")
        XCTAssertEqual(CLICommand.schoolIBeaconsList(profile: "gamma").profile, "gamma")
    }

    // MARK: - snapshotKind

    func testProAuthTokenHasNoSnapshot() {
        XCTAssertNil(CLICommand.proAuthToken(profile: "p").snapshotKind)
    }

    func testSchoolDepDevicesSnapshotKind() {
        XCTAssertEqual(
            CLICommand.schoolDepDevicesList(profile: "p").snapshotKind,
            .schoolDepDevices
        )
    }

    func testSchoolIBeaconsSnapshotKind() {
        XCTAssertEqual(
            CLICommand.schoolIBeaconsList(profile: "p").snapshotKind,
            .schoolIBeacons
        )
    }

    func testSnapshotKindRawValuesAreStableFilenameStems() {
        XCTAssertEqual(SnapshotKind.schoolDepDevices.rawValue, "school-dep-devices")
        XCTAssertEqual(SnapshotKind.schoolIBeacons.rawValue, "school-ibeacons")
    }

    // MARK: - timing

    func testTimingArgvIsTheRowsCollectArgvBehindVerboseWithTheQuietFlags() {
        let command = CLICommand.timing(kind: "protect-computers", profile: "harbor", staleDays: 30)
        XCTAssertEqual(command.argv, [
            "-v", "-p", "harbor", "protect", "computers", "list", "--output", "json",
            "--no-hints", "--no-version-check",
        ])
        XCTAssertEqual(command.profile, "harbor")
        XCTAssertNil(command.snapshotKind)
    }

    func testTimingArgvIsBuiltForEveryMatrixFamily() {
        for kind in ["computers", "school-devices", "protect-overview", ReportEngine.securityRiskKind] {
            let argv = CLICommand.timing(kind: kind, profile: "p", staleDays: 30).argv
            XCTAssertEqual(argv.first, "-v", kind)
            XCTAssertEqual(Array(argv.suffix(2)), ["--no-hints", "--no-version-check"], kind)
            XCTAssertTrue(argv.dropFirst().starts(with: ["-p", "p"]) ||
                          argv.dropFirst().starts(with: ["-p", "p", "--no-input"]), kind)
        }
    }

    /// A login the owner named `-vault` is a value after `-p`, not a verbose flag in the row.
    func testALoginNamedLikeAVerboseFlagStillGetsItsTimingArgv() {
        for login in ["-vault", "-vm-lab", "--verbose"] {
            let argv = CLICommand.timing(kind: "computers", profile: login, staleDays: 30).argv
            XCTAssertEqual(argv.first, "-v", login)
            XCTAssertEqual(Array(argv.suffix(2)), ["--no-hints", "--no-version-check"], login)
            XCTAssertTrue(argv.contains(login), login)
        }
    }

    func testTimingArgvIsEmptyForAnUnknownOrExcludedKind() {
        let excluded = ReportEngine.platformOnlyKinds.union([
            ReportEngine.dashboardKind, ReportEngine.adeDevicesKind,
            ReportEngine.schoolBlueprintsKind, "no-such-kind", "",
        ])
        for kind in excluded {
            XCTAssertEqual(
                CLICommand.timing(kind: kind, profile: "p", staleDays: 30).argv, [], kind)
            XCTAssertFalse(CLICommand.isTimeable(kind: kind), kind)
        }
    }

    func testNoKindIsInTwoMatricesAndNoMatrixArgvCarriesAVerboseFlag() {
        let rows = ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
            + ReportEngine.schoolCommandMatrix(profile: "p")
            + ReportEngine.protectCommandMatrix(profile: "p")
            + ReportEngine.securityCommandMatrix(profile: "p")
        let kinds = rows.map(\.kind)
        XCTAssertEqual(kinds.count, Set(kinds).count, "a kind in two matrices would time the first")
        for row in rows {
            XCTAssertFalse(
                row.args.contains { $0 == "--verbose" || ($0.hasPrefix("-v") && !$0.hasPrefix("--")) },
                "\(row.kind) already carries a verbose flag; -v is a count flag")
        }
    }

    func testTimingArgvIsEmptyForAnInvalidProfile() throws {
        #if DEBUG
        throw XCTSkip("assertionFailure fires in debug — verified in release builds")
        #else
        XCTAssertEqual(
            CLICommand.timing(kind: "computers", profile: "../escape", staleDays: 30).argv, [])
        #endif
    }

    // MARK: - Invalid profile guard

    /// Verifies the `[]` release safety-net return for invalid profiles.
    /// Skipped in debug builds where `assertionFailure` would terminate the process.
    func testArgvReturnsEmptyForInvalidProfile() throws {
        #if DEBUG
        throw XCTSkip("assertionFailure fires in debug — invalid-profile argv guard is verified in release builds")
        #else
        let invalidProfiles = ["", "../escape", "foo bar", "--config=/etc/passwd", "dotted.name"]
        for profile in invalidProfiles {
            XCTAssertEqual(
                CLICommand.proAuthToken(profile: profile).argv, [],
                "argv must be empty for invalid profile: '\(profile)'"
            )
        }
        #endif
    }
}
