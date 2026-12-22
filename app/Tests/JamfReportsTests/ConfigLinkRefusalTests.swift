import Foundation
import XCTest
@testable import JamfReports

/// A workspace's config.yaml that is a link, or has another hard link, is not read: what a read
/// would return is another file's text. Every reader of the file goes through `ConfigLoader`,
/// so the refusal sits in its one read (`readData`), and a person sees it as `.linked`, never
/// as "not found" or "may be corrupt".
final class ConfigLinkRefusalTests: XCTestCase {
    private var folder: URL!
    private let good = "thresholds:\n  stale_device_days: 45\n"

    override func setUpWithError() throws {
        folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-test-linkrefusal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { [folder] in try? FileManager.default.removeItem(at: folder!) }
    }

    private enum Plant: CaseIterable {
        case symbolicLinkOutOfTheFolder, symbolicLinkIntoTheSameFolder, danglingLink, hardLink
        var isHard: Bool { self == .hardLink }
    }

    private final class Warnings: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// A `workspace/config.yaml` of the kind `plant` names, in a folder of its own.
    private func config(_ plant: Plant) throws -> URL {
        let fm = FileManager.default
        let workspace = folder.appendingPathComponent("ws-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let url = workspace.appendingPathComponent("config.yaml")
        switch plant {
        case .symbolicLinkOutOfTheFolder:
            let elsewhere = folder.appendingPathComponent("elsewhere-\(UUID().uuidString).yaml")
            try good.write(to: elsewhere, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: url, withDestinationURL: elsewhere)
        case .symbolicLinkIntoTheSameFolder:
            let sibling = workspace.appendingPathComponent("real.yaml")
            try good.write(to: sibling, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: url, withDestinationURL: sibling)
        case .danglingLink:
            try fm.createSymbolicLink(
                at: url, withDestinationURL: workspace.appendingPathComponent("gone.yaml"))
        case .hardLink:
            try good.write(to: url, atomically: true, encoding: .utf8)
            try fm.linkItem(at: url, to: workspace.appendingPathComponent("second.yaml"))
        }
        return url
    }

    private struct NoRefusal: Error {}

    /// The error `load` throws for `url`.
    private func refusal(of url: URL) throws -> Error {
        do { _ = try ConfigLoader.load(from: url) } catch { return error }
        throw NoRefusal()
    }

    private func assertLinked(
        _ plant: Plant, _ body: () throws -> Any?, line: UInt = #line
    ) {
        XCTAssertThrowsError(try body(), "\(plant)", line: line) { error in
            guard case ConfigLoader.LoadError.linked(_, let hard) = error else {
                return XCTFail("\(plant): expected .linked, got \(error)", line: line)
            }
            XCTAssertEqual(hard, plant.isHard, "\(plant)", line: line)
        }
    }

    // MARK: - The loader's reads

    func testEveryReadRefusesALinkWithTheLinkedError() throws {
        for plant in Plant.allCases {
            let url = try config(plant)
            assertLinked(plant) { try ConfigLoader.load(from: url) }
            assertLinked(plant) { try ConfigLoader.loadIfPresent(from: url) }
            assertLinked(plant) { try ConfigLoader.readText(at: url) }
            // The default of `readData` itself: `readText` passes its own flag, so a default that
            // flipped back would not show through the others. `SharedConfigPin` relies on it.
            assertLinked(plant) { try ConfigLoader.readData(at: url) }
        }
    }

    func testALinkIsPresentSoItIsNeverReadAsNoConfig() throws {
        for plant in Plant.allCases {
            XCTAssertTrue(ConfigLoader.isPresent(try config(plant)), "\(plant)")
        }
    }

    func testBestEffortGivesNilWithOneWarningNamingTheLinkAndNoPath() throws {
        for plant in Plant.allCases {
            let url = try config(plant)
            let seen = Warnings()
            let loaded = ConfigLoader.loadBestEffort(
                from: url, defaultsEffect: "the effect", warn: { effect, reason in
                    seen.add("\(effect): \(reason)")
                })
            XCTAssertNil(loaded, "\(plant)")
            XCTAssertEqual(seen.all.count, 1, "\(plant): \(seen.all)")
            let warning = seen.all.joined()
            XCTAssertTrue(warning.contains(plant.isHard ? "hard link" : "is a link"), warning)
            XCTAssertFalse(warning.contains(folder.lastPathComponent), "no path: \(warning)")
        }
    }

    func testACopyOfTheFileLoads() throws {
        let url = folder.appendingPathComponent("config.yaml")
        try good.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(try ConfigLoader.load(from: url).thresholds?.staleDeviceDays, 45)
        XCTAssertEqual(try ConfigLoader.readText(at: url), good)
    }

    /// Only the file at the name is refused: a workspace folder that is a link (a moved or synced
    /// root) still loads, as it did.
    func testALinkedWorkspaceFolderStillLoads() throws {
        let real = folder.appendingPathComponent("real-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try good.write(
            to: real.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let linked = folder.appendingPathComponent("linked-folder")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        XCTAssertEqual(
            try ConfigLoader.load(from: linked.appendingPathComponent("config.yaml"))
                .thresholds?.staleDeviceDays, 45)
    }

    /// jamf-cli's own config never goes through `ConfigLoader`: a dotfiles setup that links it
    /// keeps loading, while a link at a workspace config.yaml is refused beside it.
    func testALinkedJamfCLIConfigStillLoadsWhileAWorkspaceLinkIsRefused() throws {
        let fm = FileManager.default
        let xdg = folder.appendingPathComponent("xdg", isDirectory: true)
        let dotfiles = folder.appendingPathComponent("dotfiles", isDirectory: true)
        try fm.createDirectory(
            at: xdg.appendingPathComponent("jamf-cli", isDirectory: true),
            withIntermediateDirectories: true)
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let real = dotfiles.appendingPathComponent("config.yaml")
        try """
            default-profile: acme
            profiles:
              acme:
                url: https://acme.example.com
                auth-method: oauth2
            """.write(to: real, atomically: true, encoding: .utf8)
        let url = ProfileService.jamfCLIConfigFileURL(
            environment: ["XDG_CONFIG_HOME": xdg.path], home: folder)
        try fm.createSymbolicLink(at: url, withDestinationURL: real)

        let profiles = try XCTUnwrap(ProfileService.readConfigFile(at: url))
        XCTAssertEqual(profiles.map(\.name), ["acme"])
        XCTAssertThrowsError(try ConfigLoader.load(from: url), "the loader refuses the same link")
    }

    // MARK: - What a person sees

    func testTheScreenTextIsCatalogTextNamingTheCauseAndNoPath() throws {
        for plant in Plant.allCases {
            let error = try refusal(of: try config(plant))
            let english = ConfigLoader.screenText(for: error)
            XCTAssertTrue(english.contains(plant.isHard ? "hard link" : "is a link"), english)
            XCTAssertFalse(english.contains(folder.lastPathComponent), "no path: \(english)")
            let marked = Localization.$isPseudo.withValue(true) {
                ConfigLoader.screenText(for: error)
            }
            XCTAssertTrue(marked.contains("\u{27E6}"), "wrapped in L(): \(marked)")
        }
    }

    /// The loader's own text for a file that is missing, too large or not text carries its path;
    /// the screen shows one sentence without it.
    func testAnotherErrorShowsOneSentenceWithNoPath() {
        let error = ConfigLoader.LoadError.fileNotFound(folder)
        let text = ConfigLoader.screenText(for: error)
        XCTAssertTrue(text.hasPrefix("config.yaml is missing, so it was not read."), text)
        XCTAssertTrue(text.hasSuffix("Restore a copy of the file."), "the repair: \(text)")
        XCTAssertFalse(text.contains(folder.path), text)
        XCTAssertNotEqual(text, error.localizedDescription)
    }

    /// The fallback sites (the Generate error, the environment's unreadable state, onboarding,
    /// the best-effort warning) show `displayDetail`, which would say "may be corrupt" for a
    /// refusal that carries no key path.
    func testTheDisplayDetailNamesTheLinkAndNoPath() throws {
        for plant in Plant.allCases {
            let url = try config(plant)
            let environment = EnvironmentProfiles.read(configURL: url, workspace: "ws")
            let detail = try XCTUnwrap(environment.unreadable?.detail, "\(plant)")
            XCTAssertTrue(detail.contains(plant.isHard ? "hard link" : "is a link"), detail)
            XCTAssertFalse(detail.contains(folder.lastPathComponent), "no path: \(detail)")
        }
    }

    func testTheRefusalSentenceOfAHeadlessRunNamesTheCauseAndNoPath() throws {
        let url = try config(.symbolicLinkOutOfTheFolder)
        let error = try refusal(of: url)
        let text = ConfigLoader.undecodableText(error)
        XCTAssertEqual(
            text, "config.yaml is a link, so the product cannot be told and nothing ran: "
                + "replace the link with a copy of the file")
        let hard = ConfigLoader.undecodableText(ConfigLoader.LoadError.linked(url, hard: true))
        XCTAssertTrue(hard.hasPrefix("config.yaml has another hard link"), hard)
        for sentence in [text, hard] {
            XCTAssertFalse(sentence.contains(folder.lastPathComponent), sentence)
        }
    }

    /// What a run record, a console line and a bundle log carry: the sentence without the path
    /// the error's own text names, and every other error unchanged.
    func testTheLogTextOfARefusalNamesNoPathAndOtherErrorsKeepTheirText() throws {
        let url = folder.appendingPathComponent("config.yaml")
        let symbolic = ConfigLoader.logText(for: ConfigLoader.LoadError.linked(url, hard: false))
        XCTAssertEqual(
            symbolic, "config.yaml is a link, so the app did not read it; "
                + "replace the link with a copy of the file")
        let hard = ConfigLoader.logText(for: ConfigLoader.LoadError.linked(url, hard: true))
        XCTAssertTrue(hard.hasPrefix("config.yaml has another hard link"), hard)
        for sentence in [symbolic, hard] {
            XCTAssertFalse(sentence.contains(folder.lastPathComponent), sentence)
        }
        let other = ConfigLoader.LoadError.fileNotFound(url)
        XCTAssertEqual(ConfigLoader.logText(for: other), other.englishDescription)
    }

    /// The Overview's alert rules read the file through the loader: a link is a config that did
    /// not load (the block says it fell back to the built-in levels), not no config.yaml.
    func testTheLogLinesThatReportAConfigThatDidNotLoadNameNoPath() throws {
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let workspace = folder.appendingPathComponent("log-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let elsewhere = folder.appendingPathComponent("elsewhere.yaml")
        try good.write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("config.yaml"), withDestinationURL: elsewhere)
        let warnings = Warnings()
        XCTAssertEqual(
            ReportEngine.schoolStaleDays(profile: "log-ws") { warnings.add($0.text) }, 30)
        let schoolLine = try XCTUnwrap(warnings.all.first)
        XCTAssertTrue(schoolLine.contains("config.yaml is a link"), schoolLine)
        XCTAssertFalse(schoolLine.contains(folder.lastPathComponent), schoolLine)
        let failure = try XCTUnwrap(ProBackup.readConfig(profile: "log-ws").failure)
        XCTAssertTrue(failure.contains("config.yaml is a link"), failure)
        XCTAssertFalse(failure.contains(folder.lastPathComponent), failure)
    }

    func testTheOverviewRulesCallALinkedConfigUnreadable() throws {
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let workspace = folder.appendingPathComponent("rules-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let url = workspace.appendingPathComponent("config.yaml")
        XCTAssertFalse(WorkspaceStore.overviewRules(profile: "rules-ws").unreadable, "no file")
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: workspace.appendingPathComponent("gone.yaml"))
        XCTAssertTrue(WorkspaceStore.overviewRules(profile: "rules-ws").unreadable, "a dangling link")
    }

    /// A link to a file that is gone is a config.yaml that does not load, not no config.yaml: the
    /// Scoring card says it could not read the file and locks its edits, and the Config tab can
    /// reveal the link (`fileExists` follows a link, so a dangling one read as absent).
    func testTheScoringCardAndTheRevealButtonTreatADanglingLinkAsThere() throws {
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let workspace = folder.appendingPathComponent("card-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let url = workspace.appendingPathComponent("config.yaml")
        XCTAssertNil(ScoreFactorsSnapshot.load(profile: "card-ws").unread, "no file")
        XCTAssertFalse(ConfigFileReading.canReveal(at: url), "no file")
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: workspace.appendingPathComponent("gone.yaml"))
        XCTAssertEqual(ScoreFactorsSnapshot.load(profile: "card-ws").unread, .config)
        XCTAssertTrue(ConfigFileReading.canReveal(at: url), "a dangling link")
    }

    /// View YAML on a link that leads nowhere says what it is, not "save first": a save refuses
    /// the link, so that advice goes in a circle. A link to a file that is there opens that file.
    func testViewYAMLNamesALinkThatLeadsNowhere() throws {
        let workspace = folder.appendingPathComponent("open-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let url = workspace.appendingPathComponent("config.yaml")
        XCTAssertEqual(
            ConfigFileReading.openRefusal(at: url)?.contains("does not exist yet"), true, "no file")
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: workspace.appendingPathComponent("gone.yaml"))
        let refusal = try XCTUnwrap(ConfigFileReading.openRefusal(at: url), "a dangling link")
        XCTAssertTrue(refusal.contains("is a link to another file"), refusal)
        XCTAssertFalse(refusal.contains("save first"), refusal)
        let real = workspace.appendingPathComponent("real.yaml")
        try Data(good.utf8).write(to: real)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: real)
        XCTAssertNil(ConfigFileReading.openRefusal(at: url), "a link to a file that is there")
        try FileManager.default.removeItem(at: url)
        try Data(good.utf8).write(to: url)
        XCTAssertNil(ConfigFileReading.openRefusal(at: url), "the file")
    }

    func testTheErrorDescriptionNamesTheCause() throws {
        let url = folder.appendingPathComponent("config.yaml")
        let symbolic = try XCTUnwrap(ConfigLoader.LoadError.linked(url, hard: false).errorDescription)
        XCTAssertTrue(symbolic.contains("is a link to another file"), symbolic)
        XCTAssertFalse(symbolic.contains("copied or written"), "this is a read: \(symbolic)")
        let hard = try XCTUnwrap(ConfigLoader.LoadError.linked(url, hard: true).errorDescription)
        XCTAssertTrue(hard.contains("another hard link"), hard)
    }

    func testTheConfigTabsFileReaderShowsTheLinkRefusal() throws {
        let url = try config(.symbolicLinkIntoTheSameFolder)
        guard case .unavailable(let text) = ConfigFileReading.read(at: url) else {
            return XCTFail("a link must not read as the file's sections")
        }
        XCTAssertTrue(text.contains("is a link to another file"), text)
        guard case .unavailable(let dangling) = ConfigFileReading.read(
            at: try config(.danglingLink)
        ) else { return XCTFail("a dangling link must not read as a file to create") }
        XCTAssertFalse(dangling.contains("does not exist yet"), dangling)
    }

    func testTheDoctorShowsTheRefusalAsItsParseRow() throws {
        let root = folder.appendingPathComponent("workspaces", isDirectory: true)
        let workspace = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("outside.yaml")
        try good.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("config.yaml"), withDestinationURL: target)
        let report = ConfigDoctorService.run(
            profile: "linked", workspaceRoot: root, includeProbes: false)
        let row = try XCTUnwrap(report.rows.first { $0.id == "config.parse" })
        XCTAssertTrue(row.detail.contains("is a link to another file"), row.detail)
        XCTAssertFalse(row.detail.contains(folder.lastPathComponent), "no path: \(row.detail)")
    }

    /// A screen shows `linkedDetail` inside a localized sentence through `LShown`, which finds it
    /// by its exact English: the two sentences are catalog keys, in every language, and the key
    /// path of a decode failure (no entry) is shown as it is.
    func testTheLinkedDetailsAreCatalogKeysWithEveryTranslation() throws {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Localization/Localizable.xcstrings")
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        for hard in [true, false] {
            let detail = ConfigLoader.linkedDetail(hard: hard)
            let units = try XCTUnwrap(
                strings[detail]?["localizations"] as? [String: [String: Any]], detail)
            for language in ["de", "es", "fr", "it", "ja", "pt-BR"] {
                let unit = units[language]?["stringUnit"] as? [String: String]
                XCTAssertFalse(unit?["value"]?.isEmpty ?? true, "\(language): \(detail)")
            }
        }
        let keyPath = "conn.host: value has the wrong type"
        XCTAssertEqual(LShown(keyPath), keyPath)
    }
}
