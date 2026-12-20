# Every per-row Mac site takes its left-out Macs from the summary's keys

Status: design, revised 2026-12-19, not built. It writes against `DeviceInventoryService`,
`FleetDeviceStore` and `OverviewLiveData` after the screens lane's stack has merged, which edits
`cachedComputerRecordsSplit`, `readJamfPro` and the Overview partition.

## Problem

The summary, the Fleet Drift tab, the change counts and the Protect inventory decide which Macs
`devices.exclude_unmanaged` leaves out with one rule: `UnmanagedKeys`, built from the `computers`
rows and the newest `device-compliance` rows. It places a Mac by its own Jamf ID or a serial no
other Mac shares, and it keeps a Mac it cannot place (`result` returns `.unmatched`) whatever the
Mac's flag says (`UnmanagedPlacementTests.testAnUnplacedMacIsKeptWhateverItsFlagSays`).

The sites below decide Mac by Mac from the record's own managed text, which the inventory merge
made (`DeviceRecordMerger`: the `computers` flag, else the compliance one), with
`FleetScope.keeps(managedText:)` or `partition(_, managed:)`:

| Site | What it decides |
|---|---|
| `StaleDeviceService.snapshot(from:)`, `partition` | the Outreach tiers and `macsLeftOut` |
| `OverviewLiveData` recent-devices block, `partition` | the "of N Macs" table |
| `FleetDeviceStore.staleWithoutBinaryCount()` | the no-binary stale count |
| `FleetDeviceStore.noBinaryMacs(in:records:...)` | the Fleet no-binary band counts |
| `FleetScope.keptPredicate` over `FleetDevice.readings[.managed]` | the Devices list, every count that opens it, `FleetScopeNote+Text` |
| `DemoData+FleetScope.makeScopedFleet`, `partition` | the demo's Outreach records |

`SnapshotFleetDrift.kept(_ snapshot:, _:)` is already routed: it filters by the keys the
`decode` call built, and the by-flag `kept(rows, scope)` is its fallback when a day has no keys.
Nothing changes there.

The two ways the rule and the sites disagree:

1. A Mac the keys cannot place (no Jamf ID of its own, serial missing or shared) with an
   explicit unmanaged flag: the summary keeps it, each site above drops it.
2. Two Macs on one serial, each with its own Jamf ID and neither with a flag of its own, and a
   compliance row that marks the serial unmanaged: `UnmanagedKeys` gives the flag to both Macs
   and, placing each by its ID, leaves both out. The inventory merge (`DeviceRecordMerger`,
   `Placement.leaveOut`) cannot tell which Mac the compliance row describes and leaves both flags
   blank, so every site above keeps both.
   `UnmanagedMembershipReviewTests.testTheDeviceListCountsTheMacsTheSummaryMembershipKeeps` names
   this case as "not covered" in its comment and no committed test pins it. The earlier version
   of this note records an uncommitted check over five never-inventoried Macs plus this pair:
   the summary's membership kept 2, the list's no-binary count kept 4 (read, not re-run).

They agree for a Mac with its own Jamf ID or a unique serial, where the keys give the flag the
record already carries. A list that disagrees with its own headline is the defect.

## Decision

One rule for every per-row Mac site: the keys decide membership, and the record's own managed
text decides only when no keys could be built. Nothing stored changes: the keys live in memory for
one load, no file, saved query, config key or workspace format is written or read differently.

### The keys travel with the snapshot

- `DeviceInventorySnapshot` gains `var keys: UnmanagedKeys?` (in `Models.swift`). `loadFromDisk`
  already holds `computerRows` and `complianceRows` and knows which file was there but would not
  read (`unreadable["computers"]`, `unreadable["device-compliance"]`). It builds the keys from
  them: a source that was absent or unreadable is passed as nil, so `UnmanagedKeys.unreadable`
  names it, as `cachedComputerRecordsSplit` and the drift do. With neither source the keys are
  nil. `DeviceInventoryService.load` reads no file it does not read today.
- The loader does not know the switch and the facts outlive a switch change, so the keys are
  built whatever the switch says and `FleetScope.keeps` decides whether they matter. A small
  factory on `UnmanagedKeys` (`UnmanagedKeys.make(computers:compliance:)`, which
  `FleetScope.unmanagedKeys` then calls after its switch check) stops the loader building a scope
  it does not have.
  Cost: one pass over the rows the loader already decoded; check it against the large-fleet
  synthetic workspace (the `Device inventory load` signpost, at most 10% longer).
- Demo has no files: `DemoData.fleetInventory` carries `keys: nil` and `DemoData+FleetScope`
  stays on the flag. A test pins that this loses nothing (below).

### One helper, three spellings gone

`FleetScope` gains the per-record twin of `keeps(jamfID:serial:keys:)`:

```swift
func partition(_ records: [DeviceInventoryRecord], keys: UnmanagedKeys?)
    -> (kept: [DeviceInventoryRecord], leftOut: Int, unknown: Int)
```

With `keys` it asks `keeps(jamfID:serial:keys:)` for each record; an `.unmatched` record is kept.
`unknown` keeps today's meaning, the kept records whose own flag does not parse, so the notes that
print it say what they say now. With no keys it behaves as
`partition(_, managed: { BinaryMissing.managed($0.managedState) })` does today, so a workspace
with no `computers` file moves nowhere. `keeps(record:keys:)` is the single-record form for the
two no-binary counts. Every site below calls these, and no Mac record is judged by
`keeps(managedText:)` again; the drift's by-flag fallback for a day with no keys is the one
remaining spelling, and it is not a Mac record.

### The sites

- `StaleDeviceService.snapshot(from:)` takes `keys: UnmanagedKeys? = nil`, and
  `snapshot(profile:demoMode:...)` passes `deviceSnapshot.keys`. `OutreachView` and the tests call
  the second form or leave the default; their code does not change.
- `OverviewLiveData` calls the helper with `inventory.keys`.
- `FleetDeviceStore`: `Facts` gains `unmanagedKeys` (set from `inventory.keys` in
  `jamfProFacts`), the store keeps it beside `macRecords`, `staleWithoutBinaryCount()` and
  `noBinaryMacs(in:records:...)` take it (`keys:` on the static function), and the comment that
  names this note is replaced by one that says the keys decide.
- The Devices list. `FleetDevice` is not `Codable`, so it can carry the answer without any stored
  format changing: a new `var scopeKept: Bool? = nil`, the keys' answer for a Mac whatever the
  switch says, nil when no keys could be built and for mobile and School devices.
  `FleetDeviceStore.derive` sets it where it already walks `macs` and `records` in step:
  `macs[i].scopeKept = facts.unmanagedKeys.map { $0.result(jamfID: records[i].jamfID,
  serial: records[i].serial).isKept }`, once per derive, which runs once per load or rules change
  and re-reads the keys with the records. `DevicePredicate.matches` gains one branch in its
  `.anyOf` case: when `self == FleetScope.keptPredicate` and `device.scopeKept` is not nil, the
  answer is `scopeKept`; otherwise the managed reading decides, as today. The predicate is still
  only evaluated when the switch is on (`queryScope`, `keeps(_ device:)` check it first). The
  predicate, its chip in the list (`DeviceListView` removes and shows it by equality),
  `queryScope`, `seesEveryMac` and the saved-query encoding are untouched; `DevicePredicate`'s
  cases do not change, so no saved query decodes differently. Every caller that evaluates the
  predicate gets the keys' answer from the device alone, including the two that pass
  `resolved: .none` (`FleetScope.keeps(_ device:)` in `SecurityCoverage` and
  `FleetScopeNote+Text`), so no `DeviceQueryInputs` plumbing is added. The managed column keeps
  showing the row's own text. The branch compares the predicate to a constant of three cases per
  device per pass: time one Devices list pass on the large-fleet synthetic workspace before and
  after, and test `options.count == 3` first if it shows.
- `SnapshotFleetDrift` and every site that already calls `keeps(jamfID:serial:keys:)` are not
  touched. `MobileDevicesSection`, the mobile partitions and `SchoolFleetService` have no join
  to place a row by and stay on their flag.

Class grep for the PR body: `rg -n 'keeps\(managedText|\.partition\(' app/Sources` lists every
site; each is a Mac record (routed here), a mobile or School row (no join; unchanged) or the
drift's fallback (unchanged).

## Counts that move, and counts that do not

For a Mac with its own Jamf ID or a serial no other Mac shares, the keys give the flag the record
carries, so no count on any screen moves. A test pins it (below).

A count can move in exactly two cases, both for data with a missing ID or a shared serial, and
both only with `devices.exclude_unmanaged` on:

1. A Mac the keys cannot place, with an explicit unmanaged flag, is now kept by Outreach, the
   Overview table, the no-binary counts and the Devices list, as the summary keeps it.
2. Two Macs on one serial with no flag of their own, which the compliance list marks unmanaged,
   are now left out of the same places, as the summary leaves them out.

CHANGELOG line (Fixed): "With unmanaged Macs left out, Outreach, the Overview table, the Fleet
no-binary counts and the Devices list now count the same Macs as the daily summary when a Mac has
no Jamf ID of its own or shares its serial with another Mac: a Mac that cannot be told apart is
kept, and two Macs on one serial that the compliance list marks unmanaged are both left out."
The owner is told before the release notes are written.

No note text changes. Outreach's scope note keeps its two figures (`macsLeftOut`, `macsUnknown`
with today's meaning), and the Overview table has no note.

## School

A School workspace has no such row. `FleetDeviceStore` takes the School branch (`source.school`,
`schoolFacts`, `FleetDeviceStore.swift:462`) and builds no Mac record; a School device carries its
own `isManaged` flag and its own School ID, so there is nothing to place, and
`SchoolFleetService+Scope` stays on that flag. Where `DeviceInventoryService.load` is called for a
School workspace (Stale, Overview), it finds no `computers` or `device-compliance` file, returns
an empty snapshot with `keys == nil`, and the helper's fallback is the flag over no records
(read; the School tests pin the counts and stay as they are).

## Tests

In `UnmanagedMembershipReviewTests` and `UnmanagedPlacementTests` (fixtures on disk, as there):

- Placeable fixture, no count moves: for every record of a fixture whose Macs all carry a Jamf ID
  or a unique serial, `keeps(record:keys:)` equals `keeps(managedText:)` and equals
  `UnmanagedKeys.result` through `keptComputers`; and Stale, Overview, the two no-binary counts
  and the list's count are the same before and after for it.
- Unplaced Mac with an explicit flag (no ID, serial missing; and no ID, serial shared): kept by
  `partition(_, keys:)`, in `kept` and not in `leftOut` or `unknown` (its flag parses), kept by
  the list through `scopeKept`, as `keptComputers` keeps it. Include a compliance-only row and a
  `computers` row with no `id`.
- Two Macs on one serial with no flag of their own, compliance marks the serial unmanaged: both
  left out by every site, as the summary does (the note's failing case, now passing); the same
  pair with the switch off: both kept.
- No snapshot: no `computers` file gives `keys == nil`, the helper falls back to the flag, and the
  list's `scopeKept` is nil; counts equal today's.
- Unreadable snapshot: a `device-compliance` file that will not read keys the Macs by `computers`
  alone, `keys.unreadable == [.compliance]`; an unreadable `computers` file keys by compliance
  alone, `[.computers]`; neither sets a note.
- The list equals its headline: with the keys' answer on the device, the list's count of the
  kept predicate equals the summary's kept total on the fleet-scope fixture and on each case
  above.
- `DevicePredicate`: the `keptPredicate` evaluation with `scopeKept` nil equals today's, a
  `.reading(.managed, ...)` predicate never reads `scopeKept`, and a saved query containing the
  scope predicate encodes and decodes to the same bytes as before.
- Demo: every Mac record in the demo is placed by `UnmanagedKeys` built from those records as
  rows, and its membership by keys equals its membership by flag, so routing nothing through keys
  loses nothing.

## Files

`Models/Models.swift` (`DeviceInventorySnapshot.keys`), `Models/FleetScope.swift` (`partition`,
`keeps(record:keys:)`, `UnmanagedKeys.make`), `Models/FleetDevice.swift` (`scopeKept`),
`Models/DeviceQuery.swift` (the one `.anyOf` branch), `Services/DeviceInventoryService.swift`
(`loadFromDisk`), `Services/StaleDeviceService.swift`, `Services/OverviewLiveData.swift`,
`Services/FleetDeviceStore.swift` (`Facts`, `jamfProFacts`, `derive`, the two counts),
`Models/DemoData+FleetScope.swift` (its one `partition` call takes `keys: nil`, so the demo goes
through the same helper), `CHANGELOG.md`, and the tests above, including the comment of
`testTheDeviceListCountsTheMacsTheSummaryMembershipKeeps`, which then covers the pair it names as
not covered. `OutreachView` is read, not edited.

## Not in this change

- The compliance rows' own placement in the merge (`DeviceRecordMerger`) does not change: a
  record's managed text stays what the cell shows.
- The Mac partition inside `StaleDeviceService` runs after the no-binary Macs are counted from
  every record, as it does today (Decision 6).
- Whether a Mac the keys cannot place, or a compliance file that will not read, should be named
  in the Outreach note and the list's note as the summary's note names them (`unmatched`,
  `unreadableSources`) is a wording change for the screens' pass. This change moves the Macs and
  leaves the notes' text alone; the keys carry `unreadable` and `unplacedCount` for that pass.
  The earlier version of this note had the list's note say a count is not complete when the
  compliance file will not read; that sentence is left for the same pass.
