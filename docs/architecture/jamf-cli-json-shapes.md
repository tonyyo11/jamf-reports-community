# jamf-cli JSON shapes

Moved out of `CLAUDE.md` verbatim on 2026-12-08 so the always-loaded file holds rules only. Read the section for the area you change; add new notes for this area here, not to `CLAUDE.md`.

## jamf-cli JSON Shapes (v1.18.0)

The Swift engine parses these exact shapes. Minimum supported jamf-cli is **v1.29.0** (2.10;
`JamfCLIInstaller.minimumSupportedVersion`); since 2.11 it is also the oldest the app runs (one floor; `minimumRunnableVersion` is gone).
Older versions are not supported — older fallback branches were removed in W21 (patch-status
`installed/total` shape). The `update-status` older shape is preserved pending live
verification against a tenant with active update plans.

The floor was bumped to 1.16.1 (from 1.14.0) on 2026-05-08 to pick up the platform-section
nil-guard in `pro device <id>` (PR #185). v1.15 added URL normalization at all entry points,
which complements `WorkspaceStore.consoleURL`'s defensive scheme prepend. JamfCLIInstaller
surfaces a Settings notice when the detected jamf-cli is below the supported floor, and a scheduled collect or backup below it stops with one `[error]` line (`JamfCLIInstaller.floorLine`); any collect does (see Spec-derived command names). 2.10 raised the supported floor
to 1.29.0 for environment-scope Platform profiles (1.28), the spec-derived resource names (1.29)
and `pro report security`, which 1.24–1.27 sent to the Security Cloud gate. 2.11 moved the runnable floor to 1.29.0 and deleted the 1.28 and 1.29 gates (epic #226); the version gates that remain are the
`ReportEngine.minimumJamfCLI` table (2.13).

**An empty list.** Go prints a nil slice as `null` and an empty one as `[]`, so which a jamf-cli command prints is its own: Jamf School's devices list prints `null` (captured), and Jamf Pro's computer list prints `[]` (captured 2026-12-20: `jamf-cli -p <profile> pro computers list --filter 'general.name=="<name of no Mac>"' --output json` exited 0 and printed `[]`, 3 bytes with the newline, so that command also accepts `--filter`). `pro report duplicate-serials` and `pro group-tools analyze --unused` print `[]` for no rows, by jamf-cli v1.38.0's source (`pro_report_serials.go` builds its rows with `make(..., 0)`, `pro_group_tools.go` swaps an empty result for an empty slice, and `printRows` in `output_route.go` turns a nil slice into one). The duplicate serials report was also captured: `jamf-cli -p <profile> pro report duplicate-serials --output json` printed `[]` on a tenant with no duplicate serials (2026-12-21). The unused groups command is source only, with no empty capture. Other Jamf Pro commands were seen printing `null` for a list field of an object (the update-status scan's `error_devices`), and no other Jamf Pro list command has been captured empty. A typed decode of a list a collect saved passes its bytes through `Data.nullAsEmptyList` (`Engine/ServerHealthReduction.swift`, beside `ReportEngine.listRows(of:)`): exactly `null`, JSON whitespace aside, becomes `[]`. It checks bytes and parses nothing, so a truncated file stays unreadable. `NullListDecodeScanTests` fails on a decode of a list type, or a `LenientElement<…>.rows` call, that neither takes the helper (`rows(at:nullIsEmpty: true)` for `LenientElement`, or `ReportEngine.listBytes`, which keeps `null` unreadable for the kinds below) nor is listed there as strict with its reason: files the app writes itself (the device scan's kinds, `patch-release-dates`, `patch-device-failures`, `security-risk`, the benchmark payload), objects and fields, and the lists a screen states a verdict from (`duplicate-serials`, captured printing `[]`; the Analyze Groups result, source only; the audits). The empty form is per command: `null` is read as no rows only where a command was captured printing it (Jamf School's devices list), and an app-written file's empty form is `[]`. The workbook loader (`loadLatestJSON`, `loadLatestTyped`) keeps that rule in `ReportEngine.emptyIsNeverNullKinds` (the failure scans, the device scan's kinds, the benchmark payload, both audits, and the listings captured printing `[]`: the Jamf Pro computers under each spelling the app reads and `duplicate-serials`): a `null` there throws, and the Patch and Update Failures tabs say the scan could not be read. The Devices table's patch failures reader refuses it the same way. `CLIBridge.cachedJSONSnapshots` returns a `null` newest snapshot as its own bytes, which no decode accepts (`AuditRows.newest` reads it as not read), so the Audit screen says the audit or group analysis could not be read rather than showing the older one or completed checks, and the HTML audit section and its Security summary line name it as not read. A truncated or malformed newest file is the other case: `cachedJSONSnapshots` skips it (S-01, so the bytes never reach a decoder) and the Audit screen shows the older snapshot under its own date, while the HTML report reads the newest file only and says the audit was not read. The two differ for now; the newest-file readers are one seam, and whether a damaged newest file should give way to the older one is that design's call. A survey of the readers that take `null` as no rows (122 sites) found about 100 for commands with no capture (listings, figures and the daily summary). Read literally, the per-command rule makes most of them unread, which would also mark an honestly empty tenant unread, so they keep reading `null` as no rows, and the default flips one command at a time, when it is captured printing `[]`. The registry holds the Jamf Pro computers and `duplicate-serials` since 3.0: a `null` computers file is a damaged one, not a fleet of no Macs, for every reader of it (the Devices load, the HTML report, the workbook's inventory sheets, the site scope check, the daily summary's score, the device scan's targets, the inventory CSV), where it used to read as 0 Macs and show an empty fleet. `pro group-tools analyze --unused` stays on the default until it has an empty capture. A `null` compliance or inventory list in the daily summary, a `null` snapshot in the stale recount and a `null` EA results day in the coverage drift stay unread, so a `null` never becomes the measured zero (or the fall to 0%) that `[]` is.

**`pro report security --output json`**
```json
[
  {"section": "summary", "data": {"total_devices": N, "filevault_encrypted": N,
    "gatekeeper_enabled": N, "sip_enabled": N, "firewall_enabled": N}},
  {"section": "device", ...},
  {"section": "os_version", "os_version": "15.7.3", "count": N, "pct": "N%"}
]
```

**`pro report policy-status --output json`**
```json
[{"summary": {"total_policies": N, "enabled": N, "disabled": N,
              "config_findings": N, "warnings": N, "info": N},
  "config_findings": [{"severity": "...", "policy": "...", "policy_id": "...",
                       "check": "...", "detail": "..."}]}]
```

**`pro report patch-status --output json`**
```json
[{"title": "Firefox", "id": "123", "on_latest": 100, "on_other": 20,
  "total": 120, "latest": "130.0", "compliance_pct": "83%"}]
```

`on_latest` / `on_other` is the canonical shape on v1.14. The pre-v1.4
`installed`/`total` legacy shape is no longer supported.

**`pro report patch-status --scan-failures --output json`** (jamf-cli 1.29.0+)
```json
[{"section": "title_compliance", "data": [ ...the patch-status rows... ]},
 {"section": "policy_failures", "data": [ ... ], "fetch_error": ""},
 {"section": "device_failures", "fetch_error": "",
  "data": [{"policy": "Firefox 130.0", "policy_id": "42", "device": "MacBook-001",
            "device_id": "123", "status_date": "2026-04-01", "attempt": 3,
            "last_action": "Retrying", "serial": "ABC123",
            "os_version": "15.7.3", "username": "jdoe"}]}]
```

One document of labelled sections; `fetch_error` is `""` on success and always present.
jamf-cli 1.24–1.28 printed the same three arrays as a `── heading ──` stream instead.
`ReportEngine.patchDeviceFailurePayload` reads both and stores only the `device_failures`
rows (one per failing device × patch policy) as the `patch-device-failures` snapshot; a
non-empty `fetch_error` is recorded as not landed, never as zero failures, with the error as
its cause (a 403 is a missing permission). `last_action` is
fetched from `/v2/patch-policies/{id}/logs/{deviceId}/details` (highest attempt, highest
action order). Feeds PatchStatusService, the CoreDashboard "Patch Failures" sheet and the
HTML report.

`attempt` arrives as a string (`"3"`) on jamf-cli 1.28–1.29; `PatchFailureRow` accepts either form.

**`pro report update-status --output json`**
```json
[{"total": N,
  "status_summary": [{"status": "PENDING", "count": N}, ...],
  "plan_total": N,
  "plan_state_summary": [{"state": "Activated", "count": N}, ...]}]
```

`error_devices` and `failed_plans` only appear with `--scan-failures`.

**`pro report update-status --scan-failures --output json`**
```json
[{"total": N,
  "status_summary": [{"status": "...", "count": N}],
  "error_devices": [{"name": "...", "serial": "...", "device_type": "...",
                     "os_version": "...", "username": "...", "status": "...",
                     "product_key": "...", "updated": "..."}],
  "plan_total": N,
  "plan_state_summary": [{"state": "...", "count": N}],
  "failed_plans": [{"name": "...", "serial": "...", "device_type": "...",
                    "os_version": "...", "username": "...", "state": "...",
                    "action": "...", "version": "...", "error": "...",
                    "last_event": "..."}]}]
```

A list or both lists may be `null` when empty (jamf-cli prints an empty Go slice as `null`).
Used by `JamfCLIBridge.update_device_failures()` → CoreDashboard "Update Failures" sheet.
API-expensive: fetches full computer and mobile inventory plus per-plan events in parallel.
v1.7 server-side now drops devices Jamf considers stale before returning the failure list,
so totals match the live console rather than including never-checked-in records.

**`pro advanced-mobile-device-searches list --output json`** (v1.18)
```json
{"totalCount": N,
 "results": [{"id": "211", "name": "...",
              "criteria": [{"name": "...", "priority": 0, "andOr": "and",
                            "searchType": "...", "value": "...",
                            "openingParen": false, "closingParen": false}],
              "displayFields": ["..."], "siteId": "-1"}]}
```

A `{totalCount, results}` envelope (not a bare array). `id`/`siteId` are strings; `siteId`
`-1` means "All Sites". Used by `JamfCLIBridge.advanced_mobile_device_searches_list()` →
CoreDashboard "Advanced Mobile Searches" sheet.

**`pro classic-computer-groups list --output json`** / **`pro classic-mobile-device-groups list --output json`** (v1.18)
```json
[{"id": 1, "is_smart": true, "name": "..."}]
```

Classic API: a flat array with snake_case `is_smart` (absent → treated as static). Returns
BOTH smart and static groups — the static-group visibility the modern smart-groups API omits.
Used by `JamfCLIBridge.classic_computer_groups_list()` → CoreDashboard "Computer Group
Inventory" sheet and `JamfCLIBridge.classic_mobile_device_groups_list()` → "Mobile Device
Groups" sheet.

**`protect alerts|computers|plans list`** / **`school <resource> list`** (`--output json`)

Not the SDK structs: each prints jamf-cli's own `flatten*` rows, a bare array with lowerCamelCase
keys, where a nested SDK object arrives as a string and an unset field is absent rather than null.
Protect: an alert's `computer` is a host name and `analytics` a comma-joined list; a computer's
`hostname`, `fullDiskAccess` (an enum string) and `plan` (a plan name) are strings, and
`signaturesVersion` is a number; a plan carries `name`, `logLevel`,
`autoUpdate` and the names of its `actionConfig`/`telemetry`/`usbControlSet`. A plan has no
`uuid`. An alert's `severity` is High, Medium, Low or Informational (there is no
Critical) and its `status` is New, InProgress, Resolved or AutoResolved. School: a device carries `os` ("macOS 14.3"), `isManaged`, `isSupervised`
and `lastCheckin` ("yyyy-MM-dd HH:mm:ss"); a device group carries `members` and `locationId`.
The School shapes were captured on 2026-10-28 from jamf-cli 1.33.0 (`school <resource> list
--output json`, a read-only tenant; keys and JSON types only, no values): ten kinds, each a bare
array. `school-ibeacons` returned no rows, and `school-blueprints` exits 1 without Platform fields,
so neither has a captured row shape. `app/Tests/JamfReportsTests/SchoolRows.swift` holds the
captured keys and types, and School test rows come from it, never from documentation.
`school groups list` (a user group list, jamf-cli 1.38.0, captured 2026-12-18 the same way) is a
bare array of `{description, id, locationId, modified, name, userCount}`: `id`, `locationId` and
`userCount` are integers, the rest strings. `description` is free text an admin typed; the app
reads `name`, `userCount` and `locationId` and shows no description.
The app reads a School list through `ReportEngine.recordRows` (a list of records, `null`, or a
`{results: [...]}` envelope), the one reader: the workbook loader, the Overview reader
(`SchoolFleetService.listRows(from:)`), the change log's School day and its two lookups, the
blueprint count and the server-health reductions all use it. No captured School list was an
envelope, so that acceptance rests on the shared reader and not on a School capture. A School
file of any other shape (`{items: [...]}`, `{nodes: [...]}`, `{data: [...]}`, a list with an entry
that is no record) is unreadable everywhere: the workbook loader throws `SchoolListUnreadable`,
a failed tab, where the Overview reader marks the source unreadable and the change log's day is
not compared when it is the devices file that is unreadable. An unreadable locations or ADE devices
lookup does not stop that day: it is counted in the day's `lookupUnread` and the day is still
compared, without what the lookup would have named. A Pro saved file is read separately, through `DeviceInventoryService.rows(decoding:)`,
which also takes `null` as no rows; a day it reads as empty after a day with devices (or the
reverse) is flagged `large` at any fleet size (`SnapshotFleetDrift.largeChangePercent`), so the
return is not read as new devices.
`protect overview` and `school overview` print `{section, resource, value}` rows. The keys are the
same at 1.18.0 and 1.29.0, except a plan's `unifiedLoggingFilterSets`, which 1.18.0 lacks.

`pro sso-settings cert get --output json` (1.38.0, a Jamf Pro test server with no certificate
uploaded): `{keystore{key, keys[], type, keystoreSetupType, keystoreFileName},
keystoreDetails{keys[], serialNumber, subject, issuer, expiration}}`. `expiration` was null; its
format once a certificate is uploaded (epoch or ISO 8601) is unverified, so the reduction accepts
both. The app keeps `keystoreDetails.expiration` alone.

`pro classic-restricted-software list --output json` (1.38.0, a Jamf Pro test server with two
records): a bare list of `{id, name}`, `id` a number. An empty server is unseen, so the reduction
reads `null`, `[]` and `{results: [...]}` as `ReportEngine.listRows(of:)` does (`null` is a zero
too: Go prints a nil slice as `null`). The rows are counted only when every entry is
a record; a list with an entry that is not one gives no count. `get <id>` was read
on the same two records: `general{id, name, process_name, kill_process, delete_executable,
send_notification, display_message, match_exact_process_name, site}` with the three flags present
as false on an inert record; whether Jamf leaves false flags out is unsettled (the flag-on half
needs a write to the test server), and nothing reads `get`. The app keeps the row count alone.

`protect data-forwarding get` (1.38.0, a Jamf Protect test server): `{uuid, forward{s3{bucket,
enabled, encrypted, prefix, role, cloudformation}, sentinel{enabled, customerId, sharedKey,
logType, domain}, sentinelV2{enabled, azureTenantId, azureClientId, secretExists, endpoint,
alerts|ulogs|telemetries|telemetriesV2{enabled, dcrImmutableId, streamName}}}}`: the destinations
sit under `forward`. `protect data-retention get`: `{database{log{recordCount, numberOfDays},
alert{recordCount, numberOfDays}}, cold{alert{numberOfDays}}, updated}` (`updated` was `""`).
`protect config-freeze get`: `{configFreeze}`. The app keeps each destination's `enabled`, the
day and record counts, a parseable `updated` and `configFreeze`.

`pro computers list --section CERTIFICATES|LOCAL_USER_ACCOUNTS|STORAGE --output json` (1.38.0,
a Jamf Pro test server): a list of `{id, udid, general, …}` rows with every section but the one
asked for `null`. `certificates[]`: `{commonName, identity, expirationDate, username,
lifecycleStatus, certificateStatus, subjectName, serialNumber, sha1Fingerprint, issuedDate}`
(`identity` true and false both seen). `localUserAccounts[]`: `{uid, userGuid, username, fullName, admin,
userAccountType, homeDirectory, homeDirectorySizeMb, fileVault2Enabled, password…,
…AzureActiveDirectoryId}`.
`storage`: `{bootDriveAvailableSpaceMegabytes, disks[]}`; the test server returned `null` and `[]`
for every Mac, so `disks[]{id, device, model, revision, serialNumber, sizeMegabytes, smartStatus,
type, partitions[]{name, sizeMegabytes, availableMegabytes, partitionType (BOOT, RECOVERY,
OTHER), percentUsed, fileVault2State, fileVault2ProgressPercent, lvmManaged}}` is from the Jamf
Pro API schema, not captured. The app keeps `id`, `udid`, each certificate's `expirationDate`,
`identity`, `lifecycleStatus` and `certificateStatus`, account counts, and the first `BOOT`
partition's size and percent used with the boot drive's free space.

`pro action-logs list|get|devices --output json` (1.40.0, Jamf Pro 11.34.1 NFR server with one
action log; read as counts only since 3.0, epic 390). Every name, id, serial and management id below
is made up. `list` prints a bare array of `{id, createdTime, requestor{type, id, name},
actionType, target{type, id, name, deviceClass, deviceCount}, status}` (jamf-cli unwraps the
API's `{totalCount, results}`; `--all` asks 2000 a page). `get <id>` prints one object: the same
keys plus `statusSummary{completed, failed, pending, canceled}`, which are counters kept on the
action, not counted from the device rows. `devices <id>` prints a bare array of `{deviceName,
deviceClass, deviceId, deviceType, deviceModel, serialNumber, managementId, outcome}`. All ids are
strings, `createdTime` is ISO 8601 with milliseconds.

    {"id": "7", "createdTime": "2026-11-27T11:48:24.911Z",
     "requestor": {"type": "USER", "id": "3", "name": "Alex Torres"},
     "actionType": "DELETE",
     "target": {"type": "DEVICES", "id": "12", "name": "Lab Mac 04",
                "deviceClass": "COMPUTER", "deviceCount": 1},
     "status": "COMPLETED"}
    statusSummary: {"completed": 1, "failed": 0, "pending": 0, "canceled": 0}
    device row:    {"deviceName": "Lab Mac 04", "deviceClass": "COMPUTER", "deviceId": "12",
                    "deviceType": "MACOS", "deviceModel": "VirtualMac2,1",
                    "serialNumber": "C02EXAMPLE01",
                    "managementId": "11111111-2222-3333-4444-555555555555",
                    "outcome": "COMPLETED"}

The 11.34.1 server printed none of the 11.35 additions, and only `COMPLETED` was seen, so the rest
is read from the spec (`specs/JamfProAPI.yaml` at jamf-cli v1.40.0, schemas `ActionLog*V1`), not
from a response:
- `actionType`: `DELETE`, `WIPE`, `LOCK`, `UNMANAGE`.
- Action `status`: `PENDING`, `PROCESSING`, `COMPLETED`, `FAILED`, `MIXED`, `CANCELED`,
  `AWAITING_APPROVAL`, `NOT_EXECUTED`. A device row's `outcome` has the same set without `MIXED`.
- `statusSummary` gains `processing`, `awaitingApproval` and `notExecuted` (seven counters).
- `get` adds `decidedBy[]` (the accounts that approved or denied it through Change Approval, each
  `{type, id, name}`, `type` `USER`, `API_CLIENT` or `SYSTEM`; empty when no approval was needed)
  and `failureReason` (a string, set on `NOT_EXECUTED` and on a part-executed action).
- A device row adds `deviceSiteId` (a string, `"-1"` for no site). `deviceId`, `deviceModel`,
  `deviceType` (`IOS`, `APPLE_TV`, `MACOS`, `WATCH`, `VISION_PRO`), `managementId` and
  `serialNumber` may be null; `target.type` is `DEVICES`, `SMART_GROUP`, `STATIC_GROUP`,
  `ADVANCED_SEARCH`, `SEARCH`, `OTHER` or `UNKNOWN`, and `target.name`, `id` and `deviceCount` may
  be null. `deviceClass` is `COMPUTER` or `DEVICE`.
- The spec marks `decidedBy` and `deviceSiteId` required, so an 11.35 server should always print
  them; the 11.34.1 server printed neither, so a reader treats both as optional.

Access: the commands need the View Event Logs privilege and a full administrator, and the API
refuses a request made in a site context. A login without the privilege exited 5 with the hint
`Required privilege(s): View Event Logs` (the NFR restricted profile; the cause, privilege or site,
is not separable from the error). On a Platform gateway profile jamf-cli refuses every subcommand
(`pro action-logs --help`: outside the published API, not declared by the gateway's Jamf Pro
11.33.0, so exit 8 in the app's reading of a refusal); only a classic Jamf Pro login serves it.
That refusal was read from the help text, not run.
