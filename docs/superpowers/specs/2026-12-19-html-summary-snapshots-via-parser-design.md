# The HTML timeline reads summaries through the summary parser

Status: design, not built. `HtmlReport` and `SummaryJSONParser` are held by the summary writer
and history round; build this after it merges.

## Problem

`HtmlReport.loadSummarySnapshots` (the timeline section) opens each `summary_*.json` itself,
reads a few keys with its own `JSONSerialization` code (camelCase or snake_case spellings, its own
number rules, its own date string) and builds a `SummarySnapshot`. Everything else that reads a
summary goes through `SummaryJSONParser`: size limit, number-range checks, the recorded scope
(`RecordedFleetScope`), and the rules for which fields exist in which summary version. A rule
changed there is not changed here. This is the "one parser" class: a second reader of the same
file kind with its own rules.

What it already does differently:

- **Scope:** it reads only `fleetScope.macsLeftOut` as an `Int`. The parser reads the whole
  recorded scope (`RecordedFleetScope`: the basis, the left-out counts, the sources it could not
  read).
- **Numbers:** its rule is "a Double that fits `Int`"; the parser rejects a number past
  `maxSummaryNumber` and fails the file.
- **Dates:** the timeline trusts the `date` inside the file. The parser drops a file whose body
  date is not the day its name says, and one dated past tomorrow.
- **Size:** it reads with `BoundedFile.readLogged` and the default limit; the parser reads with
  `maxSummaryFileBytes`. Both refuse a linked file. The timeline read opens each file from
  `summariesRoot` (`BoundedFile.readLogged(url, inside: summariesRoot)`), the folder above the
  fixed components of the summaries folder (`HtmlReport.summariesFolder` returns the two
  together), and it refuses a linked `summaries` folder (`FileManager.snapshotFolderEntries`).
- **Spellings:** it accepts snake_case keys. `DailySummary` decodes camelCase only, so a summary
  in snake_case shows in the timeline and nowhere else.

## Decision

Replace the body of `loadSummarySnapshots` with `SummaryJSONParser.parseDirectory`-style reads of
`DailySummary` (one file at a time with `SummaryJSONParser.parse(_:inside:)`, counting the
failures in the section, since `parseDirectory` returns no skipped count; one bad file is still a
`skipped` count and not a failed section), and build each `SummarySnapshot` from `DailySummary`
fields. Keep the section's output as it is: same columns, same order, same `skipped` wording.

`parse(_ url: URL, inside root: URL? = nil)` reads at most `maxSummaryFileBytes`, refuses a link
at the file's name, and with a `root` follows no link between `root` and the file. The default
`root` is nil, which confines nothing, so the HTML read must pass `summariesRoot` itself.

- The read stays confined as it is today, and moving onto the parser must not loosen it. The
  summaries folder and its root come from `HtmlReport.summariesFolder`; the listing is
  `FileManager.snapshotFolderEntries`, which gives nothing for a linked `summaries` folder, as the
  Trends read does; each file is opened with `parse(url, inside: summariesRoot)`. The root is the
  folder above the fixed components of the summaries folder, not the data folder: the summaries
  sit beside the data folder, in `<workspace>/snapshots/summaries` unless
  `charts.historical_csv_dir` says otherwise, so `inside:` the data folder would refuse every
  file. The tests below cover each refusal.

- The snake_case spellings: its own comment says both writers emit camelCase, so they are
  defensive. Drop them, and say so in the CHANGELOG, rather than teach `DailySummary` a second
  spelling.
- `macsLeftOut` comes from the recorded scope, so a summary with an unreadable scope shows no
  left-out figure instead of a made-up zero.

## Cases and tests

- The existing timeline tests (camelCase, snake_case, skipped counts, ordering) pass unchanged
  or change with a stated reason.
- A summary with a number past the parser's range is skipped and counted, not truncated.
- A body dated another day than its file name, or past tomorrow, is skipped.
- A summary with an unreadable recorded scope shows no left-out figure.
- A file past `maxSummaryFileBytes` is skipped and counted.
- A linked file, and a file reached through a link below `summariesRoot`, are skipped and counted;
  a linked `summaries` folder gives no snapshots.
- The section's HTML for the committed fixtures is byte-identical before and after: generate the
  report at both refs and compare the timeline section's text directly. `format-diff` compares
  headings, not the section's body, so it cannot show this.

## Class sweep

The one-line grep `rg -n 'JSONSerialization.jsonObject' app/Sources | rg -i summar` misses a
reader whose line does not say "summary" (the variable is `data` or `existingData`), so it lists
none of the siblings below. Search with context instead, files first, because a filter on the output drops the parse
lines themselves (they do not say "summary"):
`rg -l 'summary_|summaries' app/Sources | xargs rg -n -B8 'JSONSerialization\.jsonObject'`.
It finds the HTML read through `summariesRoot` on the line above the call, so a rename would
hide it; the list below names each site, and a new hit is a site to add to it. The file filter
is wide: it also reaches files that only mention a summary elsewhere, so read each hit and add
it to the list when it parses a `summary_*.json`. The sites known at the time of writing are in
`HtmlReport+Sections.swift`, `ReportEngine.swift`, `ReportEngine+StaleBackfill.swift`,
`ReportLibrary.swift` and `DiagnosticBundleService.swift`.

Readers of a `summary_*.json` that parse it by hand, each to move onto the parser in the same
change or to leave with a reason:

- `HtmlReport+Sections.swift` `loadSummarySnapshots`: the site this spec moves.
- `ReportEngine.swift`, the same-day check before a rebuild and the "already collected today"
  check in the collect path: each tests only that `date`, `totalDevices` and `source` exist, so a
  file the parser would refuse still counts as a valid same-day summary. Move onto the parser's
  own validity.
- `ReportLibrary.deviceCount(forReportURL:…)`: reads `totalDevices` from the file named by a
  report's date. Move.
- `ReportEngine+StaleBackfill.swift` `patchSummary`: patches two keys in place and writes the file
  back, so it must keep the file's other keys as they are. Leave, and say so in the code comment.
- `DiagnosticBundleService.swift` `collectSummaries`: reads each summary as a generic JSON value
  (a link and a file past `maxSummaryFileBytes` are already refused), redacts every value in it
  and stages that value in the bundle. Leave: the bundle carries what is on disk, so a summary
  the app reads wrongly can still be looked at, and a decode into `DailySummary` would keep only
  the keys the struct knows and refuse a file the parser rejects, which is the file someone
  debugging a bad summary needs to see.

Not in the class: `ReportLibrary.scheduledFiles` reads a status file, not a summary.
