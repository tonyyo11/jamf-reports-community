# Accessibility

Jamf Reports has two surfaces people read: the macOS app and the reports it writes (the HTML
report, its PDF, and the Excel workbook). This page says what each one supports today, what it
does not, and how to tell us about a barrier.

## Goals

- **The app:** every screen works with VoiceOver and the keyboard, follows the system's Reduce
  Motion, Increase Contrast and Reduce Transparency settings, and never uses color as the only
  way to show a status.
- **The reports:** a report can be read with a screen reader and the keyboard in a current
  browser, and its charts have a text equivalent.
- We work toward WCAG 2.2 Level AA for both. Nobody has audited the project for conformance,
  so this is a target, and this page makes no conformance claim.

## What is supported

"Tested" means a test in the suite fails when the behaviour breaks. "In code" means the
behaviour is there but nothing checks it automatically.

### macOS app (macOS Sequoia 15 or later)

| Setting or tool | Status |
|---|---|
| VoiceOver labels on tiles, status pills, icon-only buttons and the workspace chip | Tested (`AccessibilitySweepTests`) |
| VoiceOver chart navigation: trend, multi-series, donut, bar and stacked-bar charts carry an `AXChartDescriptor` with a spoken summary | Tested for the descriptors; the wiring on each chart is in code |
| Stat tiles say the direction of a change and whether it is better or worse, not only by color | Tested |
| Reduce Motion: animations routed through the motion helper turn off | Tested |
| Differentiate Without Color: status dots (AI insight bullets, Health Audit tiles, connections, the workspace chip) become different shapes, and pills gain a shape beside their text; the AI insight and connection dots are also spoken | Tested (`AccessibilityModesTests`) |
| Keyboard: menu shortcuts, ⌘[ and ⌘] to move between screens; no two shortcuts share a key, and each posts the notification its menu item names | Tested (`AppShortcut`) |
| Larger text: text uses the semantic styles in `Theme.Fonts`; the Overview was checked at the largest size | The mapping from size to text style is tested; that text grows is in code (see below) |
| Increase Contrast: secondary text, borders and pill fills use stronger colors | Tested (`ThemeContrastAccessorTests`, `Pill.backgroundOpacity`) |
| Reduce Transparency: glass surfaces fall back to solid backgrounds, also on macOS 26 | Tested (`GlassSurfaceKind`) |
| Icons beside text or inside a labelled control are hidden from VoiceOver | Tested against the views' source (`IconAccessibilityTests`), for the screens it lists (Schedules, Data Sources and its Source timing card, Backups, Config) |
| Text contrast: the ratio of each text color against the dark surfaces is recorded in `ThemeSemanticTokens.swift` | In code |
| Sortable tables (Devices, Policies, Groups, Reports, Automation schedules, Health Audit, School ADE): a cell with no value shows a dash and VoiceOver says "Not available", or "None" where nothing is set | In code (`TableCellText`, `spokenDash`) |

### HTML report and PDF

| Feature | Status |
|---|---|
| Page language set, "Skip to main content" link, theme switch that reports its state (`aria-pressed`) | Tested (`HtmlReportAccessibilityTests`) |
| Table header cells carry `scope="col"` and every table has a `<caption>` (hidden on screen) | Tested |
| The two history charts have a label naming their series and dates, and their values as a table | Tested |
| Animations stop under `prefers-reduced-motion`; a `prefers-contrast` style darkens secondary text and borders | Tested |
| Section groups are `<details>`/`<summary>`, so they open and close from the keyboard | In code |
| Bar charts are HTML with a spoken label per bar; no chart needs a canvas or a script | In code |
| Printing or saving to PDF opens every section first | In code |

## Appearance

The app is dark only and does not follow a light system appearance. This is a decision
(2026-12-06), not an oversight: every color in the app is a fixed dark value, and a light
appearance would need adaptive color tokens and a visual pass over every screen in both
schemes. The HTML report has a light and a dark theme. If you need a light app, say so in an
issue.

## Known limitations

Each is an item in the Accessibility section of epic
[#421](https://github.com/tonyyo11/jamf-reports-community/issues/421). If one blocks you, say
so there or open an issue.

- **App:** a colored bar that shows a level (the Health Audit's "Affected" bar, compliance and
  policy bars) is colored by severity and carries its number, not a status word. Chart series
  are told apart by color.
- **App:** the sortable tables sort by clicking a column heading, the system table's own header,
  which VoiceOver announces as sortable. No second control sorts them, and nothing here checks
  that VoiceOver or Full Keyboard Access reaches a heading and reads its direction: that needs a
  person with VoiceOver on a Mac. The sort order is read from the table's stored sort, which the
  tests cover.
- **App:** SwiftUI views hosted in a unit test expose no labels to the accessibility API, so
  nothing checks a screen's spoken output end to end. `IconAccessibilityTests` reads the source of
  the screens it lists; an icon on another screen is not checked until someone adds a row.
- **App:** that text grows with a larger text size is not tested: a hosted label did not change
  height under a larger Dynamic Type size on macOS 27.
- **HTML report:** the embedded jamf-cli dashboard is jamf-cli's own page, shown in a frame;
  this project does not control its markup.
- **PDF:** WebKit prints the report as an untagged PDF: no structure tree, no language and no
  title. Checked on macOS 27.2 through `PDFExporter`. WebKit's print path has no option to tag,
  and the tagging API Apple added in macOS 27 (`CGPDFStructureElement`) has the caller add
  structure elements to a drawing context one by one, so using it would mean laying the report
  out ourselves, and the app runs on macOS 15. The HTML report is
  the accessible format; the PDF is a print copy.
- **Workbook:** chart images in the Excel workbook have no alternative text.

## Report a barrier

Open a [GitHub issue](https://github.com/tonyyo11/jamf-reports-community/issues/new/choose)
and say what you were trying to do, where you got stuck, and which assistive technology or
setting you use, if you want to. You do not need to tell us about any disability, and you do
not need to attach screenshots. If you can, put "Accessibility" in the title; the issue then
gets the `accessibility` label.

## What happens next

The project has one maintainer, working on it in their own time. Each accessibility issue is
read, labelled and answered, and you will hear whether and when a fix is planned. There is no
guaranteed response time.

## For contributors and coding agents

- A new or changed view keeps `app/Tests/JamfReportsTests/AccessibilitySweepTests.swift` and
  `IconAccessibilityTests.swift` passing, and adds a test there when it adds a spoken label or
  chart descriptor.
- An icon that carries meaning gets `.accessibilityLabel`; a decorative one gets
  `.accessibilityHidden(true)`. Status uses words as well as color.
- Charts use the descriptors in `app/Sources/JamfReports/Theme/AccessibilityDescriptors.swift`.
- Animations go through the Reduce Motion helper (`Animation.resolved(_:reduceMotion:)`).
- HTML report markup keeps the page language, the skip link and a text label on every chart.

## Owner

Maintained by Tony Young (tonyyo11 on GitHub). Last reviewed 2026-11-29.
