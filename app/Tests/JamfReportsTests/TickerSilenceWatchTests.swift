import XCTest
@testable import JamfReports

final class TickerSilenceWatchTests: XCTestCase {
    private let awake = SuspendingClock().now
    private let wall = ContinuousClock().now

    /// One pass `seconds` of awake time after the first, with `asleep` seconds slept in all.
    private func pass(
        _ watch: inout TickerSilenceWatch, _ verdict: TickerWakeCheck.Verdict, at seconds: Int,
        asleep: Int = 0, newest: Date? = nil
    ) -> TickerWakeCheck.Verdict {
        watch.observe(
            verdict, newest: newest, awake: awake.advanced(by: .seconds(seconds)),
            wall: wall.advanced(by: .seconds(seconds + asleep))
        ).verdict
    }

    func testSilenceIsActedOnOnlyAfterItHasBeenWatchedAwake() {
        for silent in [
            TickerWakeCheck.Verdict.silent, .noEvidence, .notRegistered, .notWritable("x"),
        ] {
            var watch = TickerSilenceWatch()
            XCTAssertEqual(pass(&watch, silent, at: 0), .quiet)
            XCTAssertEqual(pass(&watch, silent, at: 599), .quiet)
            XCTAssertEqual(pass(&watch, silent, at: 600), silent)
        }
    }

    func testTheCallerIsToldOnceThatAWatchBegan() {
        var watch = TickerSilenceWatch()
        XCTAssertTrue(watch.observe(.silent, newest: nil, awake: awake, wall: wall).began)
        XCTAssertFalse(watch.observe(.silent, newest: nil, awake: awake, wall: wall).began)
        XCTAssertFalse(watch.observe(.quiet, newest: nil, awake: awake, wall: wall).began)
    }

    func testASleepANewerSignOfLifeAndAQuietPassStartOver() {
        var slept = TickerSilenceWatch()
        _ = pass(&slept, .silent, at: 0)
        XCTAssertEqual(pass(&slept, .silent, at: 700, asleep: 3_600), .quiet)
        XCTAssertEqual(pass(&slept, .silent, at: 1_300, asleep: 3_600), .silent)

        var woke = TickerSilenceWatch()
        _ = pass(&woke, .silent, at: 0, newest: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(
            pass(&woke, .silent, at: 700, newest: Date(timeIntervalSince1970: 2)), .quiet)

        var quiet = TickerSilenceWatch()
        _ = pass(&quiet, .silent, at: 0)
        _ = pass(&quiet, .quiet, at: 100)
        XCTAssertEqual(pass(&quiet, .silent, at: 700), .quiet)
    }

    func testNotAllowedStaysQuietAndAnUnreadableRecordIsSaidAtOnce() {
        var watch = TickerSilenceWatch()
        XCTAssertEqual(pass(&watch, .notAllowed, at: 0), .quiet)
        XCTAssertEqual(pass(&watch, .notAllowed, at: 700), .quiet)
        XCTAssertEqual(pass(&watch, .unreadable, at: 701), .unreadable)
    }
}
