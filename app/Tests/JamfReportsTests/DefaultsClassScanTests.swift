import XCTest
@testable import JamfReports

/// Every read and write of the app's preferences goes through `AppSupport.defaults`: the
/// standard preferences in the app, and the test process's own, held in memory, under test. Every
/// `swift test` on a Mac shares one preferences domain (the test tool's), so a test that set a
/// key there changed what a run in another checkout read. A count must equal its allowance: a
/// new site takes `AppSupport.defaults`, and is listed here only with the reason it needs the
/// shared domain. The `@AppStorage` properties in views (38 declarations in 19 files,
/// `rg -n '^[^/]*@AppStorage' app/Sources`) read the standard preferences without naming them,
/// so this scan does not see them; they are on the deferred list.
final class DefaultsClassScanTests: XCTestCase {
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The standard preferences by name, as a default argument, or as the fallback of a suite.
    private static let standard = [
        #"UserDefaults\s*\.\s*standard\b"#,
        #":\s*UserDefaults\??\s*=\s*\.standard\b"#,
        #"UserDefaults\(suiteName:[^\n]*\)\s*\?\?\s*\.standard\b"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// A suite, or an instance of the type, that a file backs: `UserDefaults(suiteName:)`, a bare
    /// `UserDefaults()` and a subclass of the type. Its reads came back stale on CI after a write
    /// or a removal; a test takes `InMemoryDefaults`.
    private static let fileBacked = [
        #"\bUserDefaults\(\s*suiteName:"#,
        #"\bUserDefaults\s*\.\s*init\b"#,
        #"(?<!super)\.init\(suiteName:"#,
        #"\bUserDefaults\(\)"#,
        #"\bclass\s+\w+\s*:\s*UserDefaults\b"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The lines of `source` that reach the standard preferences.
    static func standardSites(in source: String) -> Int { lines(matching: standard, in: source) }

    /// The lines of `source` that open a file-backed preferences object.
    static func fileBackedSites(in source: String) -> Int {
        lines(matching: fileBacked, in: source)
    }

    private static func lines(matching patterns: [NSRegularExpression], in source: String) -> Int {
        source.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let text = String(line)
            let range = NSRange(location: 0, length: text.utf16.count)
            return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
        }.count
    }

    private func sites(
        under folder: String, count: (String) -> Int = DefaultsClassScanTests.standardSites
    ) throws -> [String: Int] {
        let root = Self.app.appendingPathComponent(folder, isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        var visited = 0
        defer { XCTAssertGreaterThan(visited, 50, "the walk of \(folder) visited nothing") }
        for case let url as URL in files where url.pathExtension == "swift" {
            visited += 1
            // This file spells every form to prove the scan sees it.
            if url.lastPathComponent == "DefaultsClassScanTests.swift" { continue }
            let hits = count(try String(contentsOf: url, encoding: .utf8))
            if hits > 0 {
                found[String(url.path.dropFirst(root.path.count + 1))] = hits
            }
        }
        return found
    }

    /// The scan finds what it is meant to: each form once, and not a prose use of the word.
    func testTheScanSeesEachFormOfTheStandardPreferences() {
        XCTAssertEqual(Self.standardSites(in: "let a = UserDefaults.standard"), 1)
        XCTAssertEqual(Self.standardSites(in: "func f(defaults: UserDefaults = .standard) {}"), 1)
        XCTAssertEqual(Self.standardSites(in: "func f(store: UserDefaults? = .standard) {}"), 1)
        XCTAssertEqual(
            Self.standardSites(in: #"let d = UserDefaults(suiteName: "x") ?? .standard"#), 1)
        XCTAssertEqual(Self.standardSites(in: "let a = AppSupport.defaults"), 0)
        XCTAssertEqual(Self.standardSites(in: "var story: ChartStory = .standard"), 0)
        XCTAssertEqual(Self.standardSites(in: "percent: PercentFormat = .standard"), 0)
    }

    /// The scan below sees each file-backed form and none of the in-memory ones.
    func testTheScanSeesEachFileBackedForm() {
        XCTAssertEqual(Self.fileBackedSites(in: #"let a = UserDefaults(suiteName: "x")!"#), 1)
        XCTAssertEqual(Self.fileBackedSites(in: "private var defaults = UserDefaults()"), 1)
        XCTAssertEqual(Self.fileBackedSites(in: #"let a = UserDefaults.init(suiteName: "x")"#), 1)
        XCTAssertEqual(
            Self.fileBackedSites(in: #"let a: UserDefaults = .init(suiteName: "x")!"#), 1)
        XCTAssertEqual(Self.fileBackedSites(in: "final class Forced: UserDefaults {"), 1)
        XCTAssertEqual(
            Self.fileBackedSites(in: "class Store: UserDefaults, @unchecked Sendable {"), 1)
        XCTAssertEqual(Self.fileBackedSites(in: #"let a = InMemoryDefaults(suiteName: "x")!"#), 0)
        XCTAssertEqual(Self.fileBackedSites(in: "final class Forced: InMemoryDefaults {"), 0)
        XCTAssertEqual(Self.fileBackedSites(in: "let a = AppSupport.defaults"), 0)
        // A subclass hands its suite name to its parent: not an opening of its own.
        XCTAssertEqual(Self.fileBackedSites(in: "super.init(suiteName: suiteName)"), 0)
    }

    /// A walk that visits nothing finds nothing, so the two scans below would pass on a wrong
    /// root: the trees have to be there to be scanned.
    func testTheScanWalksBothTrees() throws {
        for folder in ["Sources/JamfReports", "Tests"] {
            let root = Self.app.appendingPathComponent(folder, isDirectory: true)
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil))
            let swiftFiles = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            XCTAssertGreaterThan(swiftFiles.count, 100, folder)
        }
    }

    /// No test opens a file-backed suite: each takes `InMemoryDefaults`, which returns what was
    /// last written. The two allowed need a file on purpose.
    func testNoTestOpensAFileBackedSuite() throws {
        XCTAssertEqual(
            try sites(under: "Tests", count: Self.fileBackedSites),
            [
                // A second instance on the path the store was bound to: nothing reached it.
                "JamfReportsTests/InMemoryDefaultsTests.swift": 2,
                // What another run's `defaults write` leaves in the shared domain is a file.
                "JamfReportsTests/ApplyAutomationPolicyImportTests.swift": 1,
            ])
    }

    /// The same in the app, where the four that remain each have a reason.
    func testNoSourceOpensAFileBackedSuiteWithoutAReason() throws {
        XCTAssertEqual(
            try sites(under: "Sources/JamfReports", count: Self.fileBackedSites),
            [
                // The test store is the one subclass of the type.
                "Services/InMemoryDefaults.swift": 1,
                // Reads the domain a configuration profile writes for the logging system: a
                // domain by name, with nothing of the app's own in it.
                "Services/DebugLoggingService.swift": 1,
                // A preview's own suite. Where it cannot open one the banner falls back to the
                // app's preferences (a DEBUG preview; the sorted-page preview stops instead).
                "Theme/AppUpdateBanner.swift": 1,
                "Views/SortedPagePreview.swift": 1,
            ])
    }

    /// `AppSupport` is where the standard preferences are chosen, and it names them without the
    /// type's spelling. No other source file reaches them.
    func testNoSourceReadsTheStandardPreferencesDirectly() throws {
        XCTAssertEqual(try sites(under: "Sources/JamfReports"), [:])
    }

    /// The allowed sites, each with the reason it needs the shared domain.
    private static let allowedInTests: [String: Int] = [
        // One proves the process's own preferences are not the shared ones; the other puts the
        // "import done" flag in this process's argument domain, as a run in another checkout
        // would leave it in the shared domain, to show the apply does not read it.
        "JamfReportsTests/ApplyAutomationPolicyImportTests.swift": 2,
    ]

    func testNoTestUsesTheStandardPreferencesWithoutAReason() throws {
        XCTAssertEqual(try sites(under: "Tests"), Self.allowedInTests)
    }

    /// The test above calls `makeDefaults` with both values, so it passes whatever the app
    /// passes: with the app on the test branch it would lose the person's settings at every
    /// launch. This pins the argument `AppSupport.defaults` passes, in the source.
    func testTheAppAsksWhetherItRunsUnderXCTestForItsPreferences() throws {
        let source = try String(
            contentsOf: Self.app.appendingPathComponent(
                "Sources/JamfReports/Services/AppSupport.swift"),
            encoding: .utf8)
        let pinned = #"static let defaults = makeDefaults\(\s*underTest:\s*"#
            + #"NSClassFromString\("XCTestCase"\) != nil\)"#
        XCTAssertNotNil(source.range(of: pinned, options: .regularExpression))
    }

    /// The branch the app takes: outside a test the preferences are the standard ones. The
    /// property itself cannot show it, since this process is a test.
    func testTheAppUsesTheStandardPreferencesAndATestProcessItsOwn() {
        XCTAssertTrue(AppSupport.makeDefaults(underTest: false) === UserDefaults.standard)
        let own = AppSupport.makeDefaults(underTest: true)
        XCTAssertFalse(own === UserDefaults.standard)
        XCTAssertTrue(own.bool(forKey: ScheduleImport.defaultsKey))
        // Held in memory, so what a test sets is what it reads back: nothing reaches a file or the
        // preferences daemon between the two, and no other domain adds a key.
        XCTAssertEqual(Set(own.dictionaryRepresentation().keys), [ScheduleImport.defaultsKey])
        XCTAssertFalse(AppSupport.defaults === UserDefaults.standard)
        // The one every test reads, not only a fresh one from `makeDefaults`.
        XCTAssertTrue(AppSupport.defaults is InMemoryDefaults)
    }

    /// The calls on a `UserDefaults` that `InMemoryDefaults` does not answer (it answers every read
    /// and write of a key; the persistent-domain calls stop the test): from a test the others would
    /// reach the suite it is bound to or the shared domain. The app makes none; the one
    /// `removePersistentDomain` is on a preview-local suite.
    private static let unansweredCalls = try! NSRegularExpression(
        pattern: #"\.(persistentDomain|volatileDomain|volatileDomainNames|persistentDomainNames"#
            + #"|addSuite|removeSuite|setVolatileDomain|removeVolatileDomain"#
            + #"|setPersistentDomain)\b"#)

    func testTheAppCallsNoMethodTheTestStoreDoesNotAnswer() throws {
        let sample = "defaults.persistentDomain(forName: x)"
        let range = NSRange(location: 0, length: sample.utf16.count)
        XCTAssertNotNil(Self.unansweredCalls.firstMatch(in: sample, range: range), "scan is blind")
        let own = "defaults.removePersistentDomain(forName: x)"
        XCTAssertNil(Self.unansweredCalls.firstMatch(
            in: own, range: NSRange(location: 0, length: own.utf16.count)))
        let root = Self.app.appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let whole = NSRange(location: 0, length: text.utf16.count)
            XCTAssertNil(
                Self.unansweredCalls.firstMatch(in: text, range: whole), url.lastPathComponent)
        }
    }

    /// `register(defaults:)` stops the test store (a default there would read differently from
    /// a real suite), so no file may call it where a test could reach it.
    func testNothingRegistersDefaults() throws {
        for folder in ["Sources/JamfReports", "Tests"] {
            let root = Self.app.appendingPathComponent(folder, isDirectory: true)
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                if url.lastPathComponent == "DefaultsClassScanTests.swift" { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                XCTAssertFalse(text.contains(".register(defaults:"), url.lastPathComponent)
            }
        }
    }
}
