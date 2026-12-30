import AppKit
import ObjectiveC
import SwiftUI
import XCTest
@testable import JamfReports

/// Renders every tab, the demo Jamf School workspace's tabs the Jamf Protect-only Overview and seven tabs with the unmanaged switch on in demo mode under each language at `PageScaffold.minSupportedWidth`: a page
/// wider than that and than its English self is a failure, and the PNGs are for a person. Opt-in, because it swaps the main
/// bundle for the whole process: `JRC_L10N_LAYOUT=1 swift test --filter LocalizationLayoutTests`.
/// `JRC_PREVIEW_OUT` names the folder for the PNGs. Keep them off GitHub.
@MainActor
final class LocalizationLayoutTests: XCTestCase {
    /// What `NSBundle.mainBundle` returns while `swizzled` is set.
    nonisolated(unsafe) private static var replacement: Bundle?

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["JRC_L10N_LAYOUT"] == "1", "layout render is opt-in")
    }

    private static let swizzle: Void = {
        guard let original = class_getClassMethod(Bundle.self, NSSelectorFromString("mainBundle")),
              let stand = class_getClassMethod(Bundle.self, #selector(Bundle.l10nTestMainBundle))
        else { return }
        method_exchangeImplementations(original, stand)
    }()

    nonisolated fileprivate static func currentMain() -> Bundle? { replacement }

    /// Compiles one language of the catalog into a bundle of its own, so it is the only choice.
    private func bundle(for language: String, in folder: URL) throws -> Bundle {
        let root = LocalizationCatalogTests.appDirectory
        let path = folder.appendingPathComponent("\(language).bundle")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        tool.arguments = [
            "xcstringstool", "compile",
            root.appendingPathComponent("Localization/Localizable.xcstrings").path,
            "--output-directory", path.path, "--language", language,
        ]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
        return try XCTUnwrap(Bundle(path: path.path))
    }

    /// The collecting line at its fullest: a collect running, a schedule fault behind it, every
    /// fact and an action. Demo mode only ever shows "on schedule", so this is built by hand.
    private static var worstCollectingLine: some View {
        let now = Date()
        let issue = AutomationHealthIssue(
            label: "l", displayName: "Daily collect", kind: .overdue, isMulti: false,
            expectedFire: now.addingTimeInterval(-172_800),
            lastRunFinishedAt: now.addingTimeInterval(-432_000), lastRunExitCode: nil, reason: nil)
        let status = CollectingStatus.build(CollectingStatus.Inputs(
            collecting: true, cacheSource: .fresh, issues: [issue], scheduleCovered: true,
            summaryWrittenAt: now.addingTimeInterval(-3600),
            sources: ["a": "cache", "b": "absent"], nextDue: now.addingTimeInterval(86_400),
            peerText: "Another Mac is running collect in this shared workspace about 5 minutes from now.",
            now: now))
        return VStack {
            if let status {
                CollectingLineRow(status: status, onCollect: {}, onOpenAutomation: {})
            }
        }
        .padding(Theme.Metrics.pagePadH)
    }

    /// All eight mobile rows with the longest wording of each kind; no demo fleet has them all.
    private static var worstMobileChanges: some View {
        func day(_ date: String, _ shift: Int, rule: Int, basis: String?) -> DailySummary {
            var mobile = MobileSummary(managed: 1200 + shift, unmanaged: 0)
            mobile.stale = 40
            mobile.jailbroken = shift == 0 ? 0 : nil
            mobile.staleDays = rule
            mobile.osCurrent = .init(met: 900 - shift, of: 1200)
            mobile.osCurrentBasis = basis
            mobile.platforms = ["iOS", "iPadOS", "tvOS", "visionOS"].reduce(into: [:]) {
                $0[$1] = MobileSummary(managed: 300 + shift * ($1 == "tvOS" ? 0 : 1), unmanaged: 0)
            }
            return DailySummary(
                date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                mobile: mobile)
        }
        let changes = OverviewChanges.build(summaries: [
            day("2026-12-03", 0, rule: 30, basis: nil),
            day("2026-12-08", 128, rule: 14, basis: nil),
        ], format: .standard)
        return VStack {
            if let changes { OverviewChangesCard(changes: changes, today: "2026-12-10") }
        }
        .padding(Theme.Metrics.pagePadH)
    }

    /// A page is laid out at most this tall, and its PNG holds at most the top `maxPNGHeight`
    /// points: a bitmap of 12,000 points aborted the test process.
    private static let maxPageHeight: CGFloat = 20_000
    private static let maxPNGHeight: CGFloat = 6000

    /// The tallest scroll content under `view`, or 0 when nothing scrolls.
    private static func contentHeight(of view: NSView) -> CGFloat {
        let own = (view as? NSScrollView)?.documentView?.frame.height ?? 0
        return view.subviews.reduce(own) { max($0, contentHeight(of: $1)) }
    }

    func testEveryTabFitsAtTheMinimumWidthInEveryLanguage() throws {
        let environment = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: environment["JRC_PREVIEW_OUT"]
            ?? NSTemporaryDirectory() + "jrc-l10n-layout", isDirectory: true)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-l10n-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        _ = Self.swizzle
        Localization.useAppLanguage()
        let width = PageScaffold<EmptyView>.minSupportedWidth
        var overflows: [String] = []
        var englishWidth: [String: CGFloat] = [:]
        for language in ["en"] + LocalizationCatalogTests.languages {
            Self.replacement = language == "en" ? nil : try bundle(for: language, in: folder)
            if language != "en" {
                XCTAssertNotEqual(L("Settings"), "Settings", "\(language) table not in use")
            }
            let workspace = WorkspaceStore(demoMode: true)
            let school = WorkspaceStore(demoMode: true)
            school.setProfile(DemoData.schoolWorkspace)
            // The Security row on a Jamf Pro-only workspace (one part, no switcher) and on one
            // with Protect (two parts), beside the demo's own three.
            let sandbox = WorkspaceStore(demoMode: true)
            sandbox.setProfile("meridian-sandbox")
            let msp = WorkspaceStore(demoMode: true)
            msp.setProfile("meridian-msp")
            let schoolTabs = Tab.allCases.filter { Tab.schoolTabs.contains($0) && $0 != .onboarding }
            // The demo's default workspace holds Jamf Protect; a Protect-only demo does not exist,
            // so the Overview a Protect-only workspace gets is rendered here.
            let pages: [(name: String, view: AnyView, workspace: WorkspaceStore)] =
                Tab.allCases.filter { $0 != .onboarding }.map {
                    ($0.rawValue, AnyView(TabPage(tab: .constant($0), onboardingRun: 0)), workspace)
                }
                + schoolTabs.map {
                    ("\(DemoData.schoolWorkspace)-\($0.rawValue)",
                     AnyView(TabPage(tab: .constant($0), onboardingRun: 0)), school)
                }
                + [("security-one-part", AnyView(TabPage(tab: .constant(.security), onboardingRun: 0)),
                    sandbox),
                   ("security-two-parts", AnyView(TabPage(tab: .constant(.security), onboardingRun: 0)),
                    msp),
                   ("protect-overview", AnyView(ProtectView(asOverview: true)), workspace),
                   ("collecting-worst", AnyView(Self.worstCollectingLine), workspace),
                   ("changes-mobile-worst", AnyView(Self.worstMobileChanges), workspace),
                   // The Active card names the Macs it does not count and its drill-down names
                   // the old count; demo data never does either. Both preview helpers fix their
                   // frames, so the width check cannot fail on them: they give a person the
                   // PNG of each language.
                   ("active-card-unaged", AnyView(activeCardNotCountedPreview()), workspace),
                   ("active-detail-hint", AnyView(activeDetailHintPreview()), workspace),
                   // Demo mode never lists a held section.
                   ("config-held", AnyView(configHeldPreview()), workspace),
                   ("config-keep-text", AnyView(configKeepTextPreview()), workspace),
                   ("config-replace-text", AnyView(configReplaceTextPreview()), workspace)]
            // The unmanaged switch on: the caption and note each of these pages draws, which no
            // other page here shows. Its own list keeps `pages` quick to type-check.
            let scoped = WorkspaceStore(demoMode: true)
            scoped.configState.excludeUnmanaged = true
            let scopedTabs = [
                Tab.overview, .trends, .groupInventory, .policyProfile, .updates,
                .protectDashboard,
            ]
            // The demo's Security Posture snapshot carries no scope note, so its page is pinned
            // to one that does, with every whole-fleet figure the page can name.
            var securityNoted = DemoData.securityPostureSnapshot
            securityNoted.scopeNote = FleetScopeNote(
                macsLeftOut: 4, macsUnknown: 2,
                wholeFleetFigures: [
                    L("Action Items"), L("Agent coverage"), L("macOS Version Distribution"),
                    L("Patch compliance"), L("Compliance benchmark"),
                    L("Actively Exploited Vulnerabilities"),
                ])
            let scopedPages: [(name: String, view: AnyView, workspace: WorkspaceStore)] =
                scopedTabs.map {
                    ("unmanaged-left-out-\($0.rawValue)",
                     AnyView(TabPage(tab: .constant($0), onboardingRun: 0)), scoped)
                }
                + [("unmanaged-left-out-\(Tab.securityPosture.rawValue)",
                    AnyView(SecurityPostureView(pinned: securityNoted)), scoped)]
            for (name, view, workspace) in pages + scopedPages {
                // Each page's SwiftUI graph is freed before the next: tall pages otherwise
                // exhaust the graph's tables and abort the process.
                try autoreleasepool {
                    let page = view
                        .environment(workspace)
                        .environment(\.locale, Locale(identifier: language))
                        .environment(\.colorScheme, .dark)
                        .background(Theme.Colors.winBG)
                    let controller = NSHostingController(rootView: AnyView(page))
                    controller.sizingOptions = []
                    let host = controller.view
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 900)
                    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                                          backing: .buffered, defer: false)
                    window.contentViewController = controller
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                    host.layoutSubtreeIfNeeded()
                    // A page taller than the frame scrolls, so its lower tables are neither
                    // laid out nor drawn: grow the frame to the scroll content, lay out again.
                    let content = Self.contentHeight(of: host)
                    let tall = min(content, Self.maxPageHeight)
                    if content > Self.maxPageHeight {
                        print("layout \(language) \(name): \(Int(content)) pt of content, "
                            + "laid out to \(Int(Self.maxPageHeight)) pt")
                    }
                    if tall > host.frame.height {
                        window.setContentSize(NSSize(width: width, height: tall))
                        host.frame = NSRect(x: 0, y: 0, width: width, height: tall)
                        host.layoutSubtreeIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                        host.layoutSubtreeIfNeeded()
                    }
                    let needed = controller.sizeThatFits(
                        in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
                    // English is the baseline, measured but not judged.
                    if language == "en" {
                        englishWidth[name] = needed
                    } else if needed > max(width, englishWidth[name] ?? width) + 1 {
                        overflows.append("\(language) \(name): \(Int(needed)) pt, "
                            + "English \(Int(englishWidth[name] ?? 0)) pt")
                    }
                    // The hosting view is flipped: y 0 is the top of the page.
                    let shot = NSRect(x: 0, y: 0, width: width,
                                      height: min(host.bounds.height, Self.maxPNGHeight))
                    if let rep = host.bitmapImageRepForCachingDisplay(in: shot) {
                        host.cacheDisplay(in: shot, to: rep)
                        try rep.representation(using: .png, properties: [:])?
                            .write(to: out.appendingPathComponent(
                                "\(language)-\(name).png"))
                    }
                    window.contentViewController = nil
                }
            }
        }
        Self.replacement = nil
        XCTAssertTrue(overflows.isEmpty, "wider than \(Int(width)) pt: \(overflows)")
    }

    /// The grouped Trends picker over `TrendFixtureHistory` at both widths under each language:
    /// a heading or button row wider than the page and than its English self is a failure.
    func testTrendPickerFitsInEveryLanguage() throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"]
            ?? NSTemporaryDirectory() + "jrc-l10n-layout", isDirectory: true)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-l10n-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        _ = Self.swizzle
        Localization.useAppLanguage()
        let store = TrendStore(summaries: TrendFixtureHistory.summaries(), range: .all)
        var englishHeight: [CGFloat: CGFloat] = [:]
        var problems: [String] = []
        for language in ["en"] + LocalizationCatalogTests.languages {
            Self.replacement = language == "en" ? nil : try bundle(for: language, in: folder)
            let groups = TrendPickerRenderTests.fixtureGroups(store)
            for width in [PageScaffold<EmptyView>.minSupportedWidth, 960] {
                let size = try TrendPickerRenderTests.render(
                    groups, width: width, language: language,
                    to: out.appendingPathComponent("\(language)-trend-picker-\(Int(width)).png"),
                    series: { store.points(metric: $0).map(\.value) })
                if language == "en" { englishHeight[width] = size.height }
                if size.width > width + 1 {
                    problems.append("\(language) \(Int(width)): needs \(Int(size.width)) pt")
                }
                print("trend picker \(language) \(Int(width)) pt: \(Int(size.height)) pt high, "
                    + "English \(Int(englishHeight[width] ?? 0)) pt")
            }
        }
        Self.replacement = nil
        XCTAssertTrue(problems.isEmpty, "\(problems)")
    }
}

extension Bundle {
    /// Exchanged with `+mainBundle`, so this call reaches the real one.
    @objc fileprivate class func l10nTestMainBundle() -> Bundle {
        LocalizationLayoutTests.currentMain() ?? l10nTestMainBundle()
    }
}
