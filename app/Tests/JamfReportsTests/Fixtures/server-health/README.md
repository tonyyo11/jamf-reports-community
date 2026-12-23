# Server-health fixtures

One file per jamf-cli command the server-health sources run, named `<kind>-<command>.json`.

`certificate-authority-active.json` is the output of `jamf-cli pro certificate-authority
active --output json`, captured on 2026-11-24 with jamf-cli 1.38.0 against Jamf Pro test
servers. Every value is replaced by a synthetic value of the same JSON type and format
(keys, nesting and types as captured; `notAfter` and `notBefore` are epoch seconds).

`jamf-pro-notifications-list.json` is `jamf-cli pro jamf-pro-notifications list --output json`,
built from the seven rows captured on 2026-11-25 on a second Jamf Pro test server: the `type`
values as Jamf prints them (`PATCH_EXTENTION_ATTRIBUTE` included), `params` as `{}`, `{id, name}`
or the patch EA trio, an `id` in `params` sometimes a number. Names are synthetic.

A test requires a fixture here for every server-health kind in the collect matrix, so a kind
lands in the same change as its captured shape.

`admin-accounts-list.json`, `api-integrations-list.json` and `laps-pending-rotations-list.json` are the opt-in admin-hygiene
commands (`pro accounts list`, `pro api-integrations list`, `pro local-admin-password
pending-rotations`), shapes as captured on 2026-11-24 against Jamf's public test server; every
value is synthetic and the rows are edited to cover each count. Pending rotations is the
`{totalCount, results}` envelope; its one row follows the row captured on 2026-11-25
(`{lapsUser: {clientManagementId, guid, username, userSource}, createdDate}`, `createdDate` ISO 8601
with milliseconds and `Z`, no password field), values synthetic. The reduction keeps
`totalCount` alone, so no username reaches disk. The reductions save only counts, and a test
checks that no username, name, email, client ID or display name reaches the saved document.

`volume-purchasing-locations-list.json` and `volume-purchasing-locations-get.json` are `jamf-cli pro
volume-purchasing-locations list` and `get <id> --output json`, captured on 2026-12-07 with jamf-cli
1.38.0 against a Jamf Pro 11.34 test server; every value is synthetic, of the captured type and
format (`tokenExpiration` ISO 8601 with `Z`, `lastSyncTime` with milliseconds and `Z`, the licence
counts numbers, `get` adds a `content` list of apps). The list's first row is the captured row. Two
rows are added: one with a number `id` and no `tokenExpiration` or licence counts, as another
11.34 server's list returned them on 2026-11-27 (only `get` carried them), and one with the three
set to `null`, since no capture shows which of the two a short row uses. The reduction keeps
`{id, locationName, tokenExpiration, totalPurchasedLicenses, totalUsedLicenses}` alone, so the
Apple ID, email, organization name and app list never reach disk.

`device-enrollment-syncs-list.json` is `jamf-cli pro device-enrollments syncs --output json`,
captured on 2026-12-07 with jamf-cli 1.38.0 against a Jamf Pro 11.34 test server: a bare list of
`{syncState, instanceId, timestamp}`, several rows per instance, `instanceId` a string and
`timestamp` with milliseconds and no time zone (the app reads it as UTC). The first two rows are
the captured shape with synthetic values. Two are added: an older `SUCCESSFUL` row behind the
newer `FAILED` ones, and a second instance whose time carries `+0000`, as Jamf's API reference
shows it. Only `SUCCESSFUL` and `FAILED` have been seen; any other state counts as failing.

`jamf-pro-version-list.json`: `pro jamf-pro-version list` on Jamf Pro 11.34, one object
`{version}` whose value carries the `-t<digits>` build suffix. The app compares major.minor only.

The enrollment, patch-title and settings fixtures were captured on 2026-12-07 with jamf-cli 1.38.0
against Jamf Pro 11.34 test servers. Keys, nesting and JSON types are as captured; every value is
synthetic, of the same type and format, and no server name, serial, user name or count from a
capture is in them. Short enum values (`profileStatus`, `syncStatus`, `retentionPeriodUnit`,
`flushMDMQueue`, `configurationType`) are kept as Jamf sent them, except `syncStatus`, a
placeholder.

- `ade-devices-list.json` and `ade-devices-empty.json`: `pro device-enrollments devices <instance
  id>`, a `{totalCount, results}` envelope. Dates are `yyyy-MM-ddTHH:mm:ss±hh:mm`; `syncState` is
  an object. `profilePushTime` is null on an `ASSIGNED` row and filled on every `PUSHED` row,
  in the same `yyyy-MM-ddTHH:mm:ss±hh:mm` form as the other two dates.
- `ade-devices-pushed.json`: the same envelope with two `PUSHED` rows (one push recent, one
  months older), an `ASSIGNED` row with a null push time and a `REMOVED` row, built from a
  masked capture of `PUSHED` rows. Jamf's statuses are `EMPTY`, `ASSIGNED`, `PUSHED` and
  `REMOVED`.
- `computer-prestage-scope-list.json` and `computer-prestage-scope-empty.json`: `pro
  computer-prestages scope`, `{serialsByPrestageId: {<serial>: "<prestage id>"}}`.
- `patch-title-configurations-list.json`: `pro patch-software-title-configurations list`, a bare
  list, `packages` empty. `patch-title-configurations-with-package.json` is one row whose
  `packages` holds one `{packageId, version, displayName}` entry, all three strings, captured from
  a title with a test package attached.
- `sso-settings-get.json`, `client-check-in-get.json`, `re-enrollment-get.json`: the `get`
  commands, one object each. The matching `-history.json` files are `history --sort date:desc`,
  bare lists of `{id, username, date, note, details}` (`id` a string for check-in, a number for
  the others; `date` ISO 8601 with `Z` and one to three fraction digits).
- `sso-settings-failover-never-read.json`: `pro sso-settings failover`. The app never runs it;
  the file exists so a test can show it is not read.
- `log-flushing-list.json`: `pro log-flushing list`, `{retentionPolicies: [...], hourOfDay}`.

`sso-certificate-get.json` is `jamf-cli pro sso-settings cert get --output json`, captured on
2026-12-13 with jamf-cli 1.38.0 against a Jamf Pro test server with no certificate uploaded
(`keystoreDetails.expiration` null, the arrays empty). Keys and nesting are as captured; the
secret, file name, serial number, subject and issuer carry synthetic non-empty values so a test
can check none reaches disk. The reduction keeps `keystoreDetails.expiration` alone.

`restricted-software-list.json` is `jamf-cli pro classic-restricted-software list --output json`,
captured on 2026-12-18 with jamf-cli 1.38.0 against a Jamf Pro test server holding two records: a
bare list of `{id, name}`, `id` a number. The names are replaced with synthetic ones. The
reduction keeps `{total}` alone, so no record name or id reaches disk.

`action-logs-list.json` is `jamf-cli pro action-logs list --all --output json` (1.40.0), the one row
a Jamf Pro 11.34.1 NFR server held (DELETE, COMPLETED): keys, nesting and types as captured, every
name and id made up. `action-logs-list-synthetic-unobserved.json` is not a capture. It is written
from the API spec to cover every status, an unknown type and status, a null target name and
`deviceCount`, a row that is not an object, a row with no `createdTime` and rows older than 30 days
(read against the day 2026-12-22T12:00:00Z). Every status other than COMPLETED, and every type other
than DELETE, in it is synthetic and unobserved: no server printed one. The reduction keeps counts
alone, and a test checks that no requestor, target name or id reaches the saved file.
