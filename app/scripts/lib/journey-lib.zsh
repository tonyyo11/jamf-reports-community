# Helpers for journey-table.zsh. Sourced, not run.
#
# A row builds a workspace in a stated condition (jt_new, jt_stage, the jt_put* family), runs the
# built CLI once or twice (jt_run), and states what must and must not be true afterwards
# (expect_*). A failed expectation is recorded in ROW_FAILS and the row keeps going, so one run
# shows everything a row got wrong.

typeset -ga ROW_FAILS
typeset -g ROW_ROOT WS DATA RC ROW_LOG ROW_SKIP
typeset -gi ROW_RUNS=0

jt_fail() { ROW_FAILS+=("$1") }

# Register a row: its id and title. The row is the function `row_<id>` in rows.zsh.
jt_row() { JT_ROWS+=("$1"); JT_TITLE[$1]="$2" }

# A row that cannot be staged on this machine says why and stops being counted.
jt_skip() { ROW_SKIP="$1" }

# A day-stamped snapshot name's date part: N days before today, in UTC, at 08:00:00. The CLI has
# no clock option, so rows name their files relative to the day they run on.
jt_stamp() { date -u -v-"${1}"d +%Y%m%dT080000 }

# Fresh workspace for a row: its own root (so its own tick lock and schedules file, which the
# debug build keeps under <root>/.app-support), the home and temp folders the binary is given
# (jt_run), the profile folder and an empty data folder.
jt_new() {
  ROW_ROOT="${JT_ROOT}/${1}"
  mkdir -p "${ROW_ROOT}/home" "${ROW_ROOT}/tmp"
  WS="${ROW_ROOT}/${JT_PROFILE}"
  DATA="${WS}/jamf-cli-data"
  ROW_RUNS=0
  mkdir -p "${DATA}"
  jt_config "output:\n  timestamp_outputs: false"
}

# The workspace's config.yaml: a Jamf Pro workspace whose only data is the cache. `$1` is what
# follows the jamf_cli block, with \n for line breaks.
jt_config() {
  rm -f -- "${WS}/config.yaml"
  print -- "jamf_cli:\n  profile: ${JT_PROFILE}\n  data_dir: jamf-cli-data\n${1:-}" >"${WS}/config.yaml"
}

# Snapshot `$1` (a kind) stamped `$2` days ago, holding the contents of file `$3`.
jt_put() {
  mkdir -p "${DATA}/${1}"
  cp -- "$3" "${DATA}/${1}/${1}_$(jt_stamp "$2").json" || jt_fail "cannot stage ${1} from ${3}"
}

# The same with the text `$3` in place of a file.
jt_put_text() {
  mkdir -p "${DATA}/${1}"
  print -rn -- "$3" >"${DATA}/${1}/${1}_$(jt_stamp "$2").json"
}

# A link at the stamp: the file it points to sits outside the data folder.
jt_put_link() {
  mkdir -p "${DATA}/${1}" "${ROW_ROOT}/outside"
  cp -- "$3" "${ROW_ROOT}/outside/${1}.json" || jt_fail "cannot stage ${1} from ${3}"
  ln -s -- "${ROW_ROOT}/outside/${1}.json" "${DATA}/${1}/${1}_$(jt_stamp "$2").json"
}

# A file past every size limit (the largest, for inventory kinds, is 256 MB), left sparse so it
# costs no disk.
jt_put_oversized() {
  mkdir -p "${DATA}/${1}"
  mkfile -n 257m "${DATA}/${1}/${1}_$(jt_stamp "$2").json"
}

# A folder where the file belongs.
jt_put_folder() {
  mkdir -p "${DATA}/${1}/${1}_$(jt_stamp "$2").json"
}

# The cached kinds a Jamf Pro workbook is built from, one stamped file each, two days old.
# Kinds named in the arguments are left out, so a row can stage its own version of them.
jt_stage_base() {
  local kind
  for kind in "${(@k)JT_BASE}"; do
    (($# && ${@[(Ie)${kind}]})) && continue
    jt_put "${kind}" 2 "${JT_FIXTURES}/${JT_BASE[${kind}]}"
  done
}

# Run the built CLI on the row's root. Stdout and stderr go to one log, in order. The run is
# bounded: a hung command is a failed row (exit 142), not a hung table.
#
# The binary gets only what it needs, so nothing of the caller's shell (XDG_CONFIG_HOME, a JRC_*
# root, proxies) reaches it. The home it sees is the row's: Foundation's home folder follows
# CFFIXED_USER_HOME and not HOME, so HOME alone left the old-agent import reading the Mac's own
# ~/Library/LaunchAgents. The test root also makes a debug build skip that import and the
# background item and find no installed jamf-cli (WorkspaceRootStore.isIsolatedTestRun).
jt_run() {
  RC=0
  # With no folder the isolation variable would be empty, so the binary is not run.
  [[ -n "${ROW_ROOT}" ]] || { jt_fail "a command before jt_new: it has no workspace"; RC=1; return }
  ROW_RUNS=$((ROW_RUNS + 1))
  ROW_LOG="${ROW_ROOT}/out-${ROW_RUNS}.log"
  /usr/bin/env -i PATH=/usr/bin:/bin HOME="${ROW_ROOT}/home" CFFIXED_USER_HOME="${ROW_ROOT}/home" \
    TMPDIR="${ROW_ROOT}/tmp/" JRC_TEST_WORKSPACES_ROOT="${ROW_ROOT}" \
    /usr/bin/perl -e 'alarm shift; exec @ARGV' "${JT_RUN_SECONDS}" "${JT_BIN}" "$@" \
    >"${ROW_LOG}" 2>&1 || RC=$?
}

# A release build compiles the isolation variable out, so its name is not in the binary. Such a
# binary is refused unrun: a call that does not isolate imports the old schedule agents and
# registers the background item, the probe's `schedules list` included.
jt_binary_names_test_root() {
  grep -aqF JRC_TEST_WORKSPACES_ROOT "${JT_BIN}"
}

# Does the binary honour the isolation variable? A build that names it but never reads it (a debug
# build older than the isolation) would run every row against the Mac's own paths. A schedules.json that
# cannot be read, in the row's app-support folder, must make `schedules list` fail naming it; a
# binary that never looks there lists no schedules and exits 0.
jt_probe_isolation() {
  jt_new probe
  mkdir -p "${ROW_ROOT}/.app-support"
  print -rn -- "{not json" >"${ROW_ROOT}/.app-support/schedules.json"
  jt_run schedules list
  [[ "${RC}" == 1 ]] && grep -q 'schedules\.json' "${ROW_LOG}"
}

# The newest report of a kind in the workspace's report folder; empty when there is none.
jt_newest() {
  local -a found
  found=("${WS}/Generated Reports/"*.${1}(N.om))
  print -r -- "${found[1]:-}"
}
jt_xlsx() { jt_newest xlsx }
jt_html() { jt_newest html }

# The sheet names of the newest workbook, one per line.
jt_sheets() {
  local book
  book="$(jt_xlsx)"
  [[ -n "${book}" ]] || return 0
  unzip -p "${book}" xl/workbook.xml | grep -o '<sheet [^>]*name="[^"]*"' | sed 's/.*name="//; s/"$//'
}

expect_exit() {
  [[ "${RC}" == "$1" ]] || jt_fail "exit ${RC}, expected $1"
}

expect_exit_not() {
  [[ "${RC}" != "$1" ]] || jt_fail "exit ${RC}, expected anything but $1"
}

expect_log() {
  grep -Eq -- "$1" "${ROW_LOG}" || jt_fail "log has no line matching: $1"
}

expect_no_log() {
  ! grep -Eq -- "$1" "${ROW_LOG}" || jt_fail "log has a line matching: $1 ($(grep -Em1 -- "$1" "${ROW_LOG}"))"
}

expect_workbook() {
  [[ -s "$(jt_xlsx)" ]] || jt_fail "no workbook written"
}

expect_no_workbook() {
  [[ -z "$(jt_xlsx)" ]] || jt_fail "a workbook was written: $(jt_xlsx)"
}

expect_html_file() {
  [[ -s "$(jt_html)" ]] || jt_fail "no HTML report written"
}

expect_no_html_file() {
  [[ -z "$(jt_html)" ]] || jt_fail "an HTML report was written: $(jt_html)"
}

expect_sheet() {
  jt_sheets | grep -Fxq -- "$1" || jt_fail "workbook has no sheet named: $1"
}

expect_no_sheet() {
  ! jt_sheets | grep -Fxq -- "$1" || jt_fail "workbook has a sheet named: $1"
}

# Text in the newest workbook's shared strings (every cell's text, in one stream).
jt_workbook_text() {
  local book
  book="$(jt_xlsx)"
  [[ -n "${book}" ]] && unzip -p "${book}" 'xl/sharedStrings.xml' 2>/dev/null
  return 0
}

expect_workbook_has() {
  jt_workbook_text | grep -Fq -- "$1" || jt_fail "workbook lacks text: $1"
}

expect_workbook_lacks() {
  ! jt_workbook_text | grep -Fq -- "$1" || jt_fail "workbook holds text: $1"
}

# The report text (HTML, tags and all) holds / does not hold a phrase.
expect_html_has() {
  grep -Fq -- "$1" "$(jt_html)" 2>/dev/null || jt_fail "HTML report lacks: $1"
}

expect_html_lacks() {
  ! grep -Fq -- "$1" "$(jt_html)" 2>/dev/null || jt_fail "HTML report holds: $1"
}

# Nothing under the workspace but what the row staged: no report file of any kind.
expect_nothing_written() {
  local found
  found="$(find "${WS}/Generated Reports" -type f 2>/dev/null | head -n 1)"
  [[ -z "${found}" ]] || jt_fail "a report file was written: ${found}"
}

# Needs attention: the items a run leaves in the workspace's `automation/` status file (the app
# record). The engine never creates that folder, so a row that checks attention makes it first.
jt_stage_automation() { mkdir -p "${WS}/automation" }

# With no status file the glob is empty and a bare `cat` would read the terminal, so the matches
# are collected first.
jt_attention_text() {
  local -a found
  found=("${WS}"/automation/*_status.json(N))
  ((${#found})) || return 0
  cat -- "${found[@]}" 2>/dev/null
}

expect_attention() {
  jt_attention_text | grep -Eq -- "$1" || jt_fail "Needs attention has no item matching: $1"
}

# The bytes of a file as they were when `jt_remember` read them.
jt_remember() { JT_REMEMBERED[$1]="$(shasum -a 256 -- "$1" | cut -d' ' -f1)" }

expect_unchanged() {
  [[ "$(shasum -a 256 -- "$1" 2>/dev/null | cut -d' ' -f1)" == "${JT_REMEMBERED[$1]:-}" ]] ||
    jt_fail "file changed or gone: $1"
}
