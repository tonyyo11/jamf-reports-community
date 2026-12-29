# The rows of the journey table. Sourced by journey-table.zsh after journey-lib.zsh.
#
# A row is `jt_row ID "title"` and a function `row_ID`. It builds its workspace, runs the CLI,
# and states what must hold; it never exits and never prints. "red today" in a comment means the
# row states the contract and the built product does not meet it yet: it is a finding, and the
# row is not to be loosened to pass.

# Rows that state a contract the built product does not meet yet, each with the finding. The table
# stays green while the row keeps failing; a row that starts to pass is reported until it comes off.
JT_KNOWN_RED=(
)

# What each known-red row must fail on, one failure per line as the table prints it. A row that
# fails on anything else (a crash, a missing report, another assertion) is a FAIL, not known red,
# and a row that stops failing on one of these is reported until it comes off the list.
JT_RED_FAILS=(
)

# One stamped file per kind, from the fixtures the unit tests already use (synthetic).
JT_BASE=(
  overview overview/overview.json
  security security/security.json
  patch-status patch-status/patch-status.json
  policy-status policy-status/policy-status.json
  computers computers-list/computers-list.json
  computer-extension-attributes computer-extension-attributes/computer-extension-attributes.json
  ea-results ea-results/ea-results.json
  classic-computer-groups classic-computer-groups/classic-computer-groups_2026-04-13T121845801514.json
  mobile-devices-list mobile-devices-list/mobile-devices-list.json
)

W() { jt_run generate --profile "${JT_PROFILE}" }
H() { jt_run html --profile "${JT_PROFILE}" }

jt_row Z0 "clean workspace: workbook and HTML report written, no partial"
row_Z0() {
  jt_new Z0
  jt_stage_base
  W
  expect_exit 0
  expect_workbook
  expect_sheet "Device Security State"
  expect_no_log '\[partial\]'
  H
  expect_exit 0
  expect_html_file
  expect_no_log '\[partial\]'
}

# The home the binary sees is the row's. A data_dir written as ~/snap is expanded under the home
# folder and refused as an absolute path, naming the expanded path, so the run reads and writes
# nothing. With only HOME set it named the Mac's own home (Foundation follows CFFIXED_USER_HOME),
# which is how every row that reads under the home reached the developer's.
jt_row Z1 "the home folder the binary sees is the row's, not the Mac's"
row_Z1() {
  jt_new Z1
  jt_stage_base
  print -- "jamf_cli:\n  profile: ${JT_PROFILE}\n  data_dir: \"~/snap\"" >"${WS}/config.yaml"
  W
  expect_exit 1
  expect_log "Disallowed absolute path: ${ROW_ROOT}/home/snap"
}

# ---- Config -------------------------------------------------------------------------------

# The YAML reader keeps a malformed line as text and only `check` warns about it, so the damage a
# run must refuse is a document the decoder rejects: here, jamf_cli given as a plain word.
jt_row C1 "config.yaml does not decode: both commands refuse, nothing written"
row_C1() {
  jt_new C1
  jt_stage_base
  print -- "jamf_cli: broken" >"${WS}/config.yaml"
  W
  expect_exit 1
  expect_no_workbook
  expect_log 'config\.yaml'
  expect_log 'jamf-reports check --profile'
  H
  expect_exit 1
  expect_no_html_file
  expect_log 'config\.yaml'
  expect_log 'jamf-reports check --profile'
}

jt_row C2 "config.yaml is a link: both commands refuse and do not follow it"
row_C2() {
  jt_new C2
  jt_stage_base
  mkdir -p "${ROW_ROOT}/outside"
  jt_config "output:\n  timestamp_outputs: false"
  mv -- "${WS}/config.yaml" "${ROW_ROOT}/outside/config.yaml"
  ln -s -- "${ROW_ROOT}/outside/config.yaml" "${WS}/config.yaml"
  W
  expect_exit 1
  expect_no_workbook
  expect_log 'config\.yaml'
  expect_log 'jamf-reports check --profile'
  H
  expect_exit 1
  expect_no_html_file
  expect_log 'config\.yaml'
  expect_log 'jamf-reports check --profile'
}

jt_row C3 "check names config.yaml and fails for the workspace C1 refused"
row_C3() {
  jt_new C3
  jt_stage_base
  print -- "jamf_cli: broken" >"${WS}/config.yaml"
  jt_run check --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log 'config\.yaml'
  expect_log 'Config decode failed'
}

# ---- Report folder ------------------------------------------------------------------------

# A link at the workspace folder is followed on local storage and refused on shared storage
# (WorkspacePaths.createWorkspaceFolders). Shared storage cannot be staged here: it is told by a
# system-reserved file-provider attribute or a network volume, so the shared case stays a unit test
# (WorkspacePaths.linkedRunWarning takes the storage test as a parameter).
jt_row D1 "workspace folder is a link on local storage: followed, the report lands behind it, no warning"
row_D1() {
  jt_new D1
  jt_stage_base
  mkdir -p "${ROW_ROOT}/real"
  mv -- "${WS}" "${ROW_ROOT}/real/${JT_PROFILE}"
  ln -s -- "${ROW_ROOT}/real/${JT_PROFILE}" "${WS}"
  W
  expect_exit 0
  expect_workbook
  expect_no_log 'link'
  [[ -s "${ROW_ROOT}/real/${JT_PROFILE}/Generated Reports/jamf_report_${JT_PROFILE}.xlsx" ]] ||
    jt_fail "the workbook is not in the folder the link leads to"
}

# Documented: an output_dir outside the workspace without output.allow_absolute_paths is not
# used; the run writes to Generated Reports in the workspace and says so (collect-and-config.md,
# "output config").
jt_row D2 "output_dir outside the workspace without allow_absolute_paths: not used, warned, written in the workspace"
row_D2() {
  jt_new D2
  jt_stage_base
  jt_config "output:\n  timestamp_outputs: false\n  output_dir: \"${ROW_ROOT}/elsewhere\""
  W
  expect_exit 0
  expect_workbook
  expect_log '\[warn\] output\.output_dir .* is not used'
  [[ ! -e "${ROW_ROOT}/elsewhere" ]] || jt_fail "the folder outside the workspace was created"
}

jt_row D3 "a file the app did not write at a Latest name is not replaced"
row_D3() {
  jt_new D3
  jt_stage_base
  jt_config "output:\n  timestamp_outputs: false\n  latest_copy: true"
  mkdir -p "${WS}/Generated Reports/Latest"
  print -rn -- "mine" >"${WS}/Generated Reports/Latest/jamf_report_${JT_PROFILE}.xlsx"
  jt_remember "${WS}/Generated Reports/Latest/jamf_report_${JT_PROFILE}.xlsx"
  W
  expect_exit 0
  expect_workbook
  expect_unchanged "${WS}/Generated Reports/Latest/jamf_report_${JT_PROFILE}.xlsx"
  expect_log 'latest copy not written'
}

# ---- Schedules ----------------------------------------------------------------------------
# The debug binary keeps its schedules file under <root>/.app-support, so a row never touches
# the Mac's own.

jt_row E1 "schedules list on an unreadable schedules.json fails and names the file"
row_E1() {
  jt_new E1
  mkdir -p "${ROW_ROOT}/.app-support"
  print -rn -- "{not json" >"${ROW_ROOT}/.app-support/schedules.json"
  jt_run schedules list
  expect_exit 1
  expect_log 'schedules\.json'
  expect_no_log 'no hand-built schedules'
  expect_no_log 'leaving the background item'
}

# ScheduleStore.readForUpdate: a store that cannot be read is never replaced, and one that reads
# but is not valid schedule data is kept whole as schedules.json.broken-<stamp>-<id> before the add.
jt_row E2 "schedules add on a schedules.json that cannot be read refuses and leaves it as it was"
row_E2() {
  jt_new E2
  jt_stage_base
  mkdir -p "${ROW_ROOT}/.app-support/schedules.json"
  jt_run schedules add --name "Journey" --profile "${JT_PROFILE}" --mode snapshot-only \
    --cadence "Daily 06:20"
  expect_exit 1
  expect_log 'schedules\.json'
  [[ -d "${ROW_ROOT}/.app-support/schedules.json" ]] || jt_fail "the folder at the store's name is gone"
}

jt_row E3 "schedules add on a schedules.json that is not valid schedule data keeps it whole beside the new one"
row_E3() {
  jt_new E3
  jt_stage_base
  mkdir -p "${ROW_ROOT}/.app-support"
  print -rn -- "{not json" >"${ROW_ROOT}/.app-support/schedules.json"
  jt_run schedules add --name "Journey" --profile "${JT_PROFILE}" --mode snapshot-only \
    --cadence "Daily 06:20"
  expect_exit 0
  expect_no_log 'leaving the background item'
  local -a aside
  aside=("${ROW_ROOT}"/.app-support/schedules.json.broken-*(N))
  ((${#aside})) || jt_fail "no schedules.json.broken-* beside the store"
  [[ "$(cat -- "${aside[1]:-/dev/null}" 2>/dev/null)" == "{not json" ]] ||
    jt_fail "the set-aside copy is not the original bytes"
  grep -Fq '"Journey"' "${ROW_ROOT}/.app-support/schedules.json" ||
    jt_fail "the new schedule is not in the store"
}

# The store was set aside as schedules.json.broken-<stamp>-<id>; the command's output should say so and
# name that file, or the user has a new store and no word of what happened to the old one.
jt_row E4 "schedules add on a store that is not valid data tells the user the old file was set aside"
row_E4() {
  jt_new E4
  jt_stage_base
  mkdir -p "${ROW_ROOT}/.app-support"
  print -rn -- "{not json" >"${ROW_ROOT}/.app-support/schedules.json"
  jt_run schedules add --name "Journey" --profile "${JT_PROFILE}" --mode snapshot-only \
    --cadence "Daily 06:20"
  expect_exit 0
  expect_log 'schedules\.json\.broken-'
}

# ---- Backups ------------------------------------------------------------------------------

jt_row G1 "backup on a School workspace without Protect: refused before anything is written"
row_G1() {
  jt_new G1
  jt_config "profiles:\n  jamf_school: ${JT_PROFILE}"
  jt_run backup --profile "${JT_PROFILE}"
  expect_exit 1
  [[ ! -e "${WS}/backups" ]] || jt_fail "a backups folder was created"
  expect_log 'School'
}

# jamf-cli is found by fixed folders with no override, so the row runs where none is installed
# (CI); on a Mac that has one it would run the real binary against a profile that does not exist.
jt_row G2 "backup on a Pro workspace with no jamf-cli: fails once, says so, creates nothing"
row_G2() {
  jt_new G2
  jt_stage_base
  jt_run backup --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log 'jamf-cli not found'
  [[ ! -e "${WS}/backups" ]] || jt_fail "a backups folder was created"
}

# ---- Snapshot kinds -----------------------------------------------------------------------
# The newest `computers` file is refused (a link, over the read limit, a folder) and an older one
# is valid. "Device Security State" is the tab that exists only when computers reads (Z0).
# Documented (collect-and-config.md, "Refused for size" and "Refused for another reason"): the
# tabs that need the kind are skipped with the reason, `reportSizeRefusals` adds one [warn] naming
# the kind, the run is not [partial] and ends 0, and the older file is not read in its place.

jt_computers_refused() {
  expect_exit 0
  expect_workbook
  expect_no_sheet "Device Security State"
  expect_log '\[skip\] Device Security State: the computers snapshot'
  expect_log '\[warn\] the computers snapshot .*its data is left out of the tabs'
  expect_no_log '\[partial\]'
}

jt_row B1 "newest computers snapshot is a link: refused and left out, the older one not used"
row_B1() {
  jt_new B1
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_link computers 1 "${JT_FIXTURES}/${JT_BASE[computers]}"
  W
  jt_computers_refused
  expect_log 'a link, which is not followed'
}

jt_row B2 "newest computers snapshot is over the read limit: refused and left out, the older one not used"
row_B2() {
  jt_new B2
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_oversized computers 1
  W
  jt_computers_refused
  expect_log 'over the 256 MB'
}

jt_row B3 "a folder where the newest computers snapshot belongs: refused and left out, the older one not used"
row_B3() {
  jt_new B3
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_folder computers 1
  W
  jt_computers_refused
}

# A refused snapshot is a skip with a `[warn]` in the log and a note in the report, and the run
# ends 0, because a file over the limit can be over it on every run. So the admin has to be told
# somewhere other than the log: Needs attention. B7 is the control (a size refusal raises
# snapshotTooLarge); B8 is the same for a link, which raises snapshotNotRead.
jt_row B7 "newest computers snapshot is over the read limit: Needs attention names the kind"
row_B7() {
  jt_new B7
  jt_stage_automation
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_oversized computers 1
  W
  expect_exit 0
  expect_attention '"code" *: *"snapshotTooLarge"'
  expect_attention '"message" *: *"[^"]*computers'
}

jt_row B8 "newest computers snapshot is a link: Needs attention names the kind"
row_B8() {
  jt_new B8
  jt_stage_automation
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_link computers 1 "${JT_FIXTURES}/${JT_BASE[computers]}"
  W
  expect_exit 0
  expect_attention '"code" *: *"snapshotNotRead"'
  expect_attention '"message" *: *"[^"]*computers'
}

# The Jamf Pro computer list prints [] for no Macs (jamf-cli-json-shapes.md, "An empty list"), so a
# saved null is a damaged file, not a fleet of no Macs (ReportEngine.emptyIsNeverNullKinds): the tab
# that reads it fails and the run is partial. A sheet written from it would read as zero Macs.
jt_row B4 "newest computers snapshot holds null: a damaged file, not a fleet of no Macs"
row_B4() {
  jt_new B4
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_text computers 1 null
  W
  expect_exit 7
  expect_workbook
  expect_no_sheet "Device Security State"
  expect_log '\[fail\] Device Security State: .*computers snapshot holds null instead of a list'
  # The run's own check for the file stays quiet when this tab already failed on it: one failure.
  expect_no_log '\[fail\] Computers snapshot'
  expect_log '\[partial\]'
  # The HTML report builds on it (the fleet of 101 Macs comes from the security snapshot): it is
  # written, and ends partial as the workbook does (row B9).
  H
  expect_exit 7
  expect_html_file
  expect_html_has 'on 101 Macs'
}

jt_row B6 "newest computers snapshot is [] (jamf-cli's answer for no Macs): read, not damaged"
row_B6() {
  jt_new B6
  jt_stage_base computers
  jt_put_text computers 1 '[]'
  W
  expect_exit 0
  expect_workbook
  expect_no_log '\[fail\]'
  expect_no_log '\[partial\]'
}

# The HTML report reads a computers file as the workbook does: one that reads and gives no list is
# unread, so its sections say it was not read (never "no computers snapshot"), Needs attention
# names it and the run is partial, as B13 is. A refused file (B17, B18) is not.
jt_row B9 "html on a computers snapshot that holds null: the report says the file was not read"
row_B9() {
  jt_new B9
  jt_stage_automation
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_text computers 1 null
  H
  expect_exit 7
  expect_html_file
  expect_log '\[warn\] HTML report: the computers snapshot could not be read'
  expect_log '\[partial\]'
  expect_html_has 'the computers snapshot was not read'
  expect_html_lacks 'no computers snapshot'
  expect_attention '"code" *: *"snapshotNotRead"'
}

# B4's contract for a template with no Device Security State tab. The run's verdict on a damaged
# computers file must not depend on which tabs a template holds: the Asset template reads the file
# through Fleet Drift only (a [skip] line, exit 0), the Executive template through no tab at all,
# and the scope, dates and score figures read it behind every tab.
jt_row B10 "generate --template asset on a computers snapshot that holds null: partial, names the file"
row_B10() {
  jt_new B10
  jt_stage_base computers
  jt_put inventory-summary 2 "${JT_FIXTURES}/inventory-summary/inventory-summary.json"
  jt_put device-compliance 2 "${JT_FIXTURES}/device-compliance/device-compliance.json"
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_text computers 1 null
  jt_run generate --profile "${JT_PROFILE}" --template asset
  expect_exit 7
  expect_workbook
  expect_sheet "Check-in Health"
  expect_sheet "Hardware Models"
  expect_log '\[fail\] Computers snapshot: .*computers snapshot holds null instead of a list'
  expect_log '\[partial\]'
}

jt_row B11 "generate --template executive (no tab reads computers) on a null computers snapshot: partial"
row_B11() {
  jt_new B11
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_text computers 1 null
  jt_run generate --profile "${JT_PROFILE}" --template executive
  expect_exit 7
  expect_workbook
  expect_log '\[fail\] Computers snapshot: .*computers snapshot holds null instead of a list'
  expect_log '\[partial\]'
}

jt_row B12 "Device Security State and Fleet Drift skipped by config on a null computers snapshot: still partial"
row_B12() {
  jt_new B12
  jt_config "output:\n  timestamp_outputs: false\nsheets:\n  skip:\n    - \"Device Security State\"\n    - \"Fleet Drift\""
  jt_stage_base computers
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_put_text computers 1 null
  W
  expect_exit 7
  expect_workbook
  expect_no_sheet "Device Security State"
  expect_log '\[fail\] Computers snapshot: .*computers snapshot holds null instead of a list'
  expect_log '\[partial\]'
}

# B10 to B12 for the other ways a computers file that was read fails to give a list (a refused one
# keeps its own record: B1 to B3). One rule: whatever the content, the run is partial under every
# template, and the line says so in plain words. Fleet Drift keeps its own skip line.
jt_computers_unread_row() {
  jt_new "$1"
  jt_stage_base computers
  jt_put inventory-summary 2 "${JT_FIXTURES}/inventory-summary/inventory-summary.json"
  jt_put device-compliance 2 "${JT_FIXTURES}/device-compliance/device-compliance.json"
  jt_put computers 3 "${JT_FIXTURES}/${JT_BASE[computers]}"
}

expect_computers_unread() {
  expect_exit 7
  expect_workbook
  expect_log '\[fail\] Computers snapshot: The newest computers snapshot could not be read as a list'
  expect_no_log '\[fail\] Computers snapshot: unexpected error'
  expect_log '\[partial\]'
}

jt_row B13 "generate --template asset on a computers snapshot cut off mid-array: partial, in plain words"
row_B13() {
  jt_computers_unread_row B13
  jt_put_text computers 1 '[{"name":"Mac-1","serialNumber":"C02A"},{"name":"Mac-2","serial'
  jt_run generate --profile "${JT_PROFILE}" --template asset
  expect_computers_unread
  expect_log '\[skip\] Fleet Drift'
}

jt_row B14 "generate --template executive on a computers snapshot that is an object, not a list: partial"
row_B14() {
  jt_computers_unread_row B14
  jt_put_text computers 1 '{"name":"Mac-1"}'
  jt_run generate --profile "${JT_PROFILE}" --template executive
  expect_computers_unread
}

jt_row B15 "generate on a computers snapshot cut off mid-array: the tab and the run name the file once"
row_B15() {
  jt_computers_unread_row B15
  jt_put_text computers 1 '[{"name":"Mac-1","serialNumber":"C02A"},{"name":"Mac-2","serial'
  W
  expect_exit 7
  expect_workbook
  expect_log '\[fail\] Device Security State: unexpected error .*computers snapshot could not be read as a list'
  expect_no_log '\[fail\] Computers snapshot'
  expect_log '\[partial\]'
}

jt_row B16 "generate --template asset with no computers snapshot at all: not a failure of its own"
row_B16() {
  jt_new B16
  jt_stage_base computers
  jt_put inventory-summary 2 "${JT_FIXTURES}/inventory-summary/inventory-summary.json"
  jt_run generate --profile "${JT_PROFILE}" --template asset
  expect_exit 0
  expect_workbook
  expect_no_log '\[fail\] Computers snapshot'
}

# B1 to B3 and B7 run the default template, where the Device Security State tab is the first reader
# of the computers file. Asset and Executive have no such tab, so the run-level check is the first
# reader there and must treat a refusal the same way: its own record, a clean run.
jt_row B17 "generate --template executive on a computers snapshot over the read limit: refused, a clean run"
row_B17() {
  jt_computers_unread_row B17
  jt_put_oversized computers 1
  jt_run generate --profile "${JT_PROFILE}" --template executive
  expect_exit 0
  expect_workbook
  expect_no_log '\[fail\] Computers snapshot'
  expect_no_log '\[partial\]'
  expect_log 'over the 256 MB'
}

jt_row B18 "generate --template asset on a computers snapshot that is a link: refused, a clean run"
row_B18() {
  jt_computers_unread_row B18
  jt_put_link computers 1 "${JT_FIXTURES}/${JT_BASE[computers]}"
  jt_run generate --profile "${JT_PROFILE}" --template asset
  expect_exit 0
  expect_workbook
  expect_no_log '\[fail\] Computers snapshot'
  expect_no_log '\[partial\]'
  expect_log 'a link, which is not followed'
}

jt_row B19 "html on a computers snapshot cut off mid-array: partial, and the report says it was not read"
row_B19() {
  jt_computers_unread_row B19
  jt_stage_automation
  jt_put_text computers 1 '[{"name":"Mac-1","serialNumber":"C02A"},{"name":"Mac-2","serial'
  H
  expect_exit 7
  expect_html_file
  expect_log '\[warn\] HTML report: the computers snapshot could not be read'
  expect_log '\[partial\]'
  expect_html_has 'the computers snapshot was not read'
  expect_html_lacks 'no computers snapshot'
  expect_attention '"code" *: *"snapshotNotRead"'
}

jt_row B20 "html on a computers snapshot that is a link or over the read limit: a clean run that says so"
row_B20() {
  jt_computers_unread_row B20
  jt_put_link computers 1 "${JT_FIXTURES}/${JT_BASE[computers]}"
  H
  expect_exit 0
  expect_no_log '\[partial\]'
  expect_html_has 'a link, which is not followed'
  expect_html_lacks 'no computers snapshot'
  jt_computers_unread_row B20big
  jt_put_oversized computers 1
  H
  expect_exit 0
  expect_no_log '\[partial\]'
  expect_html_has 'over the 256 MB'
  expect_html_lacks 'no computers snapshot'
}

jt_row B5 "audit under two spellings, the newer one damaged: the report says the audit was not read"
row_B5() {
  jt_new B5
  jt_stage_base
  jt_put audit-findings 3 "${JT_OWN_FIXTURES}/audit.json"
  jt_put_text audit 1 null
  H
  expect_exit 7
  expect_html_file
  expect_log '\[warn\] HTML report: the audit snapshot could not be read'
  expect_log '\[partial\]'
}

# ---- Audit --------------------------------------------------------------------------------
# The Platform audit counts only when the workspace has a Platform profile.
JT_PLATFORM_CONFIG="output:\n  timestamp_outputs: false\nprofiles:\n  jamf_pro: ${JT_PROFILE}\n  platform: ${JT_PROFILE}-platform"

jt_row A1 "main audit holds null: the HTML-only run is partial and names the audit"
row_A1() {
  jt_new A1
  jt_stage_base
  jt_put_text audit 1 null
  H
  expect_exit 7
  expect_html_file
  expect_log '\[warn\] HTML report: the audit snapshot could not be read'
  expect_log '\[partial\]'
}

jt_row A2 "one-tab workbook (Audit Summary only) whose tab fails after it is written: saved, partial"
row_A2() {
  jt_new A2
  jt_stage_base
  jt_config "${JT_PLATFORM_CONFIG}\nsheets:\n  only:\n    - \"Audit Summary\""
  jt_put audit 1 "${JT_OWN_FIXTURES}/audit.json"
  jt_put_text audit-platform 1 '{}'
  W
  expect_exit 7
  expect_workbook
  expect_sheet "Audit Summary"
}

jt_row A3 "no main audit, Platform audit truncated: the Audit Summary tab is written and the run partial"
row_A3() {
  jt_new A3
  jt_stage_base
  jt_config "${JT_PLATFORM_CONFIG}"
  jt_put_text audit-platform 1 '[{"name": "No Fi'
  W
  expect_exit 7
  expect_workbook
  expect_sheet "Audit Summary"
}

jt_row A4 "newest main audit is a link, an older readable one exists: refused, the older one not used"
row_A4() {
  jt_new A4
  jt_stage_base
  jt_put audit 3 "${JT_OWN_FIXTURES}/audit.json"
  jt_put_link audit 1 "${JT_OWN_FIXTURES}/audit-linked.json"
  W
  expect_exit 7
  expect_workbook
  expect_workbook_lacks "Journey fixture: FileVault off"
  expect_workbook_lacks "Journey fixture: finding behind a link"
  expect_log '\[partial\]'
  expect_log 'The newest audit scan could not be read'
}

jt_row A5 "readable main audit, Platform audit never collected: clean, quiet"
row_A5() {
  jt_new A5
  jt_stage_base
  jt_config "${JT_PLATFORM_CONFIG}"
  jt_put audit 1 "${JT_OWN_FIXTURES}/audit.json"
  W
  expect_exit 0
  expect_workbook
  expect_sheet "Audit Summary"
  expect_workbook_has "Journey fixture: FileVault off"
  expect_no_log '\[partial\]'
}

jt_row A6 "dashboard in the report and a readable Platform audit: the Platform checks are listed beside it"
row_A6() {
  jt_new A6
  jt_stage_base
  jt_config "${JT_PLATFORM_CONFIG}"
  jt_put audit 1 "${JT_OWN_FIXTURES}/audit.json"
  jt_put audit-platform 1 "${JT_FIXTURES}/audit-platform-checks/audit_platform_happy.json"
  mkdir -p "${DATA}/dashboard"
  print -rn -- '<!DOCTYPE html><html><head></head><body>FLEET</body></html>' \
    >"${DATA}/dashboard/dashboard_$(jt_stamp 1).html"
  H
  expect_exit 0
  expect_html_file
  expect_html_has 'id="jrc-dashboard-frame"'
  expect_html_has 'Platform API checks ('
  expect_html_has 'findings are in the Jamf fleet dashboard above'
}

# ---- Jamf School and Jamf Protect ---------------------------------------------------------
# A School workspace and a Protect-only workspace write that product's tabs from its own cached
# kinds. These are the controls (F1, F2) and the Protect case of the refused newest file (F3).

JT_SCHOOL_CONFIG="output:\n  timestamp_outputs: false\nprofiles:\n  jamf_school: ${JT_PROFILE}"
JT_PROTECT_CONFIG="output:\n  timestamp_outputs: false\nprofiles:\n  protect: ${JT_PROFILE}\nprotect:\n  enabled: true"

jt_row F1 "School-only workspace, clean: the School workbook is written, no Jamf Pro tab, no partial"
row_F1() {
  jt_new F1
  jt_config "${JT_SCHOOL_CONFIG}"
  jt_put school-overview 1 "${JT_OWN_FIXTURES}/school-overview.json"
  jt_put school-devices 1 "${JT_OWN_FIXTURES}/school-devices.json"
  W
  expect_exit 0
  expect_workbook
  expect_sheet "School Overview"
  expect_sheet "Device Inventory"
  expect_no_sheet "Fleet Overview"
  expect_no_sheet "Security Posture"
  expect_no_log '\[partial\]'
}

# Jamf School's devices list is captured printing null for no devices (jamf-cli-json-shapes.md), so a
# saved null there is no rows, as [] is: the reverse of B4, and it must stay so.
jt_row F4 "School-only workspace, devices list holds null: no devices, not damage"
row_F4() {
  jt_new F4
  jt_config "${JT_SCHOOL_CONFIG}"
  jt_put school-overview 1 "${JT_OWN_FIXTURES}/school-overview.json"
  jt_put_text school-devices 1 null
  W
  expect_exit 0
  expect_workbook
  expect_sheet "School Overview"
  expect_no_log '\[fail\]'
  expect_no_log '\[partial\]'
}

jt_row F2 "Protect-only workspace, clean: the Protect tabs are written, no partial"
row_F2() {
  jt_new F2
  jt_config "${JT_PROTECT_CONFIG}"
  jt_put protect-alerts 1 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  jt_put protect-computers 1 "${JT_FIXTURES}/protect-computers/computers_happy.json"
  W
  expect_exit 0
  expect_workbook
  expect_sheet "Protect Alerts"
  expect_sheet "Protect Computers"
  expect_no_sheet "Fleet Overview"
  expect_no_log '\[partial\]'
}

# A Protect-only workspace writes only that product's tabs (a workspace adapts to the product it
# has). F2 is the control for the Protect tabs; this is the other half. The Cover's list of tabs is
# not checked: no ruling says a Protect-only workbook has none.
jt_row F5 "Protect-only workspace: no Jamf Pro tab, tenant URL or unmanaged note is written"
row_F5() {
  jt_new F5
  # Old Jamf Pro files are on disk, and the switch that reads them is on.
  jt_config "${JT_PROTECT_CONFIG}\ndevices:\n  exclude_unmanaged: true"
  jt_stage_base
  jt_put_text overview 1 '[{"jamf_url":"https://retired.example.com"}]'
  jt_put protect-alerts 1 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  jt_put protect-computers 1 "${JT_FIXTURES}/protect-computers/computers_happy.json"
  W
  expect_exit 0
  expect_workbook
  expect_no_sheet "Compliance Posture"
  expect_no_sheet "Patch Velocity"
  expect_no_sheet "OS Currency"
  expect_workbook_lacks "retired.example.com"
  expect_workbook_lacks "Unmanaged Devices"
}

# A workspace that dropped Jamf Pro keeps the old Jamf Pro snapshots in its data folder. Nothing it
# reports or records may be sourced from them.
jt_row F6 "Protect-only workspace holding old Jamf Pro snapshots: the HTML report builds nothing from them"
row_F6() {
  jt_new F6
  jt_config "${JT_PROTECT_CONFIG}"
  jt_stage_base
  jt_put protect-alerts 1 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  H
  expect_exit 0
  expect_html_file
  expect_html_lacks 'security-controls'
  # The appendix lists every snapshot the report read.
  expect_html_lacks 'Security report (security)'
}

jt_row F7 "Protect-only workspace holding old Jamf Pro snapshots: a report run writes no daily summary from them"
row_F7() {
  jt_new F7
  jt_config "${JT_PROTECT_CONFIG}"
  jt_stage_base
  jt_put protect-alerts 1 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  W
  expect_exit 0
  expect_workbook
  local found
  found="$(find "${WS}" -name 'summary_*.json' -type f 2>/dev/null | head -n 1)"
  [[ -z "${found}" ]] || jt_fail "a daily summary was written for a Protect-only workspace: ${found:t}"
}

jt_row F3 "Protect-only workspace, newest Protect alerts snapshot is a link: refused and left out, the older one not used"
row_F3() {
  jt_new F3
  jt_config "${JT_PROTECT_CONFIG}"
  jt_put protect-computers 1 "${JT_FIXTURES}/protect-computers/computers_happy.json"
  jt_put protect-alerts 3 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  jt_put_link protect-alerts 1 "${JT_FIXTURES}/protect-alerts/alerts_happy.json"
  W
  expect_exit 0
  expect_workbook
  expect_no_sheet "Protect Alerts"
  expect_sheet "Protect Computers"
  expect_log '\[skip\] Protect Alerts: the protect-alerts snapshot was not read'
  expect_log '\[warn\] the protect-alerts snapshot was not read'
  expect_no_log '\[partial\]'
}

# ---- Upgrading from 2.12 ------------------------------------------------------------------
# Changes that can break an admin's automation, for the upgrade page to cite by row id. No row
# may run as root: RootGuardTests pins which entries are refused, and the exit code is untested.

jt_row U1 "--version prints the app's version and exits 0"
row_U1() {
  local version
  version="$(sed -n 's/^MARKETING_VERSION=.*:-\([0-9.]*\)}"$/\1/p' "${app_dir}/build-app.sh")"
  [[ -n "${version}" ]] || jt_fail "no MARKETING_VERSION in build-app.sh"
  jt_new U1
  jt_run --version
  expect_exit 0
  expect_log "^${version//./[.]}\$"
  expect_nothing_written
}

jt_row U2 "help, --help and -h exit 0 and list the scripted commands"
row_U2() {
  local form command
  jt_new U2
  for form in help --help -h; do
    jt_run "${form}"
    expect_exit 0
    expect_log '^SUBCOMMANDS:'
    for command in generate html collect check schedules; do
      expect_log "^  ${command}( |\$)"
    done
  done
  expect_nothing_written
}

jt_row U3 "collect with no jamf-cli exits 1, not 0"
row_U3() {
  jt_new U3
  jt_run collect --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log 'jamf-cli not found'
  expect_no_log '\[ok\] collect complete'
}

jt_row U4 "latest_copy: a run that wrote a workbook replaces the copy; html and a refused config do not"
row_U4() {
  jt_new U4
  jt_stage_base
  jt_config "output:\n  timestamp_outputs: false\n  latest_copy: true"
  local copy="${WS}/Generated Reports/Latest/jamf_report_${JT_PROFILE}.xlsx"
  W
  expect_exit 0
  expect_log 'latest copy written'
  jt_remember "${copy}"
  # The copy and its source are the same bytes until now: a re-copy would not show.
  print -rn -- 'x' >>"${WS}/Generated Reports/jamf_report_${JT_PROFILE}.xlsx"
  H
  expect_exit 0
  expect_unchanged "${copy}"
  print -- "jamf_cli: broken" >"${WS}/config.yaml"
  W
  expect_exit 1
  expect_log 'config\.yaml'
  expect_unchanged "${copy}"
  # The workbook's "Generated" time has to differ, or the last comparison shows nothing.
  sleep 1
  jt_config "output:\n  timestamp_outputs: false\n  latest_copy: true"
  W
  expect_exit 0
  cmp -s -- "${copy}" "${WS}/Generated Reports/jamf_report_${JT_PROFILE}.xlsx" ||
    jt_fail "the Latest copy was not replaced by the newer workbook"
}

jt_row U5 "a scheduled run that fails exits 1, records its cause and tries one failure card"
row_U5() {
  jt_new U5
  jt_stage_automation
  # A closed local port: nothing leaves the Mac, and the failed send is the evidence of the post.
  jt_config "output:\n  timestamp_outputs: false\nnotify:\n  enabled: true\n  url: https://127.0.0.1:9/hook"
  jt_run --scheduled-run --profile "${JT_PROFILE}" --mode snapshot-only
  expect_exit 1
  local tries
  tries="$(grep -c 'failure webhook notification failed.*could not reach' "${ROW_LOG}")"
  [[ "${tries}" == 1 ]] || jt_fail "${tries} failure card attempts, expected 1"
  jt_attention_text | grep -Eq '"failure_cause" *: *"jamfCLIMissing"' ||
    jt_fail "the run's status does not record the cause"
}

# The Cover and three more tabs are written with no data at all, so this run once saved a workbook
# of dashes, and a Jamf School one with no tabs, and ended as a success. One collected source, an
# empty list included, is enough for a report.
jt_row U6 "generate where nothing was ever collected: refused, nothing written, for Jamf Pro and School"
row_U6() {
  local config
  for config in "output:\n  timestamp_outputs: false" "${JT_SCHOOL_CONFIG}"; do
    jt_new U6
    jt_config "${config}"
    W
    expect_exit 1
    expect_log "No cached jamf-cli data found in .*Run 'collect' first"
    expect_no_workbook
  done
  jt_new U6
  jt_put_text packages 1 "[]"
  W
  expect_exit 0
  expect_workbook
}

# Another Mac holds the shared folder's collect, and nothing it saved is here yet. That is no
# failure: no card, and never "Run 'collect' first". The other way a run ends before its first
# source, a refresh asked for in the app, needs a jamf-cli and is held by
# testARunThatStoppedOrStoodDownBeforeCollectingDoesNotFail.
jt_row U7 "a scheduled report run that stands down where nothing was collected exits 0 and posts no card"
row_U7() {
  jt_new U7
  jt_stage_automation
  jt_config "shared_workspace:\n  enabled: true\nnotify:\n  enabled: true\n  url: https://127.0.0.1:9/hook"
  print -rn -- "{\"host\":{\"id\":\"PEER\",\"name\":\"peer-mac\"},\"operation\":\"collect\",\"startedAt\":\"$(date -u -v-1M +%Y-%m-%dT%H:%M:%SZ)\",\"expiresAt\":\"$(date -u -v+1H +%Y-%m-%dT%H:%M:%SZ)\",\"pid\":99,\"appVersion\":\"2.7.0\"}" \
    >"${WS}/automation/.workspace-claim.json"
  jt_run --scheduled-run --profile "${JT_PROFILE}" --mode jamf-cli-full
  expect_exit 0
  expect_log 'report not generated: another machine in this shared workspace'
  expect_no_log 'webhook notification failed'
  expect_no_log "Run 'collect' first"
  expect_no_workbook
}

# A folder of the CSV folder's name that holds a person's own file is never replaced. The flag asked
# for the folder, so that run is partial; one that only follows the setting stays clean.
jt_row U8 "generate --csv-folder that cannot write the folder exits 7, output.csv_folder 0; both write the workbook"
row_U8() {
  local folder
  jt_new U8
  jt_stage_base
  folder="${WS}/Generated Reports/jamf_report_${JT_PROFILE}_csv"
  mkdir -p "${folder}"
  print -- mine >"${folder}/notes.txt"
  jt_run generate --profile "${JT_PROFILE}" --csv-folder
  expect_exit 7
  expect_workbook
  expect_log "/jamf_report_${JT_PROFILE}[.]xlsx\$"
  expect_log '\[warn\] CSV folder not written: '
  expect_log '\[partial\] report for .* is incomplete'
  expect_no_log '\[fail\]'
  jt_new U8b
  jt_stage_base
  jt_config "output:\n  timestamp_outputs: false\n  csv_folder: true"
  folder="${WS}/Generated Reports/jamf_report_${JT_PROFILE}_csv"
  mkdir -p "${folder}"
  print -- mine >"${folder}/notes.txt"
  W
  expect_exit 0
  expect_workbook
  expect_log '\[warn\] CSV folder not written: '
  expect_no_log '\[partial\]'
}

# ---- The command's name ---------------------------------------------------------------------
# Help and usage are built once per process, so only a run through a link of that name shows them.

jt_row N1 "started through a link named junco, usage, help and the check pointer say junco"
row_N1() {
  jt_new N1
  jt_stage_base
  ln -s -- "${JT_BIN}" "${ROW_ROOT}/junco"
  local JT_BIN="${ROW_ROOT}/junco"
  jt_run --help
  expect_exit 0
  expect_log '^USAGE: junco '
  jt_run help generate
  expect_exit 0
  expect_log '^USAGE: junco generate '
  print -- "jamf_cli: broken" >"${WS}/config.yaml"
  jt_run generate --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log 'junco check --profile'
  expect_no_log 'jamf-reports (check|generate) '
}

jt_row N2 "started as junco, the School, shared-workspace and HTML pointers say junco"
row_N2() {
  jt_new N2
  jt_stage_base
  ln -s -- "${JT_BIN}" "${ROW_ROOT}/junco"
  local JT_BIN="${ROW_ROOT}/junco"
  jt_run school-check --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log '`junco check` instead'
  jt_run treat-as-shared --profile "${JT_PROFILE}"
  expect_exit 0
  expect_log 'run junco treat-as-shared --undo'
  printf '\xff\xfe' >"${WS}/config.yaml"
  jt_run treat-as-shared --profile "${JT_PROFILE}"
  expect_exit 1
  expect_log '`junco check --profile'
  jt_config "${JT_SCHOOL_CONFIG}"
  jt_run html --profile "${JT_PROFILE}"
  expect_exit_not 0
  expect_log 'use `junco generate`'
  # Stopping looks at config.yaml only where there is a pin.
  jt_config "output:\n  timestamp_outputs: false"
  jt_run treat-as-shared --profile "${JT_PROFILE}" --apply
  expect_exit 0
  printf '\xff\xfe' >"${WS}/config.yaml"
  jt_run treat-as-shared --profile "${JT_PROFILE}" --undo
  expect_exit 1
  expect_log '`junco check --profile'
}

# The bundle's own version shows that the run started over from inside the app. Its program is
# not named junco, so that only the name the run was started by can say so.
jt_row N3 "through a link into an app bundle, the name junco is kept when the run starts over"
row_N3() {
  jt_new N3
  local contents="${ROW_ROOT}/Probe.app/Contents"
  mkdir -p -- "${contents}/MacOS"
  # A hard link does not cross volumes; the row runs there too.
  ln -- "${JT_BIN}" "${contents}/MacOS/Probe" 2>/dev/null ||
    cp -- "${JT_BIN}" "${contents}/MacOS/Probe" || { jt_fail "cannot stage the binary"; return }
  print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>test.junco.journey</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleShortVersionString</key><string>9.9.9</string>
</dict></plist>' >"${contents}/Info.plist"
  ln -s -- "${contents}/MacOS/Probe" "${ROW_ROOT}/junco"
  local JT_BIN="${ROW_ROOT}/junco"
  jt_run --version
  expect_exit 0
  expect_log '^9\.9\.9'
  jt_run --help
  expect_exit 0
  expect_log '^USAGE: junco '
}
