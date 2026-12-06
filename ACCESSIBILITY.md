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
| Keyboard: menu shortcuts, ⌘[ and ⌘] to move between screens | In code |
| Larger text: text uses the semantic styles in `Theme.Fonts`; the Overview was checked at the largest size | In code |
| Increase Contrast: secondary text and borders use stronger colors | In code |
| Reduce Transparency: glass surfaces fall back to solid backgrounds | In code |
| Text contrast: the ratio of each text color against the dark surfaces is recorded in `ThemeSemanticTokens.swift` | In code |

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

## Known limitations

Each is an item in the Accessibility section of epic
[#421](https://github.com/tonyyo11/jamf-reports-community/issues/421). If one blocks you, say
so there or open an issue.

- **App:** the Differentiate Without Color setting is not read. Status is spoken in words
  where the tests above cover it, but not every colored mark has a text label.
- **App:** the app is dark only and does not follow a light system appearance.
- **App:** most of the support above has no automated check, and the icon decision table in
  `IconAccessibilityTests` documents choices rather than inspecting the views.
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
