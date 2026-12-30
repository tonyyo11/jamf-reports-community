import XCTest
@testable import JamfReports

/// A save on the Scoring tab writes one setting of `security_policy`. Anything else typed there
/// that the app did not read refuses it; a mistyped level alone does not, and stays as typed.
final class ConfigPolicyHoldTests: XCTestCase {
    private typealias Setting = SecurityPolicyConfigWriter.Setting

    private static let refused: [(typed: String, names: [String], kept: String)] = [
        ("  score_factors:\n    - factor: firewal\n      weight: 5\n    - factor: filevault\n"
            + "      weight: 5\n    - factor: firewall\n      weight: ten\n",
         ["score_factors[0]", "score_factors[2]"],
         "  score_factors:\n    - factor: filevault\n      weight: 5\n"),
        ("  score_factors:\n    - factor: os_current\n      weight: 5\n      grace_days: soon\n",
         ["score_factors[0].grace_days"],
         "  score_factors:\n    - factor: os_current\n      weight: 5\n"),
        ("  score_factors:\n    - factor: filevault\n      weight: 5\n      grace_days: 3\n",
         ["score_factors[0].grace_days"],
         "  score_factors:\n    - factor: filevault\n      weight: 5\n"),
        ("  score_factors: 5\n  edr_agent: Falcon\n", ["score_factors"], "  edr_agent: Falcon\n"),
        ("  controls: strict\n  edr_agent: Falcon\n", ["controls"], "  edr_agent: Falcon\n"),
        ("  controls:\n    - firewall\n  edr_agent: Falcon\n", ["controls"],
         "  edr_agent: Falcon\n"),
        ("  controls:\n    filevault: fail\n  edr_agent: [Falcon, X]\n", ["edr_agent"],
         "  controls:\n    filevault: fail\n"),
        ("  on_values: yes\n  edr_agent: Falcon\n", ["on_values"], "  edr_agent: Falcon\n"),
        // A line under a key goes by that key's name, and with it.
        ("  controls:\n    filevault: fail\n    firewall ignore\n  edr_agent: Falcon\n",
         ["controls"], "  edr_agent: Falcon\n"),
        // An entry a later one replaces is not in use either.
        ("  score_factors:\n    - factor: sip\n      weight: 5\n    - factor: sip\n"
            + "      weight: 7\n", ["score_factors[0]"],
         "  score_factors:\n    - factor: sip\n      weight: 7\n"),
    ]

    func testAPolicySaveIsRefusedWhenItWouldLoseWhatWasTyped() throws {
        let settings: [Setting] = [
            .level(.warning, for: .gatekeeper), .hardwareLevel(.warning), .edrAgent("Other"),
            .scoreFactors([SecurityScoreFactor(.fileVault, weight: 9)]),
        ]
        for (typed, names, kept) in Self.refused {
            for setting in settings {
                let (root, config) = try workspace("security_policy:\n" + typed)
                defer { root.restore() }
                XCTAssertThrowsError(
                    try SecurityPolicyConfigWriter.save(setting, profile: "acme"),
                    "\(setting) over\n\(typed)"
                ) { error in
                    guard case ConfigService.ConfigError.heldBlock(let held) = error else {
                        return XCTFail("\(error)")
                    }
                    XCTAssertEqual(held.keys, names.map { "security_policy.\($0)" }, typed)
                }
                XCTAssertEqual(
                    try String(contentsOf: config, encoding: .utf8), "security_policy:\n" + typed)
            }
            let document = try YAMLCodec.decode("security_policy:\n" + typed)
            let expected = try YAMLCodec.decode("security_policy:\n" + kept).root.mapping
            XCTAssertEqual(
                ConfigService.readValue(of: "security_policy", in: document),
                expected?.value(for: "security_policy"), typed)
        }
    }

    func testAMistypedLevelAloneDoesNotHoldTheSection() throws {
        for typed in ["  controls:\n    filevault: wrn\n    firewall: [warning]\n",
                      "  filevault_off_hardware_encrypted: fial\n",
                      "  controls:\n    unknown_one: fail\n  mine: 5\n",
                      "  on_values:\n    firewall: [1, enabled]\n"] {
            let document = try YAMLCodec.decode("security_policy:\n" + typed)
            XCTAssertNil(ConfigService.heldForWriting("security_policy", in: document), typed)
        }
    }

    private struct Root {
        let url: URL
        let previous: String?
        func restore() {
            if let previous { setenv("JRC_TEST_WORKSPACES_ROOT", previous, 1) } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func workspace(_ yaml: String) throws -> (Root, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-policy-\(UUID().uuidString)", isDirectory: true)
        let folder = url.appendingPathComponent("acme", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = folder.appendingPathComponent("config.yaml")
        try yaml.write(to: config, atomically: true, encoding: .utf8)
        let root = Root(
            url: url, previous: ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"])
        setenv("JRC_TEST_WORKSPACES_ROOT", url.path, 1)
        return (root, config)
    }
}
