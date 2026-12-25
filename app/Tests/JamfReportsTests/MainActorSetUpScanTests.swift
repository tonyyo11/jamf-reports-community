import XCTest

/// Swift 6.1 (the macOS 15 build) refuses a synchronous `setUp`, `setUpWithError`, `tearDown`
/// or `tearDownWithError` override in a `@MainActor` test class that touches main-actor state:
/// the override is nonisolated there. The host's newer compiler accepts it, so the host suite
/// passes and the macOS 15 build fails later. The cure is the `async throws` form, as
/// `OverviewSectionPreviewTests` writes it; the two `...WithError` methods have no async form,
/// so they become `setUp() async throws` and `tearDown() async throws`.
///
/// A file's count must equal its allowance. The allowances are the sites that existed when
/// this scan landed; a count above its allowance is a new site and a count below it means the
/// allowance is stale, so it can only be lowered or removed, never raised. Counts are per file,
/// so one site made async while another is added in the same file is not seen. The scan reads
/// lines, not syntax: a set-up it cannot place (outside a class it recognised, or in a class
/// whose superclass it never saw) is counted under a name that no allowance has, so it fails
/// where a file with no allowance would otherwise pass.
///
/// It does not catch a class that is not `@MainActor` whose set-up reads main-actor state, or a
/// `@MainActor` class that reaches main-actor state some other way; the check of the changed
/// test files before a push and the macOS 15 build in CI still cover those.
///
/// A second rule has no allowance: no test file may `await` the superclass's `setUp` or
/// `tearDown`. Swift 6.1 refuses that call in an async override of a `@MainActor` test class
/// ("sending value of non-Sendable type 'XCTestCase'") and the host's compiler accepts it. It
/// is checked in every file, whatever the class, because the line is wrong wherever it is.
///
/// A third rule: a test class that names a `View` type or a store is `@MainActor` on the class,
/// not on single members, which the host's compiler accepts and 6.1 need not. Its baseline
/// holds the classes of the day it landed.
final class MainActorSetUpScanTests: XCTestCase {
    private static let tests = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    /// A class declared at the left margin: its superclass, whether `@MainActor` marks it, and
    /// the names of the synchronous set-up overrides in its body.
    private struct Declared {
        let name: String
        let superclass: String
        let mainActor: Bool
        var syncMethods: [String] = []
        /// The first line of the body that isolates a member of its own.
        var memberLine: Int?
        var words: Set<String> = []
    }

    /// The reader's result and its place in the file.
    private struct Parsed {
        var classes: [Declared] = []
        var orphans: [String] = []
        private var inside = false
        private var attributed = false
        private var number = 0

        /// Only a `}` at the left margin ends a class, so a margin line inside a body (a
        /// multi-line string, an `#if`) does not lose the place; a `}` there does, and the
        /// overrides after it count as orphans.
        mutating func read(_ line: String) {
            number += 1
            guard let first = line.first, !first.isWhitespace else {
                if inside { readMember(line) }
                if let method = MainActorSetUpScanTests.synchronousSetUp(line) {
                    countSetUp(method)
                }
                return
            }
            if let parts = MainActorSetUpScanTests.groups(
                MainActorSetUpScanTests.declaration, in: line) {
                declare(parts, on: line)
            } else if line.hasPrefix("}") {
                inside = false
                attributed = false
            } else if line.hasPrefix("@") {
                attributed = attributed || line.contains("@MainActor")
            } else if !line.hasPrefix("//") {
                attributed = false
            }
        }

        private mutating func declare(_ parts: [String], on line: String) {
            let root = parts[1].split(separator: ".").last.map(String.init) ?? ""
            classes.append(Declared(
                name: parts[0], superclass: root,
                mainActor: attributed || line.contains("@MainActor")))
            inside = !line.hasSuffix("}")
            attributed = false
            // A body on the class line: `final class A: XCTestCase { override ... }`.
            if let brace = line.firstIndex(of: "{"),
               let method = MainActorSetUpScanTests.synchronousSetUp(
                   " " + String(line[line.index(after: brace)...])) {
                classes[classes.count - 1].syncMethods.append(method)
            }
        }

        /// What an indented line of a class body says of its isolation and the names it uses.
        private mutating func readMember(_ line: String) {
            let code = line.drop(while: \.isWhitespace)
            guard !code.hasPrefix("//") else { return }
            let last = classes.count - 1
            if code.hasPrefix("@MainActor") && classes[last].memberLine == nil {
                classes[last].memberLine = number
            }
            // A source file's name in a string is not a use of the type.
            let plain = code.replacingOccurrences(
                of: #"[\w+]+\.swift\b"#, with: "", options: .regularExpression)
            classes[last].words.formUnion(
                plain.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
        }

        private mutating func countSetUp(_ method: String) {
            if inside {
                classes[classes.count - 1].syncMethods.append(method)
            } else {
                orphans.append(method)
            }
        }
    }

    private static let attribute = #"@[\w.]+(?:\([^)]*\))?"#
    private static let modifiers =
        #"(?:(?:final|public|internal|open|private|fileprivate|package)\s+)*"#
    private static let declaration = try! NSRegularExpression(
        pattern: "^(?:" + attribute + #"\s+)*"# + modifiers
            + #"class\s+(\w+)(?:<[^>]*>)?\s*:\s*([\w.]+)"#)
    private static let setUpOverride = try! NSRegularExpression(
        pattern: #"^\s+(?:"# + attribute + #"\s+)*"# + modifiers
            + #"override\s+func\s+(setUp|setUpWithError|tearDown|tearDownWithError)"#
            + #"\s*\(\s*\)([^{]*)"#)

    private static func groups(_ regex: NSRegularExpression, in line: String) -> [String]? {
        let whole = NSRange(location: 0, length: line.utf16.count)
        guard let match = regex.firstMatch(in: line, range: whole) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    /// The method's name when the line overrides one of the four without `async`.
    private static func synchronousSetUp(_ line: String) -> String? {
        guard let parts = groups(setUpOverride, in: line), !parts[1].contains("async") else {
            return nil
        }
        return parts[0]
    }

    /// The classes declared at the left margin of one file, in order, each with the synchronous
    /// set-up overrides in its body, and the overrides found outside any class.
    private static func parse(_ text: String) -> Parsed {
        var parsed = Parsed()
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            parsed.read(String(line))
        }
        return parsed
    }

    /// Per file, the names of the synchronous set-up overrides in `XCTestCase` subclasses that
    /// are marked `@MainActor` themselves or through a superclass, plus an entry named for each
    /// place the scan could not read: a set-up outside a class, a class name declared twice with
    /// a set-up in either, and a marked class whose superclass chain does not reach `XCTestCase`.
    static func methods(in sources: [(file: String, text: String)]) -> [String: [String]] {
        var found: [String: [String]] = [:]
        var byName: [String: (file: String, declared: Declared)] = [:]
        for source in sources {
            let parsed = parse(source.text)
            if !parsed.orphans.isEmpty {
                found["\(source.file) (set-up outside a recognised class)"] = parsed.orphans
            }
            for declared in parsed.classes {
                if let first = byName[declared.name],
                   first.declared.syncMethods.count + declared.syncMethods.count > 0 {
                    let twice = "\(source.file) (class \(declared.name) declared twice)"
                    found[twice] = [declared.name]
                }
                byName[declared.name] = (source.file, declared)
            }
        }
        for (name, entry) in byName where !entry.declared.syncMethods.isEmpty {
            let chain = lineage(name, in: byName)
            guard chain.contains(where: \.mainActor) else { continue }
            let root = chain.last?.superclass ?? ""
            let key = root == "XCTestCase"
                ? entry.file : "\(entry.file) (superclass \(root) not found)"
            found[key, default: []] += entry.declared.syncMethods
        }
        return found
    }

    /// The class and the superclasses the scan saw, nearest first.
    private static func lineage(
        _ name: String, in byName: [String: (file: String, declared: Declared)],
        seen: Set<String> = []
    ) -> [Declared] {
        guard let entry = byName[name], !seen.contains(name) else { return [] }
        return [entry.declared]
            + lineage(entry.declared.superclass, in: byName, seen: seen.union([name]))
    }

    /// Test classes isolated one member at a time that name a `View` type or a store, keyed
    /// "file:Class", each with where it is and what to do.
    static func memberIsolated(
        in sources: [(file: String, text: String)], naming types: Set<String>
    ) -> [String: String] {
        var byName: [String: (file: String, declared: Declared)] = [:]
        for source in sources {
            for declared in parse(source.text).classes {
                byName[declared.name] = (source.file, declared)
            }
        }
        var found: [String: String] = [:]
        for (name, entry) in byName {
            let chain = lineage(name, in: byName)
            guard let line = entry.declared.memberLine,
                  let type = entry.declared.words.intersection(types).min(),
                  chain.last?.superclass == "XCTestCase",
                  !chain.contains(where: \.mainActor) else { continue }
            found["\(entry.file):\(name)"] = "\(entry.file):\(line): \(name) is `@MainActor` on a "
                + "member only and names `\(type)`. Put `@MainActor` on the class; write set-up "
                + "as `async throws` without a `super` call."
        }
        return found
    }

    private static let typeDeclaration = try! NSRegularExpression(
        pattern: #"\bstruct\s+(\w+)(?:<[^>]*>)?\s*:\s*(?:[\w.]+\s*,\s*)*View\b"#
            + #"|\bclass\s+(\w*Store)\b"#)

    /// The `View` types and stores the app declares.
    private static func viewAndStoreNames() throws -> Set<String> {
        let app = tests.deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: app.path))
        var names: Set<String> = []
        for case let path as String in files where path.hasSuffix(".swift") {
            let text = try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
            let whole = NSRange(text.startIndex..., in: text)
            for match in typeDeclaration.matches(in: text, range: whole) {
                for group in 1...2 {
                    guard let found = Range(match.range(at: group), in: text) else { continue }
                    names.insert(String(text[found]))
                }
            }
        }
        return names
    }

    private static let awaitedSuper = try! NSRegularExpression(
        pattern: #"\bawait\s+super\.(setUp|tearDown)\b"#)

    /// One line per `await super.setUp` or `await super.tearDown` in any file: where it is and
    /// what to write instead. Only a line that starts with `//` is skipped, so a call with a
    /// trailing comment still counts and a mention in a trailing comment fails loudly.
    static func awaitedSuperCalls(in sources: [(file: String, text: String)]) -> [String] {
        var found: [String] = []
        for source in sources {
            let lines = source.text.split(
                omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (index, line) in lines.enumerated() {
                guard !line.drop(while: \.isWhitespace).hasPrefix("//"),
                      let name = groups(awaitedSuper, in: String(line))?.first else { continue }
                found.append("\(source.file):\(index + 1): `await super.\(name)` is refused by "
                    + "Swift 6.1 in a @MainActor test class; leave the super call out of the "
                    + "async override, as OverviewSectionPreviewTests does")
            }
        }
        return found
    }

    /// `methods(in:)` as counts, which is what the allowances are.
    static func sites(in sources: [(file: String, text: String)]) -> [String: Int] {
        methods(in: sources).mapValues(\.count)
    }

    /// One line for a file whose count is above its allowance: the file, the methods found and
    /// what to write instead.
    static func explain(_ file: String, methods: [String], allowed: Int) -> String {
        let found = methods.joined(separator: ", ")
        if file.contains(" (") {
            return "\(file): \(found); the scan could not place it: make the file's shape "
                + "plain, or move the key if the file was renamed"
        }
        let fixes = Set(methods.map { $0.hasPrefix("setUp") ? "setUp" : "tearDown" }).sorted()
            .map { "`override func \($0)() async throws`" }
        return "\(file): \(found) synchronous in a @MainActor test class (\(allowed) allowed, "
            + "\(methods.count) found); write " + fixes.joined(separator: " and ")
    }

    /// Every compiled test file, keyed by its path under `app/Tests`. The quarantine folder is
    /// not part of the test target.
    private static func testSources() throws -> [(file: String, text: String)] {
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: tests.path))
        return try files.compactMap { $0 as? String }
            .filter { $0.hasSuffix(".swift") && !$0.hasPrefix("_quarantine/") }
            .map { path in
                (path, try String(
                    contentsOf: tests.appendingPathComponent(path), encoding: .utf8))
            }
    }

    /// The files whose count is above their allowance, and those whose allowance is above it.
    static func drift(_ found: [String: Int], against baseline: [String: Int])
        -> (grew: [String], stale: [String]) {
        (found.filter { $0.value > (baseline[$0.key] ?? 0) }.keys.sorted(),
         baseline.filter { $0.value > (found[$0.key] ?? 0) }.keys.sorted())
    }

    private static func count(_ lines: String...) -> [String: Int] {
        sites(in: [("a.swift", lines.joined(separator: "\n"))])
    }

    private static let marked = "@MainActor"
    private static let decl = "final class A: XCTestCase {"
    private static let setUp = "    override func setUp() {}"

    /// The scan finds what it is meant to: each of the four methods, a marker on the line above
    /// or on the class line, a `@MainActor` base class and a chain of two.
    func testTheScanSeesWhatSwift61Refuses() {
        let (marked, decl, setUp) = (Self.marked, Self.decl, Self.setUp)
        let one = ["a.swift": 1]
        XCTAssertEqual(Self.count(marked, decl, setUp, "}"), one)
        XCTAssertEqual(Self.count(marked + " " + decl, "    override func tearDown() {}", "}"), one)
        XCTAssertEqual(
            Self.count(marked, decl, "    override func setUpWithError() throws {", "    }",
                       "    override func tearDownWithError() throws {", "    }", "}"),
            ["a.swift": 2])
        XCTAssertEqual(
            Self.sites(in: [
                ("base.swift", "@MainActor\nclass Base: XCTestCase {\n}"),
                ("sub.swift", "final class Sub: Base {\n    override func setUp() {\n    }\n}"),
            ]), ["sub.swift": 1])
        XCTAssertEqual(
            Self.sites(in: [
                ("base.swift", "@MainActor\nclass Base: XCTestCase {\n}"),
                ("mid.swift", "class Mid: Base {\n}"),
                ("leaf.swift", "final class Leaf: Mid {\n    override func setUp() {\n    }\n}"),
            ]), ["leaf.swift": 1])
    }

    /// The report names each method, in the order the file declares them.
    func testTheScanNamesTheMethods() {
        let (marked, decl) = (Self.marked, Self.decl)
        XCTAssertEqual(
            Self.methods(in: [("a.swift", [
                marked, decl, "    override func tearDownWithError() throws {}", Self.setUp,
                "    override func tearDown() async throws {}", "}",
            ].joined(separator: "\n"))]),
            ["a.swift": ["tearDownWithError", "setUp"]])
    }

    /// The message a lane reads at a rebase names the file, the methods and the fix.
    func testTheMessageNamesTheFileTheMethodsAndTheFix() {
        XCTAssertEqual(
            Self.explain("JamfReportsTests/A.swift", methods: ["setUpWithError", "tearDown"],
                         allowed: 1),
            "JamfReportsTests/A.swift: setUpWithError, tearDown synchronous in a @MainActor test "
                + "class (1 allowed, 2 found); write `override func setUp() async throws` and "
                + "`override func tearDown() async throws`")
        XCTAssertTrue(
            Self.explain("a.swift (set-up outside a recognised class)", methods: ["setUp"],
                         allowed: 0).contains("could not place"))
    }

    /// Shapes of a class line, an attribute and an override that the scan has to read.
    func testTheScanReadsEveryShapeOfAClass() {
        let (marked, decl, setUp) = (Self.marked, Self.decl, Self.setUp)
        let one = ["a.swift": 1]
        let available = "@available(macOS 27, *)"
        XCTAssertEqual(Self.count(marked, available, "/// note", decl, setUp, "}"), one)
        XCTAssertEqual(Self.count(available, marked, decl, setUp, "}"), one)
        XCTAssertEqual(Self.count(available + " " + marked + " " + decl, setUp, "}"), one)
        XCTAssertEqual(Self.count("@preconcurrency " + marked + " " + decl, setUp, "}"), one)
        XCTAssertEqual(Self.count(marked, "private final class P: XCTestCase {", setUp, "}"), one)
        XCTAssertEqual(Self.count(marked, "final class A: XCTest.XCTestCase {", setUp, "}"), one)
        XCTAssertEqual(
            Self.count(marked + " final class C: XCTestCase { override func setUp() { x = 1 } }"),
            one)
        XCTAssertEqual(
            Self.count(marked, decl, "    @available(macOS 27, *) final override func setUp() {}",
                       "}"), one)
        // A line at the left margin inside the body (a multi-line string) does not end the class.
        XCTAssertEqual(
            Self.count(marked, decl, "    let yaml = \"\"\"", "version: 1", "\"\"\"",
                       "    override func tearDown() {}", "}"), one)
        // A file that ends its lines with CRLF is read the same way.
        XCTAssertEqual(
            Self.sites(in: [("a.swift", [marked, decl, setUp, "}"].joined(separator: "\r\n"))]),
            one)
    }

    /// The forms that are fine, and a marker that stays with the class it sits above.
    func testTheScanLeavesTheFormsThatAreFine() {
        let (marked, decl, setUp) = (Self.marked, Self.decl, Self.setUp)
        XCTAssertEqual(Self.count("final class B: Helper {", setUp, "}"), [:])
        XCTAssertEqual(Self.count(decl, setUp, "}"), [:])
        XCTAssertEqual(Self.count(marked, decl, "    override func setUp() async throws {", "}"),
                       [:])
        XCTAssertEqual(Self.count(marked, decl, "    override func tearDown() async {", "}"), [:])
        XCTAssertEqual(Self.count(marked, decl, "    // override func setUp() {}", "}"), [:])
        XCTAssertEqual(Self.count(marked, decl, "    func setUp() {}", "}"), [:])
        XCTAssertEqual(Self.count(marked, decl, "    nonisolated override func setUp() {}", "}"),
                       [:])
        // A one-line class takes the marker above it; the class after it does not inherit it.
        XCTAssertEqual(Self.count(marked, "final class Fake: Helper {}", decl, setUp, "}"), [:])
        XCTAssertEqual(Self.count(marked, "struct S {", "}", decl, setUp, "}"), [:])
    }

    /// What the scan cannot place is reported under a name no allowance has, so it fails.
    func testTheScanReportsWhatItCannotPlace() {
        let (marked, decl, setUp) = (Self.marked, Self.decl, Self.setUp)
        let orphan = ["a.swift (set-up outside a recognised class)": 1]
        // A `}` at the left margin inside a string ends the class early.
        XCTAssertEqual(
            Self.count(marked, decl, "    let json = \"\"\"", "}", "\"\"\"", setUp, "}"), orphan)
        XCTAssertEqual(Self.count(marked, decl, "}", "extension A {", setUp, "}"), orphan)
        XCTAssertEqual(
            Self.count(marked, "final class U: JRCase {", setUp, "}"),
            ["a.swift (superclass JRCase not found)": 1])
        let twice = "@MainActor\nfinal class A: XCTestCase {\n    override func setUp() {}\n}"
        XCTAssertEqual(
            Self.sites(in: [("a.swift", twice), ("b.swift", twice)]),
            ["b.swift (class A declared twice)": 1, "b.swift": 1])
    }

    /// A file that is new, or that is gone, shows in the comparison: neither side is skipped.
    func testTheComparisonSeesNewAndStaleFiles() {
        let drift = Self.drift(["a": 2, "b": 1, "new": 1], against: ["a": 1, "b": 2, "gone": 1])
        XCTAssertEqual(drift.grew, ["a", "new"])
        XCTAssertEqual(drift.stale, ["b", "gone"])
    }

    /// A walk that visits nothing, or the wrong folder, finds nothing: the tree and its
    /// main-actor test classes have to be there, read through the same parser as the scan.
    func testTheScanWalksTheTestTree() throws {
        let sources = try Self.testSources()
        XCTAssertGreaterThan(sources.count, 500)
        XCTAssertTrue(
            sources.contains { $0.file == "JamfReportsTests/MainActorSetUpScanTests.swift" })
        XCTAssertFalse(sources.contains { $0.file.hasPrefix("_quarantine") })
        let marked = sources.reduce(0) {
            $0 + Self.parse($1.text).classes.filter(\.mainActor).count
        }
        XCTAssertGreaterThan(marked, 200)
    }

    /// An awaited `super.setUp` or `super.tearDown` is found in any class and any file, with its
    /// line number; the calls that are fine and the lines that only mention it are left alone.
    /// The calls are built from two parts so that this file does not hold the text it looks for.
    func testTheScanSeesAnAwaitedSuperCall() {
        let (setUp, tearDown) = ("try await " + "super.setUp()", "await " + "super.tearDown()")
        let body = "final class A: Helper {\n    override func setUp() async throws {\n"
            + "        \(setUp)\n    }\n"
            + "    override func tearDown() async throws { \(tearDown) }\n}"
        let hits = Self.awaitedSuperCalls(in: [("a.swift", body)])
        XCTAssertEqual(hits.map { $0.prefix { $0 != " " } }, ["a.swift:3:", "a.swift:5:"])
        XCTAssertEqual(
            hits.first,
            "a.swift:3: `await " + "super.setUp` is refused by Swift 6.1 in a @MainActor test "
                + "class; leave the super call out of the async override, as "
                + "OverviewSectionPreviewTests does")
        // Line numbers hold in a file that ends its lines with CRLF.
        let crlf = ["x", "    " + setUp].joined(separator: "\r\n")
        XCTAssertEqual(
            Self.awaitedSuperCalls(in: [("b.swift", crlf)]).map { $0.prefix { $0 != " " } },
            ["b.swift:2:"])
        XCTAssertEqual(
            Self.awaitedSuperCalls(in: [("c.swift", "    " + setUp + " // note")]).count, 1)
    }

    func testTheScanLeavesTheSuperCallsThatAreFine() {
        let awaited = "try await " + "super.setUp()"
        for line in [
            "        try super.setUpWithError()", "        super.setUp()",
            "        try super.tearDownWithError()", "        await superView.setUp()",
            "        // " + awaited, "        /// " + awaited,
        ] {
            XCTAssertEqual(Self.awaitedSuperCalls(in: [("a.swift", line)]), [], line)
        }
    }

    /// The sites that existed when the scan landed. Lower an entry when a file loses a site and
    /// remove it at zero; never add one. Rename `setUpWithError` and `tearDownWithError` to
    /// `setUp() async throws` and `tearDown() async throws`, which have no other async form.
    private static let baseline: [String: Int] = [
        "JamfReportsTests/AgentCoverageTests.swift": 2,
        "JamfReportsTests/AnyProfileNameTests.swift": 2,
        "JamfReportsTests/AppUpdateCheckTests.swift": 1,
        "JamfReportsTests/CLIBridgePDFTests.swift": 2,
        "JamfReportsTests/CLIBridgeTightenOnSuccessTests.swift": 2,
        "JamfReportsTests/CLIWorkspaceSeamTests.swift": 2,
        "JamfReportsTests/ChangeLogBuildTests.swift": 2,
        "JamfReportsTests/ChartsConfigStoreTests.swift": 2,
        "JamfReportsTests/CollectRouterChangeLogTests.swift": 2,
        "JamfReportsTests/ComplianceBenchmarksServiceTests.swift": 2,
        "JamfReportsTests/ConfigLinkedRootAppPathTests.swift": 1,
        "JamfReportsTests/DDMBlueprintServiceTests.swift": 2,
        "JamfReportsTests/DeviceDetailStagingTests.swift": 2,
        "JamfReportsTests/DeviceDetailTimeoutTests.swift": 2,
        "JamfReportsTests/Engine/AccountNameReduceOperatorTests.swift": 2,
        "JamfReportsTests/Engine/DeviceScanSheetsTests.swift": 2,
        "JamfReportsTests/Engine/MSCPComplianceSheetsTests.swift": 2,
        "JamfReportsTests/Engine/OSCurrencySheetTests.swift": 2,
        "JamfReportsTests/Engine/PDFExporterTests.swift": 2,
        "JamfReportsTests/Engine/SchoolSummaryTests.swift": 2,
        "JamfReportsTests/EnvironmentProductsReportTests.swift": 1,
        "JamfReportsTests/EnvironmentProfilesGoldenTests.swift": 2,
        "JamfReportsTests/FirstLaunchChooserBehaviorTests.swift": 3,
        "JamfReportsTests/FleetOverviewActiveWorkspaceTests.swift": 2,
        "JamfReportsTests/FleetScopeCaptionTests.swift": 1,
        "JamfReportsTests/FleetScopeDevicesTests.swift": 1,
        "JamfReportsTests/FleetScopeKeptZeroTests.swift": 1,
        "JamfReportsTests/FleetScopeMatchScreensTests.swift": 1,
        "JamfReportsTests/FleetScopeSchoolDefaultOffTests.swift": 2,
        "JamfReportsTests/FleetScopeSchoolTests.swift": 2,
        "JamfReportsTests/FleetScopeScreenBoundaryTests.swift": 1,
        "JamfReportsTests/FleetScopeScreensTests.swift": 1,
        "JamfReportsTests/JamfCLIProbeTests.swift": 2,
        "JamfReportsTests/LinkedWorkspacesRootCallSiteTests.swift": 1,
        "JamfReportsTests/LocalizationLayoutTests.swift": 1,
        "JamfReportsTests/MacSectionFindingsTests.swift": 2,
        "JamfReportsTests/MembershipByKeysTests.swift": 1,
        "JamfReportsTests/MobileListUnreadableSurfacesTests.swift": 1,
        "JamfReportsTests/NewWorkspaceProfilesBlockTests.swift": 2,
        "JamfReportsTests/OnboardingDemoExitTests.swift": 2,
        "JamfReportsTests/OnboardingFlowSignatureGateTests.swift": 1,
        "JamfReportsTests/OnboardingSecretLifecycleTests.swift": 2,
        "JamfReportsTests/OnboardingStartOverTests.swift": 2,
        "JamfReportsTests/OnboardingUnreadableConfigTests.swift": 1,
        "JamfReportsTests/OnboardingWorkspaceConfigTests.swift": 2,
        "JamfReportsTests/OrganizationLevelProfileTests.swift": 2,
        "JamfReportsTests/OverviewLensRenderTests.swift": 1,
        "JamfReportsTests/PlatformTwinTests.swift": 2,
        "JamfReportsTests/PreviewSnapshotTests.swift": 1,
        "JamfReportsTests/ProfileProductTests.swift": 2,
        "JamfReportsTests/ProfileSlugCaseTests.swift": 2,
        "JamfReportsTests/RootLevelConfinementTests.swift": 2,
        "JamfReportsTests/RunManifestTests.swift": 2,
        "JamfReportsTests/SOFAFeedServiceTests.swift": 2,
        "JamfReportsTests/SalvageAnnotationTests.swift": 2,
        "JamfReportsTests/SchoolWorkspaceTests.swift": 2,
        "JamfReportsTests/SecurityCloudCollectTests.swift": 1,
        "JamfReportsTests/SecurityFleetNotReportedTests.swift": 2,
        "JamfReportsTests/SecurityScoreInputsTests.swift": 2,
        "JamfReportsTests/ServicesQ2Tests.swift": 2,
        "JamfReportsTests/SidebarDeviceCountTests.swift": 2,
        "JamfReportsTests/SourceTimingPinTests.swift": 1,
        "JamfReportsTests/TrendPickerTimingTests.swift": 1,
        "JamfReportsTests/TrendPlatformsTests.swift": 2,
        "JamfReportsTests/TrendStoreDeploymentMetricsTests.swift": 2,
        "JamfReportsTests/TrendStoreMobileMetricsTests.swift": 2,
        "JamfReportsTests/TrendStorePatchRecomputeTests.swift": 2,
        "JamfReportsTests/TrendStoreProtectMetricsTests.swift": 2,
        "JamfReportsTests/UndecodableConfigGUITests.swift": 1,
        "JamfReportsTests/UnmanagedMembershipReviewTests.swift": 1,
        "JamfReportsTests/WorkspaceFolderCreationTests.swift": 1,
        "JamfReportsTests/WorkspaceMenuTests.swift": 2,
        "JamfReportsTests/WorkspaceMigrationTests.swift": 2,
        "JamfReportsTests/WorkspacePermissionInvariantTests.swift": 2,
        "JamfReportsTests/WorkspaceStoreChangeLogTests.swift": 2,
        "JamfReportsTests/WorkspaceStoreMobileCompositionTests.swift": 2,
        "JamfReportsTests/WorkspaceStorePlatformLensTests.swift": 2,
    ]

    func testTheScanSeesAClassIsolatedOneMemberAtATime() {
        func found(_ lines: String...) -> [String] {
            Self.memberIsolated(
                in: [("a.swift", lines.joined(separator: "\n"))], naming: ["HomeView"]
            ).keys.sorted()
        }
        let uses = "    @MainActor func testA() { _ = HomeView.self }"
        XCTAssertEqual(found(Self.decl, uses, "}"), ["a.swift:A"])
        XCTAssertEqual(found(Self.marked, Self.decl, uses, "}"), [])
        XCTAssertEqual(found(Self.decl, "    @MainActor func testA() {}", "}"), [])
        XCTAssertEqual(found(Self.decl, "    func testA() { _ = HomeView.self }", "}"), [])
        let reads = "    @MainActor func testA() { read(\"HomeView.swift\") }"
        XCTAssertEqual(found(Self.decl, reads, "}"), [])
        XCTAssertEqual(found("final class A: Helper {", uses, "}"), [])
    }

    /// The classes isolated member by member when this rule landed. It only gets shorter.
    private static let memberIsolatedBaseline: Set<String> = [
        "JamfReportsTests/CSVEAAdoptionTests.swift:CSVEAAdoptionTests",
        "JamfReportsTests/CollectSkipSwitchTests.swift:CollectSkipSwitchTests",
        "JamfReportsTests/CollectSourcesPlanTests.swift:CollectSourcesPlanTests",
        "JamfReportsTests/ConnectionStoreTests.swift:ConnectionStoreTests",
        "JamfReportsTests/Engine/CSVFolderTests.swift:CSVFolderTests",
        "JamfReportsTests/FailedTabLeftOutTests.swift:FailedTabRunTests",
        "JamfReportsTests/HeldProtectOnlyTests.swift:HeldProtectOnlyTests",
        "JamfReportsTests/LaunchFreshnessTests.swift:LaunchFreshnessTests",
        "JamfReportsTests/MacPresenceRuleTests.swift:MacPresenceRuleTests",
        "JamfReportsTests/OlderFileRefusalTests.swift:OlderFileRefusalTests",
        "JamfReportsTests/PageTableMetricsTests.swift:PageTableMetricsTests",
        "JamfReportsTests/PerformanceRegressionTests.swift:PerformanceRegressionTests",
        "JamfReportsTests/ProtectOnlyCollectTests.swift:ProtectOnlyCollectTests",
        "JamfReportsTests/RunStopTests.swift:RunStopTests",
        "JamfReportsTests/ScheduleConsolidationTests.swift:ScheduleConsolidationTests",
        "JamfReportsTests/ScheduleImportTests.swift:ScheduleImportTests",
        "JamfReportsTests/UnmanagedScopeBoundaryTests.swift:UnmanagedScopeBoundaryTests",
        "JamfReportsTests/UnreadSnapshotItemTests.swift:UnreadSnapshotItemTests",
    ]

    func testNoNewTestClassIsIsolatedOneMemberAtATime() throws {
        let found = Self.memberIsolated(
            in: try Self.testSources(), naming: try Self.viewAndStoreNames())
        for new in found.filter({ !Self.memberIsolatedBaseline.contains($0.key) }).values.sorted() {
            XCTFail(new)
        }
        XCTAssertEqual(
            Self.memberIsolatedBaseline.subtracting(found.keys).sorted(), [],
            "These classes are fixed or renamed: remove their entries.")
    }

    func testNoMainActorTestClassGainsASynchronousSetUp() throws {
        let found = Self.methods(in: try Self.testSources())
        let drift = Self.drift(found.mapValues(\.count), against: Self.baseline)
        let explained = drift.grew.map {
            Self.explain($0, methods: found[$0] ?? [], allowed: Self.baseline[$0] ?? 0)
        }
        XCTAssertEqual(explained, [], "Swift 6.1 refuses a synchronous set-up or tear-down in a "
            + "@MainActor test class that touches main-actor state. setUpWithError and "
            + "tearDownWithError have no async form: rename them.")
        XCTAssertEqual(drift.stale, [], "These files hold fewer synchronous set-ups than their "
            + "allowance, or were renamed: lower the entry, remove it at zero, or move it.")
    }

    /// No allowance: the tree had no such call when the rule landed, and none may be added.
    func testNoTestFileAwaitsItsSuperSetUpOrTearDown() throws {
        XCTAssertEqual(Self.awaitedSuperCalls(in: try Self.testSources()), [])
    }
}
