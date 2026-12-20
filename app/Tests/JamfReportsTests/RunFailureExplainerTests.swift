import XCTest
@testable import JamfReports

/// F2 seam: construction-time redaction, stub, and factory. All assertions run
/// on the default toolchain — they exercise the UNGATED seam/stub/factory,
/// never constructing a FoundationModels type.
final class RunFailureExplainerTests: XCTestCase {

    private func input(rawLog: String, label: String = "managed-reports") -> RunFailureInput {
        RunFailureInput.build(
            label: label, exitCode: 3, runDate: Date(timeIntervalSince1970: 1_770_000_000),
            rawLog: rawLog, profile: nil
        )
    }

    // MARK: - Privacy invariant 1: redaction at construction

    func testStoredExcerptNeverContainsTokenOrHostname() {
        let token = "sekrettokenABCDEF1234567890"
        let secret = "supersecretvalue123"
        let host = "jamf.prod-example.gov"
        let raw = """
        [info] collecting from https://\(host)/api/v1/auth/token
        [fail] Authorization: Bearer \(token)
        [fail] client_secret: \(secret)
        [fail] jamf-cli failed (3)
        """
        let built = input(rawLog: raw)

        XCTAssertFalse(built.redactedLogExcerpt.contains(token))
        XCTAssertFalse(built.redactedLogExcerpt.contains(secret))
        XCTAssertFalse(built.redactedLogExcerpt.contains(host))
        XCTAssertTrue(built.redactedLogExcerpt.contains("REDACTED_BEARER"))
        XCTAssertTrue(built.redactedLogExcerpt.contains("REDACTED_CLIENT_SECRET"))
        // The non-sensitive failure line survives redaction.
        XCTAssertTrue(built.redactedLogExcerpt.contains("jamf-cli failed (3)"))

        // The prompt is built from the stored excerpt only, so it inherits
        // the same guarantee.
        let prompt = built.promptContext()
        XCTAssertFalse(prompt.contains(token))
        XCTAssertFalse(prompt.contains(secret))
        XCTAssertFalse(prompt.contains(host))
    }

    func testExcerptIsTailTruncatedTo200Lines() {
        let raw = (1...250).map { "line-\($0)" }.joined(separator: "\n")
        let built = input(rawLog: raw)
        let lines = built.redactedLogExcerpt.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, RunFailureInput.maxExcerptLines)
        XCTAssertEqual(lines.first, "line-51")
        XCTAssertEqual(lines.last, "line-250")
    }

    /// The excerpt and the label go through the redactor a copied log gets: the workspace's name
    /// and the logins of a config.yaml the full decode rejects are hidden; a demo run seeds none.
    func testExcerptAndLabelHideTheWorkspaceNameAndItsLogins() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-explain-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("Fabrikam", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = folder.appendingPathComponent("config.yaml")
        try "profiles:\n  platform: Zenithapi\nnotify: \"not a mapping\"\n"
            .write(to: config, atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let log = "[info] collecting Zenithapi for Fabrikam\n[error] Zenithapi: exit 3"

        let built = RunFailureInput.build(
            label: "Fabrikam.refresh", exitCode: 3, runDate: Date(), rawLog: log,
            profile: "Fabrikam")
        for name in ["Fabrikam", "Zenithapi"] {
            XCTAssertFalse(built.redactedLogExcerpt.contains(name), built.redactedLogExcerpt)
            XCTAssertFalse(built.label.contains(name), built.label)
        }
        XCTAssertTrue(built.redactedLogExcerpt.contains("[error]"), built.redactedLogExcerpt)

        let demo = RunFailureInput.build(
            label: "Fabrikam.refresh", exitCode: 3, runDate: Date(), rawLog: log, profile: nil)
        XCTAssertEqual(demo.redactedLogExcerpt, log)
    }

    func testLabelIsCappedAndDateIsFormatterDerived() {
        let built = input(rawLog: "x", label: String(repeating: "a", count: 300))
        XCTAssertEqual(built.label.count, 120)
        // dateRange comes from a Date via the strict formatter — never free text.
        XCTAssertNotNil(
            built.dateRange.range(
                of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression
            )
        )
    }

    // MARK: - Prompt budgeting (tail-weighted)

    func testPromptBudgetKeepsNewestExcerptLines() {
        let raw = (1...100).map { "log line number \($0) with some padding text" }
            .joined(separator: "\n")
        let built = input(rawLog: raw)
        let prompt = built.promptContext(maxApproxTokens: 100)  // ~400 chars
        XCTAssertTrue(prompt.contains("log line number 100"))
        XCTAssertFalse(prompt.contains("log line number 1 "))
        // Header always survives budgeting.
        XCTAssertTrue(prompt.contains("Exit code: 3."))
        XCTAssertTrue(prompt.contains("managed-reports"))
    }

    func testBudgetTailAlwaysKeepsAtLeastOneExcerptLine() {
        let rendered = RunFailureInput.budgetTail(
            header: ["header"], excerpt: ["first", "the failure line"], maxApproxTokens: 1
        )
        XCTAssertTrue(rendered.contains("the failure line"))
    }

    // MARK: - Privacy invariant 2: on-device only

    /// There is one model to construct, so a log excerpt can only reach the
    /// on-device one. A config still naming the removed `external` or `pcc`
    /// tier gets the same explainer as a default config: not a refusal, and
    /// not an off-box path.
    @MainActor
    func testRemovedTiersGetTheOnDeviceExplainer() {
        for tier in ["external", "pcc"] {
            let explainer = makeRunFailureExplainer(
                config: AIConfig(enabled: true, tier: tier), availability: .available
            )
            XCTAssertEqual(
                explainer is StubRunFailureExplainer, !ModelAvailability.platformSupported,
                "a config naming the \(tier) tier must be served like a default config"
            )
        }
    }

    // MARK: - Stub determinism

    func testStubReturnsNeutralPlaceholder() async throws {
        let result = try await StubRunFailureExplainer().explain(input(rawLog: "x"))
        XCTAssertFalse(result.summary.isEmpty)
        XCTAssertTrue(result.likelyCause.isEmpty)
        XCTAssertTrue(result.firstStep.isEmpty)
    }

    func testStubSurfacesAvailabilityMessage() async throws {
        let result = try await StubRunFailureExplainer(availability: .disabledByConfig)
            .explain(input(rawLog: "x"))
        XCTAssertEqual(result.summary, ModelAvailability.disabledByConfig.message)
    }

    // MARK: - Factory routing

    @MainActor
    func testFactoryReturnsStubWhenDisabled() {
        let explainer = makeRunFailureExplainer(
            config: AIConfig(enabled: false), availability: .available
        )
        XCTAssertTrue(explainer is StubRunFailureExplainer)
    }

    @MainActor
    func testFactoryReturnsStubWhenUnavailable() {
        let explainer = makeRunFailureExplainer(
            config: AIConfig(enabled: true), availability: .requiresMacOS27
        )
        XCTAssertTrue(explainer is StubRunFailureExplainer)
    }

    /// Same gate as the views: Swift 6.4 on macOS 27 constructs the on-device
    /// explainer; anything else resolves to the stub. See the matching test in
    /// FleetInsightGeneratorTests for why this is not asserted by toolchain.
    @MainActor
    func testFactoryFollowsThePlatformGate() {
        let explainer = makeRunFailureExplainer(
            config: AIConfig(enabled: true), availability: .available
        )
        if ModelAvailability.platformSupported {
            XCTAssertFalse(explainer is StubRunFailureExplainer,
                           "macOS 27 with Swift 6.4 must construct the on-device explainer")
        } else {
            XCTAssertTrue(explainer is StubRunFailureExplainer,
                          "a pre-27 host or pre-6.4 toolchain elides the FoundationModels branch")
        }
    }
}
