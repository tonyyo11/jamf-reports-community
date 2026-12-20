# Every per-row Mac site takes its left-out Macs from the summary's keys

Status: design, revised 2026-12-19 after the plan review, not built. It writes against
`DeviceInventoryService`, `FleetDeviceStore` and `OverviewLiveData` after the screens lane's stack
has merged, which edits `cachedComputerRecordsSplit`, `readJamfPro` and the Overview partition.

**What moves, in one sentence.** For ordinary jamf-cli data this change moves no count in a
workspace where every Mac has its own Jamf ID and no serial repeats in the compliance list or the
computers list; where two Jamf records or two compliance rows share a serial, or a row has no
Jamf ID, it moves those Macs, in both directions, so that Outreach, the Overview table, the Fleet
no-binary counts, the Devices list and its CSV export leave out the same Macs as the daily summary.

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

Measured at `0559ef2f` with a throwaway test that loads each fixture through
`DeviceInventoryService.load` and compares `keeps(managedText:)` on the record with
`keeps(jamfID:serial:keys:)` on the keys `FleetScope.unmanagedKeys` builds from the same rows (the
scenarios become committed tests, below). The computers rows have the `computers-list` shape:
`general.id`, `general.name`, `hardware.serialNumber` and no flag of their own.

| # | Data | Today | After | In ordinary jamf-cli data |
|---|---|---|---|---|
| S1 | Each Mac has its own ID and a serial no other row shares; compliance rows with unique serials | by flag | same | the common case; nothing moves |
| S1b | The serial differs only in case or spaces between the two files | by flag | same | nothing moves |
| S1c | A Mac's own flag is set and compliance says the opposite | own flag | same | nothing moves |
| S2 | One Mac, two compliance rows on its serial, the first unmanaged | out | kept | a computers list behind its compliance list |
| S3 | Two Macs (own IDs) on one serial, one unmanaged compliance row | the Mac the row's name picks is out, the other kept; with no name match both kept (read) | both out | duplicate Jamf records on one serial |
| S4 | Two Macs (own IDs) on one serial, each with its own unmanaged compliance row | both out (each row joins by name) | both kept | duplicate Jamf records on one serial |
| S5 | Compliance rows only, two on one serial, unmanaged | out | kept | a compliance row with no computers row, twice |
| S6 | A compliance row only, unique serial, unmanaged | out | out | nothing moves |
| S7 | A computers row with no Jamf ID and no serial, or a serial another row shares, its own flag unmanaged | out | kept | no: the jamf-cli fixtures carry an ID on every row; exports without one |
| S8 | The same Mac twice in the computers file (same ID) | one record, out | kept | a computers file with repeated rows |
| S9 | A compliance row keyed `serial_number`, or by `jamf_id` or name only | out (the merge joins it) | kept (the keys read `serial` only) | no: the typed `DeviceComplianceRow` reads `serial` only |
| S10 | A computers row with a bare `serialNumber` (flat shape) and a compliance row | out | kept | no: jamf-cli nests it under `hardware` |

"Today" is what the Devices record's flag decides; "After" is what the summary decides and what
every site below will decide. S2, S4, S5, S7, S8, S9 and S10 go from left out to kept; S3 goes
from kept to left out. In S7 and S8 two rows are one record, so a count of Macs also changes unit
there: the summary counts rows, the list counts records.

In S2, S4 and S5 the owner has a choice. The per-row answer (every compliance row for the Mac says
unmanaged) is arguably the better one, and parity moves the list toward the summary, which keeps the
Mac because it will not guess between rows. The other way, making the keys read compliance as the
merge does, moves the summary and every stored day's comparison. This note takes the summary as the
published headline and moves the list.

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

Every reader of the managed reading, classified. The class greps:

```
rg -n '\.reading\(\.managed' app/Sources
rg -n 'keeps\(managedText|\.partition\(' app/Sources
```

| Reader | Meaning | Treatment |
|---|---|---|
| `FleetScope.keptPredicate` | kept | the branch above |
| `FleetScope.seesEveryMac` (`.reading(.managed, .off)`, line 187) | the Unmanaged lists are about the flag | unchanged: a fact, not membership |
| `SecurityCoverage.line` `leftOut` (line 240) | left out | the count becomes the devices of the platform that `scope.keeps` rejects; the figure's link still opens the Unmanaged list |
| `SecurityCoverage.line` `managedKnown`, `denominator`, `missing` (245-266) | "a kept device is never off" | the comment is amended: a Mac the keys cannot place can be kept and off, and is in `devices` and in no sub-figure, as a not-reported one is today |
| `FleetScopeNote+Text.matchShare` (152-155) | left out and unknown | `out` already uses `scope.keeps`; `unknown` becomes the kept devices with no readable value, so a left-out Mac is in one count only |
| `FleetCounts.onOffRows`, `school`, `supervisionRows` (165-237) | readings | unchanged: facts |
| `PresentSnapshot.swift:69`, `OverviewView+Detail.swift:429`, `FleetDeviceConverters.swift:108` | a link or a label | unchanged |

In S2 to S10 the `SecurityCoverage` left-out count and the Unmanaged list it links to can differ by
the moved Macs. A left-out predicate would remove that, and it is a saved-query format change, so
it is the owner's call and is not made here.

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

For data in S1 nothing moves. In S2 to S10 the Macs named move, with `devices.exclude_unmanaged`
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
- Per scenario the expected answer is the summary's: `keptComputers` over the same rows.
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
- A class scan in `ChecklistClassScanTests`, baseline zero: no `keeps(managedText` on a Mac record
  and no `.reading(.managed, .off)` outside the allow-list the table above names.

## Measurements

The keys decode every computers row again (`ComputerDates(item:)`) on each caller of
`DeviceInventoryService.load`, with the switch off too. The build adds an absolute budget test over
12,000 generated rows (the top size in the large-fleet design) that builds the keys five times and
asserts the median under 2 seconds; it catches a quadratic mistake and nothing finer. The PR body
gives the loader's time before and after on that fleet (five runs each, the median, the
`Device inventory load` signpost) and the time of one Devices list pass with the new `.anyOf`
branch. If the keys add more than a tenth to the load, they are built only when the switch is on
and the store re-reads on a switch change.

## Files

`Models/Models.swift` (`DeviceInventorySnapshot.keys`), `Models/FleetScope.swift` (`make`,
`keeps(_ record:)`, the two helpers, the comment), `Models/FleetDevice.swift` (`scopeKept`),
`Models/DeviceQuery.swift` (the one `.anyOf` branch), `Models/FleetScopeNote+Text.swift`
(`unknown`), `Services/DeviceInventoryService.swift` (`loadFromDisk`),
`Services/StaleDeviceService.swift`, `Services/OverviewLiveData.swift`,
`Services/FleetDeviceStore.swift` (`Facts`, `jamfProFacts`, `derive`, the counts),
`Services/SecurityCoverage.swift` (`leftOut`, the comment), `Models/DemoData+FleetScope.swift`,
`CHANGELOG.md`, and the tests above, including the comment of
`testTheDeviceListCountsTheMacsTheSummaryMembershipKeeps`.

## Not in this change

- The inventory merge's own placement of compliance rows does not change: a record's managed text
  stays what the cell shows.
- Whether a Mac the keys cannot place, or a compliance file that will not read, should be named in
  the Outreach note and the list's note as the summary's note names them (`unmatched`,
  `unreadableSources`; checklist class 16) is a wording change for the screens' pass, logged to the
  epic. The keys carry `unreadable` and `unplacedCount` for it.
- A left-out predicate for the `SecurityCoverage` link (a saved-query format change, the owner's).
- Not checked: the Trends recount, AI input, the Present snapshot and the CLI for a reader of the
  record's managed text.
