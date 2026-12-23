# Action logs (epic #390) — mini-spec

Date: 2026-12-22. Base: `development` at 3525e938. Status: draft 3, revised after two plan reviews
for the 3.0 slice. It builds on `dev/jamf-cli-1-40` (the 1.40 catalog and retry seam).

## Overview

jamf-cli 1.40.0 adds `pro action-logs list|get|devices`, the Jamf Pro log of mass actions (delete,
wipe, lock, unmanage). The 3.0 slice is one opt-in collect kind that reads `list`, reduces it to
counts before anything is saved, and one workbook sheet. Every state in which the sheet cannot show
counts is named. No requestor, target or device name, and no id, is read into the snapshot (a `pro backup` on 1.40
writes its own raw `action-logs` folder with names; backups are outside this claim). The
Needs Attention items, the mass threshold and the webhook line are deferred (Non-Goals). Shapes:
`docs/architecture/jamf-cli-json-shapes.md` on `dev/jamf-cli-1-40`.

## Premises checked

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | The app has no action-log code. | proven | `rg -n -i 'action-log\|actionLog\|action_log' app/Sources app/Tests` finds nothing. |
| P2 | `list` rows are `{id, createdTime, requestor, actionType, target, status}`; `statusSummary` is on `get` only. A Jamf Pro 11.34.1 NFR server holds one row: DELETE, COMPLETED. | proven | Read-only capture, 1.40.0. |
| P3 | The spec has 8 action statuses (PENDING, PROCESSING, COMPLETED, FAILED, MIXED, CANCELED, AWAITING_APPROVAL, NOT_EXECUTED) and 4 types (DELETE, WIPE, LOCK, UNMANAGE). Only COMPLETED and DELETE were observed. | read | `ActionLog*V1` in jamf-cli's `JamfProAPI.yaml`. Any fixture for the other values is marked unobserved. |
| P4 | The slice reads three keys only: `actionType`, `status`, `createdTime`. All three print on 11.34.1. `target.deviceCount` and every name are never read. | proven | P2 capture. |
| P5 | A login without View Event Logs exits 5 with that privilege in the hint; the API also 403s a site context. | proven / read | The exit 5 was run; the site rule is from the spec. |
| P6 | `serverStateKinds` feeds "collected by default" (`CommandCatalog.usedWhenGrantedArguments`) and `untilFirstLandingKinds`; the opt-in gate keys on `serverHealthOptInKinds` (`ReportEngine+CollectPlan.swift:394`). `serverHealthKinds` is the union of both, so quiet refusal, reduction and the Platform skip reach an opt-in kind. | read | `Engine/ReportEngine.swift:2342-2358`. |
| P7 | `callTimeout(for:)` gives a server-health kind 180 s unless it is `adeDevicesKind`, which keeps the kind limit. | read | `Engine/ReportEngine.swift:2366-2371`. |
| P8 | No raw payload is written before the reduction. | open | The build proves it (D2, matrix 21). |

## Goals

- A "Action Logs" sheet: counts by action type and status for the last 30 days, open actions of any age.
- Every non-count state is named apart (D4); none reads as 0, empty or success.

## Non-Goals (deferred until real FAILED, PENDING or approval rows exist)

The NFR server stays on Jamf Pro 11.34.1 until 2027-01-09, after the 3.0 release. 11.34.1 has no
Change Approval, so AWAITING_APPROVAL, NOT_EXECUTED and MIXED, and the 11.35 fields, cannot be
captured before 3.0 ships, and the items would rest on documentation. That is why they wait. The
first step of the follow-up is to capture real rows, read-only, after that date; the items are
designed from them.

- The Needs Attention codes, the mass threshold and the webhook line. Notes for their spec: an item's
  `count` is sightings, so an action count goes in the message as two whole plural strings; an item
  must survive a stale, refused or unreadable run unchanged, as site scope does, and a dismissed item
  must not hide a new failure; a code needs a `destination` case; cards come from daily-summary
  metrics (`MetricAlertEvaluator.swift:48`), so a webhook line needs a metric first.
- Per-device rows, `get`, names, `failureReason`, `decidedBy`, config keys, Trends, HTML sections.

## Decisions

**D1. The kind.** `action-logs`, a row of `collectCommandMatrix`: `["-p", profile, "pro",
"action-logs", "list", "--all", "--output", "json"]`. It goes in `serverHealthOptInKinds` alone, never
`serverStateKinds` (P6), so it is off until `jamf_cli.collect_opt_in` lists it. Also needed:
`minimumJamfCLI["action-logs"] = "1.40.0"`, a `CollectionTier` row (inventory, as `api-integrations`),
`knownCollectKinds`, `ReportEngine+FleetSides`, a `ServerHealthReduction.reduce` case, and the privilege. `optionalPrivileges` is derived
(`CommandCatalog.swift:229`); the sites are `bundledOptionalPrivileges` (:281) and, if the 1.40
catalog row names none, `supplementalPrivileges["pro action-logs list"]`, either way View Event Logs.
The catalog test fixture moves from 1.38.0 to 1.40.0 with its count assertions
(`CommandCatalogTests.swift:191-193`). The sibling readers of the set each get a case in
the plan: `CollectSkip` (43, 48), `CollectSkipConfigWriter` (62, 96), `CollectSourcesPlan` (281),
`CommandCatalog` (163, 179), `ConfigDoctorService+ServerHealth` (36, 79), `+Values` (571),
`SharedConfigPin` (531), `WorkspaceStore+Automation` (890). Literal siblings that return nothing
for a new kind: `ServerHealth.optInLabel` and `sourceName` (`Models/ServerHealth.swift:217-240`) and the
Doctor hint that names three kinds (`ConfigDoctorService+ServerHealth.swift:98`). The log only grows and `--all` walks
2000 a page, so `callTimeout(for:)` excludes it as it excludes `adeDevicesKind` (P7): the kind limit,
not 180 s. The limit is above 375 s, so the retry seam leaves jamf-cli's two retries on; but jamf-cli
never re-sends an `--all` page, so a timed-out page fails the kind and the retries do nothing here.
The Platform skip (`.serverHealthNotOnGateway`) runs before the call, so there is no exit 8 branch.

**D2. Reduction before disk.** Saved: `{capturedAt, windowDays: 30, byTypeStatus: {DELETE:
{COMPLETED: n, …}}, notRecognised: n}`. A row is counted by `actionType` and `status` and read no
further. A terminal status (COMPLETED, FAILED, MIXED, CANCELED, NOT_EXECUTED) counts only inside the
window, cut by `createdTime` from the run's one `now`; PENDING, PROCESSING and AWAITING_APPROVAL
count at any age, so the oldest waiting action is never cut. A type or status outside the known sets,
a terminal row with no readable `createdTime`, or a row that is not an object counts as "not
recognised"; the other rows still count. A null `deviceCount` or target name changes nothing, since
neither is read.

**D3. The sheet.** `SheetID.actionLogs`, tab "Action Logs", after Management Settings in `trailing`
(`CoreDashboard.swift:164`) and in the Full Instance and Operational templates. When the kind is
opted in the tab is always written, read through `ServerHealth.loadFact` and `ServerHealth.text(for:)`:
a non-count state is one sentence, never a zero grid (the neighbour throws `noCachedData`, so its tab
vanishes). Not opted in: no tab. Rows are the four types and "Not recognised, any age";
columns are the eight statuses and a total; a header line says "As of <day>, last 30 days; waiting
actions of any age". Text is English (workbook rule). The CHANGELOG announces the new tab.

**D4. States, named apart.**

| State | Shown |
|---|---|
| Not opted in | No call, no tab; plan text "off until turned on (jamf_cli.collect_opt_in)". |
| Opted in, jamf-cli under 1.40 or not found | `needsJamfCLI` names the version. |
| Platform login | `serverHealthNotOnGateway`: "Platform API profile". |
| Exit 5, no snapshot yet | Advisory "Not permitted: View Event Logs"; Config Doctor `server_health.not_permitted`. |
| Exit 5 after a snapshot | An ordinary failure with its cause. |
| Site-limited | From the stored `SiteScope` verdict: the site sentence; unjudged or `unknown`: a sentence naming both causes (privilege, site). An `oauth2` login is not applicable. |
| Exit 4 (hypothesis: an older server) | "Not set up on this server", quiet. An opt-in kind is outside `untilFirstLandingKinds`, so it stays quiet even after a landing (`StateFileStore.swift:207`). |
| Opted in, never collected | The tab says "Not collected yet". |
| Empty list | "No action logs in the last 30 days": a measured 0. |
| Timeout or failure mid-walk | The failure with its cause; the last counts with "(as of <day>)". |
| Snapshot a link, oversize or undecodable | "Could not be read". |
| Stale | Counts with the date. |
| School-only, Protect-only | No call, no row and no tab: the Jamf Pro matrix is never planned for such a workspace (`CollectSourcesPlan.sources`), so there is no Data Sources row, `collect` plan line or Config Doctor entry to carry a reason, and the build adds none (a reason line would be a new row kind). A mixed workspace follows its Jamf Pro login. |

A shared workspace takes its opt-in through `SharedConfigPin.collectOptIn`. GUI strings use `L(...)`
in seven languages; the sheet, log and CLI text stay English.

## Review disposition

MUST-FIX 1 and 6 applied (D1, D4); 2 applied for the slice (D2: open actions kept, one `now`); 3, 4
and 5 deferred with notes (Non-Goals). SHOULD-FIX applied (site wording, surfaces, sheet,
localization); exit 4 stays a hypothesis. Open questions 1 to 7 take the review's answers.

## Tests

Every row of the review's 24-row matrix that applies: counted and unknown rows (1 to 7), the three
"no call" reasons (8 to 10), exit 5 before and after a snapshot and the site states (11 to 13), exit 4,
timeout, unreadable and stale snapshots (14 to 17), School, Protect and mixed workspaces (18, 19),
shared opt-in (20), pseudo-localization and demo mode (22, 23) and the midnight window (24); added by
the second review: 25 opted in and never collected ("Not collected yet"), 26 a terminal row older than
30 days dropped while a PENDING of that age is kept, 27 catalog and privilege tests on the 1.40.0
fixture, 28 each non-count state's tab text. Row 2 (FAILED, PENDING, CANCELED) is synthetic, unobserved. Row 21
puts a made-up requestor, target and device name in a stub list and finds it in no file under the
workspace or the run's temporary folder (proves P8: the reduction runs in memory before the save,
`ReportEngine.swift:4222`; the build reads `runAndCapture` to confirm no raw payload is written). Every fixture for a state other than COMPLETED is
"synthetic, unobserved".

## Open questions

1. Does 11.35 print `list` rows differently? Only 11.34.1 is available; the three keys read are
   required in the spec, so a missing one counts as "not recognised".
2. Is the exit 4 on an older server real? Not run.
