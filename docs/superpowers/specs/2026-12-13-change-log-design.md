# Device change log and the Timeline on the device page

*   **Author:** the controller (EGM), for the owner.
*   **Status:** Approved 2026-12-13.
*   **Decisions:** the plan is written to the controller defaults. `[Dn]` marks the main places
    that change if the owner picks another option for Decision n.
*   **Date:** 2026-12-13
*   **Target:** 3.0
*   **Builds on:** the device work as built on `development` (`FleetDevice`, `FleetDeviceStore`,
    the Devices list and the device page), not on the device-work spec text.

--------------------------------------------------------------------------------

## Overview

The app knows what each device looks like at the last collect, and from daily summaries how
fleet totals moved. It cannot say what changed on one device and when.

This design adds:

1.  A **change log**: a per-Mac index, in Application Support, of what changed on each device
    from one collected day to the next, built only from snapshots the workspace already keeps.
2.  A **writer** that runs after each successful collect and compares the new day with the
    previous kept day.
3.  A **history build** that runs once per workspace in scheduled and headless collects, newest
    day first, comparing kept snapshots that predate the change log. It resumes after a stop or
    crash.
4.  A **Timeline** section on the device page, below "Now": that device's changes, newest first,
    grouped by day, in plain words, with gaps shown and the first recorded day stated.
5.  A **"Changed" filter** on the Devices screen: devices that changed in the last 7 days or the
    last 30 days, optionally for one kind of change.

Jamf Pro and Jamf School workspaces get all five, with fewer facts on Jamf School. A Jamf
Protect-only workspace has no Devices screen and no device page, so it gets none (section 11).

Terms used below:

| Term | Meaning |
|---|---|
| Change log | The files this design adds, one folder per workspace on this Mac. |
| Day | A local calendar day, taken from a snapshot's filename stamp. |
| Compared day | A day whose snapshot of a source was compared with the previous kept day's. |
| Fact | One value the log tracks for a device, as the app reads it (section 1). |
| Rollout | One change (same fact, same old value, same new value) on 20 or more devices of a source in one day, grouped when the log is read. |
| Layer | Whether a Mac has a Jamf Protect or a Security Cloud record, as the Security screens design attaches it (its section 2). |
| Reversal | A change on one day that goes back to the old value on the next compared day. |
| History build | The one-time pass over kept snapshots that predate the log. |
| Source | Jamf Pro computers, Jamf Pro mobile devices, or Jamf School devices (`DeviceSource`, `Models/FleetDevice.swift:69-71`). |

## Premises checked

Paths are under `app/Sources/JamfReports/` unless they start with `app/` or `docs/`.

The design brief and the carry-over note were checked against the tree. These premises are false or need correcting; the design follows the code.

1.  **`SnapshotFleetDrift` does not hold `ChangeKind`, `MacKey` or the unreadable outcome.**
    `ChangeKind` and `MacKey` are in `Models/ChangeFilter.swift:4-6,140`; the unreadable outcome is
    `SnapshotReadFailure` in `Engine/SnapshotPair.swift:3-36`. `SnapshotFleetDrift` compares two
    `computers` snapshots of `ComputerDates` rows (`Engine/SnapshotFleetDrift.swift:8,46-123`),
    Macs only, joined by Jamf ID then serial (`:3-7`). A Mac's `FleetDevice.key` is its UDID, else
    its server ID (`Services/FleetDeviceConverters.swift:47-50`). Reusing the drift for the log
    would mean two identity rules for one device. Decision 3 takes a parity test instead.
2.  **The device store cannot be loaded for a past day.** `FleetDeviceStore` reads through
    `DeviceInventoryService.load` (`Services/FleetDeviceStore.swift:363`), which takes the newest
    file of each kind (`Services/DeviceInventoryService.swift:44-48,335-353`), and
    `SchoolFleetService.load(dataDir:now:)` (`Services/SchoolFleetService.swift:141`), which does
    the same. Only `MobileFleetService.load(listURL:inventoryURL:profilesURL:)` takes files
    (`Services/MobileFleetService.swift:512-513`), and it is documented as a test seam. None of the
    three returns why a file failed: the mobile path returns nil for a read and a decode failure
    alike and takes no `inside:` (`:513-517,530-550`), the Mac path returns nil or a `Bool` with
    warning strings (`Services/DeviceInventoryService.swift:407-427,676-688`), and School's
    `readRows(kind:in:)` is private and returns `.unreadable` with no reason
    (`Services/SchoolFleetService.swift:282-294`). "Two store loads" is not available; the plan
    reads each file once through `SnapshotPair.read` and adds entry points that take decoded rows
    (Detailed plan, step 2).
3.  **"Pruned at the same day count as snapshots" assumes retention is on.** Retention is off by
    default and then removes nothing (`Services/SnapshotRetentionService.swift:3-8,32`); with it
    on, the rule can be by count only (`:23-33`), and archive mode moves files out rather than
    deleting (`:10-11`). There is often no day count to follow. The log follows the files that are
    kept instead (section 6). On a default install the log, the history build and their cost are
    bounded only by how many snapshots the workspace keeps.
4.  **The `#n` suffix is not general, and the first repeat keeps the bare key.**
    `FleetDevice.unique` runs for Jamf Pro mobile and Jamf School rows only
    (`Services/FleetDeviceStore.swift:414,421,477`), in the store, not in the converters. It keeps
    the bare key on the first row and suffixes only later rows (`Models/FleetDevice.swift:48-58`),
    so which device holds the bare key depends on file order. Macs never get it; their key is UDID
    or server ID. Separately, a Jamf Pro mobile device's key is `udid:` from the full
    inventory but `id:` from the light list (`Services/FleetDeviceConverters.swift:66-67,102`), so
    a day that falls back to the light list would read as every mobile device leaving and
    arriving.
5.  **The rollout fields are not on `FleetDevice`.** `DeviceInventoryRecord` has no OS build,
    XProtect, boot ROM or supplemental build (`Models/Models.swift:500-546`). XProtect is read only
    by `ComputerScoreFacts` (`Services/SecurityScoreInputs.swift:216-252`) and the Jamf binary
    version by `ManagementFacts` (`Models/ManagementFacts.swift:30,58`). Reading them for the log
    needs a second decode of the `computers` file or new readers. Decision 2 leaves them out.
6.  **The log cannot answer "when it last had a user" beyond the username.** Since 2.12 saved
    snapshots drop `realname`, `phone`, `position` and `room` (and last-logged-in names) unless
    `jamf_cli.keep_account_names` is true (`Engine/ReportEngine.swift:5366-5387,5420-5422`), and the
    account-name pass reduces older files in place (`Services/CollectRouter.swift:376-385`;
    `Engine/ReportEngine+AccountNameReduce.swift:85-96`). `username` is kept and is what
    `FleetDevice.user` holds (`Services/FleetDeviceConverters.swift:23,71,106`). The brief's
    measurement counted `realname`, `position` and `phone` changes; those came from files that
    still held them. The log stores only what `FleetDevice` holds.
7.  **The FileVault noise is not proven to go away by using the app's reader.** The app reads the
    partition state, then `fileVault2Status`, then `fileVault2Enabled`, the first that is set
    (`Services/FileVaultValue.swift:6-21`). If one day's snapshot lacks the first two, the reader
    falls back to the field that flips. The brief notes the partition state was not measured.
    Step 6 first measures how often the answering field differs between days; the same-field rule
    (section 4, rule 3) is built only if FileVault fails the release gate.
8.  **"Lock file name and stale-lock rule" (carry-over item 3) needs no new lock.** The writer
    runs inside the post-claim block, which runs only while this process holds the tick lock
    (`Services/CollectRouter.swift:352-356`; `TickLock.bodyHoldsLock`,
    `Services/TickScheduler.swift:740-746`, which GUI collects also hold through
    `CLIBridge.holdingTickLock`, `:711`). The tick lock is the log's lock.
9.  **Diagnostic bundles and the app's backups already leave Application Support out.**
    `DiagnosticBundleService` has no reference to `AppSupport` (grep), and seeds its redactor from
    the data folder (`Services/DiagnosticBundleService.swift:333`). The app's backups are Jamf Pro
    and Jamf Protect configuration backups in the workspace's `backups/` folder
    (`Services/BackupMaintenance.swift:3-12`). "Never in a bundle or a backup" therefore holds by
    construction for those two; the design pins it with tests and adds a Time Machine exclusion,
    which no file in the app sets today (grep for `isExcludedFromBackup`: no hits).
10. **Carry-over line references.** `CollectRouter.run`'s post-claim block is
    `Services/CollectRouter.swift:352-399` as stated. `trashLocalWorkspace` is
    `Services/ProfileService.swift:466-476`; its real caller is `Services/OnboardingFlow.swift:285`
    (`removeLocalWorkspace`, `:454-462`, is called for the demo workspace at
    `Services/WorkspaceStore.swift:730`). The copied workspace key is in `StaleAgesStore.init`,
    `Services/TrendStore+StaleRecount.swift:260-263`.
11. **A Mac's facts on screen come from more than the `computers` file.** The list merges the
    newest `computers`, `device-compliance` and patch-failure files into one record
    (`Services/DeviceInventoryService.swift:44-85`, the merge at `Models/Models.swift:588-617`).
    The compliance row supplies name, serial, OS version, last contact and the managed state, no
    security control (`Services/DeviceInventoryService.swift:568-592`). The log's Mac day merges
    that day's `computers` file with a `device-compliance` file by the same merger (section 3), so
    its stale, managed and OS facts match the list's; the control readings come from `computers`
    only, as on screen.
12. **Jamf Protect and Security Cloud have no same-day reader.** Protect has a per-file entry
    point, `ProtectDashboardService.load(overviewURL:alertsURL:computersURL:plansURL:)`
    (`Services/ProtectDashboardService.swift:134-137`), documented as a test seam like the mobile
    one; the store calls `load(dataDir:)`, which reads the newest files
    (`Services/FleetDeviceStore.swift:339`). Security Cloud's `SecurityRiskRow.load(dataDir:)`
    reads the newest `security-risk` file only (`Models/SecurityCloudSummaryFigures.swift:42-47`).
    `readings[.protectConnection]` is `connectionStatus` as written
    (`Services/FleetDeviceConverters.swift:191-192`). What the log lacks is a same-day file choice
    for both, a per-file Security Cloud read, and the per-device match, which the Security
    screens design builds as `FleetDevice.layers` (its section 2; not in the tree today). The log
    records layer presence (Decision 11) and leaves Protect connection, signature and agent
    versions out of 3.0 (Decision 2), as noise, not for want of a reader.

## The Problem

*   **No history per device.** The help desk question "this Mac was fine last week, what
    changed?" and the audit question "when did encryption turn off, and for how long?" have no
    answer in the app. The kept snapshots hold the answer, but reading 30 of them whole to draw one
    page takes seconds to minutes at large fleets, and one Mac snapshot reaches the 256 MB read
    limit near 25,000 Macs (`Services/BoundedFile.swift:148`).
*   **The raw difference is mostly noise.** On one real fleet of about 680 Macs over 51 days, a
    non-contact field differed on 34% of device-days, but most of it was the server reporting one
    device two ways (FileVault flipping back the next day, `26.7` against `26.7.0`, a zero that
    meant "not reported") or a vendor rollout (XProtect, OS build, binary version). What is left
    that is neither is on the order of 1 to 2% of device-days (brief, "Third run").
*   **No "what changed since" for the fleet.** The Devices list can open the Macs behind a
    "since last collect" count only when the app holds both snapshots of that count
    (`DevicePredicate.change`, `Models/DeviceQuery.swift:115,134`). There is no way to ask
    "which devices changed this week".

## Goals

*   **A device's Timeline answers "what changed, and when".** Newest first, grouped by day, one
    line per change in plain words. Check: on demo data and on a captured two-week fixture, the
    page lists every change the fixture holds and nothing else.
*   **Never a flip-flop.** No Timeline shows a value going and coming back on consecutive days,
    and no Timeline shows two forms of one value as a change. Check: the real-data gate in Rollout.
*   **Says how far back it sees.** Every Timeline states its first recorded day and marks the days
    built from kept snapshots apart from days recorded at collect. Days with no comparison are
    shown as gaps with the reason.
*   **Works before the history build finishes.** The page shows what is recorded and says how much
    of the build is left.
*   **A rollout is one entry.** A change that reaches 20 or more devices of a source in a day is
    shown as one fleet line with its device count, on the device's Timeline and under the Devices
    "Changed" filter. It is stored per device and grouped when the log is read (Decision 2).
*   **A "Changed" filter on Devices.** Last 7 days and last 30 days, for any change or one kind;
    a window that starts before every listed source's first recorded day is disabled with the
    reason.
*   **Cost stated.** Disk and time per workspace and for an operator with 35 workspaces (section 2,
    section 5 and Non-Functional Requirements).
*   **Private.** The log never leaves this Mac: owner-only files, out of diagnostic bundles,
    backups, Time Machine, webhooks and AI input; a device's lines are removed when it leaves.
*   **Specified to about 25,000 devices per source**, the device work's promise
    (`docs/superpowers/specs/2026-12-10-device-work-design.md`, Goals).

## Non-Goals

*   Linking the Overview's "since last collect" rows to the log (Decision 9).
*   History longer than the kept snapshots. A year of history is a retention setting.
*   Per-device history of Jamf Protect alerts (events, not state).
*   Syncing the log between Macs. Each Mac builds its own from the workspace's snapshots.
*   Any new collect, and any change to the daily summary, Trends, the workbook or the HTML report.
*   "What changed since last month" in a generated report (a later item; reports are unchanged in
    the redesign).
*   The platform lens and grouped Trends (their own design).
*   Logging XProtect, Jamf binary, OS build, boot ROM and Jamf Protect connection, signature or
    agent versions (Decision 2). Layer presence is logged (Decision 11).
*   "Changed since the last collect" on Devices: the Overview's `ChangeFilter` links already
    answer it (Decision 8).

## Decisions (decided by the owner 2026-12-13, all as recommended)

Each decision lists up to three options with mechanism, cost and when it fails, then the
controller default: the most conservative option consistent with the persona panel's guidance
(brief, "Persona panel"). The rest of this document is written to the defaults.

### Decision 1: raw facts or the app's verdicts

*   **A. Store the fact as the app reads it; store only the stale verdict, with its day's rule.**
    Each change line holds the old and new value as the screens read them (on or off, a
    normalised OS version, a name). The stale transition ("went stale", "checking in again") is the
    one verdict stored, with the rule key of its day (`RecordedStaleRule.key`,
    `Models/StaleAgeCounts.swift:40-58`). Both days of a comparison are judged under the later
    day's rule, so a rule change between two days is not read as the fleet going stale. The
    Timeline words a fact plainly ("FileVault turned off") and labels a stale line with its rule
    when today's rule differs. A Mac line shows the rule's basis ("rule then: 30 days since
    check-in"); mobile and School lines show days only ("rule then: 30 days"), because their
    stale check uses `rule.days` only (`Services/FleetDeviceStore.swift:649,661`). Risk level,
    attention reasons and management findings are not logged. Cost: none beyond the facts.
    Fails: a person who asks "when did this Mac enter Needs attention" gets the facts behind it,
    not the verdict.
*   **B. Also store verdict transitions** (risk level, attention reasons) with a fingerprint of the
    rules they were judged under. Cost: a rules fingerprint per day, a verdict recompute per day
    during the history build with rules that were not recorded for past days. Fails: past days'
    rules other than the stale rule were never recorded, so built verdicts would be judged by
    today's rules and labelled as if they were of their day.
*   **C. Verdicts only.** Cost: smallest log. Fails: a rule change rewrites what the log means;
    audit facts (FileVault, SIP, OS version) are lost.

At collect, the rule is today's, from the workspace's config. Backfilled stale lines take the
rule the day's daily summary recorded (`Services/SummaryJSONParser.swift:110`, `staleRule`). A
day whose summary records none gets facts only and no stale line, and the Timeline says "stale
changes not recorded for this day". Two limits follow from the summary:

*   `DailySummary.staleRule` is nil whenever the Mac `staleCount` is nil
    (`Services/SummaryJSONParser.swift:570,716`), so a mobile-only Jamf Pro day gets no
    backfilled mobile stale lines.
*   Pre-2.13 summaries get their rule only from the resumable stale backfill
    (`Engine/ReportEngine+StaleBackfill.swift:19-26,48`). The history build of a Jamf Pro
    workspace therefore waits until that backfill's marker exists, so it never fixes "not
    recorded" on a day the backfill would have filled. Jamf School summaries record their rule
    at write time (`Engine/ReportEngine+SchoolSummary.swift:43`) and need no wait.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 2: the fact list, and what a rollout is

Under every option the fact list is fixed per source (section 1), and XProtect, Jamf binary,
OS build, supplemental build, boot ROM and the Jamf Protect connection, signature and agent
versions are not logged in 3.0 (Premise 5; for Protect, vendor rollouts and raw text, Premise
12). Layer presence is logged (Decision 11).

*   **A. Rollouts stored as one fleet line that carries the member keys.** A transition shared by
    20 or more devices of a source in one day is written once, as a `roll` line with the device
    keys; fewer devices get one `chg` line each. Cost: a member key is about 45 bytes against
    about 120 for a change line; a fourth line type that the reversal rule, departure removal,
    the Changed filter and the filter's rollout lines must each handle. Fails: nothing a person
    sees; the cost is in the rules.
*   **B. Per-device `chg` lines for every change; the reader groups a rollout.** When the log is
    read, identical `(source, day, fact, a, b)` changes on 20 or more keys are shown as one
    rollout line with the count, on the device's Timeline and under the Changed filter. Cost: a
    rollout day writes one line per device (25,000 devices, about 3 MB, the rollout-day column of
    section 2's table). Fails: the grouping runs on every read; reversals are already applied on
    read (section 4, rule 4), so it is the same pass.
*   **C. Fleet counts only for rollouts, no members.** Cost: smallest. Fails: "which devices moved
    to the new OS this week" and the rollout line on one device's Timeline cannot be answered.

Option A was the draft's default. The review found its saving small (the log is under 1% of the
snapshots, and the brief says size is not the hard part) and its cost spread through every rule.
The persona panel asked for one entry per rollout, which B shows.

Decided (owner, 2026-12-13, as recommended): **B**. If the owner also wants XProtect and the Jamf
binary version as rollout lines, step 4 adds a second decode of each `computers` file through
`ComputerScoreFacts` and `ManagementFacts` (about one extra parse per day) `[D2]`.

### Decision 3: reuse, and where the previous day's facts come from

*   **A. New per-file readers feed the existing converters; the previous day is re-read from its
    kept snapshot; a parity test against `SnapshotFleetDrift`.** Each day's files go through the
    same record builder and `FleetDeviceConverters` the store uses, reduced to compact facts
    (section 1), and the parse is released before the next file is read. At collect, the previous
    kept day is read again. Cost: one extra snapshot read per collect; no second copy of the fleet
    on disk. Fails: a fact absent on the previous day cannot be compared with the last day it was
    reported (section 4, absent rule), so a change across an absent day is missed; the Timeline
    then says so beside "Now" (section 9).
*   **B. As A, plus a per-Mac `last-facts` file of the last compared day per source.** Saves the
    extra read and carries a fact's last reported value across absent days. Cost: a second
    on-disk copy of names and users (about 10 to 15 MB at 25,000 devices) under the same privacy
    rules; one more file to keep in step with pruning and device removal. Fails: a stale or
    corrupt file must be detected and rebuilt from snapshots.
*   **C. Two `FleetDeviceStore` loads.** Cost: per-day loading does not exist (Premise 2); two
    loads at 25,000 devices are about 1.8 GB (brief: about 900 MB per load); the store's verdicts
    follow today's rules. Fails: memory on large fleets.

The parity test makes one assertion: on the same fixture pair, the log's set of Macs whose OS
changed equals `SnapshotFleetDrift`'s, on the devices both identity rules match. The two differ
on purpose elsewhere (UDID against Jamf ID and serial; the log's reversal rule), so nothing else
is pinned.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 4: the read limit

*   **A. Whole-file reads at `BoundedFile.inventoryLimit` (256 MB); a day over the limit is "not
    compared: over the read limit".** Matches the device work's promise of about 25,000 per
    source. Cost: none new. Fails: above about 25,000 Macs every day is not compared, and the
    Timeline says so.
*   **B. A row-by-row reader for `computers` and the mobile inventory.** Cost: a streaming JSON
    reader the app does not have (no dependency may be added), and a second reader to keep in step
    with `JSONSerialization` decoding. Fails: drift between two readers of one file.
*   **C. A higher limit for the log's reads only.** Cost: memory near 1 GB per parse at the limit.
    Fails: the background pass competes with the collect it follows.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 5: identity across days

*   **A. Exact key per source; repeated keys are not logged; a day whose key kind changes is not
    compared for that source.** A device is the same device on two days only when its
    `FleetDevice.key` is equal. A key that occurs more than once in the day's file (mobile and
    School repeats, which the store would suffix `#n` by file position) is left out, the first
    occurrence included, and counted on the day line (Premise 4). If more than half of a source's
    keys change kind (`udid:` to `id:` or back) between the two days, that source is not compared
    that day ("identifiers differ"). Below that share, a `udid:` key on one day and an `id:` key
    on the other that carry the same server ID are a pair: neither is `seen` nor counted in
    `left`, the pair is not compared that day (counted as `rekeyed` on the `day` line), and the
    older key's lines are kept while the pair lasts. This covers a Mac known only from
    `device-compliance`, which has no UDID (`Services/DeviceInventoryService.swift:568-592`), and
    a mobile day that falls back to the light list for some devices. A re-enrolled device starts
    a new Timeline. Cost: a server ID per key in `DayFacts`. Fails: a re-enrolled Mac's earlier
    history is not shown on its page.
*   **B. As A, plus a display-only note linking a new key to an old one by serial** ("A device
    with this serial was recorded until 3 December under another record"). Cost: a serial index
    over the log at page open. Fails: serials can repeat after a logic-board swap
    (`Services/ComputerDates.swift:126-130`), so the note can name the wrong record.
*   **C. Match on any identifier** (UDID, serial, server ID) across days. Cost: a join like
    `ComputerDateIndex` per source. Fails: two identity rules for one device again (Premise 1),
    and an identifier two devices share joins neither or the wrong one.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 6: more than one snapshot a day, and a partial collect

*   **A. The newest selectable snapshot of the local day wins, for every source and every
    pass.** "Selectable" is `FileManager.isSelectableSnapshot`
    (`Services/FileSystemHelpers.swift:132-137`: no manifest, no `.partial`, no sync-conflict
    copy) with a trusted stamp (`TrendStore.datedSnapshots`, `Services/TrendStore.swift:832-846`).
    This is the file `SnapshotPair.earlierDay` takes as a baseline
    (`Engine/SnapshotPair.swift:40-48`). The collect writer uses the same rule, not "the file the
    collect landed": `LandedSources` records only `computerFile`, `complianceRulesStamp` and
    `patchFailuresStamp` (`Engine/ReportEngine+EnvironmentFinalize.swift:46-50,67-80`), nothing
    for mobile or School, and `computerFile` is nil when the cadence skipped `computers`. So a
    peer's newer file of the same day wins, and a run that crosses midnight writes the newest
    stamp's day. A source's newest day is compared when it has no `day` line yet, or when its
    `day` line names an older `file` than the newest selectable one, so a source that landed
    nothing in this run is not compared again. A later collect on the same day replaces that
    day's lines for the source:
    the month file is rewritten without them and the day is compared again with the newer file.
    A collect that throws never reaches the writer (`Services/CollectRouter.swift:352-355`). A day
    whose joins and departures pass the large change rule (`SnapshotFleetDrift.largeChangePercent`,
    `Engine/SnapshotFleetDrift.swift:35-42`, made a static function in step 5) is marked on its
    `day` line, and the Changed filter's sentence says the snapshot may be incomplete. Cost: a
    month rewrite per extra same-day collect (the measured fleet had up to 7 files on a day).
    Fails: a partial collect that wrote a complete-looking file reads as departures; the devices'
    "in the snapshot of D, not in the one before" lines on the next day show them back, and
    section 8's departure rule keeps their history.
*   **B. The snapshot the day's daily summary names.** Cost: a summary read per day. Fails for
    mobile and School only: the summary's change block names the Mac `computers` pair
    (`ChangeFilter.from`, `Models/ChangeFilter.swift:74-83`, `currentStamp` and `baselineStamp`),
    and the stale source names the `device-compliance` file
    (`Services/TrendStore+StaleRecount.swift:190-194`), but nothing names the mobile or School
    file. Two selection rules for one log.
*   **C. The first snapshot of the day.** Fails: later same-day collects, often the complete ones,
    are ignored.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 7: when the history build runs

*   **A. In scheduled and headless post-collect passes only, newest day first, until the run's
    scan budget; a GUI collect compares today only.** A GUI collect has no run budget
    (`Services/CollectRouter.swift:370-375`) and the person waits on it
    (`Services/CLIBridge.swift:761`; `Services/WorkspaceStore+Automation.swift:962,1218`), so it
    writes today's comparison and stops (`ReportEngine.runStop == nil` marks it). A scheduled or
    headless pass then compares earlier kept days until `passShouldStop`
    (`Engine/ReportEngine+DeviceScan.swift:253-257`), as `backfillStaleHistoryOnce` does, and
    resumes next run. There is no separate cap. It runs for every workspace a tick collects, open
    or not. Cost: section 5. Fails: a workspace that is only ever collected by hand never gets
    history before today, and the page says so; a workspace that never collects on this Mac gets
    nothing; on a shared workspace a Mac whose runs always stand down for a peer (the gate, or
    the peer-claim skip at `Services/CollectRouter.swift:359-365`) never reaches the pass; a long
    kept history at 25,000 devices takes several runs.
*   **B. In every post-collect pass, GUI collects included, at most 5 minutes per pass.** The
    draft's default. Cost: a "Collect now" can run up to 5 more minutes after the person's data
    is in, and holds the tick lock for that time (`Services/CLIBridge+TickLock.swift:125-136`),
    so a collect, a Generate or a tick is refused; the 5 minutes has no measured reason. Fails:
    the person's wait, and the peak memory of section 5 lands in the app process, where the
    device store is loaded.
*   **C. GUI only, for the open workspace, when the device page or the Changed filter first needs
    history.** Cost: work while the person waits; nothing for workspaces not open. Fails: an
    operator with 35 workspaces sees no history until each is opened; the writer still has to run
    at collect, so this adds a second trigger, not a simpler one.

Also rejected: every workspace at once at the first launch of 3.0 (competes with the person's
work and with ticks; shared or unmounted workspaces fail).

The brief's "oldest to newest" is replaced by newest first under every option: each day is
compared with the kept day before it on its own, and the rules that look across days
(reversals, a device back after a missing day) are applied when the log is read, not when it is
written (section 4), so write order does not change what a Timeline shows. The recent days a
person asks about arrive first. A test builds one fixture in both orders and compares the
visible lines.

Decided (owner, 2026-12-13, as recommended): **A** (changed from the draft's default, now B, after
the review).

### Decision 8: the "Changed" filter on Devices

*   **A. In scope, fixed windows: last 7 days and last 30 days; optional kind of change.** A
    window that starts before the first recorded day of every listed source is disabled with the
    reason. "Since the last collect" is left to the `ChangeFilter` links
    (`Models/DeviceQuery.swift:115,134`), which match by Jamf ID then serial; a log window of the
    same name would match by UDID, apply the reversal rule and leave out repeated keys, so the
    Overview link and the filter could show two sets for one question (review checklist class
    1). Cost: one predicate, one menu, one sentence. Fails: a person who wants "since 3
    December" picks the nearest window; "since the last collect" for mobile stays unanswered.
*   **B. As A, plus "since the last collect".** The draft's default. Cost: a saved-format value
    later work must keep decoding. Fails: two answers to one question, as above.
*   **C. In scope, with a date picker.** Cost: a date control on a bar that already wraps; a saved
    query carries a date. Fails: more layout risk at `PageScaffold.minSupportedWidth`.

Not offered: a follow-up only (the panel's MSP and help desk asks; five of six wanted it now).

Decided (owner, 2026-12-13, as recommended): **A** (narrowed from the draft's default, now B, after the
review).

### Decision 9: the Overview's change rows

*   **A. Out of scope.** The Overview keeps `ChangeFilter` links as today
    (`Models/ChangeFilter.swift:60-110`).
*   **B. Link the mobile "since last collect" rows from the log.** Cost: a second resolver for the
    same row type. Fails: two sources for one count (review checklist class 1).
*   **C. Re-base every change row on the log.** Cost: the Overview's own design. Fails: the rows'
    counts come from the summary; the log's must equal them first.

Decided (owner, 2026-12-13, as recommended): **A** (five of six panel personas).

### Decision 10: naming and the workspace key

*   **A. "Timeline" on the page, "change log" in code and docs, "Building history" for the
    history build; key = SHA-256 of the resolved, standardised data-folder path, through one
    shared function that `StaleAgesStore` also calls.** "Catch-up" stays the name of a collect
    (`Services/WorkspaceStore+Automation.swift:1193-1215`). The key is the one `StaleAgesStore`
    computes today (`Services/TrendStore+StaleRecount.swift:260-263`), so its existing files keep
    their names. Fails: changing `jamf_cli.data_dir` gives the workspace a new key and a new,
    empty log (section 6 removes the old one).
*   **B. Key by workspace name.** Fails: two names can resolve to one data folder, and a renamed
    workspace loses its log; the stale-ages store would still use the path key (two key rules).
*   **C. A random ID per workspace in this Mac's Application Support map.** Cost: a map file to
    keep. Fails: the map is one more per-Mac record to prune and back up.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 11: Jamf Protect and Security Cloud layer presence

Raised by the Security screens design, whose question "since when did this Mac lack a layer"
needs per-device history of a Protect or Security Cloud record appearing or going.

*   **A. Log layer presence, not Protect versions.** Two facts per Mac, `layerProtect` and
    `layerSecurityCloud`, each `record` or `noRecord`, from the Security screens design's
    `FleetDevice.layers` (its section 2) run on that day's files. A move between those two
    states is a `chg` line; the rollout grouping applies unchanged. A layer state that describes
    the source rather than the device (not collected, unreadable, withheld, no identifier,
    ambiguous) is never a change: that layer is not compared for the device that day, as with
    any absent fact (section 4, rule 1). Cost: the same-day file choice and per-file reads for
    the Protect computers file and `security-risk` (Premise 12) in step 2; the Security screens'
    layer states must land before step 4 writes layer facts. Fails: history starts the first
    day both the layer states and a same-day Protect or Security Cloud file exist; a day whose
    file is missing writes no layer line.
*   **B. Leave every Protect and Security Cloud fact out of 3.0.** The draft's position. Cost:
    none. Fails: the Security screens keep the caption "When a Mac lost a layer is not
    recorded".
*   **C. Log presence and the Protect connection and versions.** Cost: as A, plus raw
    `connectionStatus` text (Premise 12) and vendor rollouts. Fails: the noise Decision 2 exists
    to keep out.

Jamf School: Security Cloud cannot be matched on School, so no `layerSecurityCloud` fact there;
`layerProtect` only where the workspace pairs Protect with School.

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 12: one-day reversals of a security control

The security asker wants "when did encryption turn off, and for how long" (brief). Rule 4 of
section 4 hides a change that goes back the next day, so a real one-day FileVault-off would be
hidden.

*   **A. Hidden from the list, dated in the note.** The reversal note lists the dates and can be
    expanded: "FileVault turned off and back on the next day on 3, 9 and 14 December; this may be
    the server reporting two ways." Cost: dates kept in the read result. Fails: the Changed
    filter does not match a reversed change.
*   **B. Exempt FileVault, SIP, Gatekeeper and the firewall from hiding** once the real-data gate
    shows their noise is gone. Cost: one exemption list. Fails: on a fleet where the gate passed
    by a margin, server noise reaches the Timeline as real changes.
*   **C. Count only, no dates.** The draft's position. Fails: the audit question.

Decided (owner, 2026-12-13, as recommended): **A**. B can follow once step 6 has run on more fleets.

### Decision 13: what departure removal keeps

A device absent from the source's two newest days whose `day` line is `compared` or `baseline`
has its lines removed (section 8).
The review found the history lost while the kept snapshots still hold it, if the device returns.

*   **A. Removal is final; a returning device starts again.** Guarded so that it fires only on a
    real departure: two days whose `day` line is `compared` or `baseline`, no removal on a day
    marked `large`, and a `udid:`/`id:` pair with one server ID is not a departure (Decision 5).
    Cost: none. Fails: a device that is away for two compared days and comes back loses its
    earlier history on this Mac; removing the whole log folder and letting it rebuild brings it
    back.
*   **B. Also delete the affected days' `day` lines, so the build compares them again.** Cost:
    one snapshot read per affected day on the next runs, which at 25,000 devices adds to section
    5's table on most days. Fails: the device is still outside `keep` when those days are read
    again, so nothing returns until it is back.
*   **C. A tombstone file of removed keys, hashed, with the days they touched.** A returning key
    re-compares those days. Cost: one more file to prune. Fails: a departed device's identity
    stays on disk as a hash, against section 8's "its identity does not stay".

Decided (owner, 2026-12-13, as recommended): **A**.

### Decision 14: the newest compared day

*   **A. Shown, marked "seen in one collect so far"** until the next compared day keeps it
    (section 4, rule 5). Fails: a change the next day reverses is shown for a day.
*   **B. Held back until the next collect confirms it** (Alternative I). Fails: the help desk is
    blind to today's changes for a day. Only `TimelineText` and the filter's newest day differ.

Decided (owner, 2026-12-13, as recommended): **A**.

## Critical User Journeys (CUJs)

One journey per asker in the brief ("Who asks, and what they ask"), written to the controller
defaults.

1.  **Help desk, one device.** Given a Mac whose workspace has collected on a schedule for two
    weeks, when the technician opens the Mac's device page, then the Timeline below "Now" lists
    its changes newest first, grouped by day, in plain words ("FileVault turned off", "Renamed
    from …"), and a change on today's collect is marked "seen in one collect so far".
2.  **Security or audit.** Given a Mac whose FileVault reading went off on 3 December and on
    again on 10 December, when the auditor opens its Timeline, then "FileVault turned off" is
    listed under 3 December and "FileVault turned on" under 10 December, a day not compared
    shows as a gap with its reason, and a one-day off-and-on is not listed but dated in the
    reversal note `[D12]`.
3.  **Fleet admin after a rollout.** Given 461 Macs that moved from macOS 26.6 to 26.7 on 3
    December, when the admin picks Changed, last 7 days, macOS version on the Devices bar, then
    the list shows those Macs, the bar shows one line "macOS 26.6 → 26.7: 461 Macs on 3
    December", and the Macs that did not move are those left out of the list `[D2]` `[D8]`.
4.  **School admin.** Given a Jamf School workspace, when the admin opens a device page, then
    the Timeline shows name, OS, managed, supervised, location (ADE devices) and stale changes,
    with the stale rule shown in days only, and the Changed filter works as on Jamf Pro.
5.  **An admin with three days of history.** Given a new install with three kept days, when the
    admin opens a device page, then the Timeline says "History from" the oldest kept day, and
    the Changed filter shows "last 7 days" and "last 30 days" disabled with the reason (both
    windows start before the first recorded day, section 10). While the history build
    has days left, the page says how many, and on a workspace with no schedule it says earlier
    days appear once the workspace runs on a schedule `[D7]`.

## Technical Plan (Architecture)

Paths follow the convention stated under Premises.

### What exists and is reused

| Piece | Where | Used for |
|---|---|---|
| Device record and converters | `FleetDevice` (`Models/FleetDevice.swift:8-67`), `FleetDeviceConverters` (`Services/FleetDeviceConverters.swift:13-130`) | The facts and their readings, per source |
| Typed snapshot read | `SnapshotPair.read(_:limit:dataDir:)` (`Engine/SnapshotPair.swift:61-68`), `Result<Data, SnapshotReadFailure>` | Each day's file, read once |
| Mac record builder | `DeviceInventoryService.recordFromComputer` and `loadComputersList` (`Services/DeviceInventoryService.swift:407-427,493`) | Mac records from decoded rows (new entry point, step 2) |
| Mobile assembly | `MobileFleetService.load(listURL:inventoryURL:profilesURL:)`, `inventorySource` (`Services/MobileFleetService.swift:513-517,556`) | Mobile records from decoded rows (new entry point, step 2) |
| School loader | `SchoolFleetService.load(dataDir:now:)` (`Services/SchoolFleetService.swift:141`) | School devices from decoded rows (new entry point, step 2) |
| Location names | `LocationNames.Maps` (`Services/LocationNames.swift:6-9`) | Department, building and site names of the same day |
| Security policy | `SecurityPolicyConfigLoader.load(profile:)` (`Services/SecurityPolicyConfigStore.swift:7`) | Today's on and off values, for both days of a comparison |
| Layer states | `FleetDevice.layers` (Security screens design, section 2; not in the tree), `ProtectDashboardService.load(overviewURL:alertsURL:computersURL:plansURL:)` (`Services/ProtectDashboardService.swift:134-137`), `SecurityRiskRow` (`Models/SecurityCloudSummaryFigures.swift:42-47`) | Layer presence `[D11]` |
| Control readings | `SecurityControlPolicy.readings(of:)`, `reading(_:for:)` (`Models/SecurityPolicy.swift:441-456`) | On or off for FileVault, SIP, firewall, Gatekeeper |
| FileVault field order | `FileVaultValue` (`Services/FileVaultValue.swift:6-21`) | Same-field rule, only if the gate needs it (section 4) |
| OS version forms | `OSVersionName.normalized` (`Services/OSVersionName.swift:28-33`), `isMeasured` | `26.7.0` equals `26.7` |
| Stale judgments | `FleetDeviceStore.judged`, `record.isStale(rule, now:)`, `MobileSummary.isStale`, `SchoolFleetService.Device.isStale` (`Services/FleetDeviceStore.swift:592-597,634,649,661`) | Stale transitions, judged at the snapshot date |
| Day's stale rule | `DailySummary.staleRule` (`Services/SummaryJSONParser.swift:110`), `RecordedStaleRule.key` (`Models/StaleAgeCounts.swift:58`) | Rule label of a stale line |
| Dated snapshots | `TrendStore.datedSnapshots` (`Services/TrendStore.swift:832-846`), `SnapshotPair` (`Engine/SnapshotPair.swift:40-67`) | Day selection, bounded reads |
| Folder listing | `FileManager.snapshotFolderEntries(in:)` (called at `Services/TrendStore.swift:835`) | Prune horizon; nil is unlistable, not empty |
| Bounded reads | `BoundedFile.read`, `inventoryLimit` (`Services/BoundedFile.swift:148-150`) | Every read of a snapshot and of the log |
| Large change rule | `SnapshotFleetDrift.largeChangePercent` (`Engine/SnapshotFleetDrift.swift:35-42`), made a static function in step 5 | Marking a day whose membership looks incomplete |
| Post-collect pass | `CollectRouter.run` post-claim block (`Services/CollectRouter.swift:352-399`), `ReportEngine.passShouldStop` (`Engine/ReportEngine+DeviceScan.swift:253-257`) | Writer and history build |
| Resumable once-per-workspace pass | `ReportEngine.backfillStaleHistoryOnce` (`Engine/ReportEngine+StaleBackfill.swift:19-48`) | Pattern for marker-after-success |
| Per-Mac folder | `AppSupport.directory()` (`Services/AppSupport.swift:6-17`, 0700) | The log's root |
| Index follows files | `StaleAgesStore.keepOnly(snapshotNames:)` (`Services/TrendStore+StaleRecount.swift:161,293`) | Pruning pattern |
| Query and resolve | `DevicePredicate`, `DeviceQueryInputs` (`Models/DeviceQuery.swift:103-161`), `FleetDeviceStore.resolve` (`Services/FleetDeviceStore.swift:221-249`) | The Changed filter |
| Device page sections | `deviceSections` (`Views/DevicePageView+Sections.swift:67-86`) | Timeline below Now |
| Workspace removal | `ProfileService.trashLocalWorkspace`, `removeLocalWorkspace` (`Services/ProfileService.swift:454-476`) | Removing a workspace's log |

### 1. Data model

**Facts per source** `[D2]`. Every value is the app's read of it; absent is never a value.

| Fact (`ChangeFact`, stored raw value) | Jamf Pro Mac | Jamf Pro mobile | Jamf School | Reader |
|---|---|---|---|---|
| `seen` (first recorded) | yes | yes | yes | key present on this day, absent on the previous compared day |
| `name` | yes | yes | yes | `FleetDevice.name` |
| `os` | yes | yes | yes | `FleetDevice.osVersion` through `OSVersionName.normalized`, only when `isMeasured` |
| `user` | yes | yes | no (not collected) | `FleetDevice.user` (username only, Premise 6) |
| `department`, `building`, `site` | yes | yes | no | `FleetDevice.groups` |
| `location` | no | no | yes (ADE devices) | `FleetDevice.groups.location` |
| `managed`, `supervised` | yes | yes | yes | `readings[.managed]`, `[.supervised]` |
| `fileVault`, `sip`, `firewall`, `gatekeeper`, `bootstrapToken` | yes | no | no | `readings`, through `SecurityControlPolicy` |
| `passcode`, `dataProtection`, `activationLock`, `jailbreak` | no | yes | no | `readings` |
| `stale` (verdict) | yes | yes | yes | the store's stale check for the source, at the snapshot date |
| `layerProtect`, `layerSecurityCloud` | yes, with Protect or Security Cloud in the workspace | no | `layerProtect` only where the workspace pairs Protect | `FleetDevice.layers` (Security screens design) `[D11]` |

A Mac day is that day's `computers` file merged with a `device-compliance` file through the
list's own merger (Premise 11); section 3 says which compliance file. Patch failures are not
read.

Not logged, with the reason: last check-in, last inventory, last contact, IP address, battery,
capacity and free space (move on most live days; the stale transition covers contact); network
speed (follows the cable); processor and core counts (a zero that means "not reported"); model,
serial and asset tag (identity, not state); enrollment method (206 unexplained changes in the
measured fleet; revisit after the real-data gate); patch failures (Fleet Drift covers them);
shared iPad, School enrol type; XProtect, Jamf binary, OS build, supplemental build, boot ROM,
and the Jamf Protect connection, signature and agent versions `[D2]`.

**Compact day facts** (in memory only `[D3]`):

```text
DayFacts
  source          DeviceSource
  day             String                        "yyyy-MM-dd", local day of the filename stamp
  file            String                        the snapshot file name, never a path
  complianceFile  String?                       the merged device-compliance file (Macs)
  keyKinds        [String: Int]                 keys per kind (udid, serial, id)
  repeats         Int                           keys that occur more than once, all left out
  devices         [String: [ChangeFact: String]]  only reported values; absent is missing
  serverIDs       [String: String]              server ID per key, for the pair rule [D5]
  staleInputs     [String: DayStaleInputs]      so the day can be judged under D's rule
  snapshotDate    Date                          the filename stamp the day is judged at
```

`DayStaleInputs` is `mac(StaleInputs, binaryMissing: Bool)`, `mobile(lastSeen: Date?)` or
`school(lastCheckin: Date?)`. The rule is not part of `DayFacts`: the comparison passes D's rule
to both days (section 3, step 8).

At 25,000 devices this is about 15 MB (an estimate: 20 facts of short strings and a 41-character
key per device in Swift dictionaries; not measured).

**On-disk lines.** One JSON object per line, sorted keys, English raw values, never localized
(CLAUDE.md, Localization). Unknown `t` values and lines that do not decode are skipped and counted,
so one bad line costs that line only.

```text
day   {"t":"day","d":"2026-12-11","s":"jamfProComputer","st":"compared","by":"collect",
       "file":"computers_20261211T060512.json","cfile":"device-compliance_20261211T060530.json",
       "prior":"2026-12-10","n":680,"rep":0,"joined":4,"left":1,"rekeyed":0,"large":false,
       "rule":"30d:checkIn"}
day   {"t":"day","d":"2026-12-10","s":"jamfProMobile","st":"notCompared","why":"too_large",
       "by":"build","file":"mobile-device-inventory-details_20261210T060044.json"}
chg   {"t":"chg","d":"2026-12-11","s":"jamfProComputer","k":"udid:…","f":"fileVault",
       "a":"on","b":"off"}
seen  {"t":"seen","d":"2026-12-11","s":"jamfProComputer","k":"udid:…"}
```

There is no reversal line and no rollout line: both are found when the log is read (section 4,
rule 4; Decision 2), so the order days are written in does not matter. Departures are a count
on the `day` line (`left`); a departed device's lines are removed (section 8), so its identity
does not stay.

| Field | On | Values |
|---|---|---|
| `t` | every line | `day`, `chg`, `seen` |
| `d` | every line | local day, `yyyy-MM-dd`, POSIX formatter |
| `s` | every line | `DeviceSource.rawValue`: `jamfProComputer`, `jamfProMobile`, `jamfSchool` |
| `k` | `chg`, `seen` | `FleetDevice.key`; never a key that occurs more than once in the day's file |
| `f` | `chg` | `ChangeFact` raw value; an unknown value skips the line and is counted |
| `a`, `b` | `chg` | old and new value: `on`/`off` (`FleetDevice.on`, `.off`), `stale`/`fresh`, `record`/`noRecord`, a normalised OS version, or a name of at most 200 characters |
| `st` | `day` | `compared`, `baseline` or `notCompared` |
| `why` | `day`, when `notCompared` | the raw value of `SnapshotReadFailure.reason`, a `ComputerChanges.UnreadableReason` (`too_large`, `undecodable`, `read_error`; `Models/FleetChangeSummary.swift:58-59`, whose decoder reads an unknown value as `read_error`), or `identifiersDiffer`, `noCompliance`, `legacyLayout` |
| `by` | `day` | `collect` (written at that day's collect) or `build` (history build) |
| `file` | `day` | the snapshot file name, never a path |
| `cfile` | `day`, Macs | the merged `device-compliance` file name |
| `prior` | `day`, when `compared` | the kept day the day was compared with |
| `n` | `day`, when `compared` | keys on both days, the compared device count |
| `rep` | `day` | keys left out because they occur more than once in the file |
| `joined`, `left` | `day`, when `compared` | keys only in this day; keys only in the prior day |
| `rekeyed` | `day`, when `compared` | `udid:`/`id:` pairs with one server ID (Decision 5) |
| `large` | `day`, when `compared` | whether `joined` plus `left` pass the large change rule |
| `fvSkipped` | `day`, Macs | FileVault comparisons the same-field rule skipped; present only if that rule is built |
| `rule` | `day` | `RecordedStaleRule.key` D was judged under; absent when there was none |

**`mark.json`**, per workspace folder, written atomically, 0600:

```text
{ "schema": 1,
  "workspace": "<workspace name>",          for the data-folder-moved sweep (section 6)
  "dataDir": "<resolved data folder path>" } the key's input, to detect a moved data folder
```

An unknown `schema` removes the folder, and the next run rebuilds it from the kept snapshots.
Progress is not stored: the reader counts, per source, the kept selectable days with no `day`
line, and the first recorded day is the oldest `day` line of the oldest month file.

### 2. Where it is stored, and its size

`change-log/<key>/` inside the app's per-Mac Application Support folder (through
`AppSupport.directory()`, never a typed path): `mark.json` and one
`yyyy-MM.jsonl` per month. Directories 0700, files 0600, the `change-log` folder marked excluded
from Time Machine. Never in the workspace folder (owner decision).

Size, from the one measured real fleet's rates (about 680 Macs, 51 days; small and unproven at
other fleets). A change line with a UDID key is about 120 bytes.

*   Expected rate: OS changes about 0.055 per device-day (1,825 real version changes after the
    `26.7`/`26.7.0` pairs are removed, over 33,365 device-days), other non-rollout changes 0.01 to
    0.02. Stored per device at 120 bytes that is about 10 bytes per device-day, rollouts
    included (Decision 2). The table uses 10.
*   Rollout day: every device changes one fact once.
*   Upper bound: every measured difference survives the noise rules (1.2 per device-day, the
    brief's figure).

| Devices per workspace | Expected per day | Expected per 30 days | Expected per year (retention off) | Rollout day | Upper bound per 30 days |
|---|---|---|---|---|---|
| 500 | 5 KB | 150 KB | 1.8 MB | 60 KB | 2.2 MB |
| 6,000 | 60 KB | 1.8 MB | 22 MB | 720 KB | 26 MB |
| 25,000 | 250 KB | 7.5 MB | 90 MB | 3 MB | 108 MB |

Arithmetic: devices × 10 B; × 30; × 365; devices × 120 B; devices × 1.2 × 120 B × 30. `day`
lines add about 250 bytes per source per day.

**35 workspaces.** At 500 devices each: about 5 MB a month, 63 MB a year. At 6,000 each: about
63 MB a month, 770 MB a year with retention off; the upper bound is about 910 MB a month. The
log is bounded by the kept snapshots, which at 6,000 Macs are about 58 MB a day per workspace
(brief), so the log is under 1% of the snapshots it indexes at the expected rate.

### 3. How a day's changes are computed

For one source and one day D with snapshot file F_D:

1.  Pick F_D: the newest selectable, trusted-stamp file of D's kind folder, through
    `TrendStore.datedSnapshots` `[D6]`. The log reads only these folders: `computers` and
    `device-compliance` for Macs, `MobileFleetService.deviceKind` (with the legacy inventory, and
    the light list when it is the only one) for mobile, and `SchoolFleetService.devicesKind` for
    School. The Devices list also picks from `computers-list`, `computers_list` and flat
    `<name>_*.json` files (`Services/DeviceInventoryService.swift:44-48,335-353`;
    `Services/BoundedFile.swift:152`). A workspace whose Macs are only in those gets `day` with
    `notCompared: legacyLayout`, so "Now" and the Timeline never read different files without
    saying so.
2.  For Macs, pick the compliance file: the newest `device-compliance` file of D, else the newest
    earlier one within `max_cache_age_hours`, the pairing the stale recount uses
    (`Services/TrendStore+StaleRecount.swift:166-169`). With none, the Mac day is `notCompared:
    noCompliance`, because records known only from compliance would read as departures and the
    merged contact date would move. **(choice)**
3.  Pick the previous compared day P: the newest kept day before D with a selectable file
    (`SnapshotPair.earlierDay`). No P: write `day` with `st: baseline` and nothing else. The first
    day of a source is a baseline, not "everything first recorded".
4.  Read F_P then F_D, one at a time, each file once, through `SnapshotPair.read(_:limit:dataDir:)`
    at the kind's limit `[D4]`, decode the rows, and pass them to the step 2 entry points that
    take rows. A read failure gives its `SnapshotReadFailure`; a decode failure is
    `.undecodable`. Either gives `day` with `st: notCompared` and the reason (review checklist
    class 16), never an empty day. Release each parse before the next read.
5.  Apply the source rules: if more than half the keys change kind, `notCompared:
    identifiersDiffer` `[D5]`. Leave out every key that occurs more than once in the day's file,
    the first occurrence included; `ChangeLogFacts` counts repeats before `FleetDevice.unique`
    would suffix them. Pair `udid:` and `id:` keys that carry one server ID (Decision 5).
6.  Keep only keys in `keep`: the keys of the source's two newest days whose `day` line is
    `compared` or `baseline`, plus the older key of any live pair. `recordChangeLog` builds
    `keep` from those two days' `DayFacts.devices.keys` (at collect, D once it is compared and
    its P). With fewer than two such days, or when those two days are not the ones this pass
    parsed (today's D was not compared, or the source landed nothing), `keep` is every key and
    no removal runs that pass (section 8). So the history build never writes lines for a
    device that has already left.
7.  For each key in both days and each fact reported on both: if the values differ after section
    4's rules, it is a `chg` line. Keys only in D get a `seen` line; keys only in P are counted in
    `left`. Joins and departures that pass the large change rule set `large`. Rollouts are not
    grouped here; the reader groups them (Decision 2).
8.  Stale: judge each key on P (at P's snapshot date) and on D (at D's) under D's rule; a
    difference is a `stale` change and the `day` line carries the rule. D's rule is today's at
    collect and the day's recorded rule in the history build (Decision 1). With no rule for D, no
    stale line.
9.  Hand D's lines and its `day` line to the pass's single write (section 6), which rewrites D's
    month file once.

**Per-day inputs.** Every input of a day comes from that day, or from today where stated:

| Input | Source | Day it comes from |
|---|---|---|
| Device rows | the kind folders of this section's step 1 | D (and P for the prior day) |
| Mac compliance rows | `device-compliance` | step 2's rule |
| Department, building, site names | `departments`, `buildings`, `sites` through `LocationNames` (`Services/DeviceInventoryService.swift:50-53,524-530`) | the same day's file; with none, the fact is absent that day, so a rename is never read as a fleet-wide change |
| School location | `school-dep-devices` and the School locations files (`Services/FleetDeviceStore.swift:435-437,468-476`; `Services/FleetDeviceConverters.swift:149-159`) | the same day's files; with none, absent |
| Mobile inventory choice | `MobileFleetService.inventorySource` | the same day's files; `Context` empty, no `sites` beyond the same-day names |
| Layer states `[D11]` | the Protect computers file and `security-risk` | the same day's files; with none, absent |
| Security policy | `SecurityPolicyConfigLoader.load(profile:)`, loaded once per pass and passed to `recordChangeLog` | today, for both days of every comparison |
| Stale rule | config at collect; the day's summary in the build | Decision 1 |

Because both days of a comparison use today's policy, a policy edit does not flip control lines
between two days. Lines written before the edit keep the policy they were judged under.

At collect, D is the newest selectable day of each source, by the same rule as the build
(Decision 6). If D already has a `day` line for the source that names an older `file` (an
earlier collect that day), D's lines for that source are dropped in the same write and D is
compared again with the newer file; a `day` line that names the newest file is left as it is
`[D6]`.

### 4. Noise rules

1.  **Absent is not a change.** A fact missing, empty, `notReported` or `notCollected` on either
    day is not compared (review checklist class 2). A layer state that describes the source (not
    collected, unreadable, withheld, no identifier, ambiguous) is absent `[D11]`. With Decision 3
    A, a change across an absent day is not recorded `[D3]`.
2.  **Normalise before comparing.** OS through `OSVersionName.normalized` and only when
    `isMeasured`; on/off through the readers; names trimmed, compared exactly (case kept, since a
    rename in case is a rename).
3.  **FileVault same-field rule, only if the gate needs it.** Step 6 measures how often the
    answering field of `FileVaultValue`'s order (partition state, `fileVault2Status`,
    `fileVault2Enabled`) differs between two days of one Mac. If FileVault fails the 5% gate, the
    rule is built: FileVault is compared only when both days read it from the same field, and
    otherwise not compared for that device that day, counted in `fvSkipped`. It then needs a
    field index on the record, set in `recordFromComputer`, and nil for a Mac with no FileVault
    reading (`Services/DeviceInventoryService.swift:547`); the merge keeps the `computers` row's
    value (`Models/Models.swift:588-617`).
4.  **Next-day reversal is noise, applied on read.** For one key and fact, a change a→b on day D
    and a change b→a on the next compared day of that source (the day whose `day` line names D as
    `prior`) cancel each other. Reversals are cancelled before rollouts are grouped, so a member
    that reversed leaves the group and the others stay. Because it is applied when the log is
    read, the history build's order and a same-day rewrite cannot defeat it. The Timeline never
    shows a cancelled pair, and the Changed filter does not match it. It shows one note per fact
    when a device had reversals in its visible window, with their dates: "FileVault turned off
    and back on the next day on 3, 9 and 14 December; this may be the server reporting two
    ways." A real change that lasts one day is hidden from the list; the note dates it `[D12]`.
5.  **The newest day is provisional.** A change on the newest compared day has no next day yet.
    The Timeline marks it "seen in one collect so far" until the next compared day keeps it
    `[D14]`.
6.  **Contact fields are not facts.** The stale transition stands for them.
7.  **A day's source is compared whole or not at all** (unreadable, too large, identifiers
    differ). The Timeline shows that day as a gap with the reason.

### 5. Backfill (the history build)

Mechanism `[D7]`: in a scheduled or headless run, after the writer compares today, the same pass
walks the kept days of each source newest first, skipping days that have a `day` line, and
compares each with its previous kept day by section 3. Newest first, the older day of one
comparison is the newer day of the next, so its `DayFacts` is kept and each compared day costs
one read of its device file (plus its compliance file for Macs). The pass collects its lines in
memory and writes them through the single write path (section 6) at the end of each month it
finishes and when it stops, so a crash loses at most the unwritten days, which the next run
compares again. Lines it writes carry `by: build`. A GUI collect does none of this (Decision 7).
A Jamf Pro workspace's build waits until the stale backfill's marker exists (Decision 1).

The pass stops at the first of: the run's remaining scan budget or a person waiting in the app
(`passShouldStop`, the same stop `backfillStaleHistoryOnce` takes), or a run stop. It has no cap
of its own.

**Time cost.** The app's own per-day read is not measured yet. Seed T, the read-and-convert time
for one day's device file, from the measured device store load: 1.81 s at 6,000, 4.34 s at
15,000 and 7.39 s at 25,000 devices (decision log, 2026-12-11). The store load also scores every
Mac, which the log does not, so these are upper bounds. Step 2 measures T with a signpost and the
numbers replace this table. Comparing two days of compact facts is about 0.007 s and is ignored.

| Devices | Today's comparison (2 reads) | History build, 51 kept days | History build, 365 kept days | Runs to finish at the 30-minute default budget |
|---|---|---|---|---|
| 500 | about 0.3 s | about 8 s | about 1 min | 1 |
| 6,000 | about 4 s | about 1.5 min | about 11 min | 1 |
| 25,000 | about 15 s | about 6.5 min | about 45 min | 2 |

Arithmetic: 2 × T; 51 × T; 365 × T; T at 500 is taken as 0.15 s (6,000's figure scaled). The
Mac rows add one compliance read per day, at most about a quarter of T (its read limit is a
quarter of the `computers` limit); mobile and School files are smaller and add in proportion.

**Lock hold.** The writer and the build run while this process holds the tick lock, which is one
per Mac (`Services/TickScheduler.swift:708-711`). A GUI collect holds it for today's comparison
only (the first column). A scheduled run holds it for at most the remaining scan budget, and a
person waiting in the app stops the build at once. For 35 workspaces at 6,000 devices and 51
kept days, the build adds about 53 minutes of lock hold in total, once, spread over the first
scheduled run of each workspace; after that, each run adds today's comparison (about 4 s).

**Memory peak.** One parsed snapshot (brief: about 220 MB at 6,000, about 900 MB at 25,000) plus
two `DayFacts` (about 30 MB at 25,000). A scheduled or headless run has no device store loaded. A
GUI collect runs today's comparison in the app process, where the device store can hold up to
1 GB at 25,000 devices (`docs/superpowers/specs/2026-12-10-device-work-design.md`, its limits table); that peak is
about 2 GB and has a limit in Non-Functional Requirements.

**Before it finishes**, the device page shows what is recorded, newest days first (they are built
first), and says "Building history from kept snapshots: 12 of 51 days done. Earlier days appear
after later scheduled runs." A workspace with no schedule says "Earlier days appear once this
workspace runs on a schedule."

### 6. Retention and removal

*   **One write path.** Every change to a month file goes through `AtomicInstall.write(_:to:mode:
    0o600, sweeping: nil)`: the pass collects its mutations (new days, a same-day replacement,
    the prune, departure removals) and writes each touched month once. There is no append open
    and no recovery rule for a half-written day: a month is either the old file or the new one.
    `sweeping: nil`, because the default `.workspace` scope is for workspace folders
    (`Engine/AtomicInstall.swift:70-77`). Cost: at 25,000 devices with a year kept, the current
    month is at most about 7.5 MB at the expected rate, so a run rewrites about 7.5 MB, plus each
    older month that names a departed device (about 7.5 MB each, on a day with departures).
*   **One owner for pruning: the change log's own prune step,** run in the same pass, after the
    writer and before the history build. It follows the kept files, not the retention setting:
    for each source, the horizon is the oldest day with a selectable snapshot in the kind folder
    now. Month files wholly before it are removed; the month that holds it is rewritten without
    the earlier lines. This covers retention off (nothing is pruned), by days, by count only,
    archive mode (archived files have left the data folder) and a file deleted by hand, with one
    rule, and the log never outlives the snapshots.
*   **An unlistable data folder prunes nothing.** The step lists each kind folder with
    `FileManager.snapshotFolderEntries(in:)` directly, not through `TrendStore.datedSnapshots`,
    which returns `[]` for both an unlistable and an empty folder (`Services/TrendStore.swift:835-836`).
    Nil (a shared volume not mounted, a refused link) skips the step with one `[info]` line.
    A listable but empty folder sets no horizon and keeps the log until a newer snapshot sets
    one. Unreadable is never empty (class 16).
*   **Workspace removal.** `ProfileService.trashLocalWorkspace` and `removeLocalWorkspace`
    (`Services/ProfileService.swift:454-476`) compute the key from `WorkspacePaths.dataDir` before
    the folder goes, and remove the workspace's log folder (removed, not trashed: it is an index
    the snapshots can rebuild). A failure to remove it is logged and does not stop the removal.
    Removal does not take the tick lock, so a pass in progress could create the folder again;
    the writer checks that the workspace's folder still exists before each month write and
    stops the pass with one `[info]` line when it does not.
*   **Moved data folder.** When the prune step runs for a workspace, any other log folder whose
    `mark.json` names the same workspace and a different data folder is removed. This needs the
    workspace present and readable, so an unmounted volume never triggers it.
*   **No launch-time orphan sweep.** A folder whose workspace cannot be found is left in place,
    because a missing workspace and an unmounted one look the same. Workspace removal and the
    moved-folder rule are the only other deletions.

### 7. Identity across days

Section 3 and Decision 5 A: exact `FleetDevice.key` per source. Mac keys are UDID, else Jamf Pro
ID (`Services/FleetDeviceConverters.swift:47-50`); mobile keys UDID from the full inventory, ID
from the light list (`:66-67,102`); School keys serial, else ID (`:123-124`). A re-enrolled
device's new key starts a new Timeline with a "first recorded" day. A key that occurs more than
once in one file is left out, the first occurrence included: the store keeps the bare key on the
first row (`Models/FleetDevice.swift:48-58`), and file order can differ between days. A `udid:`
and an `id:` key with one server ID are a pair, not a departure and a join (Decision 5).

### 8. Privacy: what never leaves the Mac

| Rule | How |
|---|---|
| Owner-only | Folders 0700 and files 0600 through `AppSupport.directory()` and `AtomicInstall.write(_:to:mode: 0o600, sweeping: nil)`, the only write path (section 6); reads refuse links |
| Not in a diagnostic bundle | The bundle reads no Application Support path (Premise 9); a test builds a bundle with a log present and asserts no log path or line is in it |
| Not in a backup | App backups are Jamf Pro and Jamf Protect configuration only (Premise 9); the `change-log` folder is excluded from Time Machine (`URLResourceValues.isExcludedFromBackup`, cited from Apple's documentation in the PR) |
| Not in a webhook | Webhook payloads are built from the run and the summary (`Services/WebhookNotifier.swift:4-9`); a test pins that no payload builder takes log input |
| Not in AI input | `FleetInsightInput` (`Intelligence/FleetInsight.swift:53`) gains no log field; a test pins its fields |
| Not in log lines | The writer's run-log lines carry counts and day stamps only, never a key, name or user (review checklist class 8); a test feeds a named device and asserts the line holds no name |
| Redactor seed | Unchanged: every stored value comes from a snapshot the bundle redactor already seeds from (`Services/DiagnosticBundleService.swift:333`), and nothing from the log is emitted |
| Removed when a device leaves | A device absent from the source's two newest days whose `day` line is `compared` or `baseline` has every `chg` and `seen` line that names it removed in that pass; only the `left` counts stay. No removal runs with fewer than two such days, on a day marked `large`, or for the older key of a `udid:`/`id:` pair. The history build skips it too (section 3, step 6). If it returns, it is "first recorded" again, and its earlier history comes back only if the log folder is removed and rebuilt `[D13]` |
| Holds about what the kept snapshots hold | Only `FleetDevice` values (Premise 6), pruned to the kept snapshots (section 6). One exception: a change on the oldest kept day keeps its old value from the day before, whose snapshot has been pruned |
| Threat model | `docs/architecture/jamf-reports-community-threat-model.md` gains the log in its stored-data list (step 14) |
| Workspace removed mid-pass | The writer checks the workspace folder before each month write (section 6), so an orphaned folder is not created again |

The log reads peer-writable snapshots on a shared workspace; it is as trustworthy as they are,
the same as every screen. It writes nothing a peer can read (class 13).

### 9. The Timeline on the device page

Placement: a new section after "Now" and before "Attention"
(`Views/DevicePageView+Sections.swift:67-86`), titled "Timeline". Shown for a device of the list
(`DevicePageInput.device`); a device looked up on the server (`.lookedUp`) shows no Timeline.

```text
Timeline
  History from 2 November · days before 11 December rebuilt from kept snapshots
  [Building history from kept snapshots: 12 of 51 days done.]           while building
  12 December   (seen in one collect so far)
    FileVault turned off
  3 December
    macOS 26.6 → 26.7 · one of 461 Macs that day
    Renamed from "Lab-12" to "Lab-12-old"
  No collect from 28 November to 2 December
  27 November · rebuilt
    Went stale (rule then: 30 days since check-in)
  25 November · not compared: the snapshot was over the read limit
  2 November · rebuilt
    First recorded
  FileVault turned off and back on the next day on 3, 9 and 14 December; this may be the
  server reporting two ways.                                             [D12]
  [Show all 84 changes]                                                  after 60 lines
```

*   Days with no change and a compared `day` line are not drawn; runs of missing days are one gap
    line. "rebuilt" marks `by: build` days, in words, not colour (class 20).
*   A stale line shows its rule only when it differs from today's rule `[D1]`.
*   When a fact on "Now" differs from the newest value the Timeline holds for it (a change across
    a day where it was not reported, Decision 3 A), the Timeline adds one line under the newest
    day: "FileVault reads on now; the change was not recorded because a collect in between did
    not report it." `[D3]`
*   A rollout line names the count ("one of 461 Macs that day"): the reader groups identical
    `(source, day, fact, a, b)` changes on 20 or more keys, and "of 461" is that count `[D2]`.
*   Capped at 60 lines with "Show all N changes" (class 12).
*   "History from" is the source's oldest `day` line; with none yet: "No history yet. It starts
    after the next collect." "First recorded" is the device's `seen` day; with no `seen` line
    (the device was present on the baseline day) it is the source's oldest `day` line.
*   "Now differs" compares a fact's "Now" value with the `b` of the device's newest `chg` line
    for that fact; with no `chg` line for the fact, there is nothing to compare and no line.
*   A month file over the read limit, or one that cannot be read, draws one gap line: "History
    for November 2026 could not be read." The rest of the Timeline is shown.
*   Reads off the main actor (class 18) through a per-workspace `ChangeLogReader` on
    `WorkspaceStore`. It loads month files lazily, newest first: the Timeline reads until it has
    60 lines and loads the rest on "Show all"; the Changed filter reads only the months in its
    window. It is cleared where `fleetDevices.clear()` runs (`Services/WorkspaceStore.swift:588,690`)
    and after a collect. It keeps no file-stat key; one is added only if the signpost shows
    re-reading is slow. First read of a large log carries an `AppLogger.signpost`.
*   Change sentences reuse `ChangeKind.label` (`Models/ChangeFilter.swift:10-22`) where a fact
    maps to a kind ("FileVault turned off", "Went stale", "Checking in again").
*   Every sentence goes through `L()`; plurals are two whole strings; stored values are shown
    through `LShown` where they are fixed English words; names and OS versions are shown as
    stored (class 17).
*   Accessible: each day is a group with its date as the spoken label; "Show all" is a button
    reachable by keyboard.

### 10. "Changed" on Devices

`[D8]` A new predicate and menu:

```text
DevicePredicate
  case changed(ChangeWindow, ChangeFact?)      nil fact: any change
ChangeWindow: String, Codable { days7, days30 }
DeviceQueryInputs
  changeLogKeys: [DevicePredicate: Set<String>]
  changeLogGroups: [DevicePredicate: [ChangeLogGroup]]   rollouts, for the bar's lines
  changeLogFirstDay: [DeviceSource: String]
```

*   `FleetDeviceStore.resolve` (`Services/FleetDeviceStore.swift:221-249`) resolves `changed`
    through the `resolveChangeLog` closure, the same way it resolves `change` and `noPrestage`:
    keys with a `chg` or `seen` line in the window, less cancelled changes.
*   Windows, per source: from the newest compared day − N + 1 through the newest compared day,
    both inclusive, N = 7 or 30. A day 7 days before the newest is outside `days7`.
*   The menu sits in the filter bar (`Views/DeviceListView+Filters.swift:9-24`), shown only when
    the workspace has at least one compared day. A window that starts before the first recorded
    day of every listed source is shown disabled with the reason. "Listed" means the sources of
    the platforms the filter bar has selected, or every source with none selected.
*   The filters sentence (`DeviceListText.filters`) says "changed in the last 7 days (history from
    2 November)". When rollouts fall in the window, one line each under the bar: "macOS 26.6 →
    26.7: 461 Macs on 3 December", capped "N of M".
*   A carried query is validated on decode like `ChangeFilter`: an unknown window or fact rejects
    the whole carried query, because `DeviceQuery.init?(userInfo:)` returns nil when decoding
    fails (`Models/DeviceQuery.swift:82-89`) and the synthesized `Codable` throws on an unknown
    raw value.
*   Layout change: visual verification at `PageScaffold.minSupportedWidth` (CLAUDE.md), and
    `LocalizationLayoutTests` in seven languages.

### 11. What each workspace gets

| Piece | Jamf Pro | Jamf School | Jamf Protect only | Demo mode |
|---|---|---|---|---|
| Writer and history build | Macs and mobile | School devices (section 1's School column) | None: no MDM source; the pass gates on `environment.mdm != nil` (`Services/CollectRouter.swift:388`), without the stale pass's `detected.type != .jamfSchool` | Never runs (class 10) |
| Timeline | Macs and mobile | All School devices: name, OS, managed, supervised, location, stale, first recorded | No device page | From `DemoData`: a fixed set of lines for a few demo devices, including a rollout, a gap, a rebuilt day and a reversal note |
| Changed filter | Yes | Yes | No Devices screen | Over the demo lines |
| Layer presence `[D11]` | Logged, with Protect or Security Cloud in the workspace | Protect only where the workspace pairs it; no Security Cloud (it cannot be matched on School) | None | Demo lines include one |
| Protect versions | Not logged in 3.0 `[D2]` | Not logged | None | None |

The Jamf School stale line uses the School check the list uses
(`Services/FleetDeviceStore.swift:660-661`), with the rule its summary records
(`Engine/ReportEngine+SchoolSummary.swift:43`). The School device scan lands after the post-claim
block (`Services/CollectRouter.swift:400`); no logged School fact comes from it.

### What does not change

The daily summary, Trends, alerts, webhooks, the workbook, the HTML report, the Overview's change
rows and their `ChangeFilter` links, Fleet Drift, the device store's newest-day load, retention.

## Non-Functional Requirements

### Limits

Targets, not measurements: step 2 and the Verification Plan measure them on synthetic 500,
6,000 and 25,000-device workspaces with a release build, and a miss is a finding before Group 3.

| Measure | 500 | 6,000 | 25,000 |
|---|---|---|---|
| Timeline open, first lines on screen | 0.2 s | 0.5 s | 1 s |
| Changed filter resolve, 30-day window | 0.1 s | 0.5 s | 2 s |
| Time added to a GUI collect (today's comparison) | 0.5 s | 5 s | 20 s |
| Peak memory added by a scheduled pass (no device store loaded) | 100 MB | 300 MB | 1 GB |
| Peak memory of a GUI collect, device store loaded | 300 MB | 1 GB | 2 GB |
| Tick-lock hold added to one scheduled run | at most the remaining scan budget | same | same |

If a GUI collect at 25,000 devices passes 2 GB, the GUI collect leaves today's comparison to the
next scheduled run, and the page says history updates after it.

### Privacy, cost and floors

*   Privacy: section 8. Cost: sections 2 and 5.
*   Floors: macOS 15; Swift 6.1, 6.2 and 6.4 (CI's three toolchains); no new dependency; no
    config key.

### Rollout and rollback

1.  **Real-data gate, before Group 3 lands.** The owner runs step 6 on: the real fleet the brief
    measured (about 680 Macs, 51 days), a Jamf School workspace, an NFR workspace
    with mobile devices, and the synthetic large fleet. It passes when, for every fact, reversals
    are at most 5% of surviving changes, no `os` change is two forms of one version, and the
    surviving non-rollout rate is within twice the 1 to 2% the brief measured, and no device shows
    a visible a→b→a for one fact within seven days. The run also reports how often FileVault's
    answering field differs and how many Mac days had no same-day compliance file. A fact that fails
    is left out of the fact list (section 1) until its noise is explained; the result is written
    into this document and the decision log.
2.  **3.0 beta.** The writer and history build ship enabled; there is no switch (no config key).
    Release notes state the disk and time cost table and that history starts from the snapshots
    the workspace keeps.
3.  **Upgrade.** A 3.0 install starts with no log; the first collect of each workspace writes a
    baseline or today's comparison, and its first scheduled run starts the history build.
    Downgrade to 2.x leaves the folder unread. Removing the whole folder by hand loses nothing
    the snapshots cannot rebuild; it also brings back the history of a device that left and
    returned (Decision 13).
4.  **Watch.** The run log's `[info]` counts per collect; a not-compared reason that recurs on a
    workspace is a finding for the epic.

## Risks and Mitigations

| Risk | Mitigation |
|---|---|
| The noise rules do not remove the FileVault and OS noise on other fleets | The real-data gate in Rollout, per fact, before release |
| The reversal rule hides a real one-day change | The page's reversal note dates it `[D12]` |
| A partial collect reads as departures and removes history | The day is marked with the large change rule; removal needs absence from two compared or baseline days, never runs on a `large` day, and skips `udid:`/`id:` pairs `[D13]` |
| A stale-rule change between two days reads as the fleet going stale | Both days are judged under the later day's rule |
| Reversal and departure rules depend on the order days are written | Reversals are applied on read; departed keys are skipped by the build; a test compares both build orders |
| Light-list fallback on mobile flips every key | Identifiers-differ rule leaves the day not compared |
| History build time at 25,000 devices and a long kept history | Scheduled runs only, stopped by the scan budget or a person waiting; newest first, resumable; T measured in step 2 |
| Memory peak in a GUI collect, beside the loaded device store | Today's comparison only; one parse at a time; a limit in Non-Functional Requirements, and its fallback |
| A second store of names and users | Section 8; Time Machine exclusion; removal on departure |
| Disk on an operator Mac with 35 large workspaces and retention off | Section 2's table in the release notes; the log is under 1% of the snapshots it indexes |
| A changed `jamf_cli.data_dir` | Moved-folder rule removes the old log; the new one builds again |
| The stale rule for a backfilled mobile or School day | Only a rule the day's summary recorded is used; otherwise no stale line. School summaries record it (`Engine/ReportEngine+SchoolSummary.swift:43`); a mobile-only Jamf Pro day has none (`Services/SummaryJSONParser.swift:570,716`) |
| Layer presence depends on the Security screens' layer states | The step that writes layer facts lands after them; until then no layer line is written |
| Two readers of one day's Mac files drifting | The per-file entry point (`computers` plus `device-compliance`, merged) is the newest-file loader's own body; the newest loader calls it. Patch failures are left out of the log |

## Alternatives Considered

### Alternative A: SQLite, or one file per device

Rejected by the owner (brief, "Already decided"). SQLite adds a dependency the project avoids;
one file per device is 25,000 files per workspace and a directory listing per page.

### Alternative B: Read the kept snapshots when the page opens, no log

No new store. Reading 30 days whole at 6,000 Macs is about 30 parses of 58 MB per page open, and
near the read limit at 25,000. Rejected for time.

### Alternative C: Log raw snapshot fields, as the measurement script did

The measurement showed 34% of device-days differing, most of it two forms of one value. Rejected:
the log would show flip-flops (brief, "What the design must take from this", item 1).

### Alternative D: Reuse `SnapshotFleetDrift` for the Mac facts

Its identity is Jamf ID then serial, the device list's is UDID (Premise 1); it covers OS, FileVault
and stale only, Macs only. Kept as a parity test (Decision 3).

### Alternative E: A last-day facts file

Decision 3 B. Advised against by the earlier review and weighed again there: it saves one read per
collect and carries values across absent days, at the cost of a second copy of names.

### Alternative F: Match a device on any identifier

Decision 5 C. Two identity rules for one device.

### Alternative G: Raw-gap entries for every missing field

Carry-over C2. Would log absence as a state; absent is not a change (class 2). The `day` line
records a source that was not compared instead.

### Alternative H: A collect-record check per day

Carry-over C6: confirm each kept day was a complete collect from the collect records. Records for
old days are not kept with the snapshots, and a peer's records are peer-writable. The large change
rule and the two-day departure rule do the same job from the data.

### Alternative I: Hold the newest day until the next collect confirms it

Never shows a change that might be reversed, but leaves the help desk blind for a day. Decision
14 B; the default shows it marked provisional (section 4, rule 5).

## Detailed Implementation Plan

Paths are relative to the repository root; `Sources/` means `app/Sources/JamfReports/` and
`Tests/` means `app/Tests/JamfReportsTests/`. Four groups, in order. Each step compiles, passes
its tests and leaves the app usable; each lands with a caller or a test that exercises it.
Every step that adds user-visible text also updates `app/Localization/Localizable.xcstrings`
(after `app/scripts/sync-strings.zsh --prune-stale`, translated to all seven languages) and
`app/Localization/glossary.md` (Timeline, Building history, rebuilt, Changed).

### Declarations

```text
// Sources/Models/ChangeLog.swift
enum ChangeFact: String, Codable, Sendable, CaseIterable
    seen, name, os, user, department, building, site, location, managed, supervised,
    fileVault, sip, firewall, gatekeeper, bootstrapToken, passcode, dataProtection,
    activationLock, jailbreak, stale, layerProtect, layerSecurityCloud
enum DayStaleInputs: Sendable
    mac(StaleInputs, binaryMissing: Bool), mobile(lastSeen: Date?), school(lastCheckin: Date?)
struct DayFacts: Sendable                                        // section 1
enum DayState: String, Codable { compared, baseline, notCompared }
enum WrittenBy: String, Codable { collect, build }
struct DayKey: Hashable, Sendable { day: String; source: DeviceSource }
struct DayLine: Codable, Sendable, Equatable                     // section 1's day fields
    d: String; s: DeviceSource; st: DayState; why: String?; by: WrittenBy; file: String
    cfile: String?; prior: String?; n, rep, joined, left, rekeyed: Int?; large: Bool?
    fvSkipped: Int?; rule: String?
struct ChangeLine: Codable, Sendable, Equatable { d: String; s: DeviceSource; k: String
    f: ChangeFact; a: String; b: String }
struct SeenLine: Codable, Sendable, Equatable { d: String; s: DeviceSource; k: String }
enum ChangeLogLine: Sendable, Equatable                          // one case per `t`
    day(DayLine), change(ChangeLine), seen(SeenLine)
    init?(jsonLine: Data); func jsonLine() -> Data              // sorted keys, per-line decode
struct ChangeLogGroup: Sendable, Equatable                       // a rollout, built on read
    source: DeviceSource; day: String; fact: ChangeFact; a: String; b: String; keys: Set<String>
struct ChangeLogView                                             // read-time rules, pure
    static func visible(_ lines: [ChangeLogLine], rolloutMinimum: Int = 20)
        -> (lines: [ChangeLogLine], groups: [ChangeLogGroup], reversals: [ChangeFact: [String]])
struct ChangeLogMark: Codable                                    // mark.json, schema 1

// Sources/Services/ChangeLogCompare.swift      pure
enum ChangeLogCompare
    static func compare(prior: DayFacts, current: DayFacts, keep: Set<String>,
                        rule: StaleRule?) -> [ChangeLogLine]

// Sources/Services/ChangeLogFacts.swift        nonisolated, off the main actor
enum ChangeLogFacts
    static func dayFacts(_ source: DeviceSource, file: URL, complianceFile: URL?, dataDir: URL,
                         inputs: DayInputs, policy: SecurityControlPolicy, snapshotDate: Date,
                         limitOverride: Int? = nil) -> Result<DayFacts, SnapshotReadFailure>
    // DayInputs: the same-day lookup files of section 3's per-day inputs table
    // each file is read at BoundedFile.limit(forKind:); limitOverride is for tests only

// Sources/Services/ChangeLogStore.swift
struct ChangeLogStore: Sendable
    init(dataDir: URL, workspace: String, root: URL = AppSupport.directory())
    func months() -> [String]                                    // newest first
    func lines(month: String) -> Result<(lines: [ChangeLogLine], skipped: Int), SnapshotReadFailure>
    func apply(_ edits: ChangeLogEdits) throws                   // the one write path
    static func removeWorkspace(dataDir: URL) throws
    static func removeMoved(workspace: String, keeping dataDir: URL, root: URL) throws
    var mark: ChangeLogMark? { get }; func write(_ mark: ChangeLogMark) throws
struct ChangeLogEdits                                           // collected over one pass
    add: [String: [ChangeLogLine]]                               // by day
    replaceDays: Set<DayKey>; removeDevices: [DeviceSource: Set<String>]
    horizon: [DeviceSource: String]

// Sources/Services/WorkspaceStore+ChangeLog.swift
final class ChangeLogReader                                      // per workspace, lazy by month
    func timeline(for key: String, source: DeviceSource, limit: Int?) async -> TimelineResult
    func keys(changed window: ChangeWindow, fact: ChangeFact?) async
        -> (keys: Set<String>, groups: [ChangeLogGroup], firstDay: [DeviceSource: String])
    func clear()

// Sources/Services/FleetDeviceStore.swift
var resolveChangeLog: (@Sendable (ChangeWindow, ChangeFact?) async
    -> (keys: Set<String>, groups: [ChangeLogGroup], firstDay: [DeviceSource: String]))?

// Sources/Services/PerMacStoreKey.swift
enum PerMacStoreKey
    static func forDataDir(_ dataDir: URL) -> String   // SHA-256 hex of resolved, standardised path

// Sources/Engine/ReportEngine+ChangeLog.swift
extension ReportEngine
    static func recordChangeLog(workspace:dataDir:summariesDir:policy:staleRule:build:now:
                                shouldStop:onLine:)          // build: false in a GUI collect
```

`DeviceSource.rawValue` is the stored `s`; there is no separate source enum. `ChangeFact` stays
a flat `String` enum so its stored value is its raw value.

**Data-model and saved-format additions for owner sign-off:** `DevicePredicate.changed(ChangeWindow,
ChangeFact?)`, which is encoded into saved and linked queries (step 12);
`DeviceQueryInputs.changeLogKeys`, `changeLogGroups`, `changeLogFirstDay` (step 12); the on-disk
line schema and `mark.json`, schema 1 (step 3); the FileVault field index on
`DeviceInventoryRecord`, only if step 6 shows it is needed.

### Target Files to Create/Modify

#### Group 1: readers, model and comparison (no screen changes)

##### 1. `Sources/Services/PerMacStoreKey.swift` (Create); `Sources/Services/TrendStore+StaleRecount.swift` (Modify)

*   **Type / Scope**: refactor; one shared key function.
*   **Proposed Changes**: Move the digest at `:260-263` into `PerMacStoreKey.forDataDir`;
    `StaleAgesStore.init` calls it. `[D10]`
*   **Tests**: `Tests/PerMacStoreKeyTests.swift` (Create): the key for a path equals the digest the
    old code computed (a fixed expected hex), and a symlinked path gives the target's key.
    Existing stale-recount tests pass unchanged.

##### 2. `Sources/Services/DeviceInventoryService.swift`, `Sources/Services/SchoolFleetService.swift`, `Sources/Services/MobileFleetService.swift`, `Sources/Services/ProtectDashboardService.swift`, `Sources/Models/SecurityCloudSummaryFigures.swift` (Modify)

*   **Type / Scope**: new entry points that take decoded rows; no behaviour change for the
    newest-file loads.
*   **Proposed Changes**: Entry points that take rows, so each file is read once, by the caller,
    through `SnapshotPair.read`:
    *   `DeviceInventoryService.records(computerRows:complianceRows:snapshotDate:locations:)`,
        the body of `loadFromDisk`'s `computers` and `device-compliance` handling and their merge,
        with its warnings; `loadFromDisk` calls it for the newest files and adds patch failures,
        so the newest load and the per-day load are one function.
    *   `MobileFleetService.snapshot(inventoryRows:listRows:)`, the body of `assemble`;
        `load(listURL:inventoryURL:profilesURL:)` calls it and keeps its test-seam comment.
    *   `SchoolFleetService.devices(rows:date:)`, the body after `readRows`; `load(dataDir:now:)`
        calls it for the newest.
    *   For layer presence `[D11]`: the Protect computers rows and `SecurityRiskRow` rows decoded
        from given data, beside `ProtectDashboardService.load(overviewURL:…)` and
        `SecurityRiskRow.load(dataDir:)`.

    Measure T (section 5) with an `AppLogger.signpost("Change log day read")` around the read and
    convert of one day.
*   **Tests**: `Tests/DeviceInventoryPerFileTests.swift` (Create; there is no
    `DeviceInventoryServiceTests.swift`), `Tests/SchoolFleetServiceTests.swift`,
    `Tests/MobileFleetServiceTests.swift` (Modify): the newest load is unchanged on existing
    fixtures; the rows entry point on the newest file's rows equals it.

##### 3. `Sources/Models/ChangeLog.swift` (Create)

*   **Type / Scope**: new model and codec.
*   **Proposed Changes**: The declarations above; JSON-lines codec with sorted keys and a POSIX
    day formatter; per-line decode that skips and counts a bad line, an unknown `t` and an
    unknown `f`.
*   **Tests**: `Tests/ChangeLogCodecTests.swift` (Create): round trip of every line type; an
    unknown `t`, an unknown `f`, a truncated last line and a non-UTF-8 line are skipped and
    counted; an unknown `mark.json` schema is reported; values are never localized (run under
    `JRC_PSEUDO_L10N=1` and compare bytes).

##### 4. `Sources/Services/ChangeLogFacts.swift` (Create)

*   **Type / Scope**: new reader, off the main actor.
*   **Proposed Changes**: `dayFacts` per source: one `SnapshotPair.read` per file at the kind's
    limit (`computers` and the mobile kinds at `inventoryLimit`, 256 MB; `device-compliance` and
    `school-devices` at 64 MB, `Services/BoundedFile.swift:151-156,197-200`) `[D4]`; a decode
    failure maps to `.undecodable`; rows through the step 2 entry points and
    `FleetDeviceConverters`; facts by section 1's table and the per-day inputs of section 3;
    repeated keys counted and left out before any `unique`; the stale inputs kept. Layer facts
    are read only once the Security screens' `FleetDevice.layers` exists `[D11]`.
*   **Tests**: `Tests/ChangeLogFactsTests.swift` (Create) on captured jamf-cli fixtures (never
    written from documentation): a Mac day, a rich and a light mobile day, a School day; absent
    values missing, `26.7.0` stored as `26.7`, a key repeated twice leaves out both rows, an
    oversize file (a limit injected small) gives `tooLarge`, an undecodable file gives
    `undecodable`, a symlinked file is refused; a day with no same-day department file has no
    department fact.

##### 5. `Sources/Services/ChangeLogCompare.swift` (Create); `Sources/Engine/SnapshotFleetDrift.swift` (Modify)

*   **Type / Scope**: pure comparison and read-time rules; one extracted calculator.
*   **Proposed Changes**: Section 3 steps 5 to 8 in `ChangeLogCompare`, and section 4 rule 4 and
    the rollout grouping in `ChangeLogView.visible`, both pure. Extract `static func
    largeChangePercent(moved:currentCount:priorCount:)` on `SnapshotFleetDrift`; the instance
    property calls it, and `compare` calls it, so there is one calculator.
*   **Tests**: `Tests/ChangeLogCompareTests.swift` (Create), one test per rule: baseline; on to
    off is one `chg`; on, off, on over three days is hidden by `visible` and listed once in
    reversals with its date, whichever order the two days were compared in; absent on either
    side not compared; 20 equal changes are one group and 19 are 19 lines; a reversal by one
    group member leaves that member out of the group; key-kind flip over half gives
    `identifiersDiffer`; a 30% key-kind flip for two days pairs the keys and leaves earlier
    history in place; a large change sets `large`; a stale-rule change between the days writes
    no stale line for a device fresh on both days under D's rule; a stale line only with a rule;
    a key outside `keep` is not written; a test that would fail if `compare` returned nothing
    (`docs/testing.md`). `Tests/Engine/SnapshotFleetDriftTests.swift` (Modify): the static function
    equals the instance property. Parity: `Tests/ChangeLogDriftParityTests.swift` (Create) runs
    `SnapshotFleetDrift` and `compare` on one fixture pair and asserts equal OS-changed sets on
    the devices both match `[D3]`.

##### 6. `Tests/ChangeLogRealDataTests.swift` (Create)

*   **Type / Scope**: opt-in release-gate test; not part of a normal `swift test` run.
*   **Proposed Changes**: Skipped unless `JRC_CHANGELOG_WORKSPACE` names a workspace data folder.
    Runs `dayFacts` and `compare` over every kept day, writes nothing, prints per source and
    fact: change lines, rollout groups, reversals, not-compared days with reasons, how often
    FileVault's answering field differs between days, T per day, peak memory. Fails when any
    fact's reversals exceed 5% of its surviving changes, when any device shows a visible a→b→a
    for one fact within seven days (the flip-flops the next-day rule did not catch), or when any
    `os` change has `a` and `b` equal after normalisation. The release gate (Rollout).
*   **Tests**: this file is the test; `swift test` without the variable skips it.

##### 7. `Sources/Services/ChangeLogStore.swift` (Create)

*   **Type / Scope**: new store, one write path.
*   **Proposed Changes**: Folder under `AppSupport.directory()/change-log/<key>/`, 0700, Time
    Machine exclusion on `change-log`; every write through `apply(_:)`, which rewrites each
    touched month once through `AtomicInstall.write(_:to:mode: 0o600, sweeping: nil)`; reads
    through `BoundedFile.read` at `inventoryLimit`, links refused, one month at a time;
    `removeWorkspace`; `removeMoved`; `mark.json`.
*   **Tests**: `Tests/ChangeLogStoreTests.swift` (Create): modes 0600/0700; a symlinked month file
    or folder is refused and written through to nothing; `apply` with new days, a replaced day,
    removed devices and a horizon in one call writes each month once; the horizon drops whole
    months and trims the boundary month; removing devices leaves other keys' lines; a month over
    the limit reads as `tooLarge` and the others still read; the backup exclusion is set; an
    unknown `mark.json` schema removes the folder.

#### Group 2: the writer, the history build and removal

##### 8. `Sources/Engine/ReportEngine+ChangeLog.swift` (Create); `Sources/Services/CollectRouter.swift` (Modify)

*   **Type / Scope**: new post-collect pass and its call site.
*   **Proposed Changes**: `recordChangeLog` runs inside the post-claim block, after
    `backfillStaleHistoryOnce`, behind its own guard after `Services/CollectRouter.swift:398`:
    `if peer == nil, environment.mdm != nil, !demoMode`, with no `detected.type` check, so Jamf
    School runs it. It is already inside `TickLock.bodyHoldsLock`. `peer == nil`, because a
    peer's merge can move snapshots mid-read; skipping keeps the day for the next collect. A nil
    `summariesDir` still runs the writer, with no backfilled stale lines. `build` is
    `ReportEngine.runStop != nil` (a scheduled or headless run) `[D7]`; the policy is
    `SecurityPolicyConfigLoader.load(profile:)` and the stale rule today's config. Order: today's
    comparison per source, the prune step with device removals, then, when `build` and the stale
    backfill marker exists (Jamf Pro), the history build newest first until `passShouldStop`;
    all of it lands in one `ChangeLogStore.apply` per month. One `[info]` line of counts
    ("change log: 3 days compared, 41 changes, 1 rollout; history 12 of 51 days"). The peer-skip
    line at `Services/CollectRouter.swift:361-364` gains "change log" in its list of passes.
*   **Tests**: `Tests/CollectRouterChangeLogTests.swift` (Create): a failed collect writes
    nothing; a live peer claim skips it with the shared line naming the change log; a
    Protect-only workspace writes nothing; a School workspace writes School lines; without the
    tick lock nothing is written; a GUI collect writes today's comparison and no build day; a
    stop mid-build resumes on the next run and every kept day ends with a `day` line; a second
    collect on one day replaces that day's lines; a fixture built at collect, day by day, and one
    built by the history build give the same `ChangeLogView.visible` lines; a device absent from
    the two newest days whose `day` line is `compared` or `baseline` is gone from every line; two light-list mobile days after full-inventory
    days leave earlier history in place; no removal runs on a `large` day; the `[info]` line
    holds no device name; demo mode writes nothing; a workspace folder removed mid-pass stops the
    pass and leaves no log folder.

##### 9. `Sources/Services/ProfileService.swift` (Modify)

*   **Type / Scope**: removal of a workspace's log.
*   **Proposed Changes**: `trashLocalWorkspace` and `removeLocalWorkspace` remove the workspace's
    log before the folder goes; failure logged, removal continues. The moved-folder rule lives in
    the prune step (step 8, `ChangeLogStore.removeMoved`).
*   **Tests**: `Tests/ProfileServiceTests.swift` (Modify): trash and remove each delete the log of
    that workspace and no other; a missing log is not an error. `Tests/ChangeLogStoreTests.swift`:
    an unlistable kind folder prunes nothing; a listable empty one prunes nothing; a log whose
    mark names the workspace and another data folder is removed, one that names another
    workspace is kept.

#### Group 3: the Timeline and the Changed filter

##### 10. `Sources/Services/WorkspaceStore+ChangeLog.swift`, `Sources/Models/DemoData+ChangeLog.swift` (Create); `Sources/Services/WorkspaceStore.swift` (Modify)

*   **Type / Scope**: per-workspace reader, wired into the store.
*   **Proposed Changes**: `ChangeLogReader`, loaded off the main actor, month by month, newest
    first; cleared where `fleetDevices.clear()` is called (`Services/WorkspaceStore.swift:588,690`)
    and after a collect. `WorkspaceStore` sets `fleetDevices.resolveChangeLog` beside
    `resolveChange` (`Services/WorkspaceStore.swift:548`). Demo mode reads `DemoData` lines only.
*   **Tests**: `Tests/WorkspaceStoreChangeLogTests.swift` (Create): profile switch, demo toggle
    and a collect clear it; the Timeline of a device reads only the months it needs (a read
    counter, as `FleetDeviceStore.factReads` does); demo reads no disk.

##### 11. `Sources/Views/DevicePageView+Timeline.swift`, `Sources/Views/TimelineText.swift` (Create); `Sources/Views/DevicePageView+Sections.swift` (Modify)

*   **Type / Scope**: new page section; layout change.
*   **Proposed Changes**: Section 9. `TimelineText` holds the pure wording functions (day
    headings, change sentences reusing `ChangeKind.label`, gap, unreadable month, rebuilt,
    provisional, dated reversal note, rule label, rollout count, cap) so they test without a
    view. `deviceSections` draws `timelineSection` after `nowSection`. Layout primitives change:
    commit marked `DRAFT — needs visual verification`.
*   **Tests**: `Tests/TimelineTextTests.swift` (Create): every sentence, both plural forms, the
    rule label only when the rule differs and by days only for mobile and School, a cancelled
    change never listed, the reversal dates, the 60-line cap with "Show all N".
    `Tests/DevicePageRenderTests.swift` (Modify): the page renders with and without history,
    while building, with an unreadable month, for a School device, in demo mode.
    `LocalizationLayoutTests` under `JRC_L10N_LAYOUT=1` in seven languages.

##### 12. `Sources/Models/DeviceQuery.swift`, `Sources/Services/FleetDeviceStore.swift`, `Sources/Views/DeviceListView+Filters.swift`, `Sources/Views/DeviceListText.swift` (Modify)

*   **Type / Scope**: new predicate and menu; saved-format addition; layout change.
*   **Proposed Changes**: Section 10 `[D8]`. `resolve` calls `resolveChangeLog`, set by
    `WorkspaceStore` as `resolveChange` is (`Services/FleetDeviceStore.swift:40-41`). Layout
    change: commit marked DRAFT.
*   **Tests**: `Tests/DeviceQueryTests.swift` (Modify): the predicate matches keys in the window,
    a change on day N − 1 before the newest inside `days7` and one on day N outside it, not
    cancelled ones, rollout members; encode and decode; an unknown window rejects the carried
    query. `Tests/FleetDeviceStoreTests.swift` (Modify): resolve fills `changeLogKeys` and first
    days. `Tests/DeviceListTextTests.swift` (Modify): the sentence and the rollout lines with
    "N of M".

#### Group 4: documents and privacy pins

##### 13. Privacy tests: `Tests/DiagnosticBundleServiceTests.swift`, `Tests/WebhookNotifierTests.swift`, `Tests/FleetInsightInputTests.swift` (Modify)

*   **Type / Scope**: tests only.
*   **Proposed Changes**: None to sources.
*   **Tests**: a bundle built with a log present holds no log path or line; no webhook payload
    builder takes log input; `FleetInsightInput`'s fields are pinned.

##### 14. `CHANGELOG.md`, `README.md`, `docs/architecture/app-architecture.md`, `docs/architecture/jamf-reports-community-threat-model.md`, `docs/wiki/03-App-Dashboards.md`, `docs/wiki/08-Jamf-School.md`, `docs/wiki/11-Data-Provenance.md`, `docs/wiki/Glossary.md` (Modify)

*   **Type / Scope**: documents.
*   **Proposed Changes**: Unreleased Added bullets (Timeline, Changed filter, history build and its
    cost, and that history builds in scheduled runs); Key services rows for the new services; the
    log in the threat model's stored-data list with its protections; the wiki pages say what a
    School workspace gets and where history comes from; Glossary terms.
*   **Tests**: none (docs).

### Verification Plan

*   **Compilation/Build**: `cd app && swift build --build-tests` on the host (Swift 6.4) and in
    both CI-parity toolchains (Swift 6.1 and 6.2) before each group is called done.
*   **Unit Tests**: `cd app && swift test`, one run at a time; full suite at the end of each
    group, with executed and failed counts reported.
*   **Static Analysis**: the `class-sweep` skill over each group's diff, answering classes 1, 2,
    4, 5, 8, 9, 10, 12, 13, 14, 16, 17, 18 and 20; its block kept for the PR body.
*   **E2E**: the `verify` skill after Group 2 (workbook and HTML report unchanged);
    `HTMLWithWorkbookGUITests.testNoTranslatedTextReachesAReportOrItsLog` passing.
*   **Measurements**: T, history build time, lock hold and peak memory with a release build on
    synthetic 6,000 and 25,000-device workspaces and one real workspace, checked against the
    Non-Functional Requirements limits; the numbers replace section 5's seeded T.
*   **Real data**: step 6 on the workspaces named in Rollout.
*   **Visual**: the owner's pass at `PageScaffold.minSupportedWidth` for the device page and the
    Devices bar, on an NFR workspace, a Jamf School workspace and demo mode, dark.

## Future Improvements

*   XProtect and the Jamf binary version as rollout facts (Decision 2's second decode).
*   Protect connection, signature and agent versions (Decision 11 C).
*   Exempting security controls from the reversal rule once the gate allows it (Decision 12 B).
*   "Since the last collect" for mobile devices, and linking the Overview's change rows to the
    log (Decisions 8 and 9).
*   A display-only note linking a re-enrolled device to its earlier record (Decision 5 B).
*   Enrollment method as a fact, after the real-data gate explains its changes.
*   A date picker for the Changed filter (Decision 8 C).

## Additional Resources

*   The design brief and the carry-over note (no committed copy).
*   The measurement script used for the brief's figures (no committed copy).
*   The review checklist: `docs/superpowers/review-checklist.md`.
*   The device work spec: `docs/superpowers/specs/2026-12-10-device-work-design.md`.
*   The Security screens spec: `docs/superpowers/specs/2026-12-13-security-screens-design.md`, and
    the Protect conflict note (no committed copy).
*   The review of this draft (no committed copy).

--------------------------------------------------------------------------------

*Drafted with EGM*
