#!/bin/zsh
# Damaged-workspace journey table: end-to-end checks through the built app's included CLI.
#
# Each row is a workspace in a stated condition, one command, the exit code it must end with,
# and what must and must not be on disk and in the run log afterwards. Unit tests pin the
# pieces; this pins the whole run from the binary, which is where "a run ends clean, or writes
# nothing, when a file cannot be read" shows.
#
# Usage: journey-table.zsh [--no-build] [--keep] [--list] [ROW ...]
#   --no-build  use the debug binary as it is (CI and the gate build it first)
#   --keep      leave the row workspaces under app/.build/journey-table for a look
#   --list      print the rows and stop
#   ROW         run only these rows (ids such as A2 or Z0)
# Exit: 0 every row passed, 1 a row failed or the build did, 2 usage.
#
# No jamf-cli and no network: every workspace holds cached snapshots only, staged from synthetic
# fixtures (app/Tests/JourneyTable/README.md). The debug build reads JRC_TEST_WORKSPACES_ROOT,
# which also moves its tick lock and schedules file under that root, so a row never touches the
# Mac's own state. Neither `generate` nor `html` has a clock option; rows name their snapshots
# relative to the day they run on and never assert on a date.
set -u
set -o pipefail

script_dir="${0:A:h}"
app_dir="${script_dir:h}"
repo="${app_dir:h}"

build=1
keep=0
list_only=0
wanted=()
for arg in "$@"; do
  case "${arg}" in
  --no-build) build=0 ;;
  --keep) keep=1 ;;
  --list) list_only=1 ;;
  -h | --help)
    sed -n '2,19p' "$0"
    exit 0
    ;;
  -*)
    print -u2 "journey-table: unknown option ${arg}"
    exit 2
    ;;
  *) wanted+=("${arg}") ;;
  esac
done

typeset -gA JT_BASE JT_REMEMBERED JT_TITLE JT_KNOWN_RED
typeset -ga JT_ROWS
JT_PROFILE=j
JT_RUN_SECONDS=120
JT_FIXTURES="${app_dir}/Tests/JamfReportsTests/Fixtures/jamf-cli-data"
JT_OWN_FIXTURES="${app_dir}/Tests/JourneyTable/fixtures"
JT_BIN="${app_dir}/.build/debug/JamfReports"
JT_ROOT="${app_dir}/.build/journey-table"

source "${script_dir}/lib/journey-lib.zsh"
source "${script_dir}/journey-table/rows.zsh"

if ((list_only)); then
  for id in "${JT_ROWS[@]}"; do print -r -- "${id}  ${JT_TITLE[${id}]}"; done
  exit 0
fi

for id in "${wanted[@]}"; do
  (($JT_ROWS[(Ie)${id}])) || {
    print -u2 "journey-table: no row ${id}"
    exit 2
  }
done

if ((build)); then
  if [[ -f "${app_dir}/scripts/swift-test-slot.zsh" ]]; then
    (cd "${app_dir}" && zsh scripts/swift-test-slot.zsh -- swift build --product JamfReports) ||
      { print "build: FAILED"; exit 1 }
  else
    (cd "${app_dir}" && swift build --product JamfReports) || { print "build: FAILED"; exit 1 }
  fi
fi
[[ -x "${JT_BIN}" ]] || { print "journey-table: no binary at ${JT_BIN}; build it first" >&2; exit 1 }

# One folder per run under app/.build (git-ignored, removed by `swift package clean`); the CLI
# refuses a workspaces root under the temp folder. A passing run moves its folder to the Trash.
JT_ROOT="${JT_ROOT}/run-$$"
mkdir -p "${JT_ROOT}"

passed=0
failed=0
skipped=0
xfailed=0
failed_ids=()
for id in "${JT_ROWS[@]}"; do
  if ((${#wanted})) && ! (($wanted[(Ie)${id}])); then continue; fi
  ROW_FAILS=()
  ROW_SKIP=""
  "row_${id}"
  # A known-red row states a contract the product does not meet yet (rows.zsh names the finding).
  # It must still fail; one that passes is a row to take off the list.
  if [[ -n "${ROW_SKIP}" ]]; then
    skipped=$((skipped + 1))
    print "skip ${id}  ${ROW_SKIP}"
  elif [[ -n "${JT_KNOWN_RED[${id}]:-}" ]]; then
    if ((${#ROW_FAILS})); then
      xfailed=$((xfailed + 1))
      print "xfail ${id}  ${JT_TITLE[${id}]}"
      print "       known red: ${JT_KNOWN_RED[${id}]}"
    else
      failed=$((failed + 1))
      failed_ids+=("${id}")
      print "FAIL ${id}  passes now; take it off JT_KNOWN_RED in rows.zsh"
    fi
  elif ((${#ROW_FAILS})); then
    failed=$((failed + 1))
    failed_ids+=("${id}")
    print "FAIL ${id}  ${JT_TITLE[${id}]}"
    for line in "${ROW_FAILS[@]}"; do print "       ${line}"; done
    print "       logs: ${JT_ROOT}/${id}/out-*.log"
  else
    passed=$((passed + 1))
    print "pass ${id}  ${JT_TITLE[${id}]}"
  fi
done

print "journey table: $((passed + failed + skipped + xfailed)) rows, ${passed} passed, ${failed} failed, ${xfailed} known red, ${skipped} skipped"
if ((failed == 0 && keep == 0)); then
  trash "${JT_ROOT}" 2>/dev/null || print "left ${JT_ROOT} (no trash command)"
else
  print "workspaces kept under ${JT_ROOT}"
fi
((failed == 0))
