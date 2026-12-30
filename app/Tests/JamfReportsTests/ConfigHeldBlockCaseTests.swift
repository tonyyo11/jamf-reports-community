import XCTest
@testable import JamfReports

/// One rule for a line or value of config.yaml the app did not read, whoever writes the file: its
/// block is left as typed, only a key whose own value was not read shows its default, and a Replace
/// names every line that goes. Each case runs with Mac and with Windows line ends.
struct HeldBlockCase {
    let id: String
    let typed: String
    /// The block a confirmed Replace writes; nil for a plain save.
    var replace: String?
    /// The keys and lines named, by held block. A block that is not listed must not be held.
    var held: [String: [String]] = [:]
    var shows: [String: String] = [:]
    /// Text the file must still hold as typed; all of it when nil and nothing is replaced.
    var kept: [String]?
    /// Lines the file must hold afterwards, and text it must not.
    var writes: [String] = []
    var gone: [String] = []
}

extension ConfigHeldBlockTests {
    static let html = "html:\n  a: 1\n"
    private static let address = "https://t.example.com/x"

    static let missingColons: [HeldBlockCase] = [
        .init(id: "A1", typed: "thresholds:\n  stale_device_days 45\n  cert_warning_days: 9\n",
              held: ["thresholds": ["thresholds.stale_device_days"]],
              shows: ["stale": "30", "cert": "9"]),
        .init(id: "A2", typed: "thresholds:\n  stale_device_days 45\n",
              held: ["thresholds": ["thresholds.stale_device_days"]]),
        .init(id: "A3", typed: "thresholds:\n  cert_warning_days: 9\n  stale_device_days 45\n",
              held: ["thresholds": ["thresholds.stale_device_days"]], shows: ["cert": "9"]),
        .init(id: "A4", typed: "jamf_cli:\n  profile: main\n  use_cached_data false\n",
              held: ["jamf_cli": ["jamf_cli.use_cached_data"]]),
        .init(id: "A5", typed: "output:\n  output_dir Reports2\n  keep_latest_runs: 3\n",
              held: ["output": ["output.output_dir"]], shows: ["runs": "3"]),
        .init(id: "A6",
              typed: "platform:\n  compliance_benchmarks\n    - CIS\n    - NIST\n",
              held: ["platform": ["platform.compliance_benchmarks"]]),
        .init(id: "A7", typed: "devices:\n  exclude_unmanaged true\n",
              held: ["devices": ["devices.exclude_unmanaged"]]),
        .init(id: "A8", typed: "jamf_cli:\n  profile main\n  use_cached_data: true\n",
              held: ["jamf_cli": ["jamf_cli.profile"]], shows: ["cached": "true"]),
        .init(id: "A9", typed: "branding:\n  accent_color: \"#112233\"\n  org_name Team: One\n",
              held: ["branding": ["branding.org_name"]], shows: ["accent": "#112233"]),
        .init(id: "A10",
              typed: "output:\n  site_code: A\n  timestamp_authority \(address)\n",
              held: ["output": ["output.timestamp_authority"]]),
    ]

    static let otherKeys: [HeldBlockCase] = [
        .init(id: "B1",
              typed: "jamf_cli:\n  use_cached_data: true\n  collect_skip: [a,\n    b]\n",
              held: ["jamf_cli": ["jamf_cli.collect_skip"]], shows: ["cached": "true"]),
        .init(id: "B2",
              typed: "jamf_cli:\n  use_cached_data: true\n  data_dir: |\n    /x/y\n",
              held: ["jamf_cli": ["jamf_cli.data_dir"]]),
        .init(id: "B3",
              typed: "jamf_cli:\n  use_cached_data: true\n  collect_skip:\n\t- a\n\t- b\n",
              held: ["jamf_cli": ["jamf_cli.collect_skip"]]),
        .init(id: "B4",
              typed: "jamf_cli:\n  use_cached_data: false\n  collect_skip:\n\t- a\n"
                + "  profile: main\n",
              held: ["jamf_cli": ["jamf_cli.collect_skip", "jamf_cli.profile"]],
              shows: ["cached": "false"]),
        .init(id: "B5", typed: "output:\n  site_code: [A, B\n  output_dir: R\n",
              held: ["output": ["output.site_code"]], shows: ["folder": "R"]),
        .init(id: "B6",
              typed: "custom_eas:\n  - name: A\n    column: B\n    type: text\n"
                + "    note: [x,\n      y]\n",
              held: ["custom_eas": ["custom_eas[0].note"]]),
        .init(id: "B7",
              typed: "security_agents:\n  - name: A\n    column: B\n    connected_value: C\n"
                + "    extra: |\n      hi\n",
              held: ["security_agents": ["security_agents[0].extra"]]),
        .init(id: "B8", typed: "thresholds:\n  stale_device_days: 45\n   mine: 1\n",
              held: ["thresholds": ["thresholds.mine"]], shows: ["stale": "45"]),
    ]

    private static let charts = "charts\n  enabled: true\n  custom: x\n"
    private static let stuff = "thresholds:\n  stale_device_days: 45\nmystuff\n  a: 1\n"
    private static let stuffLines = ["thresholds": ["lines 3 to 4, from \"mystuff\""]]

    static let margin: [HeldBlockCase] = [
        .init(id: "C1",
              typed: "jamf_cli:\n  use_cached_data: true\n  profile: main\n" + charts + html,
              kept: [charts + html], writes: ["  profile: main", "  require_manifest: false"]),
        .init(id: "C2",
              typed: "output:\n  output_dir: R\n  site_code: A\n"
                + "notify\n  enabled: true\n  url: x\n" + html,
              shows: ["folder": "R"], kept: ["notify\n  enabled: true\n  url: x\n" + html]),
        .init(id: "C3",
              typed: "platform:\n  compliance_benchmarks: [A, B]\n" + charts + html,
              shows: ["benchmarks": "A,B"], kept: [charts + html]),
        .init(id: "C4", typed: "platform:\n  compliance_benchmarks: CIS\n" + charts + html,
              replace: "platform", held: ["platform": ["platform.compliance_benchmarks"]],
              kept: [charts + html], writes: ["  compliance_benchmarks: []"]),
        .init(id: "C5",
              typed: "thresholds:\n  stale_device_days: [30]\n"
                + "notify\n  url: https://h/x\n  events:\n    - a\ncharts:\n  a: 1\n",
              replace: "thresholds", held: ["thresholds": ["thresholds.stale_device_days"]],
              kept: ["notify\n  url: https://h/x\n  events:\n    - a\ncharts:\n  a: 1\n"],
              writes: ["  stale_device_days: 30"]),
        .init(id: "C6", typed: stuff + html, held: stuffLines, shows: ["stale": "45"]),
        .init(id: "C7", typed: stuff + html, replace: "thresholds", held: stuffLines,
              kept: [html], writes: ["  stale_device_days: 45"], gone: ["mystuff"]),
        .init(id: "C8", typed: "thresholds\n  stale_device_days: 45\n" + html,
              held: ["thresholds": ["thresholds"]], gone: ["thresholds:"]),
        .init(id: "C9", typed: "platform:\n  other: 1\nthresholds\n  stale_device_days: 45\n",
              held: ["thresholds": ["thresholds"]],
              kept: ["thresholds\n  stale_device_days: 45\n"], gone: ["thresholds:"]),
        .init(id: "C10", typed: "\"thresholds\":\n  stale_device_days: 45\n",
              held: ["thresholds": ["thresholds"]], gone: ["\nthresholds:"]),
        .init(id: "C11",
              typed: "platform:\n  other: 1\n---\n  compliance_benchmarks: [A]\n  more: 2\n" + html,
              kept: ["---\n  compliance_benchmarks: [A]\n  more: 2\n" + html]),
        .init(id: "C12", typed: "platform:\n  compliance_benchmarks: CIS\n---\n  more: 2\n",
              replace: "platform", held: ["platform": ["platform.compliance_benchmarks"]],
              kept: ["---\n  more: 2\n"], writes: ["  compliance_benchmarks: []"]),
        .init(id: "C13", typed: "platform:\nwords\n  compliance_benchmarks: [A, B]\n",
              held: ["platform": ["platform.compliance_benchmarks", "line 2"]]),
        .init(id: "C14", typed: "jamf_cli:\n  use_cached_data false\nplatform:\nwords\n",
              held: ["jamf_cli": ["jamf_cli.use_cached_data"], "platform": ["line 4"]]),
    ]

    static let readValues: [HeldBlockCase] = [
        .init(id: "D1", typed: "thresholds:\n  stale_device_days: 45\n  some words\n",
              held: ["thresholds": ["line 3"]], shows: ["stale": "45"]),
        .init(id: "D2", typed: "thresholds:\n  stale_device_days: 45\n  some words\n",
              replace: "thresholds", held: ["thresholds": ["line 3"]],
              writes: ["  stale_device_days: 45"], gone: ["some words"]),
        .init(id: "D3", typed: "jamf_cli:\n  use_cached_data: false\n\tcollect_skip: [a]\n",
              replace: "jamf_cli", held: ["jamf_cli": ["jamf_cli.collect_skip"]],
              writes: ["  use_cached_data: false"], gone: ["collect_skip"]),
        .init(id: "D4",
              typed: "jamf_cli:\n    - b\n\nthresholds:\n  stale_device_days: 45\n"
                + "notify\n  url: x\n",
              held: ["jamf_cli": ["jamf_cli"]], shows: ["stale": "45"],
              kept: ["jamf_cli:\n    - b\n\nthresholds:\n  stale_device_days: 45\n",
                     "notify\n  url: x\n"]),
        .init(id: "D5", typed: "thresholds:\n  stale_device_days: 45\n    words\n",
              held: ["thresholds": ["thresholds.stale_device_days"]], shows: ["stale": "30"]),
        .init(id: "D6", typed: "output:\n   file_prefix: a\n  site_code: A\n  output_dir: R\n",
              replace: "output", held: ["output": ["output.output_dir", "output.site_code"]],
              writes: ["  file_prefix: a"], gone: ["site_code", "output_dir"]),
        .init(id: "D7", typed: "thresholds:\n   critical_disk_percent: 5\n  mine: |\n",
              replace: "thresholds", held: ["thresholds": ["thresholds.mine"]],
              writes: ["  critical_disk_percent: 5"], gone: ["mine"]),
    ]

    static let named: [HeldBlockCase] = [
        .init(id: "E1", typed: "output:\n  file_prefix: [x]\n    site_code: A\n",
              replace: "output", held: ["output": ["output.file_prefix", "output.site_code"]],
              gone: ["file_prefix", "site_code"]),
        .init(id: "E2", typed: "output:\n    /y\n  site_code: A\n  file_prefix: [x]\n",
              replace: "output",
              held: ["output": ["output.file_prefix", "output.site_code", "line 2"]],
              gone: ["/y", "site_code", "file_prefix"]),
        .init(id: "E3", typed: "jamf_cli:\n\trequire_manifest: true\n  data_dir: |\n",
              replace: "jamf_cli",
              held: ["jamf_cli": ["jamf_cli.require_manifest", "jamf_cli.data_dir"]],
              gone: ["data_dir"]),
        .init(id: "E4", typed: "platform:\nwords\n  compliance_benchmarks: [A, B]\n",
              replace: "platform",
              held: ["platform": ["platform.compliance_benchmarks", "line 2"]], gone: ["words"]),
        .init(id: "E5",
              typed: "jamf_cli:\n  use_cached_data: true\n  collect_skip: null\n"
                + "  require_manifest: false\n\t- a\n\t- b\n",
              replace: "jamf_cli", held: ["jamf_cli": ["lines 5 to 6"]],
              writes: ["  require_manifest: false"], gone: ["- a"]),
    ]

    static let asBefore: [HeldBlockCase] = [
        .init(id: "F1", typed: "platform:\n  compliance_benchmarks:\n\t- M\n" + html,
              replace: "platform", held: ["platform": ["platform.compliance_benchmarks"]],
              kept: [html], writes: ["  compliance_benchmarks: []"], gone: ["- M"]),
        .init(id: "F2", typed: "devices:\n  exclude_unmanaged: true\nsome words\n" + html,
              shows: ["unmanaged": "true"]),
        .init(id: "F3",
              typed: "security_agents: []\n  - name: A\n    column: B\n    connected_value: Up\n",
              shows: ["agents": "A"],
              kept: ["  - name: A\n    column: B\n    connected_value: Up\n"]),
        .init(id: "F4", typed: "thresholds:\n  stale_device_days: 45\n  stale_device_days: 60\n",
              shows: ["stale": "60"]),
        .init(id: "F5", typed: "thresholds:\n  stale_device_days: 80%\n",
              shows: ["stale": "80%"], kept: [], writes: ["  stale_device_days: \"80%\""]),
    ]

    static let added: [HeldBlockCase] = [
        .init(id: "N1",
              typed: "output:\n  timestamp_authority:\n\(address)\n  output_dir: R\n",
              held: ["output": ["output.output_dir", "line 3"]]),
        .init(id: "N2",
              typed: "thresholds:\n  stale_device_days: 45\n  some words\nmystuff:\n  a: 1\n",
              replace: "thresholds", held: ["thresholds": ["line 3"]],
              kept: ["mystuff:\n  a: 1\n"], gone: ["some words"]),
        .init(id: "N3", typed: "output:\n  file_prefix: [A, B\n" + html,
              held: ["output": ["output.file_prefix"]], shows: ["prefix": ""]),
        .init(id: "N3 with a section between",
              typed: "output:\n  file_prefix: [A, B\n" + charts + html, replace: "output",
              held: ["output": ["output.file_prefix"]], kept: [charts + html],
              gone: ["file_prefix"]),
        .init(id: "N3 with a section's word inside",
              typed: "platform:\n  compliance_benchmarks: [A,\ncharts\n]\n" + html,
              replace: "platform", held: ["platform": ["platform.compliance_benchmarks"]],
              kept: [html], gone: ["charts", "\n]\n"]),
        .init(id: "N5 with an earlier copy and nothing to write",
              typed: "devices:\n  mine: 1\ndevices:\n  words\n" + html, replace: "devices",
              held: ["devices": ["line 4"]], kept: ["devices:\n  mine: 1\ndevices: null\n" + html],
              gone: ["words"]),
        .init(id: "N4", typed: "platform:\n  other:\n  compliance_benchmarks\n    - CIS\n",
              replace: "platform",
              held: ["platform": ["platform.compliance_benchmarks", "platform.other"]],
              gone: ["CIS"]),
        .init(id: "N5",
              typed: "\"thresholds\":\n  stale_device_days: 9\n"
                + "thresholds:\n  stale_device_days: 45\n",
              shows: ["stale": "45"], kept: ["\"thresholds\":\n  stale_device_days: 9\n"],
              writes: ["  stale_device_days: 45"]),
        .init(id: "N7", typed: "output:\n  timestamp_authority:\n\(address)\n" + html,
              held: ["output": ["line 3"]]),
        .init(id: "N8", typed: "output:\n  output_dir: \"a\nhttps://b\"\n" + html,
              held: ["output": ["output.output_dir"]], shows: ["folder": "Generated Reports"]),
        .init(id: "N9", typed: "security_agents:\n- name: A\n  column: B\n  connected_value: C\n",
              shows: ["agents": "A"], kept: [],
              writes: ["  - name: A", "    column: B", "    connected_value: C"]),
        .init(id: "N10", typed: "output:\n  output_dir: R\n\(address)\n  file_prefix: P\n",
              held: ["output": ["output.file_prefix", "line 3"]], shows: ["folder": "R"]),
        .init(id: "N11", typed: "output:\n  output_dir_note: mine\n  output_dir: R\n",
              shows: ["folder": "R"]),
        .init(id: "N11 replaced", typed: "branding:\n  logo_path: L\n  org_name Team: One\n",
              replace: "branding", held: ["branding": ["branding.org_name"]],
              writes: ["  logo_path: L"], gone: ["Team"]),
        .init(id: "an address at the keys' column",
              typed: "output:\n  output_dir: R\n  \(address)\n" + html,
              held: ["output": ["line 3"]], shows: ["folder": "R"]),
        .init(id: "an address under a key",
              typed: "output:\n  site_code:\n    \(address)\n" + html,
              held: ["output": ["output.site_code"]]),
        .init(id: "an address in a list",
              typed: "output:\n  mine:\n    - \(address)\n  output_dir: R\n" + html,
              held: ["output": ["output.mine"]], shows: ["folder": "R"]),
        .init(id: "a tab after a space",
              typed: "output:\n \tfile_prefix: A\n \toutput_dir: R\n",
              held: ["output": ["output.output_dir", "output.file_prefix"]],
              shows: ["folder": "R", "prefix": "A"]),
        .init(id: "a retired section", typed: "columns:\n  a: b\nwords\n  c: d\n" + html),
    ]

    /// An entry of the wrong shape goes with a Replace, and the list's other entries stay.
    static let listEntries: [HeldBlockCase] = [
        .init(id: "a skipped source typed as a key",
              typed: "jamf_cli:\n  collect_skip:\n    - patch:\n    - computers\n",
              replace: "jamf_cli", held: ["jamf_cli": ["jamf_cli.collect_skip[0]"]],
              writes: ["    - computers"], gone: ["patch"]),
        .init(id: "two entries of one list",
              typed: "jamf_cli:\n  collect_opt_in: [a, {b: c}, d, [e]]\n", replace: "jamf_cli",
              held: ["jamf_cli": ["jamf_cli.collect_opt_in[1]", "jamf_cli.collect_opt_in[3]"]],
              writes: ["    - a", "    - d"], gone: ["b: c", "- e"]),
        .init(id: "an entry of both lists",
              typed: "jamf_cli:\n  collect_skip: [a, [b]]\n  collect_opt_in: [{c: d}, f]\n",
              replace: "jamf_cli",
              held: ["jamf_cli": ["jamf_cli.collect_skip[1]", "jamf_cli.collect_opt_in[0]"]],
              writes: ["    - a", "    - f"], gone: ["- b", "c: d"]),
        .init(id: "two entries inside an attribute",
              typed: "custom_eas:\n  - name: A\n    column: B\n    type: version\n"
                + "    current_versions: [v1, {b: c}, v2, [e]]\n",
              replace: "custom_eas",
              held: ["custom_eas": [
                "custom_eas[0].current_versions[1]", "custom_eas[0].current_versions[3]"]],
              writes: ["      - v1", "      - v2"], gone: ["b: c", "- e"]),
    ]

    private static let wide = "output:\n  output_dir: Real\n"

    /// White space the reader does not count as indentation, so the line is a section's own.
    static let wideSpaces: [HeldBlockCase] = ["\u{A0}", "\u{2003}", "\u{202F}", "\u{3000}"]
        .flatMap { space -> [HeldBlockCase] in
            let name = String(space.unicodeScalars.first!.value, radix: 16)
            return [
                .init(id: "\(name) before a key", typed: wide + "\(space)\(space)keep_latest_runs: 7\n",
                      shows: ["folder": "Real", "runs": "10"],
                      kept: ["\(space)\(space)keep_latest_runs: 7\n"]),
                .init(id: "\(name) before each key",
                      typed: "output:\n\(space)output_dir: Real\n\(space)file_prefix: P\n" + html,
                      kept: ["\(space)output_dir: Real\n\(space)file_prefix: P\n" + html]),
                .init(id: "\(name) before a section",
                      typed: "\(space)platform:\n  compliance_benchmarks:\n\t- Mine\n" + html,
                      held: ["platform": ["platform.compliance_benchmarks"]]),
            ]
        }

    static let everyCase = missingColons + otherKeys + margin + readValues + named + asBefore
        + added + listEntries + wideSpaces

    // MARK: The cases

    /// What the Config screen shows, by the short names the cases use.
    private func screen(_ state: ConfigState) -> [String: String] {
        [
            "stale": state.staleDeviceDays, "cert": state.certWarningDays,
            "cached": "\(state.jamfCLIUseCachedData)", "runs": state.keepLatestRuns,
            "folder": state.outputDir, "prefix": state.filePrefix, "accent": state.accentColor,
            "benchmarks": state.complianceBenchmarks.joined(separator: ","),
            "unmanaged": "\(state.excludeUnmanaged)",
            "agents": state.securityAgents.map(\.name).joined(separator: ","),
        ]
    }

    private func heldKeys(_ root: URL) throws -> [String: [String]] {
        let loaded = try ConfigService.load(profile: Self.profile, workspaceRoot: root)
        return Dictionary(uniqueKeysWithValues: ConfigService.heldBlocks(in: loaded.document)
            .map { ($0.block, $0.keys) })
    }

    func testEveryCaseFollowsTheRule() throws {
        for item in Self.everyCase {
            for ending in ["\n", "\r\n"] {
                let name = item.id + (ending == "\n" ? "" : " (Windows)")
                let (root, url) = try workspace(
                    item.typed.replacingOccurrences(of: "\n", with: ending))
                XCTAssertEqual(try heldKeys(root), item.held, name)
                let shown = screen(
                    try ConfigService.load(profile: Self.profile, workspaceRoot: root).state)
                for (key, value) in item.shows { XCTAssertEqual(shown[key], value, name) }

                _ = try save(root, replacing: item.replace)
                let text = try read(url).replacingOccurrences(of: "\r\n", with: "\n")
                for kept in item.kept ?? (item.replace == nil ? [item.typed] : []) {
                    XCTAssertTrue(text.contains(kept), "\(name) lost\n\(kept)in\n\(text)")
                }
                for line in item.writes {
                    XCTAssertTrue(
                        text.components(separatedBy: "\n").contains(line), "\(name): \(text)")
                }
                for gone in item.gone {
                    XCTAssertFalse(text.contains(gone), "\(name) kept \(gone) in\n\(text)")
                }
            }
        }
    }

    /// Each held block of each case, replaced in turn, reads whole afterwards, and nothing outside
    /// it changes (N6).
    func testNoCaseIsHeldAfterItsReplace() throws {
        for item in Self.everyCase {
            let (root, _) = try workspace(item.typed)
            for block in item.held.keys.sorted() {
                _ = try save(root, replacing: block)
                XCTAssertNil(try heldKeys(root)[block], "\(item.id), \(block)")
            }
            XCTAssertEqual(try heldKeys(root), [:], item.id)
        }
    }

    // MARK: No typed text goes without being named

    /// The words of `text` outside its comments, each with how often it stands there.
    private func words(_ text: String) -> [String: Int] {
        YAMLCodec.removingComments(from: text).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    /// Words of `before` that `after` holds fewer times. Independent of how a block's end is found.
    private func lost(_ before: String, _ after: String) -> [String] {
        let now = words(after)
        return words(before).filter { now[$0.key, default: 0] < $0.value }.keys.sorted()
    }

    /// A save that replaces nothing keeps every word typed, and a second one changes nothing.
    func testAPlainSaveKeepsEveryWordTyped() throws {
        for item in Self.everyCase {
            for ending in ["\n", "\r\n"] {
                let (root, url) = try workspace(
                    item.typed.replacingOccurrences(of: "\n", with: ending))
                _ = try save(root)
                let once = try read(url)
                XCTAssertEqual(lost(item.typed, once), [], "\(item.id) became\n\(once)")
                _ = try save(root)
                XCTAssertEqual(try read(url), once, "\(item.id): a second save")
            }
        }
    }

    // MARK: Generated files

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private static let pieces = [
        "thresholds:", "thresholds", "output:", "platform:", "platform", "jamf_cli:", "branding:",
        "devices:", "notify:", "notify", "charts", "mystuff:", "mystuff", "words", "---", "",
        "  stale_device_days: 45", "  stale_device_days 45", "  cert_warning_days: 9",
        "   critical_disk_percent: 5", "  output_dir: R", "  file_prefix: [x]", "  site_code: A",
        "    site_code: B", "  output_dir Reports2", "  timestamp_authority:", address,
        "  \(address)", "  compliance_benchmarks: [M, N]", "  compliance_benchmarks: CIS",
        "  compliance_benchmarks:", "  compliance_benchmarks", "    - CIS", "\t- tabbed", "- item",
        "  use_cached_data: false", "\trequire_manifest: true", "  collect_skip: [a,", "    b]",
        "b]", "  data_dir: |", "    /x/y", "  org_name: \"Example", "Team\"",
        "  org_name Team: One",
        "  mine: 1", "   mine: 2", "    deeper words", "  other:", "  exclude_unmanaged: true",
    ]

    /// 2,000 files from a fixed seed: a save loses no word and leaves held blocks held, a Replace
    /// loses only what it names, and a replaced block reads whole.
    func testGeneratedFilesLoseNothingUnnamed() throws {
        var random = SeededGenerator(state: 20_261_230)
        var ran = 0
        for number in 0..<2_000 {
            let lines = (0..<Int.random(in: 2...9, using: &random)).map { _ in
                Self.pieces.randomElement(using: &random) ?? ""
            }
            let typed = lines.joined(separator: "\n") + "\n"
            guard (try? YAMLCodec.decode(typed)) != nil else { continue }
            ran += 1
            let (root, url) = try workspace(typed)
            defer { try? FileManager.default.removeItem(at: root) }
            let held = try heldKeys(root)
            _ = try save(root)
            let once = try read(url)
            XCTAssertEqual(lost(typed, once), [], "file \(number)\n\(typed)became\n\(once)")
            XCTAssertEqual(
                Set(try heldKeys(root).keys), Set(held.keys), "file \(number)\n\(typed)")
            _ = try save(root)
            XCTAssertEqual(try read(url), once, "file \(number), a second save\n\(typed)")
            for (block, keys) in held {
                let (root, url) = try workspace(typed)
                defer { try? FileManager.default.removeItem(at: root) }
                _ = try save(root, replacing: block)
                let text = try read(url)
                XCTAssertNil(try heldKeys(root)[block], "file \(number), \(block)\n\(typed)")
                let unnamed = try unnamedLosses(typed, text, block, keys)
                XCTAssertEqual(
                    unnamed, [], "file \(number), \(block) \(keys)\n\(typed)became\n\(text)")
            }
        }
        XCTAssertGreaterThan(ran, 1_500)
    }

    /// Lines a Replace of `block` removed that no name covers: not by number, not by the key on the
    /// line, and not by the key above that the line goes on from. A line outside the block that
    /// is not in `after` as typed counts too.
    private func unnamedLosses(
        _ typed: String, _ after: String, _ block: String, _ keys: [String]
    ) throws -> [String] {
        let lines = typed.components(separatedBy: "\n")
        let copies = YAMLCodec.sections(in: lines).filter { $0.name == block }
        let range = try XCTUnwrap(copies.last(where: \.isReadable) ?? copies.last).lines
        let before = lines[..<range.lowerBound].joined(separator: "\n")
        let below = lines[range.upperBound...].joined(separator: "\n")
        guard after.hasPrefix(before), after.hasSuffix(below) else { return ["outside \(range)"] }
        if keys == [block] { return [] }
        let written = String(after.dropFirst(before.count).dropLast(below.count))
        var numbers = IndexSet()
        for key in keys where key.hasPrefix("line") {
            let found = key.components(separatedBy: ", from")[0]
                .components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
            if let first = found.first, let last = found.last {
                numbers.insert(integersIn: first...last)
            }
        }
        var above = ""
        return range.dropFirst().compactMap { index in
            let line = lines[index]
            let first = line.trimmingCharacters(in: .whitespaces)
                .prefix { $0 != ":" && !$0.isWhitespace }
            let isNamed = { (word: String) in keys.contains { $0.hasPrefix("\(block).\(word)") } }
            let goesOn = isNamed(above)
            if line.contains(":") || isNamed(String(first)) { above = String(first) }
            guard !lost(line, written).isEmpty else { return nil }
            return numbers.contains(index + 1) || isNamed(String(first)) || goesOn ? nil : line
        }
    }
}
