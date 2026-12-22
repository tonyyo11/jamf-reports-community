import XCTest
@testable import JamfReports

final class AuditSnapshotCheckTests: AuditRunTestCase {

    /// A refusal found by the newest-audit check is recorded under the audit kind, whatever the
    /// refused file is named.
    func testARefusalFromTheNewestAuditCheckIsRecordedUnderTheAuditKind() async throws {
        try await withWorkspace { fixture in
            try fixture.save("audit", "[]")
            try fixture.saveOversized("audit", stem: "other-name")
            XCTAssertTrue(FileManager.newestSnapshotIsNotAList(kinds: ["audit"], in: fixture.data))
            XCTAssertEqual(BoundedFile.allSizeRefusals.map(\.kind), ["audit"])
        }
    }
}
