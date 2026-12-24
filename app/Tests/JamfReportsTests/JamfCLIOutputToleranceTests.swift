import XCTest
@testable import JamfReports

/// How the collect loop copes with what jamf-cli 1.24+ actually prints.
///
/// Both cases here came from a live production run, not from imagination:
/// `--output json` is documented to emit JSON and nothing else, and in two
/// places it does not.
final class JamfCLIOutputToleranceTests: XCTestCase {

    // MARK: - Decorative text ahead of the payload

    /// `pro report patch-status --scan-failures --output json` prints a section
    /// header before the array. That made the entire snapshot unparseable and
    /// silently dropped the Patch Failures sheet on a 134-title tenant.
    func testSectionHeaderBeforeArrayIsStripped() throws {
        let raw = Data("── Patch Title Compliance ──\n[{\"id\":\"1\"}]".utf8)
        let payload = try XCTUnwrap(ReportEngine.jsonPayload(from: raw))
        let decoded = try JSONSerialization.jsonObject(with: payload) as? [[String: Any]]
        XCTAssertEqual(decoded?.count, 1)
    }

    func testHeaderBeforeObjectIsStripped() throws {
        let raw = Data("Fetching things...\n{\"total\":3}".utf8)
        let payload = try XCTUnwrap(ReportEngine.jsonPayload(from: raw))
        XCTAssertEqual(String(decoding: payload, as: UTF8.self), "{\"total\":3}")
    }

    /// Clean output must pass through byte-identical — the repair only applies
    /// when there is something to repair.
    func testCleanJSONIsUntouched() throws {
        let raw = Data("[{\"id\":\"1\"}]".utf8)
        XCTAssertEqual(ReportEngine.jsonPayload(from: raw), raw)
    }

    /// Only a PREFIX is forgiven. Cobra help text, a truncated payload, or
    /// anything else that still will not parse must stay rejected — that guard
    /// exists because a renamed command once filled a snapshot with help text.
    func testGenuinelyBrokenOutputIsStillRejected() {
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("Usage:\n  jamf-cli pro report".utf8)))
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("[{\"id\":\"1\"".utf8)), "truncated")
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("no json at all here".utf8)))
    }

    /// A brace inside leading prose must not be mistaken for the payload start.
    func testLeadingProseContainingABraceDoesNotFalselySalvage() {
        XCTAssertNil(
            ReportEngine.jsonPayload(from: Data("warning: use {--select} to narrow\n".utf8))
        )
    }

    // MARK: - Surfacing jamf-cli's own reason

    /// `pro report security` began hard-failing with exit 2 because it demands
    /// Jamf Security Cloud credentials — a different product. "exit 2" alone
    /// sends the operator hunting; jamf-cli already said what was wrong.
    func testErrorMessageIsExtracted() {
        let raw = Data("""
        {"error":"usage","exitCode":2,"exitCodeName":"usage",
         "message":"no Jamf Security Cloud credentials configured: run 'jamf-cli security setup'"}
        """.utf8)
        let message = ReportEngine.jamfCLIErrorMessage(in: raw)
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("Security Cloud") == true)
    }

    func testMissingOrEmptyMessageYieldsNil() {
        XCTAssertNil(ReportEngine.jamfCLIErrorMessage(in: Data("{\"error\":\"usage\"}".utf8)))
        let blank = Data(#"{"error":"usage","message":"   "}"#.utf8)
        XCTAssertNil(ReportEngine.jamfCLIErrorMessage(in: blank))
        XCTAssertNil(ReportEngine.jamfCLIErrorMessage(in: Data("[{\"id\":1}]".utf8)))
        XCTAssertNil(ReportEngine.jamfCLIErrorMessage(in: Data("not json".utf8)))
    }

    /// jamf-cli always writes `error` in its failure report, so an object without one is output.
    func testAnObjectWithoutAnErrorFieldIsNotAFailureReport() {
        let output = Data(#"{"message":"authentication failed (HTTP 401): bad client"}"#.utf8)
        XCTAssertNil(JamfCLIErrorEnvelope.parse(output))
        XCTAssertFalse(ConnectionSignals().reading(output).rejectedSignIn)
    }

    /// One bad call must not flood a run log.
    func testLongMessageIsTruncated() {
        let long = String(repeating: "x", count: 900)
        let raw = Data("{\"error\":\"usage\",\"message\":\"\(long)\"}".utf8)
        let message = ReportEngine.jamfCLIErrorMessage(in: raw, limit: 100)
        XCTAssertEqual(message?.count, 101, "100 characters plus the ellipsis")
    }

    // MARK: - Error envelope after the payload

    /// What jamf-cli 1.38.0 printed on stdout for `config validate --output json` on a Mac with a
    /// Jamf School profile (exit 1): the rows, then the envelope `formatErrorTo` writes on a
    /// failing exit. Profile names replaced; layout and keys as captured.
    static let rowsThenEnvelope = Data("""
    [
      {
        "scope": "config",
        "name": "file-exists",
        "status": "pass"
      },
      {
        "scope": "school",
        "name": "auth-method",
        "status": "fail",
        "message": "invalid \\"apikey\\""
      },
      {
        "scope": "pro",
        "name": "client-secret",
        "status": "set"
      }
    ]
    {
      "error": "general",
      "exitCode": 1,
      "exitCodeName": "general",
      "message": "config validation failed"
    }

    """.utf8)

    func testPayloadFollowedByTheErrorEnvelopeIsKept() throws {
        let payload = try XCTUnwrap(ReportEngine.jsonPayload(from: Self.rowsThenEnvelope))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[1]["message"] as? String, #"invalid "apikey""#)
    }

    func testTheEnvelopeAfterAPayloadIsTheOneParsed() {
        XCTAssertEqual(JamfCLIErrorEnvelope.parse(Self.rowsThenEnvelope)?.message,
                       "config validation failed")
        XCTAssertEqual(ReportEngine.jamfCLIErrorMessage(in: Self.rowsThenEnvelope),
                       "config validation failed")
    }

    /// Exit 7: the partial result is an object, then the envelope.
    func testPartialObjectThenEnvelope() throws {
        let raw = Data("""
        Fetching things...
        {"total":3,"note":"a } and a ] inside a \\"string\\""}
        {"error":"partial_failure","exitCode":7,"exitCodeName":"partial_failure","message":"2 of 5 failed"}
        """.utf8)
        let payload = try XCTUnwrap(ReportEngine.jsonPayload(from: raw))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(object["total"] as? Int, 3)
        XCTAssertEqual(JamfCLIErrorEnvelope.parse(raw)?.message, "2 of 5 failed")
    }

    /// Only the envelope is forgiven after the payload: a second document, text, or a truncated
    /// envelope still rejects the output.
    func testOtherTrailingOutputIsStillRejected() {
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("[1]\n[2]".utf8)))
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("[1]\n{\"id\":1}".utf8)))
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("[1]\nUsage: jamf-cli".utf8)))
        XCTAssertNil(ReportEngine.jsonPayload(
            from: Data("[1]\n{\"error\":\"general\",\"exitCode\":1".utf8)))
    }

    /// An exit-7 that printed no data prints only the envelope; it is no payload to save.
    func testAnEnvelopeAloneIsNoPayload() {
        let envelope = """
        {"error":"partial_failure","exitCode":7,"exitCodeName":"partial_failure","message":"x"}
        """
        XCTAssertNil(ReportEngine.jsonPayload(from: Data(envelope.utf8)))
        XCTAssertNil(ReportEngine.jsonPayload(from: Data("Fetching...\n\(envelope)".utf8)))
    }

    /// Exit 7 that printed only the envelope: a failed attempt worded as a partial failure
    /// with no data, not as output that is not JSON.
    func testExitSevenWithOnlyTheEnvelopeIsAFailedPartialWithNoData() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("exit7-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = dir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let store = StateFileStore(directory: state)
        let lines = Box()
        let envelope = Data("""
        {"error":"partial_failure","exitCode":7,"exitCodeName":"partial_failure","message":"x"}
        """.utf8)
        let result = try ReportEngine.saveCollectedPayload(
            kind: "policy-status", data: envelope,
            outcome: ReportEngine.CollectOutcome(kind: "policy-status", exitCode: 7),
            isPartialFailure: true, dataDir: dir, recordManifest: false,
            stateStore: store, collectStart: Date(), onLine: { lines.add($0.text) })
        XCTAssertFalse(result.saved)
        XCTAssertEqual(store.lastFailureExitCode(for: "policy-status"), 7)
        XCTAssertTrue(lines.texts.contains { $0.contains("no data returned") }, "\(lines.texts)")
        XCTAssertFalse(lines.texts.contains { $0.contains("not JSON") || $0.contains("partial data returned") })
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ t: String) { lock.lock(); items.append(t); lock.unlock() }
        var texts: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// `patch-status --scan-failures` on a failing exit: the 1.29 document, then the envelope.
    func testScanFailuresDocumentFollowedByTheEnvelope() {
        let raw = Data("""
        [{"section":"device_failures","fetch_error":"","data":[{"device_id":"7","policy":"Firefox"}]}]
        {"error":"partial_failure","exitCode":7,"exitCodeName":"partial_failure","message":"x"}
        """.utf8)
        guard case .rows(let rows) = ReportEngine.patchDeviceFailurePayload(from: raw) else {
            return XCTFail("the device rows were not found")
        }
        let decoded = (try? JSONSerialization.jsonObject(with: rows)) as? [[String: Any]]
        XCTAssertEqual(decoded?.first?["device_id"] as? String, "7")
    }
}
