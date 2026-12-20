import Foundation
import XCTest
@testable import JamfReports

/// `devices.exclude_unmanaged` at each of its readers (review checklist class 6): decoder,
/// schema, saved-file reader, Settings state and write, Config Doctor, edited-keys list.
final class FleetScopeConfigTests: XCTestCase {

    private func decoded(_ yaml: String) throws -> ReportConfig {
        try ConfigLoader.loadFromString(yaml)
    }

    func testDecoderDefaultsToOffAndReadsABoolean() throws {
        XCTAssertNil(try decoded("display:\n  percent_decimals: 1\n").devices?.excludeUnmanaged)
        XCTAssertFalse(FleetScope(config: try decoded("display:\n  percent_decimals: 1\n"))
            .excludesUnmanaged)
        XCTAssertTrue(FleetScope(
            config: try decoded("devices:\n  exclude_unmanaged: true\n")).excludesUnmanaged)
        XCTAssertFalse(FleetScope(
            config: try decoded("devices:\n  exclude_unmanaged: false\n")).excludesUnmanaged)
    }

    func testANonBooleanReadsAsOffInTheDecoderAndTheRawReader() throws {
        for typed in ["yes", "1", "sometimes", "[a]"] {
            let yaml = "devices:\n  exclude_unmanaged: \(typed)\n"
            XCTAssertFalse(FleetScope(config: try decoded(yaml)).excludesUnmanaged, typed)
            XCTAssertFalse(FleetScope(raw: try ConfigLoader.rawMapping(fromYAML: yaml))
                .excludesUnmanaged, typed)
        }
        // A quoted or capitalised boolean is a boolean to both readers.
        for typed in ["True", "\"true\""] {
            let yaml = "devices:\n  exclude_unmanaged: \(typed)\n"
            XCTAssertEqual(
                FleetScope(raw: try ConfigLoader.rawMapping(fromYAML: yaml)).excludesUnmanaged,
                FleetScope(config: try decoded(yaml)).excludesUnmanaged, typed)
        }
    }

    func testSchemaKnowsTheBlockAndTheKey() {
        XCTAssertEqual(ConfigSchema.knownKeys(at: ["devices"]), ["exclude_unmanaged"])
        XCTAssertTrue(ConfigSchema.knownKeys(at: [])?.contains("devices") == true)
    }

    func testDoctorNamesANonBooleanAndStaysQuietOtherwise() throws {
        let rows = ConfigDoctorService.fileReadBooleanRows(
            try ConfigLoader.rawMapping(fromYAML: "devices:\n  exclude_unmanaged: yes\n"))
        XCTAssertEqual(rows.map(\.id), ["config.value.devices.exclude_unmanaged"])
        for ok in ["true", "false"] {
            XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(
                try ConfigLoader.rawMapping(
                    fromYAML: "devices:\n  exclude_unmanaged: \(ok)\n")), [])
        }
    }

    func testTheEditedKeysListIncludesTheKey() {
        XCTAssertTrue(ConfigEditedKeys.paths.contains(["devices", "exclude_unmanaged"]))
    }

    // MARK: - Settings state and write

    func testTurningItOnWritesTheKeyAndOffRemovesTheBlock() throws {
        let root = try workspaceRoot()
        let profile = "scope-\(UUID().uuidString.lowercased())"
        try write("output:\n  output_dir: Generated Reports\n", profile: profile, root: root)
        var loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        XCTAssertFalse(loaded.state.excludeUnmanaged)

        var state = loaded.state
        state.excludeUnmanaged = true
        _ = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root)
        let on = try saved(profile: profile, root: root)
        XCTAssertTrue(on.contains("devices:"))
        XCTAssertTrue(on.contains("exclude_unmanaged: true"))
        loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        XCTAssertTrue(loaded.state.excludeUnmanaged)

        state = loaded.state
        state.excludeUnmanaged = false
        _ = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root)
        let off = try saved(profile: profile, root: root)
        XCTAssertFalse(off.contains("devices"), off)
        XCTAssertFalse(off.contains("exclude_unmanaged"))
    }

    func testASaveThatChangesNothingAddsNoDevicesBlock() throws {
        let root = try workspaceRoot()
        let profile = "scope-\(UUID().uuidString.lowercased())"
        try write("output:\n  output_dir: Generated Reports\n", profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        _ = try ConfigService.save(
            profile: profile, state: loaded.state, existingDocument: loaded.document,
            workspaceRoot: root)
        XCTAssertFalse(try saved(profile: profile, root: root).contains("devices"))
    }

    func testAnExplicitFalseOrANonBooleanIsLeftAsTypedWhenNothingChanged() throws {
        for typed in ["false", "yes"] {
            let root = try workspaceRoot()
            let profile = "scope-\(UUID().uuidString.lowercased())"
            try write("devices:\n  exclude_unmanaged: \(typed)\n", profile: profile, root: root)
            let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
            XCTAssertFalse(loaded.state.excludeUnmanaged, typed)
            _ = try ConfigService.save(
                profile: profile, state: loaded.state, existingDocument: loaded.document,
                workspaceRoot: root)
            XCTAssertTrue(
                try saved(profile: profile, root: root).contains("exclude_unmanaged: \(typed)"),
                typed)
        }
    }

    func testTurningItOffKeepsOtherKeysOfTheBlock() throws {
        let root = try workspaceRoot()
        let profile = "scope-\(UUID().uuidString.lowercased())"
        try write("devices:\n  exclude_unmanaged: true\n  future_key: 3\n",
                  profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        _ = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root)
        let text = try saved(profile: profile, root: root)
        XCTAssertFalse(text.contains("exclude_unmanaged"))
        XCTAssertTrue(text.contains("future_key: 3"))
    }

    /// The block goes with its last key, so its comments need the same copy of the file that a
    /// rewritten block's get.
    func testTurningItOffCopiesTheFileBeforeTheEmptiedBlocksCommentsGo() throws {
        let root = try workspaceRoot()
        let profile = "scope-\(UUID().uuidString.lowercased())"
        let typed = "devices:\n  # kept for the audit\n  exclude_unmanaged: true\n"
        try write(typed, profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        let result = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root)
        XCTAssertFalse(try saved(profile: profile, root: root).contains("devices"))
        XCTAssertTrue(result.report.droppedComments, "the dropped comment is reported")
        let copy = try XCTUnwrap(result.report.backupName)
        let folder = try ConfigService.configURL(for: profile, workspaceRoot: root)
            .deletingLastPathComponent()
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(copy), encoding: .utf8), typed,
            "the copy holds the file as it was")
    }

    func testTurningItOffFromABlockWithNoCommentMakesNoCopy() throws {
        let root = try workspaceRoot()
        let profile = "scope-\(UUID().uuidString.lowercased())"
        try write("devices:\n  exclude_unmanaged: true\n", profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        let result = try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root)
        XCTAssertFalse(result.report.droppedComments)
        XCTAssertNil(result.report.backupName)
    }

    // MARK: - The saved-file reader

    func testTheSavedFileReaderTellsAMissingFileFromOneItCannotRead() throws {
        let root = try workspaceRoot().resolvingSymlinksInPath()
        var warnings: [String] = []
        XCTAssertEqual(
            DeviceInventoryService.configMapping(root: root, warnings: &warnings)?.count, 0,
            "no config.yaml is the defaults, which read as off")
        XCTAssertTrue(warnings.isEmpty)

        let file = root.appendingPathComponent("config.yaml")
        try "devices:\n  exclude_unmanaged: true\n".write(to: file, atomically: true, encoding: .utf8)
        let mapping = try XCTUnwrap(DeviceInventoryService.configMapping(root: root, warnings: &warnings))
        XCTAssertTrue(FleetScope(raw: mapping).excludesUnmanaged)

        try "- not\n- a mapping\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(DeviceInventoryService.configMapping(root: root, warnings: &warnings),
                     "bad YAML is not off")
        XCTAssertEqual(warnings.count, 1)

        warnings = []
        // Over the loader's limit (`ConfigLoader.maxConfigBytes`), the one limit both read by.
        let padding = String(repeating: "# pad\n", count: ConfigLoader.maxConfigBytes / 6 + 1)
        try (padding + "devices:\n  exclude_unmanaged: true\n")
            .write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(DeviceInventoryService.configMapping(root: root, warnings: &warnings),
                     "a file over the size limit is not off")
        XCTAssertEqual(warnings.count, 1, "the size refusal is named once")
    }

    /// The loader reads UTF-8 only, so the screens and the report must refuse a config in another
    /// encoding too, not read a scope the loader would never have loaded.
    func testAConfigThatIsNotUTF8IsRefusedByTheSavedFileReaderAsTheLoaderRefusesIt() throws {
        let root = try workspaceRoot().resolvingSymlinksInPath()
        let file = root.appendingPathComponent("config.yaml")
        let yaml = "devices:\n  exclude_unmanaged: true\n"
        for (label, data) in [
            ("UTF-16", try XCTUnwrap(yaml.data(using: .utf16))),
            ("Latin-1", try XCTUnwrap(("# caf\u{E9}\n" + yaml).data(using: .isoLatin1))),
        ] {
            try data.write(to: file)
            XCTAssertThrowsError(try ConfigLoader.readText(at: file), label)
            var warnings: [String] = []
            XCTAssertNil(
                DeviceInventoryService.configMapping(root: root, warnings: &warnings), label)
            XCTAssertEqual(warnings, ["Skipped config.yaml; it is not UTF-8 text"], label)
        }
    }

    /// The report reads a config up to `ConfigLoader.maxConfigBytes`; the screens must read the
    /// same file the same way, not call it unreadable from 256 KiB.
    func testAFileTheLoaderReadsIsReadByTheSavedFileReader() throws {
        let root = try workspaceRoot().resolvingSymlinksInPath()
        let file = root.appendingPathComponent("config.yaml")
        let text = String(repeating: "# pad\n", count: 60_000)
            + "devices:\n  exclude_unmanaged: true\n"
        XCTAssertGreaterThan(text.utf8.count, 256 * 1024)
        try text.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(try XCTUnwrap(ConfigLoader.loadFromString(text).devices?.excludeUnmanaged),
                      "the loader reads it")
        var warnings: [String] = []
        let mapping = try XCTUnwrap(
            DeviceInventoryService.configMapping(root: root, warnings: &warnings), "\(warnings)")
        XCTAssertTrue(FleetScope(raw: mapping).excludesUnmanaged)
        XCTAssertTrue(warnings.isEmpty)
    }

    func testAFolderWhereTheFileShouldBeIsNotOff() throws {
        let root = try workspaceRoot().resolvingSymlinksInPath()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("config.yaml"), withIntermediateDirectories: true)
        var warnings: [String] = []
        XCTAssertNil(DeviceInventoryService.configMapping(root: root, warnings: &warnings))
        XCTAssertFalse(warnings.isEmpty)
    }

    /// `ConfigLoader` refuses a config.yaml that is a link, dangling or not, or has a second hard
    /// link, so the screens and the report's scope, which read the same file, are unreadable
    /// there too: nil from the reader and `unreadable` on the scope, not the target's switch and
    /// not the defaults.
    func testALinkedConfigIsAnUnreadableScopeAsTheLoaderRefusesIt() throws {
        let root = try workspaceRoot().resolvingSymlinksInPath()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let fm = FileManager.default
        let on = "devices:\n  exclude_unmanaged: true\n"
        for kind in ["regular", "symbolic", "dangling", "hard"] {
            let profile = "scope-\(kind)"
            let folder = root.appendingPathComponent(profile, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let config = folder.appendingPathComponent("config.yaml")
            let target = folder.appendingPathComponent("shared.yaml")
            switch kind {
            case "regular": try on.write(to: config, atomically: true, encoding: .utf8)
            case "symbolic":
                try on.write(to: target, atomically: true, encoding: .utf8)
                try fm.createSymbolicLink(at: config, withDestinationURL: target)
            case "dangling": try fm.createSymbolicLink(at: config, withDestinationURL: target)
            default:
                try on.write(to: target, atomically: true, encoding: .utf8)
                try fm.linkItem(at: target, to: config)
            }
            let readable = kind == "regular"
            XCTAssertEqual((try? ConfigLoader.load(from: config)) != nil, readable,
                           "\(kind): the loader's answer")
            XCTAssertEqual(DeviceInventoryService.savedConfigMapping(profile: profile) != nil,
                           readable, "\(kind): the saved-file reader's answer")
            let scope = FleetScope.load(profile: profile)
            XCTAssertEqual(scope.unreadable, !readable, "\(kind): unreadable")
            XCTAssertEqual(scope.excludesUnmanaged, readable, "\(kind): the switch it reads")
            XCTAssertEqual(scope.unreadableNote != nil, !readable, "\(kind): the screens' note")
        }
    }

    private func workspaceRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JamfReportsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func write(_ text: String, profile: String, root: URL) throws {
        let url = try ConfigService.configURL(for: profile, workspaceRoot: root)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func saved(profile: String, root: URL) throws -> String {
        try String(
            contentsOf: ConfigService.configURL(for: profile, workspaceRoot: root),
            encoding: .utf8)
    }
}
