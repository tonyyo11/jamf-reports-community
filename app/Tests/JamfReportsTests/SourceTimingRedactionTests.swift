import XCTest
@testable import JamfReports

/// What reaches the saved record from a `-v` URL. The parser keeps only a templated path and the
/// integer page values; `redactedForSharing` is a second layer over each path. The jamf-cli
/// output here is written by hand to hold the values that must never be stored.
@MainActor
final class SourceTimingRedactionTests: XCTestCase {

    private nonisolated static let tenant = "a1b2c3d4-0000-4000-8000-1234567890ab"
    private nonisolated static let udid = "ABCD1234-0000-4000-8000-ABCDEF123456"

    /// Runs one `computers` command that prints `lines` and returns the saved file's text and
    /// the stored paths.
    private func runComputers(
        _ lines: [String], dependencies: ((URL) -> SourceTimingService.Dependencies)? = nil
    ) async throws -> (text: String, paths: [String?]) {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": timingCapture(lines)]),
            dependencies: dependencies?(folder) ?? timingDependencies(
                directory: folder, scopeIDs: { _ in [Self.tenant] },
                serverHosts: { _ in ["tenant-host.example.com"] }))
        guard case .file(let url) = result.saved else {
            XCTFail("the run did not save its result: \(result.saved)")
            throw CocoaError(.fileWriteUnknown)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        return (text, result.record.commands[0].calls.map(\.path))
    }

    func testAHostATenantAUDIDANumberAndAFilterNeverReachTheRecord() async throws {
        let url = "/api/v1/\(Self.tenant)/computers-inventory/\(Self.udid)/42"
        let lines = [
            "--> GET https://tenant-host.example.com\(url)?page=2&page-size=100"
                + "&filter=serialNumber==C02XYZ123&sort=general.name",
            "<-- HTTP/2.0 200 OK (31ms)",
        ]
        let (text, paths) = try await runComputers(lines)
        XCTAssertEqual(paths, ["/api/v1/{id}/computers-inventory/{id}/{id}"])
        // "/42", not "42": the saved text also holds the run's clock time and measured seconds,
        // which contain "42" in about one run in fifty.
        for secret in ["tenant-host", Self.tenant, "a1b2c3d4", Self.udid, "ABCD1234", "C02XYZ123",
                       "serialNumber", "filter", "general.name", "https", "/42"] {
            XCTAssertFalse(text.contains(secret), "\(secret) reached the record")
        }
        let record = try SourceTiming.decoder().decode(SourceTiming.self, from: Data(text.utf8))
        XCTAssertEqual(record.commands[0].calls[0].page, 2)
        XCTAssertEqual(record.commands[0].calls[0].pageSize, 100)
    }

    /// A workspace linked to another's folder shows that folder's results, so the other
    /// workspace's scope IDs are hidden in a stored path too.
    func testAScopeIDOfALinkedWorkspaceNeverReachesTheRecord() async throws {
        let root = try timingTempFolder()
        let real = root.appendingPathComponent("lab", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("peer"), withDestinationURL: real)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let (text, paths) = try await runComputers(
            ["--> GET https://host.example.com/api/v1/peerorgword/computers",
             "<-- HTTP/2.0 200 OK (3ms)"],
            dependencies: { folder in
                timingDependencies(
                    directory: folder, scopeIDs: { $0 == "peer" ? ["peerorgword"] : [] })
            })

        XCTAssertFalse(text.contains("peerorgword"), "\(paths)")
        let stored = try XCTUnwrap(paths.first ?? nil)
        XCTAssertTrue(
            stored.hasPrefix("/api/v1/") && stored.hasSuffix("/computers"), stored)
    }

    func testDefaultDenyKeepsOnlyPlainWordsVersionsAndTheClassicRoot() async throws {
        let paths = [
            "/JSSResource/computers/name/lab-mac",
            "/JSSResource/computers/serialnumber/C02XYZ",
            "/JSSResource/users/email/a%40b.example",
            "/JSSResource/computers/udid/\(Self.udid)",
            "/JSSResource/computers/macaddress/aa-bb-cc",
            "/JSSResource/users/username/jdoe",
            "/JSSResource/computers/ID/lab-mac",
            "/api/v1/Lab-Mac",
            "/api/v2/computers-inventory",
            "/api/v1/lab_mac.local",
        ]
        let (text, stored) = try await runComputers(paths.flatMap { timingCall($0) })
        XCTAssertEqual(stored, [
            "/JSSResource/computers/name/{id}",
            "/JSSResource/computers/serialnumber/{id}",
            "/JSSResource/users/email/{id}",
            "/JSSResource/computers/udid/{id}",
            "/JSSResource/computers/macaddress/{id}",
            "/JSSResource/users/username/{id}",
            "/JSSResource/computers/{id}/{id}",
            "/api/v1/{id}",
            "/api/v2/computers-inventory",
            "/api/v1/{id}",
        ])
        for secret in ["lab-mac", "C02XYZ", "a%40b", "jdoe", "Lab-Mac", "aa-bb-cc", "lab_mac"] {
            XCTAssertFalse(text.contains(secret), "\(secret) reached the record")
        }
    }

    func testAQueryValueIsDroppedUnlessItIsAnIntegerPageValue() async throws {
        let lines = [
            "--> GET https://h.example/api/v1/scripts?page=abc&page-size=2000000000000&sort=id",
            "<-- HTTP/2.0 200 OK (5ms)",
            "--> GET https://h.example/api/v1/scripts?pageSize=50&token=hunter2#fragment",
            "<-- HTTP/2.0 200 OK (5ms)",
        ]
        let (text, _) = try await runComputers(lines)
        let record = try SourceTiming.decoder().decode(SourceTiming.self, from: Data(text.utf8))
        let calls = record.commands[0].calls
        XCTAssertEqual(calls.map(\.page), [nil, nil])
        XCTAssertEqual(calls.map(\.pageSize), [nil, 50])
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertFalse(text.contains("fragment"))
    }

    /// A segment that is a plain word passes the templating; the redactor is what hides a name
    /// the logins seeded.
    func testASeededNameInAPlainWordSegmentIsHiddenBySecondLayer() async throws {
        let lines = timingCall("/api/v1/acme-keyed-tenant/scripts")
        let (text, paths) = try await runComputers(lines) { folder in
            timingDependencies(
                directory: folder, scopeIDs: { $0 == "lab" ? ["acme-keyed-tenant"] : [] })
        }
        XCTAssertFalse(text.contains("acme-keyed-tenant"))
        XCTAssertEqual(paths.count, 1)
    }

    /// With the server's own path unreadable (no base path), a word in front of the API that
    /// reads like a Protect or Security Cloud root, or a version, is the server's and is dropped.
    func testAServerPathThatReadsLikeACloudRootOrAVersionIsDroppedOnAProRow() async throws {
        let lines = timingCall("/app/acme-keyed-tenant/api/v1/computers-inventory")
            + timingCall("/risk/acme-keyed-tenant/api/v1/scripts")
            + timingCall("/graphql/acme-keyed-tenant/JSSResource/policies")
            + timingCall("/v2/acme-keyed-tenant/api/v1/buildings")
        let (text, paths) = try await runComputers(lines) { folder in
            timingDependencies(directory: folder, basePaths: { _ in [] })
        }
        XCTAssertEqual(
            paths,
            ["/api/v1/computers-inventory", "/api/v1/scripts", "/JSSResource/policies",
             "/api/v1/buildings"])
        XCTAssertFalse(text.contains("acme-keyed-tenant"))
    }

    /// A root word inside the server's own path is not the API's root: the last one is.
    func testARootWordInTheServersOwnPathIsDroppedWithTheRest() async throws {
        let lines = timingCall("/api/acme-keyed-tenant/api/v1/computers-inventory")
            + timingCall("/uapi/acme-keyed-tenant/JSSResource/policies")
            + timingCall("/v1/acme-keyed-tenant/v2/login")
            + timingCall("/api/acme-keyed-tenant/group/api/v1/computers-inventory")
        let (text, paths) = try await runComputers(lines) { folder in
            timingDependencies(directory: folder, basePaths: { _ in [] })
        }
        // A Jamf Pro call always has a root, so one with none is the server's own path; a
        // selector word in the server's path does not hide the root.
        XCTAssertEqual(
            paths, ["/api/v1/computers-inventory", "/JSSResource/policies", "/{id}",
                    "/api/v1/computers-inventory"])
        XCTAssertFalse(text.contains("acme-keyed-tenant"))
    }

    /// The depth cap used to run before the cut: with 16 words of the server's own path in front
    /// of the API, the root was lost and the words after the first root word stayed.
    func testALongServerPathIsCutBeforeTheDepthCap() async throws {
        let server = (["api"] + Array(repeating: "acme-keyed-tenant", count: 15))
            .joined(separator: "/")
        let (text, paths) = try await runComputers(
            timingCall("/\(server)/api/v1/computers-inventory")
                + timingCall("/\(server)/JSSResource/policies/category/finance")
        ) { folder in timingDependencies(directory: folder, basePaths: { _ in [] }) }
        XCTAssertEqual(paths, ["/api/v1/computers-inventory", "/JSSResource/policies/category/{id}"])
        XCTAssertFalse(text.contains("acme-keyed-tenant"))
    }

    /// Security Cloud has a call with no root (`/v1/login`) and a root of its own (`risk`); a
    /// word in front that reads like another product's root is the server's, not a start.
    func testASecurityCloudCallWithNoRootStartsAtItsVersionWhateverLeadsIt() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let kind = ReportEngine.securityRiskKind
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: [kind],
            executor: StubTimingExecutor(captures: [kind: timingCapture(
                timingCall("/api/acme-keyed-tenant/v1/login")
                    + timingCall("/app/acme-keyed-tenant/v1/login")
                    + timingCall("/v1/acme-keyed-tenant/risk/v2/devices")
                    + timingCall("/risk/acme-keyed-tenant/v1/login"))]),
            dependencies: timingDependencies(
                plan: timingPlan(securityCloud: "lab-security"), securityCloud: "lab-security",
                directory: folder))
        XCTAssertEqual(
            result.record.commands[0].calls.map(\.path),
            ["/v1/login", "/v1/login", "/risk/v2/devices", "/v1/login"])
    }

    /// One run serves every row, and the same raw path reads differently by product: the parser
    /// cuts it by the product of the row that printed it.
    func testOneRawPathIsCutByTheProductOfTheRowThatPrintedIt() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let raw = timingCall("/app/v1/alerts")
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers", "protect-overview"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(raw), "protect-overview": timingCapture(raw),
            ]),
            dependencies: timingDependencies(
                plan: timingPlan(protect: "lab-protect"), protect: "lab-protect",
                directory: folder))
        XCTAssertEqual(
            result.record.commands.map { $0.calls.map(\.path) },
            [["/{id}"], ["/app/v1/alerts"]])
    }

    /// The Protect and Security Cloud roots stay a start on their own rows, with or without
    /// words in front of them.
    func testAProtectAndASecurityCloudRowStartAtTheirOwnRoots() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let plan = timingPlan(protect: "lab-protect", securityCloud: "lab-security")
        let executor = StubTimingExecutor(captures: [
            "protect-overview": timingCapture(
                timingCall("/graphql") + timingCall("/acme-keyed-tenant/app/v1/alerts")),
            ReportEngine.securityRiskKind: timingCapture(
                timingCall("/risk/v2/devices") + timingCall("/v1/login")
                    + timingCall("/acme-keyed-tenant/risk/v2/groups")),
        ])
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["protect-overview", ReportEngine.securityRiskKind],
            executor: executor,
            dependencies: timingDependencies(
                plan: plan, protect: "lab-protect", securityCloud: "lab-security",
                directory: folder))
        XCTAssertEqual(
            result.record.commands.map { $0.calls.map(\.path) },
            [["/graphql", "/app/v1/alerts"],
             ["/risk/v2/devices", "/v1/login", "/risk/v2/groups"]])
    }

    func testAProtectAndASecurityCloudLoginsSeedsApplyWhenOnlyThoseRowsRan() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let plan = timingPlan(protect: "lab-protect", securityCloud: "lab-security")
        let executor = StubTimingExecutor(captures: [
            "protect-overview": timingCapture(timingCall("/app/v1/protect-keyed-tenant/alerts")),
            ReportEngine.securityRiskKind: timingCapture(
                timingCall("/risk/v2/security-keyed-tenant/devices")),
        ])
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["protect-overview", ReportEngine.securityRiskKind],
            executor: executor,
            dependencies: timingDependencies(
                plan: plan, protect: "lab-protect", securityCloud: "lab-security",
                directory: folder,
                scopeIDs: {
                    switch $0 {
                    case "lab-protect": ["protect-keyed-tenant"]
                    case "lab-security": ["security-keyed-tenant"]
                    default: []
                    }
                }))
        guard case .file(let url) = result.saved else { return XCTFail("not saved") }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("protect-keyed-tenant"))
        XCTAssertFalse(text.contains("security-keyed-tenant"))
        XCTAssertEqual(result.record.commands.map(\.outcome), [.finished, .finished])
    }

    func testTheRecordHoldsNoStderrTextAndNoStdout() async throws {
        let lines = [
            "Error: 401 Unauthorized for https://tenant-host.example.com/api/v1/x",
            "[warn] Authorization: Bearer abc.def.ghi",
        ] + timingCall("/api/v1/scripts")
        let (text, _) = try await runComputers(lines)
        XCTAssertFalse(text.contains("Bearer"))
        XCTAssertFalse(text.contains("Unauthorized"))
        XCTAssertFalse(text.contains("tenant-host"))
        let record = try SourceTiming.decoder().decode(SourceTiming.self, from: Data(text.utf8))
        XCTAssertEqual(record.commands[0].droppedLines, 2)
    }
}
