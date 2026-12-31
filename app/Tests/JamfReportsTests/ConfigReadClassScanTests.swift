import XCTest

/// An unreadable config.yaml read as an absent one: `try? ConfigLoader.load(` returns nil for
/// both, so a sweep, a send or a figure silently takes its defaults. The readers that fall back
/// by design go through `ConfigLoader.loadBestEffort` (nil, and one warning that names the
/// effect). A count must equal its baseline: above it, route the new site through
/// `loadBestEffort`, or `try` and refuse, and add it here only with the reason it may stay
/// silent; below it, lower the baseline in the same change, so a reintroduced site fails.
final class ConfigReadClassScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Every throwing reader of `ConfigLoader`, spelled through its `ConfigDecoder` alias too.
    private static let reader = #"Config(?:Loader|Decoder)\s*\.\s*"#
        + #"(?:load|loadIfPresent|loadFromString|readData|readText|rawMapping)\s*\("#

    /// The silent reads in `source`: a reader behind `try?`, on one line or wrapped, and a
    /// reader behind `try` whose `do` block ends in a `catch` that is empty or only returns,
    /// continues or breaks, with no log, throw or `onLine` in it. Limits: a `do` block with a
    /// closure (a `}`) between the read and its `catch`, and a `catch` that follows a typed
    /// `catch`, are not seen, and a `try` that propagates is not followed into its caller.
    static func silentReads(in source: String) throws -> Int {
        let text = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
            .joined(separator: "\n")
        let swallowedRead = try NSRegularExpression(pattern: #"try\?\s+"# + reader)
        // The catch is a lookahead, so the match is the read alone: every read in one `do`
        // counts, where one match through the catch would swallow the reads after the first.
        let swallowingCatch = try NSRegularExpression(
            pattern: #"try\s+"# + reader + #"(?=[^}]*\}\s*catch\s*\{\s*"#
                + #"(?![^}]*(?:AppLogger|[Ll]og|warn|onLine|throw))"#
                + #"(?:return\b[^\n}]*|continue|break)?\s*\})"#)
        let range = NSRange(location: 0, length: text.utf16.count)
        return swallowedRead.numberOfMatches(in: text, range: range)
            + swallowingCatch.numberOfMatches(in: text, range: range)
    }

    /// A site left on a silent read, and why that is acceptable or what is open.
    struct Site {
        let count: Int
        let reason: String
        init(_ count: Int, _ reason: String) {
            self.count = count
            self.reason = reason
        }
    }

    /// Sites left, each audited 2026-12-20 (a file not listed has none).
    private static let baseline: [String: Site] = [
        "Engine/HtmlReport.swift": Site(
            2, "`html.history_file` as typed; a file that cannot be read gives the default "
                + "place."),
        "Engine/ReportEngine+AccountNameReduce.swift": Site(
            3, "A file that cannot be read keeps the names: the pass refuses, a peer's "
                + "counts as keeping."),
        "Engine/SavedCopyFolders.swift": Site(
            4, "A merged folder whose config.yaml cannot be read, or does not load, keeps its "
                + "names, so nothing in it is changed."),
        "Services/BackupMaintenance.swift": Site(
            1, "A file the full decode rejects answers `false` from `decodes()`, which counts "
                + "the folder as shared, so the prune scope never widens."),
        "Services/CLIBridge.swift": Site(
            1, "A failed read keeps nothing, the private direction (`keep_account_names`)."),
        "Services/ConfigDoctorService+Products.swift": Site(
            1, "A file that cannot be read gives a setting that is not a boolean, which "
                + "blocks the pass."),
        "Services/ConfigDoctorService+ServerHealth.swift": Site(
            2, "One raw value for a Doctor row; the Doctor's parse row reports a file that "
                + "does not load."),
        "Services/ConfigDoctorService+Values.swift": Site(
            3, "One raw value for a Doctor row; the Doctor's parse row reports a file that "
                + "does not load."),
        "Services/ConfigDoctorService.swift": Site(
            4, "Doctor rows for keys and parse notes: none for a file that is not YAML; the "
                + "parse row says so."),
        "Services/ConfigService.swift": Site(
            6, "A failed read reads as changed, copies the file again, skips the keyed scrub"
                + " (the text scrub still runs), lists no omitted key, or gives a form an"
                + " unreadable base, which refuses its save."),
        "Services/DiagnosticBundleService.swift": Site(
            3, "Seed hosts: none for a file that cannot be read; the bundle's config entry "
                + "says it was skipped."),
        "Services/EnvironmentAttention.swift": Site(
            1, "The item is for a block that loads; a file that does not fails its runs, which "
                + "record it and send the card."),
        "Services/ExportNaming.swift": Site(
            3, "The full decode falls to the raw `output.file_prefix`; a file that cannot be"
                + " read gives `jamf`."),
        "Services/MetricAlertEvaluator.swift": Site(
            1, "Answers `unreadable: true` to its caller and logs the line."),
        "Services/NotifyConfigStore.swift": Site(
            2, "The notify block of a file the full decode already rejected, which was "
                + "warned about or kept as the run's error."),
        "Services/ProfilesConfigWriter.swift": Site(
            3, "A file that does not parse reads as no `profiles:` block, so the old-key "
                + "writers still run on it; the block writer reports it. The connect form's "
                + "early refusal leaves such a file to that writer."),
        "Services/RefreshCoordinator.swift": Site(
            1, "A display read: the refresh that acts on it stands down first."),
        "Services/SecurityPolicyConfigStore.swift": Site(
            2, "Lists values the decoder did not use as written: none for a file that cannot"
                + " be read."),
        "Services/SharedConfigPin.swift": Site(
            2, "Text this Mac wrote (`current(fromYAML:)`) that does not parse confirms "
                + "nothing; a digest read that fails answers nil (no digest). The file's own "
                + "read keeps its reason (`reading`)."),
        "Services/TrendStore+StaleRecount.swift": Site(
            1, "A file that does not load leaves the history as recorded (the site's "
                + "comment); nothing is logged."),
        "Services/WorkspaceMergeExecutor.swift": Site(
            2, "No slot when the file does not read (the function's own contract)."),
        "Services/WorkspaceStore+FleetOverview.swift": Site(
            1, "Reports `unreadable: true` to its caller, for a dangling link too."),
        "Services/WorkspaceStore+Refresh.swift": Site(
            2, "`audit` refuses on its own read; the health strip's collects route on "
                + "`routingConfig`."),
        "Views/ConfigView.swift": Site(
            1, "The parse notes are empty for a file that cannot be read; the load error "
                + "shows beneath."),
    ]

    private func counts() throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: Self.sources.appendingPathComponent(relative), encoding: .utf8)
            let hits = try Self.silentReads(in: text)
            if hits > 0 { found[relative] = hits }
        }
        return found
    }

    /// The counting must find each spelling of a silent read in a small fixture and leave each
    /// read that signals alone: a count of zero over the tree would otherwise pass.
    func testTheCountingFindsEachSpellingAndNoSignallingRead() throws {
        let silent: [(String, Int)] = [
            ("let c = try? ConfigLoader.load(from: url)", 1),
            ("try? ConfigLoader.loadIfPresent(from: url)", 1),
            ("(try? ConfigLoader.loadFromString(text)) != nil", 1),
            ("let t = try? ConfigLoader.readText(at: url)", 1),
            ("let d = try? ConfigLoader.readData(at: url)", 1),
            ("let r = try? ConfigLoader.rawMapping(fromYAML: text)", 1),
            ("let c = try? ConfigDecoder.load(from: url)", 1),
            ("let c = try? ConfigLoader\n    .load(from: url)", 1),
            ("let t = try?   ConfigLoader.readText(\n    at: url)", 1),
            ("let t = try?\tConfigLoader.readText(at: url)", 1),
            ("let t = try?\n    ConfigLoader.readText(at: url)", 1),
            ("do { c = try ConfigLoader.loadIfPresent(from: f) } catch {\n    return x(s)\n}", 1),
            ("do { c = try ConfigLoader.load(from: f) } catch { continue }", 1),
            ("do { c = try ConfigLoader.load(from: f) } catch {}", 1),
            ("do { c = try ConfigDecoder.readText(at: f) } catch { return nil }", 1),
            ("let a = try? ConfigLoader.readText(at: u)\nlet b = try? ConfigLoader.rawMapping(\n"
                + "    fromYAML: a)", 2),
            // Every read in one `do` is silent behind its shared catch, so each one counts.
            ("do {\n    a = try ConfigLoader.load(from: f)\n    b = try ConfigLoader.readText(at: f)\n"
                + "} catch { return nil }", 2),
            ("do {\n    a = try ConfigLoader.load(from: f)\n    b = try ConfigLoader.readText(at: f)\n"
                + "    c = try ConfigDecoder.rawMapping(fromYAML: b)\n} catch {}", 3),
        ]
        for (fixture, expected) in silent {
            XCTAssertEqual(try Self.silentReads(in: fixture), expected, fixture)
        }
        let signalling = [
            "// let c = try? ConfigLoader.load(from: url)",
            "    /// `try? ConfigLoader.readText(at:)` is the silent spelling",
            "let c = ConfigLoader.loadBestEffort(from: url, defaultsEffect: \"x\")",
            "let c = try ConfigLoader.load(from: url)",
            "let c = try? Other.load(from: url)",
            "do { c = try ConfigLoader.load(from: f) } catch {\n"
                + "    AppLogger.collect.warning(\"x\")\n    return nil\n}",
            "do { c = try ConfigLoader.load(from: f) } catch { throw Failure.unreadable }",
            "do { c = try ConfigLoader.load(from: f) } catch { problem = error }",
            "do { c = try ConfigLoader.load(from: f) } catch { onLine(.warn); return nil }",
            "do {\n    a = try ConfigLoader.load(from: f)\n    b = try ConfigLoader.readText(at: f)\n"
                + "} catch { throw Failure.unreadable }",
        ]
        for fixture in signalling {
            XCTAssertEqual(try Self.silentReads(in: fixture), 0, fixture)
        }
    }

    func testEverySilentConfigReadIsInTheBaselineAtItsCount() throws {
        let found = try counts()
        XCTAssertFalse(found.isEmpty, "the scan found no read: the path or the counting is broken")
        let above = found.filter { $0.value > Self.baseline[$0.key]?.count ?? 0 }
            .map { "\($0.key): \($0.value) (baseline \(Self.baseline[$0.key]?.count ?? 0))" }
            .sorted()
        XCTAssertTrue(
            above.isEmpty,
            "read config.yaml through ConfigLoader.loadBestEffort, or try and refuse, or add the "
                + "site to the baseline with its reason:\n" + above.joined(separator: "\n"))
        let below = Self.baseline.filter { found[$0.key, default: 0] < $0.value.count }
            .map { "\($0.key): \(found[$0.key, default: 0]) (baseline \($0.value.count))" }
            .sorted()
        XCTAssertTrue(
            below.isEmpty,
            "a site was routed: lower its baseline so it cannot come back:\n"
                + below.joined(separator: "\n"))
    }

    /// A reason that says a site is held, or that a screen owns it, points at the issue or pull
    /// request that tracks it, so the entry cannot outlive the work.
    static func namesItsIssueWhenItNeedsOne(_ reason: String) -> Bool {
        let says = reason.range(
            of: #"\b(?:held|screens?)\b"#, options: [.regularExpression, .caseInsensitive])
        guard says != nil else { return true }
        return reason.range(of: #"(?:#|PR |issue )\d+"#, options: .regularExpression) != nil
    }

    func testAReasonThatSaysHeldOrScreenNamesTheIssue() {
        for (file, site) in Self.baseline {
            XCTAssertFalse(site.reason.isEmpty, "\(file) has no reason")
            XCTAssertTrue(
                Self.namesItsIssueWhenItNeedsOne(site.reason), "\(file): \(site.reason)")
        }
        for reason in ["Held by unmerged branches.", "Covered by the screen round.",
                       "Screens: see the issue.", "Held, tracked in PR."] {
            XCTAssertFalse(Self.namesItsIssueWhenItNeedsOne(reason), reason)
        }
        for reason in [
            "Held, tracked in #421.", "A screen, PR 585 item 6.", "Withheld from the log.",
        ] {
            XCTAssertTrue(Self.namesItsIssueWhenItNeedsOne(reason), reason)
        }
    }
}
