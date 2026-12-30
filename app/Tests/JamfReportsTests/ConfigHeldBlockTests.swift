import XCTest
@testable import JamfReports

/// A block of config.yaml that holds a value the app could not read is not written by a save, and a
/// confirmed Replace writes that block, and only that block, as the Config screen shows it.
final class ConfigHeldBlockTests: XCTestCase {
    static let profile = "held"
    static let after = "html:\n  track_history: false\n"

    func workspace(_ text: String) throws -> (root: URL, url: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-held-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = try ConfigService.configURL(for: Self.profile, workspaceRoot: root)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return (root, url)
    }

    func save(
        _ root: URL, replacing block: String? = nil, _ edit: (inout ConfigState) -> Void = { _ in }
    ) throws -> SavedConfig {
        let loaded = try ConfigService.load(profile: Self.profile, workspaceRoot: root)
        var state = loaded.state
        edit(&state)
        return try ConfigService.save(
            profile: Self.profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root, ifUnchangedSince: loaded.stamp, replacing: block)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func copies(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: url.deletingLastPathComponent().path)
            .filter { ConfigService.isBackupName($0) }
    }

    // MARK: What holds a block

    static let attribute = "custom_eas:\n  - name: Battery\n    column: Cycles\n"

    /// Each block as typed, and the keys that hold it.
    private static let unread: [(typed: String, keys: [String])] = [
        ("thresholds:\n  stale_device_days: [30]\n", ["thresholds.stale_device_days"]),
        ("thresholds:\n  stale_device_days: [30,\n    40]\n", ["thresholds.stale_device_days"]),
        ("thresholds:\n  stale_device_days: [30,\n40]\n", ["thresholds.stale_device_days"]),
        ("branding:\n  org_name: \"Example\nTeam\"\n", ["branding.org_name"]),
        ("thresholds:\n  cert_warning_days: {a: 1}\n", ["thresholds.cert_warning_days"]),
        ("thresholds:\n  stale_basis: [check_in,\n    inventory]\n", ["thresholds.stale_basis"]),
        ("thresholds:\n  stale_basis: {a: b}\n", ["thresholds.stale_basis"]),
        ("thresholds:\n  contact_gap_days: [21]\n  cert_warning_days: [9]\n",
         ["thresholds.cert_warning_days", "thresholds.contact_gap_days"]),
        ("compliance:\n  enabled: maybe\n", ["compliance.enabled"]),
        ("compliance:\n  baseline_label: [a, b]\n", ["compliance.baseline_label"]),
        ("compliance:\n  failures_count_column: {a: b}\n", ["compliance.failures_count_column"]),
        ("platform:\n  compliance_benchmarks: CIS\n", ["platform.compliance_benchmarks"]),
        ("platform:\n  compliance_benchmarks: [A, {name: x}, B]\n",
         ["platform.compliance_benchmarks[1]"]),
        ("platform:\n  compliance_benchmarks:\n\t- CIS\n", ["platform.compliance_benchmarks"]),
        ("output:\n  file_prefix: [x]\n", ["output.file_prefix"]),
        ("output:\n\tfile_prefix: x\n", ["output.file_prefix"]),
        ("output:\n  archive_enabled: sometimes\n", ["output.archive_enabled"]),
        ("output:\n  keep_latest_runs: [5]\n", ["output.keep_latest_runs"]),
        ("output: {output_dir: X,\n  keep_latest_runs: 5}\n", ["output"]),
        ("jamf_cli:\n  use_cached_data: maybe\n", ["jamf_cli.use_cached_data"]),
        ("branding:\n  org_name: |\n    Example\n    Team\n", ["branding.org_name"]),
        ("branding:\n  org_name: >-\n    Example\n", ["branding.org_name"]),
        ("branding:\n  org_name: \"Example\n    Team\"\n", ["branding.org_name"]),
        ("devices:\n  exclude_unmanaged: maybe\n", ["devices.exclude_unmanaged"]),
        ("devices: []\n", ["devices"]),
        ("security_agents: Agent One\n", ["security_agents"]),
        ("security_agents:\n  - Agent One\n", ["security_agents[0]"]),
        ("security_agents:\n  - name: One\n    column: [x]\n    connected_value: Up\n",
         ["security_agents[0].column"]),
        (attribute + "    type: percentage\n    warning_threshold: 80%\n",
         ["custom_eas[0].warning_threshold"]),
        (attribute + "    type: percentage\n    critical_threshold: [90]\n",
         ["custom_eas[0].critical_threshold"]),
        (attribute + "    type: Version\n    current_versions: [a, b]\n", ["custom_eas[0].type"]),
        (attribute + "    type: [version]\n    current_versions: [a, b]\n", ["custom_eas[0].type"]),
        (attribute + "    current_versions: [a, b]\n", ["custom_eas[0].type"]),
        (attribute + "    type: version\n    current_versions: [a,\n      b]\n",
         ["custom_eas[0].current_versions"]),
        ("custom_eas:\n- name: Good\n  column: G\n  type: version\n  current_versions:\n"
            + "  - a\n- name: Bad\n  column: B\n  type: date\n  warning_days: soon\n",
         ["custom_eas[1].warning_days"]),
        // One space too many: the reader leaves the list there and reads no entry after it.
        (attribute + "    type: text\n   - name: Two\n     type: text\n   - name: Three\n",
         ["custom_eas[1]", "custom_eas[2]"]),
        // The screen does not edit `site_code`, but a Replace loses the line under it.
        ("output:\n  site_code: |\n    A\n  file_prefix: [x]\n",
         ["output.file_prefix", "output.site_code"]),
    ]

    func testABlockWithAnUnreadValueKeepsEveryLine() throws {
        for (typed, keys) in Self.unread {
            let (root, url) = try workspace(typed + Self.after)
            let brands = typed.hasPrefix("branding")
            let saved = try save(root) {
                if brands { $0.staleDeviceDays = "61" } else { $0.orgName = "Edited" }
            }

            let text = try read(url)
            XCTAssertTrue(text.contains(typed + Self.after), "\(typed)became\n\(text)")
            XCTAssertTrue(
                text.contains(brands ? "stale_device_days: 61" : "org_name: Edited"), text)
            XCTAssertEqual(saved.report.held.map(\.keys), [keys], typed)
            XCTAssertNil(saved.report.backupName, "nothing was dropped: \(typed)")
        }
    }

    /// Every field belongs to one block, so an edit to a held one is never taken for saved.
    func testTheBlocksTakeEveryFieldOfTheScreen() throws {
        let defaults = ConfigState.defaultState
        var edited = defaults
        edited.securityAgents = [.init(name: "A", column: "B", connectedValue: "C")]
        edited.customEAs = [ConfigEAAdopter.customEA(
            from: ProposedEA(name: "A", column: "B", type: "text", sampleValue: ""))]
        for path: WritableKeyPath<ConfigState, String> in [
            \.staleDeviceDays, \.checkinOverdueDays, \.warningDiskPercent, \.criticalDiskPercent,
            \.certWarningDays, \.profileErrorWarning, \.contactGapDays,
            \.deploymentFailureWarningPercent, \.deploymentFailureCriticalPercent,
            \.baselineLabel, \.failuresCountColumn, \.failuresListColumn, \.outputDir,
            \.archiveDir, \.keepLatestRuns, \.filePrefix, \.orgName, \.logoPath, \.accentColor,
        ] { edited[keyPath: path] = "edited" }
        for path: WritableKeyPath<ConfigState, Bool> in [
            \.complianceEnabled, \.timestampOutputs, \.archiveEnabled, \.latestCopy,
            \.jamfCLIUseCachedData, \.jamfCLIRequireManifest, \.excludeUnmanaged,
        ] { edited[keyPath: path].toggle() }
        edited.staleBasis = StaleBasis.allCases.filter { !defaults.staleBasis.contains($0) }
        edited.complianceBenchmarks = ["CIS"]
        // Row ids are equal by design; every other field was changed above.
        for (field, old) in zip(Mirror(reflecting: edited).children,
                                Mirror(reflecting: defaults).children)
        where field.label != "benchmarkRowIDs" {
            XCTAssertNotEqual("\(field.value)", "\(old.value)", field.label ?? "")
        }

        var taken = defaults
        taken.take(ConfigService.screenBlocks, from: edited)
        XCTAssertEqual(taken, edited)
    }

    /// The screen shows a default for a value it could not read, not the piece the reader took.
    func testAnUnreadValueLoadsAsItsDefault() throws {
        let (root, _) = try workspace(
            "thresholds:\n  stale_device_days: [31,\n    40]\nbranding:\n  org_name: |\n    A\n"
                + Self.attribute + "    type: Version\n")
        let state = try ConfigService.load(profile: Self.profile, workspaceRoot: root).state
        XCTAssertEqual(state.staleDeviceDays, ConfigState.defaultState.staleDeviceDays)
        XCTAssertEqual(state.orgName, "")
        XCTAssertEqual(state.customEAs.map(\.type), ["text"])
    }

    func testAHeldBlockReportsNoCommentOrRetiredKeyAsDropped() throws {
        let typed = "jamf_cli:\n  enabled: true\n  # mine\n  use_cached_data: maybe  # why\n"
        let (root, url) = try workspace(typed)
        let saved = try save(root)
        XCTAssertTrue(try read(url).contains(typed))
        XCTAssertEqual(saved.report.removedRetiredKeys, [])
        XCTAssertFalse(saved.report.droppedComments)
        XCTAssertNil(saved.report.backupName)
    }

    /// Text in a number field stays as typed, a key the type does not use goes, one word is a
    /// stale basis, a null is no value: none of them holds a block.
    func testWhatDoesNotHoldABlock() throws {
        for typed in [
            "thresholds:\n  stale_device_days: 80%\n  stale_basis: inventory\n",
            "branding:\n  org_name: ~\n  logo_path:\n", "security_agents:\ncustom_eas: []\n",
            "output:\n  latest_copy: \"true\"\n",
            Self.attribute + "    type: text\n    warning_threshold: 80%\n",
            Self.attribute + "    type: date\n    warning_days: \"30\"\n",
            "devices:\n  exclude_unmanaged: true\nsome words\n",
            "security_agents: []\n  - name: A\n    column: B\n    connected_value: Up\n",
        ] {
            let (root, _) = try workspace(typed)
            XCTAssertEqual(try save(root).report.held, [], typed)
        }
    }

    func testTheExampleHoldsNothing() throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("config.example.yaml")
        let (root, _) = try workspace(String(contentsOf: example, encoding: .utf8))
        XCTAssertEqual(try save(root).report.held, [])
        XCTAssertEqual(try save(root).report.held, [], "nor does what the save wrote")
    }

    // MARK: Replace

    /// The settings of `block` in `text`, each as `key=value`, or nil when it is not a mapping.
    private func settings(_ block: String, in text: String) throws -> [String]? {
        try YAMLCodec.decode(text).root.mapping?.value(for: block)?.mapping?.entries
            .map { "\($0.key)=\($0.value.stringValue ?? "\($0.value)")" }.sorted()
    }

    func testReplacingABlockOfTheWrongShapeWritesTheDefaults() throws {
        let state = ConfigState.defaultState
        let expected: [String: [String]?] = [
            "security_agents": nil, "custom_eas": nil, "devices": nil,
            "thresholds": [
                "cert_warning_days=\(state.certWarningDays)",
                "checkin_overdue_days=\(state.checkinOverdueDays)",
                "critical_disk_percent=\(state.criticalDiskPercent)",
                "deployment_failure_critical_percent=\(state.deploymentFailureCriticalPercent)",
                "deployment_failure_warning_percent=\(state.deploymentFailureWarningPercent)",
                "profile_error_warning=\(state.profileErrorWarning)",
                "stale_device_days=\(state.staleDeviceDays)",
                "warning_disk_percent=\(state.warningDiskPercent)",
            ],
            "compliance": ["enabled=false", "failures_count_column=", "failures_list_column="],
            "platform": ["compliance_benchmarks=\(YAMLCodec.YAMLValue.sequence([]))"],
            "output": ["archive_enabled=true", "keep_latest_runs=\(state.keepLatestRuns)",
                       "timestamp_outputs=true"],
            "jamf_cli": ["require_manifest=\(state.jamfCLIRequireManifest)",
                         "use_cached_data=\(state.jamfCLIUseCachedData)"],
            "branding": ["accent_color=\(state.accentColor)", "logo_path=", "org_name="],
        ]
        for (block, wanted) in expected {
            let typed = "\(block): {first: 1,\n  second: 2}\n"
            let (root, url) = try workspace("# top\n" + typed + Self.after)
            let saved = try save(root, replacing: block)

            let text = try read(url)
            XCTAssertEqual(try settings(block, in: text), wanted, text)
            XCTAssertFalse(text.contains("second"), text)
            XCTAssertTrue(text.hasPrefix("# top\n") && text.contains(Self.after), text)
            XCTAssertNoThrow(try ConfigLoader.loadFromString(text), text)
            XCTAssertEqual(saved.report.held, [], block)
            XCTAssertEqual(saved.report.replacedBlock, block)
            let copy = try XCTUnwrap(saved.report.backupName, block)
            XCTAssertTrue(try read(url.deletingLastPathComponent().appendingPathComponent(copy))
                .contains(typed), block)
        }
    }

    func testReplacingDevicesWritesTheSwitchTheScreenShows() throws {
        let (root, url) = try workspace("devices: []\n")
        _ = try save(root, replacing: "devices") { $0.excludeUnmanaged = true }
        XCTAssertEqual(try read(url), "devices:\n  exclude_unmanaged: true\n")
    }

    /// Every case that holds a block is readable after a Replace, by the editor and the reports.
    func testEveryHeldBlockReadsAfterAReplace() throws {
        for (typed, _) in Self.unread {
            let block = String(typed.prefix { $0 != ":" })
            let (root, url) = try workspace(typed + Self.after)
            _ = try save(root, replacing: block)
            let text = try read(url)
            XCTAssertNoThrow(try ConfigLoader.loadFromString(text), text)
            XCTAssertEqual(try YAMLCodec.decode(text).parseNotes, [], text)
            XCTAssertEqual(try save(root).report.held, [], "\(typed)became\n\(text)")
            XCTAssertTrue(try read(url).contains(Self.after), text)
        }
    }

    /// A key the screen could not read goes to its default although the screen equals it, and is
    /// never written as the piece the reader took.
    func testAReplacedKeyHoldsItsDefault() throws {
        for (typed, block, gone) in [
            ("thresholds:\n  stale_device_days: [31,\n    40]\n", "thresholds", "31"),
            ("thresholds:\n  stale_basis: [inventory,\n    check_in]\n", "thresholds", "inventory"),
            ("thresholds:\n  contact_gap_days: [21]\n", "thresholds", "contact_gap_days"),
            ("branding:\n  org_name: |\n    Example\n", "branding", "|"),
            ("output:\n  latest_copy: maybe\n", "output", "latest_copy"),
        ] {
            let (root, url) = try workspace(typed)
            _ = try save(root, replacing: block)
            let text = try read(url)
            XCTAssertFalse(text.contains(gone), text)
        }
    }

    /// The hidden field takes its default; what the screen shows and the keys it does not own stay.
    func testReplacingKeepsWhatWasRead() throws {
        let (root, url) = try workspace(
            "thresholds:\n  stale_device_days: 45\n  cert_warning_days: [30]\n"
                + "jamf_cli:\n  profile: main\n  use_cached_data: maybe\n"
                + "platform:\n  compliance_benchmarks: [A, {name: x}, B]\n")
        _ = try save(root, replacing: "thresholds")
        _ = try save(root, replacing: "jamf_cli")
        let saved = try save(root, replacing: "platform")
        let text = try read(url)
        XCTAssertTrue(text.contains("stale_device_days: 45"), text)
        XCTAssertTrue(text.contains("cert_warning_days: 90"), text)
        XCTAssertTrue(text.contains("profile: main"), text)
        XCTAssertEqual(saved.state.complianceBenchmarks, ["A", "B"])
    }

    /// Only the named block is written: the other held block, a comment elsewhere, a retired key
    /// elsewhere and an edit to another block are as they were.
    func testReplacingOneBlockLeavesEveryOtherLine() throws {
        let others = "custom_eas:\n  - Battery\ncompliance:\n  # ours\n  enabled: false\n"
            + "jamf_cli:\n  enabled: true\n  profile: main\ndevices:\n  exclude_unmanaged: true\n"
        let (root, url) = try workspace("thresholds:\n  stale_device_days: [30]\n" + others)
        let saved = try save(root, replacing: "thresholds") {
            $0.staleDeviceDays = "45"
            $0.orgName = "Not saved"
            $0.excludeUnmanaged = false
        }
        let text = try read(url)
        XCTAssertTrue(text.contains("stale_device_days: 45"), text)
        XCTAssertTrue(text.hasSuffix(others), text)
        XCTAssertEqual(saved.report.held.map(\.block), ["custom_eas"])
        XCTAssertEqual(saved.report.removedRetiredKeys, [])
        XCTAssertFalse(saved.report.droppedComments)
    }

    func testAReplaceInAFolderThatTakesNoCopyWritesNothing() throws {
        let typed = "thresholds:\n  stale_device_days: [30]\n"
        let (root, url) = try workspace(typed)
        let folder = url.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        }
        XCTAssertThrowsError(try save(root, replacing: "thresholds"))
        XCTAssertEqual(try read(url), typed)
    }

    /// The copy a Replace makes is one of the five kept, so the fifth later copy removes it.
    func testLaterCopiesPruneTheReplaceCopy() throws {
        let (root, url) = try workspace("thresholds:\n  stale_device_days: [30]\n")
        let copy = try XCTUnwrap(try save(root, replacing: "thresholds").report.backupName)
        for number in 1...5 {
            XCTAssertTrue(try copies(url).contains(copy), "\(number)")
            try (read(url) + "  # note \(number)\n")
                .write(to: url, atomically: true, encoding: .utf8)
            XCTAssertNotNil(try save(root).report.backupName)
        }
        XCTAssertEqual(try copies(url).count, 5)
        XCTAssertFalse(try copies(url).contains(copy))
    }
}
