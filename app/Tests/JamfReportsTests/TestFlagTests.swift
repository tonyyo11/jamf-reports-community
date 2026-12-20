import XCTest

/// The shared flag the hold tests wait on: raised means returned, never raised means thrown at
/// the limit, so a lost `set()` fails one test instead of hanging the run.
final class TestFlagTests: XCTestCase {
    func testWaitThrowsAtItsLimitAndReturnsOnceTheFlagIsRaised() async throws {
        let flag = TestFlag()
        do {
            try await flag.wait(limit: .milliseconds(50))
            XCTFail("a flag nobody raised must time out")
        } catch {
            XCTAssertTrue(error is TestFlag.TimedOut, "\(error)")
        }
        flag.set()
        try await flag.wait(limit: .milliseconds(50))
        XCTAssertTrue(flag.isSet)
    }
}
