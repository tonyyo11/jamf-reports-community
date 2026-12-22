# Action logs (epic #390) — mini-spec

Date: 2026-12-22. Base: `development` at 3525e938. Status: draft for review; nothing is built.

## Overview

jamf-cli 1.40.0 adds `pro action-logs list|get|devices`: the Jamf Pro log of mass actions (delete,
wipe, lock, unmanage) with a status for each action and each device in it. This spec adds one
collect kind that reads the list, reduces it to counts before disk, and shows it first as Needs
Attention items, then as one workbook sheet. Counts only: no requestor, approver, target or
device name is saved, shown on a card or sent to a webhook. The shapes are recorded in
`docs/architecture/jamf-cli-json-shapes.md` on `dev/jamf-cli-1-40`.

## Premises checked

| # | Premise | Mark | How |
|---|---|---|---|
| P1 | The app has no action-log code. | proven | `rg -n -i 'action-log|actionLog|action_log' app/Sources app/Tests` finds nothing on this branch. |
| P2 | On a Jamf Pro 11.34.1 NFR server `list` answers one row: id, actionType DELETE, status COMPLETED, target, `statusSummary` with completed, failed, pending and canceled only. | proven | Read-only `-p <NFR profile> pro action-logs list`, 1.40.0. |
| P3 | The spec has 8 action statuses (PENDING, PROCESSING, COMPLETED, FAILED, MIXED, CANCELED, AWAITING_APPROVAL, NOT_EXECUTED), 7 device outcomes (no MIXED), 4 action types (DELETE, WIPE, LOCK, UNMANAGE), 7 summary counters. | read | `specs/JamfProAPI.yaml` at v1.40.0, `ActionLog*V1`. |
| P4 | `decidedBy`, `failureReason` (get only) and `deviceSiteId` (device rows) and the three extra counters are Jamf Pro 11.35 additions. The NFR server has none. | read | Spec; absent in the P2 capture. |
| P5 | The command needs View Event Logs and a full administrator. A restricted NFR profile gives exit 5 `permission_denied` with "Required privilege(s): View Event Logs". The API refuses a site context with 403. | proven / read | The exit 5 was run; the site rule is from the spec. |
| P6 | A Platform gateway profile refuses every `pro` command, so only a classic Jamf Pro login serves it (exit 8, `FailureCause.notServed`). | read | `--help` on a gateway profile; not run. |
| P7 | A server-state kind gets the quiet refusal, the 180 s call limit, exit 7 as failure, the Platform skip and reduction before saving. | read | `ReportEngine.serverStateKinds` (`Engine/ReportEngine.swift:2348`) and the restricted-software spec's P7. |
| P8 | `ReportEngine.minimumJamfCLI` skips a kind on an older binary with a `[skip]` line. | read | `Engine/ReportEngine+ProtectReduce.swift:38`. |
| P9 | An Attention item holds a short redacted message, a count and a profile, and no device data. | read | `Models/AttentionItem.swift`. |

## Goals

- Tell the admin a mass action failed, is waiting for approval, or has sat pending too long, as
  counts: "2 mass actions failed in the last 7 days".
- A workbook sheet, "Action Logs", with the same counts by action type and status.
- Every non-value state is named. An unread source never shows as 0 or as success.

## Non-Goals

- Per-device rows (`devices`), `get`, requestor or approver names, failure reasons. They hold
  user and device data; v1 reads `list` only (D2).
- A Trends metric, daily-summary field, HTML section or Overview tile. A webhook card gets a count
  line only (D3).
- Acting on an action (approve, cancel). Read only.

## Decisions

**D1. Collect kind.** One kind, `action-logs`, a row of `collectCommandMatrix`:
`["-p", profile, "pro", "action-logs", "list", "--all", "--output", "json"]`, sorted newest first,
kept to the last 30 days by createdTime after the read. It is a server-state kind (P7), gated by
`minimumJamfCLI["action-logs"] = "1.40.0"` and **opt-in** through `jamf_cli.collect_opt_in`: the
privilege is broad and the log holds names, so a login that never asked is not probed. The 180 s
limit is the class the controller's timeout ruling covers (jamf-cli retries a read up to 375 s);
this kind inherits whichever option is chosen. Exit 5 gives `.missingPermission` ("Not permitted:
View Event Logs", or "needs a login that is not limited to a site"); exit 8 gives `.notServed`
and the kind is skipped on a Platform login with that reason.

**D2. Reduction before disk.** The saved snapshot is `{capturedAt, windowDays, byTypeStatus:
{DELETE: {FAILED: n, …}}, oldestPendingAt, oldestAwaitingApprovalAt, other: n}`. No row, name or id is kept.
Status and type strings outside the known sets count into `other` and surface as "n not
recognised", never dropped. A row's own `statusSummary` is not summed: absent counters (11.34 has
four of seven) are not 0 (P4). Only the action-level `status` is counted.

**D3. First view.** Three Attention codes, raised with a count and cleared when the next run
sees none: `actionLogFailed` (FAILED or MIXED in the window), `actionLogAwaitingApproval` (oldest
over the threshold) and `actionLogPending` (PENDING or PROCESSING over the threshold). The
message carries counts only. The webhook card repeats the same line and nothing else: no
requestor, approver, target name or device. A "mass" action is one with `target.deviceCount`
at or over a threshold; the sheet counts all actions.

**D4. Status map (all eight from day one).**

| Status | Sheet bucket | Attention |
|---|---|---|
| COMPLETED | Completed | no |
| FAILED, MIXED | Failed (MIXED shown as "Partly failed") | yes, `actionLogFailed` |
| AWAITING_APPROVAL | Waiting for approval | after the threshold |
| PENDING, PROCESSING | Pending / In progress | after the threshold |
| CANCELED, NOT_EXECUTED | Not run | no, counted on the sheet |
| anything else | Not recognised | no, counted |

**D5. Other workspaces.** A School-only or Protect-only workspace has no Jamf Pro product, so the
kind is not in its collect plan and the sheet and items do not appear. Where the Management area
lists sources, the line reads "Action logs are a Jamf Pro log; this workspace has none."
A mixed workspace follows its Jamf Pro workspace.

**D6. Honesty chain.** Never collected: nothing shown. Landed empty list: "No action logs in the
last 30 days" (a measured 0). Refused: "Not permitted: View Event Logs". A token profile limited to
a site (`SiteScope`, an `oauth2` login is not applicable) is named before the call, since the API
403s a site context. Unreadable snapshot: "Could not be read". Stale: counts with "(as of
<day>)", and no Attention item is raised from a stale snapshot. A collect failure shows its cause.

## Open questions

1. Defaults: window (30 days), pending and approval age (24 h), mass threshold (10 devices). Config
   keys under `thresholds`, or fixed in v1?
2. Opt-in (D1) or on when granted like the other server-state kinds?
3. Does `list --all` stay small on a large server (2000 per page)? Is a createdTime filter
   available to cut the read, or is the cut after the read?
4. Do NOT_EXECUTED and CANCELED deserve an item (an approval denied or expired)? v1 says no.
5. Does 11.35 report the extra counters on `list` rows, and does MIXED appear in practice? Only
   NFR on 11.34.1 is available; those are read from the spec.
6. Should a failed WIPE rank above a failed LOCK in the item text?
7. Does the Platform gateway ever serve this? If it does, D1's skip changes.
