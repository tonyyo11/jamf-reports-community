import AppKit
import struct SwiftUI.EmptyView
import Testing
@testable import JamfReports

/// The sidebar is a fixed 232 pt and its labels are one line, so a long translation is cut off
/// with "…" (seen in the 2.12.0-rc1 VM pass). The page layout test does not reach the sidebar.
struct LocalizationSidebarWidthTests {
    /// 232 sidebar - 0.5 hairline - 2×8 list inset - 2×10 row inset - 16 icon - 9 + 9 stack
    /// spacing - 4 spacer - 15 legacy scroller (a Mac with a mouse), in `Sidebar.navItem`.
    static let textWidth: CGFloat = 142.5
    /// The row's badge (mono 10 pt, two digits, 12 pt inset) and the spacing before it.
    static let badgeWidth: CGFloat = 35
    /// `Sidebar.navItem` lets a label shrink to 0.9 before it truncates.
    static let minimumScale: CGFloat = 0.9
    static let badgedTabs: Set<Tab> = [.trends, .reportHistory, .schedules]

    @MainActor
    @Test func everySidebarLabelFitsInEveryLanguage() {
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let values = Dictionary(
            LocalizationCatalogTests.catalog.map { ($0.key, $0.units) },
            uniquingKeysWith: { first, _ in first }
        )
        var tooWide: [String] = []
        for tab in Tab.allCases {
            let key = Localization.english { tab.label }
            let budget = (Self.textWidth - (Self.badgedTabs.contains(tab) ? Self.badgeWidth : 0))
                / Self.minimumScale
            var texts = [("en", key)]
            for language in LocalizationCatalogTests.languages {
                if let value = values[key]?[language]?.first?.value { texts.append((language, value)) }
            }
            for (language, text) in texts {
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                if width > budget {
                    tooWide.append("\(language) \"\(text)\" \(Int(width.rounded())) > \(Int(budget))")
                }
            }
        }
        #expect(tooWide.isEmpty, "\(tooWide.count): \(tooWide)")
    }

    /// English text to its translation per language, from the catalog.
    private static func texts(for english: String) -> [(String, String)] {
        let values = Dictionary(
            LocalizationCatalogTests.catalog.map { ($0.key, $0.units) },
            uniquingKeysWith: { first, _ in first })
        var texts = [("en", english)]
        for language in LocalizationCatalogTests.languages {
            if let value = values[english]?[language]?.first?.value { texts.append((language, value)) }
        }
        return texts
    }

    /// A group heading is one mono 10 pt semibold line with 1.2 pt tracking between 22 pt insets
    /// (`Sidebar.navSection`), under the same 15 pt legacy scroller.
    static let headingWidth: CGFloat = 232 - 0.5 - 15 - 44

    @MainActor
    @Test func everyGroupHeadingFitsInEveryLanguage() {
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
        var tooWide: [String] = []
        for group in Tab.navGroups {
            for (language, text) in Self.texts(for: Localization.english { group.label }) {
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                    + 1.2 * CGFloat(text.count)
                if width > Self.headingWidth {
                    tooWide.append("\(language) \"\(text)\" \(Int(width.rounded()))")
                }
            }
        }
        #expect(tooWide.isEmpty, "\(tooWide.count): \(tooWide)")
    }

    /// A host's segments side by side, all parts visible, must fit the page at the minimum
    /// width without `SegmentedControl` falling back to its scroller.
    @MainActor
    @Test func everyHostsSegmentsFitAtTheMinimumWidthInEveryLanguage() {
        let base = NSFont.preferredFont(forTextStyle: .callout)
        let font = NSFont.systemFont(ofSize: base.pointSize, weight: .medium)
        let budget = PageScaffold<EmptyView>.minSupportedWidth - 2 * Theme.Metrics.pagePadH
        var tooWide: [String] = []
        for host in Tab.allCases where !host.parts.isEmpty {
            let english = host.parts.map { part in
                Localization.english { PartHostView.segmentLabel(part) }
            }
            for language in ["en"] + LocalizationCatalogTests.languages {
                let labels = english.map { name in
                    Self.texts(for: name).first { $0.0 == language }?.1 ?? name
                }
                let width = labels.reduce(CGFloat(4 + labels.count - 1)) {
                    $0 + ($1 as NSString).size(withAttributes: [.font: font]).width + 24
                }
                if width > budget {
                    tooWide.append("\(host.rawValue) \(language) \(labels) \(Int(width.rounded()))")
                }
            }
        }
        #expect(tooWide.isEmpty, "\(tooWide.count): \(tooWide)")
    }
}
