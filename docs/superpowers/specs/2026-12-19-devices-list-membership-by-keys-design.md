# Every per-row Mac site takes its left-out Macs from the summary's keys

Status: design, revised 2026-12-19 after the second plan review, not built. It writes against
`DeviceInventoryService`, `FleetDeviceStore` and `OverviewLiveData` after the screens lane's stack
has merged, which edits `cachedComputerRecordsSplit`, `readJamfPro` and the Overview partition.

Decision, 2026-12-19: the owner chose option A, that the screens follow the summary on Macs with a
repeated serial. The cases in the table below are what the owner was shown; no stored history
changes. The build is round four's first item and starts when the screens lane's stack has merged.

**What moves, in one sentence.** Nothing moves where every Mac has one Jamf record and one
compliance row, and a re-enrolled Mac (two Jamf records on one serial, the same name, a compliance
row for each) does not move either; a Mac moves only when the lists are out of step, as the table
below shows: one compliance row for two Jamf records, two compliance rows for one record, two
records with different names, a repeated computers row, or a row with no Jamf ID.

## Problem

The summary, the Fleet Drift tab, the change counts and the Protect inventory decide which Macs
`devices.exclude_unmanaged` leaves out with one rule: `UnmanagedKeys`, built from the `computers`
rows and the newest `device-compliance` rows. The sites below decide Mac by Mac from the managed
text of the Devices record (`DeviceRecordMerger`), which is a second rule for the same question:

| Site | What it decides |
|---|---|
| `StaleDeviceService.snapshot(from:)`, `partition` | the Outreach tiers and `macsLeftOut` |
| `OverviewLiveData` recent-devices block, `partition` | the "of N Macs" table |
| `FleetDeviceStore.staleWithoutBinaryCount()` | the no-binary stale count |
| `FleetDeviceStore.noBinaryMacs(in:records:...)` | the Fleet no-binary band counts |
| `FleetScope.keptPredicate` over `FleetDevice.readings[.managed]` | the Devices list, every count that opens it, the CSV export, `FleetScopeNote+Text` |
| `DemoData+FleetScope.makeScopedFleet`, `partition` | the demo's Outreach records |

`SnapshotFleetDrift.kept(_ snapshot:, _:)` is already routed (it filters by the keys `decode`
built); its by-flag `kept(rows, scope)` is the fallback for a day with no keys and stays. The
fourth caller of `DeviceInventoryService.load`, the Audit's contact-gap list and `ManagementCard`,
reads every Mac by design (`ManagementCard.swift:111`) and is not a site.

The two rules read different identifiers and join differently:

- `UnmanagedKeys` places a Mac by its own Jamf ID (`id` or `general.id`) or a serial no other Mac
  shares (`hardware.serialNumber` or `general.serialNumber`), takes a compliance flag only by
  `row["serial"]` and only when no other compliance row has that serial, and keeps a Mac it
  cannot place (`result` is `.unmatched`) whatever its flag says.
- The record merge joins a compliance row to a Mac by any identifier (`serial` or `serial_number`,
  Jamf ID, `jamf_id`, name), folds rows that join into one record and keeps the first flag it
  saw (`DeviceInventoryRecord.merge`, `firstNonEmpty`), and leaves a compliance row out when two
  Macs fit it and the name does not choose (`Placement.leaveOut`).

## Every case in which a count or a list moves

Proven at `0559ef2f` by a throwaway test (filtered run, exit 0, not committed) that loads each
fixture through `DeviceInventoryService.load` and compares `keeps(managedText:)` on each record with
`keeps(jamfID:serial:keys:)` on the keys `FleetScope.unmanagedKeys` builds from the same rows; the
scenarios become committed tests, below. The computers rows have the `computers-list` shape:
`general.id`, `general.name`, `hardware.serialNumber` and no flag of their own, as the app collects
them. A compliance row carries no Jamf ID (`DeviceComplianceRow`: current jamf-cli rows do not),
so a row joins a record by serial and, when two records fit, by name (`DeviceRecordMerger`:
`.leaveOut` when the name does not pick exactly one). "Proven" below is that run; "read" is the
code, not run.

| # | Data | Today | After | Ordinary jamf-cli data? |
|---|---|---|---|---|
| S1 | Each Mac has one record with its own ID, a serial no other row shares, and one compliance row | by flag | same | the common case; nothing moves (proven) |
| S1b | The serial differs only in case or spaces between the two files | by flag | same | nothing moves (proven) |
| S1c | A record's own flag is set (with or without a compliance row saying the opposite) | own flag | same | nothing moves (proven) |
| S2 | One record, two compliance rows on its serial, the first unmanaged (same name or not) | out | kept | the compliance list is newer than the computers list and holds a second record (proven) |
| S3 | Two records (own IDs) on one serial, one compliance row, unmanaged | same name (a re-enrolled Mac): both kept. Different names, the row naming one: that one out, the other kept. The row naming neither: both kept | both out | the compliance list has one row for two records (proven) |
| S4 | Two records (own IDs) on one serial, a compliance row for each, both unmanaged | same name (a re-enrolled Mac): both kept, also with flags (unmanaged, managed). Different names: both out | both kept | moves only with different names (proven); the same-name re-enrolled Mac does not move |
| S5 | Compliance rows only, two on one serial, unmanaged (same name or not) | out | kept | a compliance row with no computers row, twice (proven) |
| S6 | A compliance row only, unique serial, unmanaged | out | out | nothing moves (proven) |
| S7 | A computers row with no Jamf ID and no serial, or a serial another row shares; its own flag unmanaged | out | kept | no: jamf-cli rows carry an ID; an export without one (proven) |
| S8 | The same Mac twice in the computers file (same ID and serial), the row's own flag unmanaged | one record, out | kept (a shared ID places nothing) | a computers file with repeated rows (proven) |
| S9 | A compliance row keyed `serial_number`, by `jamf_id` only or by name only; the computers row has no flag | out (the merge joins it) | kept (the keys read `serial` only) | no: the typed `DeviceComplianceRow` reads `serial` only (proven) |
| S10 | A computers row with a bare `serialNumber` (flat shape) and a compliance row | out | kept | no: jamf-cli nests it under `hardware` (proven) |

"Today" is what the Devices record's flag decides; "After" is what the summary decides and what
every site below will decide. S2, S4 (different names), S5, S7, S8, S9 and S10 go from left out to
kept; S3 goes from kept to left out, except where the row names one of two records (one record was
out already). In S7 and S8 two rows are one record, so a count of Macs also changes unit there:
the summary counts rows, the list counts records.

For a re-enrolled Mac the whole answer is: the same name and a compliance row for each record, no
move (S4, proven); one compliance row for the two records and that row unmanaged, both records go
from kept to left out (S3); renamed records with a row for each, both go from left out to kept
(S4). Both S3 and the renamed S4 need the lists out of step or a rename, and the first needs
`devices.exclude_unmanaged` on.

In S2, S3, S4 and S5 the owner has a choice. The summary's answer (it keeps a Mac it cannot tell
apart, and leaves both records out when one row says so) is the published headline, and parity
moves the list to it. The other way, making the keys read compliance as the merge does, moves the
summary and every stored day's comparison. This note takes the summary as the headline and moves
the list.

## Decision

One rule for every per-row Mac site: the keys decide membership, and the record's own managed
text decides only when no keys could be built. Nothing stored changes: the keys live in memory
for one load, and no file, saved query, config key or workspace format is written or read
differently.

### The keys travel with the snapshot

- `DeviceInventorySnapshot` gains `var keys: UnmanagedKeys? = nil` (in `Models.swift`).
- `loadFromDisk` holds `computerRows` and `complianceRows` as `[]` for a file that is absent,
  unreadable or empty alike. The keys take their inputs from the branches instead: a computers
  rows value is set only where `jsonRows(from:)` returned rows, and the same for compliance;
  absent or unreadable stays nil, an empty readable file is `[]`. Never from `isEmpty`. With both
  nil the keys are nil.
- `UnmanagedKeys.init` and `result` are `fileprivate`, and `FleetScope.unmanagedKeys` returns nil
  with the switch off, so the loader cannot call either. `FleetScope.swift` gains, beside the type:
  `static func make(computers:compliance:) -> UnmanagedKeys?` (the switch-free body of
  `unmanagedKeys`, which then calls it after its switch check) and
  `func keeps(_ record: DeviceInventoryRecord) -> FleetScope.KeepResult`, which asks `result` with
  the record's `jamfID` and `serial` whatever the switch says.
- The keys are built whatever the switch says: a store's facts outlive a switch change, and a held
  query can carry the kept chip with the switch off (below). The comment on `unmanagedKeys`
  ("built only when the switch is on") is rewritten: it described reading files, and the loader
  reads none beyond today's. Cost is under Measurements.
- Demo has no files: `DemoData.fleetInventory` carries `keys: nil` and goes through the same
  helper with `keys: nil`. A test pins that this loses nothing.

### One helper

`FleetScope` gains the per-record twin of `keeps(jamfID:serial:keys:)`:

```swift
func partition(_ records: [DeviceInventoryRecord], keys: UnmanagedKeys?)
    -> (kept: [DeviceInventoryRecord], leftOut: Int, unknown: Int)
func keeps(_ record: DeviceInventoryRecord, keys: UnmanagedKeys?) -> Bool
```

Both keep everything with the switch off. With keys they ask `keys.keeps(record)`; an
`.unmatched` record is kept. `unknown` keeps today's meaning, the kept records whose own flag does
not parse, so the notes that print it say what they say now. With no keys they behave as
`partition(_, managed: { BinaryMissing.managed($0.managedState) })` does today. No Mac record is
judged by `keeps(managedText:)` again; the drift's by-flag fallback for a day with no keys is the
one remaining spelling, and it is not a Mac record.

### The sites

- `StaleDeviceService.snapshot(from:)` takes `keys: UnmanagedKeys? = nil` and
  `snapshot(profile:demoMode:...)` passes `deviceSnapshot.keys`. The no-binary Macs are still
  counted from every record before the partition (Decision 6).
- `OverviewLiveData` calls the helper with `inventory.keys`.
- `FleetDeviceStore`: `Facts` gains `unmanagedKeys` (from `inventory.keys` in `jamfProFacts`);
  `staleWithoutBinaryCount()` and both `noBinaryMacs` forms (the instance and the static one) call
  `keeps(_:keys:)`.
- `DemoData+FleetScope` calls the helper with `keys: nil`.

### The Devices list, and every reader of "left out"

`FleetDevice` is not `Codable`, so it can carry the answer without any stored format changing: a
new `var scopeKept: Bool? = nil`, the keys' answer for a Mac whatever the switch says, nil when no
keys could be built and for mobile and School devices. `FleetDeviceStore.derive` sets it where it
walks `macs` and `records` in step:
`macs[i].scopeKept = facts.unmanagedKeys.map { $0.keeps(records[i]).isKept }`.
`DevicePredicate.matches` gains one branch in its `.anyOf` case: when the options are exactly the
three of `FleetScope.keptPredicate`, compared as a set so a permuted copy in a held query counts,
and `device.scopeKept` is not nil, the answer is `scopeKept`; otherwise the managed reading decides,
as today. `DevicePredicate`'s cases, the saved-query encoding, `queryScope` and the chip do not
change, so no saved query decodes differently, and the two callers that pass `resolved: .none`
(`FleetScope.keeps(_ device:)` in `SecurityCoverage` and `FleetScopeNote+Text`) get the keys'
answer from the device alone. The Managed column keeps showing the row's own text. Change-log
devices (`ChangeLogFacts`, built from per-day rows) keep `scopeKept == nil`; the list matches them
by key against the store's own devices, so they do not decide membership (read).

Every reader of the managed reading and every call that sorts a record by its flag, classified.
The class greps:

```
rg -n '\.reading\(\.managed' app/Sources
rg -n 'BinaryMissing\.(managed|isUnmanaged)\(|keeps\(managedText|\.partition\(' app/Sources
```

| Reader | Meaning | Treatment |
|---|---|---|
| `FleetScope.keptPredicate` | kept | the branch above |
| `FleetScope.seesEveryMac` (`.reading(.managed, .off)`, line 187) | the Unmanaged lists are about the flag | unchanged: a fact, not membership |
| `SecurityCoverage.line` `leftOut` (line 240) | left out | its own count, below |
| `SecurityCoverage.line` `managedKnown`, `denominator`, `missing` (245-266) | "a kept device is never off" | the comment is amended: a Mac the keys keep can read off, and is in `devices` and in no sub-figure, as a not-reported one is today |
| `SecurityCoverage.line` `managedNotReported` (line 270) | kept devices with no flag | unchanged: it counts inside the kept set, so it follows `scopeKept` |
| `FleetScopeNote+Text.matchShare` (152-155) | left out and unknown | `out` already uses `scope.keeps`; `unknown` becomes the kept devices with no readable value, so a left-out Mac is in one count only |
| `FleetCounts.onOffRows`, `school`, `supervisionRows` (165-237) | readings | unchanged: facts |
| `FleetDeviceConverters.swift:32` (the `.managed` reading) | the row's own flag | unchanged: it is the Managed column and the reading `scopeKept` sits beside |
| `ManagementHealth.swift:194`, `EnrollmentSafetyNet.swift:186` (`!isUnmanaged($0.managedState)`) | the enrolled population: a fact about the flag | unchanged: Management health reads every Mac's record, scope or not (`ManagementCard.swift:111`); in S2 to S10 a Mac the keys keep can be outside it, which this change leaves as it is |
| `SiteScope.swift:32, 73` | raw computers rows against the Fleet's Managed Computers total | unchanged: a fact |
| `PresentSnapshot.swift:69`, `OverviewView+Detail.swift:429` | a link or a label | unchanged |
| `.partition(` in `Engine/`, `SummaryDeviceMaps`, `MobileFleetService+Scope`, `SchoolFleetService`, `DeviceCorrelation` | the summary's own rows, mobile or School (read) | unchanged: not a Mac record |

A kept row can read Not managed: in S2 to S10 the Devices list keeps a Mac under the kept chip
whose own Managed cell says so, because the cell shows the row's flag and the chip shows the
summary's answer. That is the intended figure, not a defect, and a test pins it (below); the
list's note wording is the screens' pass (checklist class 16).

### The coverage line's left-out figure

`Figure` promises that its query lists exactly the counted devices (`SecurityCoverage.swift:10`),
and the left-out count after this change is not that list in S2 to S10: it counts the devices of
the platform that `scope.keeps` rejects, while its link opens the Unmanaged list, which is by flag.
So `Line.leftOut` stops being a `Figure`. It becomes `LeftOut { count, listed: Figure }`: `count` is
the keys' answer, `listed` is today's figure (the Unmanaged list and its own count). The row shows
`count`, links to `listed.query`, and draws one caption line only when the devices left out are
not the devices the list holds, compared by device key (the key the list identifies a device by),
not by count: one Mac left out under a blank flag and one kept Mac whose flag says unmanaged are
two counts of 1 over different Macs. The caption reads "The link opens the devices whose own flag
says unmanaged: M. They are not the devices counted here." (one whole string). With the two sets
the same, which is every case in S1, the row is the one it is today. No saved query and no `DevicePredicate` case changes. The row
is a layout change: `SecurityCoverageRow` gets a preview with the caption, rendered at
`PageScaffold.minSupportedWidth`, and the commit carries `DRAFT — needs visual verification`.

### Where the summary cannot count

When the summary cannot count (`macsScoped` is false: the switch is off, no keys, or more Macs left
out than the aggregate holds, `ReportEngine+FleetScope.swift:52-55`) it stays whole fleet while
these sites still leave Macs out. That already holds for Outreach today and is not new; the "list
equals headline" test below runs only where the summary counts.

### A held query, and the CSV export

A held query carries the kept chip with the switch off (`queryScope` returns a query that holds it
as it is), so the predicate is evaluated then; `scopeKept` is switch-independent for that reason.
The Devices CSV export takes its rows from the same query (`DeviceExport.csv` calls
`query.apply`), so its row set moves with the list in S2 to S10.

## Counts that move

For data in S1 nothing moves, and neither does a re-enrolled Mac with the same name and a compliance
row for each record. In the rows of S2 to S10 the Macs named move, with `devices.exclude_unmanaged`
on. CHANGELOG line (Fixed): "With unmanaged Macs left out, Outreach, the Overview table, the Fleet
no-binary counts and the Devices list, with its CSV export, now count the same Macs as the daily
summary when two Jamf records or two compliance rows share a serial or a row has no Jamf ID: a Mac
that cannot be told apart is kept, and a serial shared by two Macs with one unmanaged compliance
row leaves both out." The owner is told before the release notes are written, and the sentence at
the top of this note is its plain form.

No note text changes except `matchShare`'s `unknown`. Outreach's scope note keeps its two figures
(`macsLeftOut`, `macsUnknown` with today's meaning).

## School

A School workspace has no such row. `FleetDeviceStore` takes the School branch (`source.school`,
`schoolFacts`) and builds no Mac record; a School device carries its own `isManaged` flag and its
own School ID, so there is nothing to place, and `SchoolFleetService+Scope` stays on that flag.
`DeviceInventoryService.load` for a School workspace finds no `computers` or `device-compliance`
file, so the snapshot has no devices and `keys == nil`.

## Tests

Scenario tests build the fixtures of S1 to S10 on disk, as `UnmanagedMembershipReviewTests` does,
and enter through the real callers, so a site that is reverted fails one:

- `StaleDeviceService.snapshot(profile:)`, `OverviewLiveData.load` (with `recentLimit` of 8 and
  more Macs, so a moved Mac is in the table), the instance `FleetDeviceStore.noBinaryMacs(in:)`
  and `staleWithoutBinaryCount()`, the Devices list's count through `DeviceQuery.count`,
  `DeviceExport.csv`, and `SecurityCoverage.line` (the left-out count, and a kept-and-off Mac).
- Per scenario the expected answer is `keys.keeps(record)` for each record (not `keptComputers`,
  which filters computers rows only and has no answer for a compliance-only Mac or for two rows
  that make one record); where two rows are one record, the test also states the row count.
- Nil mapping: no file, an unreadable file (each of the two) and an empty readable file give,
  respectively, `keys` nil, keys with `unreadable` set, and keys with no Macs; an empty file never
  reads as an absent one.
- No keys: every site equals today's by-flag answer, the list's `scopeKept` is nil, and the demo's
  Mac records are placed by `make` over their own rows with the same membership by keys as by flag.
- `DevicePredicate`: `keptPredicate` with `scopeKept` nil equals today's; a permuted `anyOf` of the
  same three options takes the same branch; `.reading(.managed, ...)` never reads `scopeKept`; a
  saved query holding the scope predicate encodes and decodes to the same bytes as before; a held
  chip with the switch off follows `scopeKept`.
- `matchShare`: a Mac the keys leave out with a blank reading is in `out` and not in `unknown`.
- A kept Mac whose own flag reads off (S2): `scopeKept` is true, the Managed reading is `.off`,
  the list holds the row under the kept chip, and the coverage line's `count` and `listed.count`
  differ with the caption on; a kept Mac whose flag is off beside a left-out Mac with a blank flag
  give `count` and `listed.count` both 1, and the caption is on because the devices differ; with
  the lists in step (S1) the sets are the same and no caption shows.
- A class scan in `ChecklistClassScanTests` with a per-file baseline: the pattern
  `BinaryMissing\.(managed|isUnmanaged)\([^)]*managedState|keeps\(managedText` may appear only
  in `SnapshotFleetDrift` (the by-flag fallback), `FleetScope` (its definition), `ManagementHealth`,
  `EnrollmentSafetyNet` and `FleetDeviceConverters` (facts, one hit each). It catches
  `partition { BinaryMissing.managed($0.managedState) }` in `StaleDeviceService`,
  `OverviewLiveData` and `DemoData+FleetScope`, and `keeps(managedText:)` in `FleetDeviceStore`
  (2), which move into the helper. A second pattern holds `.reading(.managed, .off)` to the files
  the table names.

## Measurements

The keys decode every computers row again (`ComputerDates(item:)`) on each caller of
`DeviceInventoryService.load`, with the switch off too, and they are built every time: there is no
"only with the switch on" variant, because a held kept chip needs `scopeKept` with the switch off.
The build adds a ratio test: build the keys over 3,000 and 12,000 generated rows, five times each,
and assert the median time at 12,000 is under eight times the one at 3,000 (linear is four,
quadratic sixteen). A ratio holds in debug and under load, where an absolute time does not. The PR
body gives the loader's time before and after on a 12,000-row workspace (five runs each, the
median, the `Device inventory load` signpost) and the time of one Devices list pass with the new
`.anyOf` branch, as numbers, not as a bound.

## Files

`Models/Models.swift` (`DeviceInventorySnapshot.keys`), `Models/FleetScope.swift` (`make`,
`keeps(_ record:)`, the two helpers, the comment), `Models/FleetDevice.swift` (`scopeKept`),
`Models/DeviceQuery.swift` (the one `.anyOf` branch), `Models/FleetScopeNote+Text.swift`
(`unknown`), `Services/DeviceInventoryService.swift` (`loadFromDisk`),
`Services/StaleDeviceService.swift`, `Services/OverviewLiveData.swift`,
`Services/FleetDeviceStore.swift` (`Facts`, `jamfProFacts`, `derive`, the counts),
`Services/SecurityCoverage.swift` (`LeftOut`, the comment), `Views/SecurityCoverageRow.swift` (the
count, the link and the caption, with a preview), `Models/DemoData+FleetScope.swift`,
`ChecklistScanBaselines.swift`,
`CHANGELOG.md`, and the tests above, including the comment of
`testTheDeviceListCountsTheMacsTheSummaryMembershipKeeps`.

## Not in this change

- The inventory merge's own placement of compliance rows does not change: a record's managed text
  stays what the cell shows.
- Whether a Mac the keys cannot place, or a compliance file that will not read, should be named in
  the Outreach note and the list's note as the summary's note names them (`unmatched`,
  `unreadableSources`; checklist class 16) is a wording change for the screens' pass, logged to the
  epic. The keys carry `unreadable` and `unplacedCount` for it.
- A left-out predicate for the `SecurityCoverage` link (a saved-query format change): not in 3.0;
  the caption above names the difference instead.
- Not checked: the Trends recount, AI input, the Present snapshot and the CLI for a reader of the
  record's managed text.
