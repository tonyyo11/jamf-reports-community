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
  `maxSummaryFileBytes`. Both refuse a linked file, and the timeline read stays inside the data
  folder (`inside:`) and refuses a linked `summaries` folder
  (`FileSystemHelpers.snapshotFolderEntries`).
- **Spellings:** it accepts snake_case keys. `DailySummary` decodes camelCase only, so a summary
  in snake_case shows in the timeline and nowhere else.

## Decision

Replace the body of `loadSummarySnapshots` with `SummaryJSONParser.parseDirectory`-style reads of
`DailySummary` (one file at a time with `SummaryJSONParser.parse`, counting the failures in the
section, since `parseDirectory` returns no skipped count; one bad file is still a `skipped` count
and not a failed section), and build each `SummarySnapshot` from `DailySummary` fields. Keep the
section's output as it is: same columns, same order, same `skipped` wording.

- The read stays confined to the data folder and refuses a linked `summaries` folder, as the
  timeline read does today and as the Trends read does. Moving onto the parser must not loosen
  either; the tests below cover each refusal.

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
- A linked file and a file outside the data folder are skipped and counted; a linked `summaries`
  folder gives no snapshots.
- The section's HTML for the committed fixtures is byte-identical before and after: generate the
  report at both refs and compare the timeline section's text directly. `format-diff` compares
  headings, not the section's body, so it cannot show this.

## Class sweep

The one-line grep `rg -n 'JSONSerialization.jsonObject' app/Sources | rg -i summar` misses a
reader whose line does not say "summary" (the variable is `data` or `existingData`), so it lists
none of the siblings below. Search with context instead:
`rg -n -B8 'JSONSerialization\.jsonObject' app/Sources | rg -i 'summary_|summaries'`.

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

Not in the class: `ReportLibrary.scheduledFiles` reads a status file, not a summary.
