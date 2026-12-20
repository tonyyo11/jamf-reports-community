import XCTest
@testable import JamfReports

final class PageTableMetricsTests: XCTestCase {

    /// A sorted header is drawn bold, so its room is more than the regular title plus the chevron.
    func testASortableHeaderIsMeasuredBold() {
        for title in ["Members", "Generated", "Veröffentlicht"] {
            let regular = PageTableMetrics.headerFit(title, min: 0, ideal: 0).ideal
            let sortable = PageTableMetrics.headerFit(title, min: 0, ideal: 0, sortable: true).ideal
            XCTAssertGreaterThan(sortable, regular + PageTableMetrics.sortIndicatorWidth, title)
        }
    }

    func testAShortListStopsAtItsRows() {
        // 32 header + 14 insets + 5 * 28 = 186, well inside a 760 pt viewport.
        XCTAssertEqual(PageTableMetrics.height(rows: 5, viewport: 760), 186)
        XCTAssertEqual(PageTableMetrics.height(rows: 0, viewport: 760), 74, "one row's height")
    }

    /// A long list is one screenful, not the 200 pt (seven rows) it was before, and not the
    /// whole list.
    func testALongListFillsTheViewportLessWhatThePageKeepsBack() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 760), 640)
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 1000), 880)
        XCTAssertGreaterThan(PageTableMetrics.height(rows: 500, viewport: 760), 200)
    }

    func testAShortViewportStillShowsAFewRows() {
        XCTAssertEqual(PageTableMetrics.height(rows: 500, viewport: 100), 32 + 14 + 3 * 28)
    }

    func testAnUnusableViewportShowsEveryRow() {
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: 0), 326)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .infinity), 326)
        XCTAssertEqual(PageTableMetrics.height(rows: 10, viewport: .nan), 326)
    }

    /// The Health Audit's six findings sat in a 264 pt table (36 pt a row plus 48), which drew
    /// a seventh, empty striped row under them.
    func testAShortListOfRichRowsStopsAtItsRows() {
        let height = PageTableMetrics.height(
            rows: 6, rowHeight: PageTableMetrics.richRowHeight, viewport: 900)
        XCTAssertEqual(height, 32 + 14 + 6 * 30)
        XCTAssertLessThan(height, 264)
    }

    /// A table wider than its card scrolls sideways, and the scroller covers the last row unless
    /// the height holds it; a table that fits keeps no such strip, which drew as an empty row.
    func testOnlyASidewaysScrollingTableLeavesRoomForTheScroller() {
        let fits = PageTableMetrics.contentHeight(rows: 4, rowHeight: 24)
        let scrolls = PageTableMetrics.contentHeight(
            rows: 4, rowHeight: 24, scrollsSideways: true)
        XCTAssertEqual(scrolls - fits, PageTableMetrics.scrollerAllowance)
        XCTAssertEqual(fits, 32 + 14 + 4 * 24)
        XCTAssertEqual(
            PageTableMetrics.height(rows: 4, rowHeight: 24, scrollsSideways: true, viewport: 900),
            scrolls)
        XCTAssertEqual(PageTableMetrics.height(rows: 4, rowHeight: 24, viewport: 900), fits)
    }

    /// Measured in renders at 640 pt (2026-12-14): the Patch Titles and Recent Activity rows.
    func testRowHeightsAreTheMeasuredOnes() {
        XCTAssertEqual(PageTableMetrics.textRowHeight, 24)
        XCTAssertEqual(PageTableMetrics.activityRowHeight, 26)
        XCTAssertEqual(PageTableMetrics.wrappedRowHeight, 42)
    }

    /// The Generated, Automation and Backups tables stop at their rows; they were fixed at 360,
    /// a floor of 200 and 390 pt and drew empty striped rows under a short list.
    func testReportScheduleAndBackupTablesStopAtTheirRows() {
        XCTAssertEqual(PageTableMetrics.reportRowHeight, 24)
        XCTAssertEqual(PageTableMetrics.backupRowHeight, 38)
        XCTAssertEqual(PageTableMetrics.scheduleRowHeight, 58)
        func height(_ rows: Int, _ rowHeight: CGFloat) -> CGFloat {
            PageTableMetrics.height(
                rows: rows, rowHeight: rowHeight, scrollsSideways: true, viewport: 900)
        }
        XCTAssertEqual(height(3, PageTableMetrics.reportRowHeight), 32 + 14 + 16 + 3 * 24)
        XCTAssertLessThan(height(3, PageTableMetrics.reportRowHeight), 360)
        XCTAssertEqual(height(1, PageTableMetrics.scheduleRowHeight), 32 + 14 + 16 + 58)
        XCTAssertLessThan(height(1, PageTableMetrics.scheduleRowHeight), 200)
        XCTAssertLessThan(height(5, PageTableMetrics.backupRowHeight), 390)
    }

    /// Devices rows hold a two-line name cell; sized at the one-line 28 the table clipped its
    /// last rows under its own scroller (6 Macs showed 4).
    func testDevicesTableHeightUsesTheTwoLineRowHeight() {
        XCTAssertEqual(PageTableMetrics.deviceRowHeight, 42)
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.deviceRowHeight, PageTableMetrics.deviceNameMinHeight + 8)
        let height = PageTableMetrics.height(
            rows: 6, rowHeight: PageTableMetrics.deviceRowHeight, viewport: 900)
        XCTAssertEqual(height, 32 + 14 + 6 * 42)
        XCTAssertGreaterThan(height, PageTableMetrics.height(rows: 6, viewport: 900))
    }

    func testTallerRowsScaleTheContentHeight() {
        XCTAssertEqual(PageTableMetrics.contentHeight(rows: 4, rowHeight: 40), 206)
    }

    /// A two-row table scrolled and clipped its first row on macOS 27.3: measured, it needs a
    /// 27 pt header, 5 pt above the first row, two 23 pt rows and 9 pt below the last. The
    /// height it is given must hold all of it.
    func testATwoRowTableHoldsItsHeaderInsetsAndRows() {
        let needed: CGFloat = 27 + 5 + 2 * 23 + 9
        XCTAssertGreaterThanOrEqual(
            PageTableMetrics.contentHeight(rows: 2, rowHeight: 23), needed)
    }

    /// The Generated table's column ideals: 777 pt with their spacing and inset, so it scrolls at
    /// the 640 pt minimum page width and not in a wide window, where its allowance was an empty
    /// band. A page at that width holds 567 pt of table once its scroller shows.
    func testTheScrollerAllowanceFollowsTheWidthTheColumnsNeed() {
        let columns: [CGFloat] = [240, 180, 44, 52, 56, 96]
        XCTAssertEqual(PageTableMetrics.columnsWidth(columns), 668 + 6 * 17 + 7)
        XCTAssertEqual(PageTableMetrics.columnsWidth([]), 0)
        XCTAssertEqual(PageTableMetrics.pageTableWidth, 640 - 2 * 28 - 17)
        XCTAssertTrue(PageTableMetrics.scrollsSideways(columns: columns, width: 640))
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: columns, width: 1_000))
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: columns, width: 0), "unmeasured")
        XCTAssertFalse(PageTableMetrics.scrollsSideways(columns: [], width: 640))
    }

    /// The ranges were set for the English titles and stay; a longer title widens every bound
    /// to the width it needs, so no column ends a header in an ellipsis.
    func testAHeaderFitLeavesEnglishAloneAndWidensALongTitle() {
        let english = PageTableMetrics.headerFit("Released", min: 58, ideal: 62, max: 70)
        // What the title needs is a font measurement; each bound is the larger of it and the
        // range's own value.
        let needed = PageTableMetrics.headerFit("Released", min: 0, ideal: 0).ideal
        XCTAssertEqual(english.min, max(58, needed))
        XCTAssertEqual(english.ideal, max(62, needed))
        XCTAssertEqual(english.max, max(70, needed))
        let german = PageTableMetrics.headerFit("Veröffentlicht", min: 58, ideal: 62, max: 70)
        XCTAssertGreaterThan(german.ideal, 62)
        XCTAssertGreaterThanOrEqual(german.min, german.ideal)
        XCTAssertEqual(german.max, german.ideal)
        XCTAssertNil(PageTableMetrics.headerFit("Veröffentlicht", min: 58, ideal: 62).max)
    }

    /// A catalog value in `language`, or the English key.
    static func translated(_ key: String, _ language: String) -> String {
        LocalizationCatalogTests.catalog.first { $0.key == key }?.units[language]?.first?.value ?? key
    }

    static var languages: [String] {
        ["en"] + (LocalizationCatalogTests.catalog.first { $0.key == "Critical" }?.units.keys
            .sorted() ?? [])
    }

    /// Audit's Severity held its English 72 pt, so French "AVERTISSEMENT" drew over Category
    /// and German "Schweregrad" lost its tail. In every language, with and without
    /// Differentiate Without Color, Severity holds its widest pill and its title, and
    /// Recommendation takes what is left, so the findings table still fills the page exactly.
    func testAuditSeverityHoldsItsPillsAndTitleInEveryLanguage() {
        XCTAssertGreaterThan(Self.languages.count, 6, "the catalog read found no translations")
        // Under test `L` is English, so these are the catalog keys the pills show.
        let keys = ManagementDetail.findingSeverityLabels
        XCTAssertEqual(keys, ["Critical", "Warning", "Info", "OK"])
        for raw in ["CRITICAL", "WARNING", "INFO", "OK", "warning", "info"] {
            XCTAssertTrue(keys.contains(ManagementDetail.severityValue(raw)), raw)
        }
        let english = AuditView.findingWidths(differentiate: false)
        XCTAssertGreaterThanOrEqual(english.severity, 72, "English keeps its floor")
        XCTAssertGreaterThanOrEqual(english.severity, PageTableMetrics.pillWidth(keys))
        XCTAssertGreaterThanOrEqual(english.finding, AuditView.findingMinWidth())
        XCTAssertGreaterThanOrEqual(
            english.recommendation,
            PageTableMetrics.headerFit("Recommendation", min: 0, ideal: 0).ideal,
            "English holds its header whole")
        // Severity, Category and Affected each keep their bold title and its sort chevron, and
        // Recommendation its title, so at the narrowest window Finding's 110 pt floor leaves
        // English 16 pt over the width `pageTableWidth` models: with scroll bars always showing
        // the table scrolls sideways there, as in the longest languages, rather than break a
        // finding's name inside a word (94 pt did).
        let englishTotal = PageTableMetrics.columnsWidth([
            english.finding, english.severity, english.category, english.affected, 28,
            english.recommendation])
        XCTAssertEqual(english.finding, AuditView.findingMinWidth())
        XCTAssertEqual(AuditView.findingMinWidth(), 110, "English keeps the 110 pt floor")
        XCTAssertEqual(englishTotal, PageTableMetrics.pageTableWidth + 16)
        XCTAssertTrue(PageTableMetrics.scrollsSideways(
            columns: [english.finding, english.severity, english.category, english.affected, 28,
                      english.recommendation],
            width: PageTableMetrics.pageTableWidth), "the height then keeps the scroller's room")
        for language in Self.languages {
            let labels = keys.map { Self.translated($0, language) }
            let title = Self.translated("Severity", language)
            for differentiate in [false, true] {
                let recommendationTitle = PageTableMetrics.headerFit(
                    Self.translated("Recommendation", language), min: 0, ideal: 0).ideal
                let findingTitle = Self.translated("Finding", language)
                let widths = AuditView.findingWidths(
                    severities: labels, findingTitle: findingTitle, title: title,
                    categoryTitle: Self.translated("Category", language),
                    affectedTitle: Self.translated("Affected", language),
                    recommendationTitle: Self.translated("Recommendation", language),
                    differentiate: differentiate)
                let tag = "\(language) \(differentiate)"
                XCTAssertGreaterThanOrEqual(
                    widths.severity,
                    PageTableMetrics.pillWidth(labels, glyph: differentiate), tag)
                XCTAssertGreaterThanOrEqual(
                    widths.severity,
                    PageTableMetrics.headerFit(title, min: 0, ideal: 0, sortable: true).ideal, tag)
                // No header is cut: each column holds its title, and Finding gives up width
                // only down to its 110 pt minimum.
                XCTAssertGreaterThanOrEqual(widths.recommendation, recommendationTitle, tag)
                XCTAssertGreaterThanOrEqual(
                    widths.category,
                    PageTableMetrics.headerFit(
                        Self.translated("Category", language), min: 0, ideal: 0,
                        sortable: true).ideal, tag)
                XCTAssertGreaterThanOrEqual(
                    widths.affected,
                    PageTableMetrics.headerFit(
                        Self.translated("Affected", language), min: 0, ideal: 0,
                        sortable: true).ideal, tag)
                // Finding's bold title and chevron fit even where 110 pt does not hold them.
                XCTAssertGreaterThanOrEqual(
                    widths.finding,
                    PageTableMetrics.headerFit(
                        findingTitle, min: 0, ideal: 0, sortable: true).ideal, tag)
                XCTAssertGreaterThanOrEqual(
                    widths.finding, AuditView.findingMinWidth(title: findingTitle), tag)
                XCTAssertLessThanOrEqual(widths.finding, 130, tag)
                // The ideals fill the page exactly, or are wider (and the table scrolls
                // sideways) only when Finding is already at its minimum.
                let total = PageTableMetrics.columnsWidth([
                    widths.finding, widths.severity, widths.category, widths.affected, 28,
                    widths.recommendation])
                XCTAssertGreaterThanOrEqual(total, PageTableMetrics.pageTableWidth, tag)
                if widths.finding > AuditView.findingMinWidth(title: findingTitle) {
                    XCTAssertEqual(total, PageTableMetrics.pageTableWidth, tag)
                }
                let type = AuditView.groupTypeWidth(
                    labels: ["Static", "Smart"].map { Self.translated($0, language) },
                    title: Self.translated("Type", language), differentiate: differentiate)
                XCTAssertGreaterThanOrEqual(type, PageTableMetrics.pillWidth(
                    ["Static", "Smart"].map { Self.translated($0, language) },
                    glyph: differentiate), tag)
                XCTAssertGreaterThanOrEqual(type, PageTableMetrics.headerFit(
                    Self.translated("Type", language), min: 0, ideal: 0, sortable: true).ideal, tag)
                let counts = AuditView.hygieneCountWidths(
                    idTitle: Self.translated("ID", language),
                    membersTitle: Self.translated("Members", language))
                let membersTitle = Self.translated("Members", language)
                XCTAssertGreaterThanOrEqual(
                    PageTableMetrics.headerFit(membersTitle, min: 0, ideal: 0, sortable: true)
                        .ideal,
                    PageTableMetrics.headerFit(membersTitle, min: 0, ideal: 0).ideal
                        + PageTableMetrics.sortIndicatorWidth, tag)
                XCTAssertGreaterThanOrEqual(counts.members, PageTableMetrics.headerFit(
                    membersTitle, min: 0, ideal: 0, sortable: true).ideal, tag)
                XCTAssertGreaterThanOrEqual(counts.id, 44, tag)
                print("width \(tag) finding \(widths.finding) severity \(widths.severity) "
                      + "recommendation \(widths.recommendation) "
                      + "(title \(recommendationTitle)) total \(total) type \(type)")
            }
        }
    }

    /// Overview's Failed Rules was 44, the width of English "PASS"; German "BESTANDEN" ran over
    /// Last Seen. It holds its pill in every language, and Device gives up the width once the
    /// seven columns' 33 pt of slack is spent, so the table never scrolls sideways.
    func testOverviewFailedRulesHoldsItsPassPillInEveryLanguage() {
        let english = OverviewView.recentWidths(differentiate: false)
        XCTAssertGreaterThanOrEqual(english.failedRules, 44, "English keeps its floor")
        XCTAssertGreaterThanOrEqual(english.failedRules, PageTableMetrics.pillWidth(["PASS"]))
        XCTAssertEqual(
            english.device,
            min(84, PageTableMetrics.pageTableWidth
                - PageTableMetrics.columnsWidth(
                    [0, 80, 48, 56, 28, english.failedRules, english.lastSeen])))
        for language in Self.languages {
            let pass = Self.translated("PASS", language)
            for differentiate in [false, true] {
                let widths = OverviewView.recentWidths(pass: pass, differentiate: differentiate)
                let tag = "\(language) \(differentiate)"
                XCTAssertGreaterThanOrEqual(
                    widths.failedRules, PageTableMetrics.pillWidth([pass], glyph: differentiate),
                    tag)
                XCTAssertLessThanOrEqual(
                    PageTableMetrics.columnsWidth(
                        [widths.device, 80, 48, 56, 28, widths.failedRules, widths.lastSeen]),
                    PageTableMetrics.pageTableWidth, tag)
                print("width \(tag) failedRules \(widths.failedRules) device \(widths.device)")
            }
        }
    }

    /// The row gutters (Management, Server and Deployment health, Contact gap, Mobile Devices,
    /// Command health, Config Doctor) keep English's 86 pt and widen for a longer pill.
    func testAPillGutterKeepsItsEnglishFloorAndWidensForALongerPill() {
        let labels = ManagementDetail.findingSeverityLabels
        for glyph in [false, true] {
            XCTAssertEqual(
                PageTableMetrics.pillColumn(labels, floor: 86, glyph: glyph),
                max(86, PageTableMetrics.pillWidth(labels, glyph: glyph)), "glyph \(glyph)")
        }
        // "CRITICAL" with its glyph overran the 86 pt gutter; the glyph is part of the width.
        XCTAssertGreaterThan(
            PageTableMetrics.pillWidth(labels, glyph: true), PageTableMetrics.pillWidth(labels))
        let french = ["GAP", "WARNING"].map { Self.translated($0, "fr") }
        XCTAssertEqual(french[1], "AVERTISSEMENT")
        for differentiate in [false, true] {
            let gutter = PageTableMetrics.pillColumn(french, floor: 86, glyph: differentiate)
            XCTAssertGreaterThan(gutter, 86)
            XCTAssertEqual(gutter, PageTableMetrics.pillWidth(french, glyph: differentiate))
        }
        XCTAssertGreaterThan(
            PageTableMetrics.pillWidth(["OK"], icons: ["arrow.triangle.2.circlepath"]),
            PageTableMetrics.pillWidth(["OK"]), "an icon pill counts its icon")
    }

    /// Groups Status shows Empty and Unused side by side in 120 pt; Brazilian "VAZIO" and
    /// "NÃO UTILIZADO" ran past it. Protect's alert Status kept 128 for English "AUTO
    /// RESOLVED", and Brazilian "RESOLVIDO AUTOMATICAMENTE" ran into Created.
    func testGroupsStatusAndProtectAlertPillsFitInEveryLanguage() {
        XCTAssertGreaterThanOrEqual(
            GroupsView.statusWidth(differentiate: false), 120, "English keeps its floor")
        let english = ProtectView.alertPillWidths()
        XCTAssertGreaterThanOrEqual(english.severity, 124)
        XCTAssertGreaterThanOrEqual(english.status, 128)
        let statusKeys = ["Unknown", "New", "In Progress", "Resolved", "Auto Resolved"]
        XCTAssertEqual(
            [nil, "new", "inprogress", "resolved", "autoresolved"].map(ProtectView.statusLabel),
            statusKeys)
        let severityKeys = ["High", "Medium", "Low", "Informational", "Unknown"]
        for language in Self.languages {
            let empty = Self.translated("Empty", language)
            let unused = Self.translated("Unused", language)
            for differentiate in [false, true] {
                XCTAssertGreaterThanOrEqual(
                    GroupsView.statusWidth(
                        empty: empty, unused: unused, differentiate: differentiate),
                    PageTableMetrics.pillWidth([empty], glyph: differentiate) + 4
                        + PageTableMetrics.pillWidth([unused]), language)
            }
            let severities = severityKeys.map { Self.translated($0, language) }
            let statuses = statusKeys.map { Self.translated($0, language) }
            let widths = ProtectView.alertPillWidths(severities: severities, statuses: statuses)
            XCTAssertGreaterThanOrEqual(
                widths.severity, PageTableMetrics.pillWidth(severities, glyph: true), language)
            XCTAssertGreaterThanOrEqual(
                widths.status, PageTableMetrics.pillWidth(statuses, glyph: true), language)
            let status = GroupsView.statusWidth(empty: empty, unused: unused, differentiate: true)
            print("width \(language) groupsStatus \(status) protect \(widths)")
        }
    }

    /// Protect's computers grid kept 92, 56 and 88 pt for English, so Spanish "SIN CONEXIÓN"
    /// overran Connection. Each column holds its widest pill in every language, with the glyph
    /// Differentiate Without Color adds, and the Schedules Last Run column holds its title.
    @MainActor func testProtectComputerPillsAndScheduleLastRunFitInEveryLanguage() {
        let english = ProtectView.computerPillWidths()
        XCTAssertGreaterThanOrEqual(english.web, 92, "English keeps its floors")
        XCTAssertGreaterThanOrEqual(english.fullDiskAccess, 56)
        XCTAssertGreaterThanOrEqual(english.connection, 88)
        let englishText = ProtectView.computerTextWidths(pills: english)
        XCTAssertEqual(englishText.computer, 140, "English keeps its widths")
        XCTAssertEqual(englishText.plan, 80)
        // Under the plan the agent line began at 232 pt and ended 11 pt past the card (531).
        let card = PageTableMetrics.pageTableWidth - 2 * Theme.Metrics.cardPad
        XCTAssertGreaterThan(englishText.computer + englishText.plan + 12 + 310, card)
        XCTAssertEqual(ProtectView.computerAgentIndent(text: englishText), card - 310)
        for language in Self.languages {
            func words(_ keys: [String]) -> [String] { keys.map { Self.translated($0, language) } }
            let web = words(["Active", "Inactive", "Unknown"])
            let fda = words(["Yes", "No", "Unknown"])
            let connection = words(["Online", "Offline"])
            let widths = ProtectView.computerPillWidths(
                web: web, fullDiskAccess: fda, connection: connection)
            XCTAssertGreaterThanOrEqual(
                widths.web, PageTableMetrics.pillWidth(web, glyph: true), language)
            XCTAssertGreaterThanOrEqual(
                widths.fullDiskAccess, PageTableMetrics.pillWidth(fda, glyph: true), language)
            XCTAssertGreaterThanOrEqual(
                widths.connection, PageTableMetrics.pillWidth(connection, glyph: true), language)
            let text = ProtectView.computerTextWidths(pills: widths)
            let identity = text.computer + text.plan + widths.web + widths.fullDiskAccess
                + widths.connection + 48
            let card = PageTableMetrics.pageTableWidth - 2 * Theme.Metrics.cardPad
            XCTAssertLessThanOrEqual(identity, card, "\(language): the identity line fits")
            XCTAssertGreaterThanOrEqual(text.computer, 72, language)
            XCTAssertGreaterThanOrEqual(text.plan, 56, language)
            // The agent line under it: its 310 pt end inside the card, whatever the pills took.
            let agent = ProtectView.computerAgentWidths
            let agentWidth = agent.lastConnection + agent.signatures + agent.lastDisconnection + 24
            XCTAssertEqual(agentWidth, 310)
            let indent = ProtectView.computerAgentIndent(text: text)
            XCTAssertLessThanOrEqual(indent + agentWidth, card, "\(language): the agent line fits")
            XCTAssertGreaterThanOrEqual(indent, 0, language)
            print("width \(language) protectComputers \(widths) text \(text) "
                  + "identityRow \(identity) of \(card)")
            let title = Self.translated("Last Run", language)
            XCTAssertGreaterThanOrEqual(
                SchedulesView.lastRunWidth(title: title),
                PageTableMetrics.headerFit(title, min: 0, ideal: 0, sortable: true).ideal, language)
            XCTAssertGreaterThanOrEqual(SchedulesView.lastRunWidth(title: title), 104, language)
        }
    }
}
