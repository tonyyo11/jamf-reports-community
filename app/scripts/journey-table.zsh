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
# fixtures (app/Tests/JourneyTable/README.md). jt_run starts the binary in a clean environment
# with the row's own home (HOME and CFFIXED_USER_HOME), temp folder and JRC_TEST_WORKSPACES_ROOT.
# That variable makes a debug build keep its tick lock and schedules file under the row's root,
# skip the old-agent import and the background item, and find no installed jamf-cli, so a row
# reads and changes nothing of the Mac's own. A release build ignores it, so a binary that does not
# name it is refused without being run, and a probe runs before the rows and stops the table when
# JT_BIN does not honour it: JT_BIN is the debug product (and, for test-journey-table.zsh, a stub). Neither `generate` nor `html` has a clock
# option; rows name their snapshots relative to the day they run on and never assert on a date.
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
    sed -n '2,20p' "$0"
    exit 0
    ;;
  -*)
    print -u2 "journey-table: unknown option ${arg}"
    exit 2
    ;;
  *) wanted+=("${arg}") ;;
  esac
done

typeset -gA JT_BASE JT_REMEMBERED JT_TITLE JT_KNOWN_RED JT_RED_FAILS
typeset -ga JT_ROWS
JT_PROFILE=j
JT_RUN_SECONDS=120
JT_FIXTURES="${app_dir}/Tests/JamfReportsTests/Fixtures/jamf-cli-data"
JT_OWN_FIXTURES="${app_dir}/Tests/JourneyTable/fixtures"
# A variable left in the shell makes the table run something else; say so.
for var in JT_BIN JT_ROOT JT_ROWS_FILE; do
  [[ -z "${(P)var:-}" ]] || print -u2 -- "journey-table: ${var} is set in the environment: ${(P)var}"
done
JT_BIN="${JT_BIN:-${app_dir}/.build/debug/JamfReports}"
JT_ROOT="${JT_ROOT:-${app_dir}/.build/journey-table}"
JT_ROWS_FILE="${JT_ROWS_FILE:-${script_dir}/journey-table/rows.zsh}"

# Zsh goes on after a command that does not exist, while a file loads as much as inside a row, so
# its name goes to a file: the handler runs in a forked child and cannot set a variable here.
JT_NOT_FOUND="$(mktemp "${TMPDIR:-/tmp}/jt-not-found.XXXXXX")" &&
  JT_STDERR="$(mktemp "${TMPDIR:-/tmp}/jt-stderr.XXXXXX")" ||
  { print -u2 "journey-table: no temp file"; exit 1 }
# A load or a row that stops the shell leaves its last words in the second file.
trap 'cat -- "${JT_STDERR}"; rm -f -- "${JT_NOT_FOUND}" "${JT_STDERR}"' EXIT
command_not_found_handler() {
  print -u2 -- "journey-table: command not found: ${1}"
  print -r -- "${1}" >>"${JT_NOT_FOUND}"
  return 127
}

# zsh calls no handler for a command named by a path: it reports it on stderr and goes on, as it
# does for a redirect that cannot be opened (a helper's write). So a load's and a row's stderr is
# kept, shown once it ends, and read for that report.
jt_read_stderr() {
  cat -- "${JT_STDERR}" >&2
  # The line number is left out for a function written on one line. In the C locale, or one byte
  # that is not UTF-8 stops sed at that line. A missing interpreter is named before its reason.
  local reasons="no such file or directory|permission denied|exec format error|read-only file system"
  reasons+="|is a directory|not a directory|operation not permitted"
  reasons+="|too many levels of symbolic links|file name too long"
  LC_ALL=C sed -n -E \
    -e 's/^.*: bad interpreter: (.*): no such file or directory$/\1/p' \
    -e "s/^.*: (${reasons}): //p" \
    "${JT_STDERR}" >>"${JT_NOT_FOUND}" ||
    print -r -- "(what it wrote on stderr could not be read)" >>"${JT_NOT_FOUND}"
  : >|"${JT_STDERR}"
}
# The names noted since the last call, for a failure line.
jt_missing() { print -r -- "${(j:, :)${(uf)"$(<"${JT_NOT_FOUND}")"}}" }

# A sourced file with a parse error returns non-zero and zsh goes on, so each load is checked.
source "${script_dir}/lib/journey-lib.zsh" 2>|"${JT_STDERR}" ||
  { print -u2 "journey-table: could not load journey-lib.zsh"; exit 1 }
jt_read_stderr
source "${JT_ROWS_FILE}" 2>|"${JT_STDERR}" ||
  { print -u2 "journey-table: could not load ${JT_ROWS_FILE:t}"; exit 1 }
jt_read_stderr

# A row without its function, a misspelt helper and a known-red row without its stated failures
# would all end as passes.
load_problems=0
[[ -s "${JT_NOT_FOUND}" ]] && {
  print -u2 -- "journey-table: could not run or open, while the files loaded: $(jt_missing)"
  load_problems=1
}
((${#JT_ROWS})) ||
  { print -u2 "journey-table: ${JT_ROWS_FILE:t} registers no rows"; load_problems=1 }
for id in "${JT_ROWS[@]}"; do
  (($+functions[row_${id}])) || { print -u2 "journey-table: row ${id} has no function row_${id}"; load_problems=1 }
done
for id in "${(@u)JT_ROWS}"; do
  ((${#${(@M)JT_ROWS:#${id}}} == 1)) ||
    { print -u2 "journey-table: row ${id} is registered twice"; load_problems=1 }
done
for fn in "${(@)${(@M)${(@ok)functions}:#row_*}}"; do
  (($JT_ROWS[(Ie)${fn#row_}])) ||
    { print -u2 "journey-table: ${fn} is defined and no jt_row registers it"; load_problems=1 }
done
for id in "${(@k)JT_RED_FAILS}"; do
  [[ -n "${JT_KNOWN_RED[${id}]:-}" ]] ||
    { print -u2 "journey-table: JT_RED_FAILS states failures for ${id}, which is not known red"; load_problems=1 }
done
for id in "${(@k)JT_KNOWN_RED}"; do
  (($JT_ROWS[(Ie)${id}])) || { print -u2 "journey-table: known-red ${id} is not a row"; load_problems=1 }
  [[ -n "${JT_RED_FAILS[${id}]:-}" ]] ||
    { print -u2 "journey-table: known-red ${id} states no failures in JT_RED_FAILS"; load_problems=1 }
done
for name in ${(u)${(f)"$(perl -ne 'next if /^\s*#/; print "$&\n" while /\b(?:expect|jt)_[a-z0-9_]+/g' "${JT_ROWS_FILE}")"}}; do
  (($+functions[${name}])) || { print -u2 "journey-table: ${JT_ROWS_FILE:t} calls ${name}, which does not exist"; load_problems=1 }
done
((load_problems == 0)) || exit 1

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
mkdir -p "${JT_ROOT}"
JT_ROOT="$(mktemp -d "${JT_ROOT}/run.XXXXXX")" || { print -u2 "journey-table: no run folder"; exit 1 }

jt_binary_names_test_root || {
  print -u2 "journey-table: ${JT_BIN} does not name JRC_TEST_WORKSPACES_ROOT, so it is not a debug" \
    "build (a release build ignores the variable, and even a probe call would act on this Mac's" \
    "own agents). It was not run. Build the debug product and run again."
  exit 1
}

jt_probe_isolation || {
  print -u2 "journey-table: ${JT_BIN} does not honour JRC_TEST_WORKSPACES_ROOT (a release build" \
    "ignores it, so every row would run against this Mac's own paths). Build the debug product" \
    "and run again. Probe log: ${ROW_LOG}"
  exit 1
}

passed=0
failed=0
skipped=0
xfailed=0
failed_ids=()
for id in "${JT_ROWS[@]}"; do
  if ((${#wanted})) && ! (($wanted[(Ie)${id}])); then continue; fi
  ROW_FAILS=()
  ROW_SKIP=""
  # A row is judged on its own run only, not on the exit code and log of the one before.
  RC=""
  ROW_LOG=""
  ROW_ROOT=""
  WS=""
  DATA=""
  "row_${id}" 2>|"${JT_STDERR}"
  jt_read_stderr
  # A helper with no expect_ or jt_ prefix, which the scan above cannot know, or a path.
  if [[ -s "${JT_NOT_FOUND}" ]]; then
    jt_fail "the row could not run or open: $(jt_missing)"
    : >|"${JT_NOT_FOUND}"
  fi
  [[ -n "${ROW_LOG}${ROW_SKIP}" ]] || jt_fail "the row ran no command"
  # A known-red row states a contract the product does not meet yet (rows.zsh names the finding).
  # It must fail on exactly the assertions JT_RED_FAILS lists: another failure, such as a crash or
  # a missing report, is a FAIL. One that passes is a row to take off the list.
  # A skip does not drop a failure the row already has.
  if [[ -n "${ROW_SKIP}" ]] && ((${#ROW_FAILS} == 0)); then
    skipped=$((skipped + 1))
    print "skip ${id}  ${ROW_SKIP}"
  elif [[ -n "${JT_KNOWN_RED[${id}]:-}" ]]; then
    if ((${#ROW_FAILS} == 0)); then
      failed=$((failed + 1))
      failed_ids+=("${id}")
      print "FAIL ${id}  passes now; take it off JT_KNOWN_RED in rows.zsh"
    elif [[ "${(F)${(@o)ROW_FAILS}}" == "${(F)${(@of)JT_RED_FAILS[${id}]}}" ]]; then
      xfailed=$((xfailed + 1))
      print "xfail ${id}  ${JT_TITLE[${id}]}"
      print "       known red: ${JT_KNOWN_RED[${id}]}"
    else
      failed=$((failed + 1))
      failed_ids+=("${id}")
      print "FAIL ${id}  known red, but not for the stated reason: ${JT_TITLE[${id}]}"
      print "       stated:"
      for line in "${(@f)JT_RED_FAILS[${id}]}"; do print -r -- "         ${line}"; done
      print "       got:"
      for line in "${ROW_FAILS[@]}"; do print -r -- "         ${line}"; done
      print "       logs: ${JT_ROOT}/${id}/out-*.log"
    fi
  elif ((${#ROW_FAILS})); then
    failed=$((failed + 1))
    failed_ids+=("${id}")
    print "FAIL ${id}  ${JT_TITLE[${id}]}"
    for line in "${ROW_FAILS[@]}"; do print -r -- "       ${line}"; done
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
