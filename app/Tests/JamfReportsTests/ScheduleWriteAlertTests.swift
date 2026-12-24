import XCTest
@testable import JamfReports

/// The Schedules screen's write alert: one requested while the New schedule sheet is still
/// closing is held until the sheet's `onDismiss`, since SwiftUI can drop an alert requested
/// during a dismissal, and the user would never learn that the old list was set aside.
final class ScheduleWriteAlertTests: XCTestCase {
    private let aside = URL(fileURLWithPath: "/folder/schedules.json.broken-20261222-181500")

    func testAnAlertWithNoSheetClosingShowsAtOnce() {
        var alert = ScheduleWriteAlert()
        alert.raise(ScheduleWriteAlert.failure("disk full"))
        XCTAssertEqual(alert.shown?.message, "disk full")
        XCTAssertNil(alert.pending)
    }

    /// The case under test: the save finished while the sheet was closing.
    func testAnAlertRaisedWhileTheSheetClosesSurvivesTheDismissal() {
        var alert = ScheduleWriteAlert()
        alert.sheetBeginsClosing()
        alert.raise(ScheduleWriteAlert.setAside(aside))
        XCTAssertNil(alert.shown, "not requested during the dismissal")
        XCTAssertNotNil(alert.pending)

        alert.sheetClosed()
        XCTAssertEqual(alert.shown?.title, "Schedule list replaced")
        XCTAssertTrue(
            alert.shown?.message.contains("schedules.json.broken-20261222-181500") == true,
            "\(String(describing: alert.shown))")
        XCTAssertNil(alert.pending)
    }

    func testTheSheetClosingWithNothingRaisedShowsNothing() {
        var alert = ScheduleWriteAlert()
        alert.sheetBeginsClosing()
        alert.sheetClosed()
        XCTAssertNil(alert.shown)
        XCTAssertNil(alert.pending)
    }

    /// A save that finished after the sheet was gone shows at once, and a later dismissal of
    /// some other sheet does not raise it again.
    func testAnAlertRaisedAfterTheSheetClosedShowsAtOnceAndIsNotRaisedAgain() {
        var alert = ScheduleWriteAlert()
        alert.sheetBeginsClosing()
        alert.sheetClosed()
        alert.raise(ScheduleWriteAlert.failure("disk full"))
        XCTAssertEqual(alert.shown?.message, "disk full")
        alert.dismiss()
        XCTAssertNil(alert.shown)
        alert.sheetClosed()
        XCTAssertNil(alert.shown, "dismissed once")
    }

    func testDismissingClearsTheAlertForTheNextWrite() {
        var alert = ScheduleWriteAlert()
        alert.raise(ScheduleWriteAlert.setAside(aside))
        alert.dismiss()
        XCTAssertNil(alert.shown)
        alert.raise(ScheduleWriteAlert.failure("disk full"))
        XCTAssertEqual(alert.shown?.title, "Write Error")
    }

    /// The screen drives the state: the sheet's submit holds the alert and `onDismiss` releases
    /// it. The view is not hosted here, so its calls are read from source.
    func testTheSchedulesScreenHoldsTheAlertForTheSheetAndReleasesItOnDismiss() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/SchedulesView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("onDismiss: { writeAlert.sheetClosed() }"))
        let submit = try XCTUnwrap(text.range(of: "writeAlert.sheetBeginsClosing()"))
        XCTAssertTrue(
            text[submit.upperBound...].prefix(120).contains("saveSchedule(form)"),
            "held before the save runs")
        XCTAssertFalse(text.contains("showWriteError"), "one alert state, not three")
        // The alert is up exactly while the state holds one, and a write that kept the old list
        // aside raises it.
        for pinned in [
            #"isPresented: Binding\(\s*get: \{ writeAlert\.shown != nil \}"#,
            #"func noteSetAside\(_ aside: URL\?\) \{\s*guard let aside else \{ return \}\s*"#
                + #"writeAlert\.raise\(ScheduleWriteAlert\.setAside\(aside\)\)"#,
        ] {
            XCTAssertNotNil(text.range(of: pinned, options: .regularExpression), pinned)
        }
    }
}
