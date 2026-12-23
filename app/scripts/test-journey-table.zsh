#!/bin/zsh
# Self-test of the journey table's own checks: a table that can pass without proving anything is
# worse than no table. It runs journey-table.zsh on small rows files and a stub binary and asserts
# what the runner reports, so a missing row function, a misspelt helper, a parse error in a sourced
# file, a known-red row that fails for another reason and a leak of the caller's environment each
# fail loudly. No build and no real binary.
#
# Usage: test-journey-table.zsh        Exit: 0 every case held, 1 a case failed.
# JT_UNDER_TEST names another copy of the scripts folder (the mutation check runs one).
set -u

script_dir="${0:A:h}"
runner="${JT_UNDER_TEST:-${script_dir}}/journey-table.zsh"
lib="${JT_UNDER_TEST:-${script_dir}}/lib/journey-lib.zsh"
work="$(mktemp -d "${TMPDIR:-/tmp}/jt-selftest.XXXXXX")" || exit 1
failures=0

check() { # name, condition result (0 held)
  if (($2 == 0)); then print "ok   $1"; else print "FAIL $1"; failures=$((failures + 1)); fi
}

# The stub binary: `exit N` ends with N; `dumpenv` prints the variables it was given.
cat >"${work}/stub" <<'EOF'
#!/bin/zsh
case "$1" in
exit*) exit "${1#exit}" ;;
schedules) # reads its store from the test root, as a debug build does
  if [[ -f "${JRC_TEST_WORKSPACES_ROOT}/.app-support/schedules.json" ]]; then
    print "Error: schedules.json cannot be read"
    exit 1
  fi
  print "no hand-built schedules" ;;
dumpenv) for name in HOME CFFIXED_USER_HOME TMPDIR JRC_TEST_WORKSPACES_ROOT XDG_CONFIG_HOME JRC_WORKSPACES_ROOT; do
  print -r -- "${name}=${(P)name:-<unset>}"
done ;;
esac
EOF
chmod +x "${work}/stub"

# A binary that never reads the test root, as a release build.
printf '#!/bin/zsh\nprint "no hand-built schedules"\n' >"${work}/stub-release"
chmod +x "${work}/stub-release"

# Run the runner on a rows file; sets out (stdout and stderr) and rc.
table() {
  local rows="$1"
  shift
  out="$(JT_BIN="${BIN:-${work}/stub}" JT_ROOT="${ROOT:-${work}/root}" JT_ROWS_FILE="${rows}" \
    zsh "${runner}" --no-build --keep "$@" 2>&1)"
  rc=$?
}

rows() { print -r -- "$2" >"${work}/$1.zsh"; print -r -- "${work}/$1.zsh" }

# 1. A clean row passes.
table "$(rows ok 'jt_row P "passes"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 0 && "${out}" == *"1 passed, 0 failed"* ]]
check "a row that holds passes" $?

# 2. A row that does not hold fails the table.
table "$(rows bad 'jt_row P "fails"
row_P() { jt_new P; jt_run exit3; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"* ]]
check "a row that does not hold fails the table" $?

# 3. A parse error in a sourced file stops the run.
table "$(rows parse 'jt_row P "x"
row_P() {')"
[[ ${rc} == 1 && "${out}" == *"could not load"* ]]
check "a parse error in the rows file stops the run" $?

# 4. A row without its function is not a pass.
table "$(rows nofn 'jt_row P "no function"')"
[[ ${rc} == 1 && "${out}" == *"has no function row_P"* ]]
check "a row with no function stops the run" $?

# 5. A misspelt helper is not a pass.
table "$(rows typo 'jt_row P "typo"
row_P() { jt_new P; jt_run exit0; expect_exitt 0 }')"
[[ ${rc} == 1 && "${out}" == *"expect_exitt, which does not exist"* ]]
check "a misspelt expect_ helper stops the run" $?

# 6. A known-red row that fails on exactly the stated assertion is known red.
table "$(rows red 'JT_KNOWN_RED=(P "the finding")
JT_RED_FAILS=(P "exit 3, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit3; expect_exit 0 }')"
[[ ${rc} == 0 && "${out}" == *"xfail P"* && "${out}" == *"1 known red"* ]]
check "a known-red row failing on the stated assertion is known red" $?

# 7. A known-red row that fails for another reason (a crash) is a failure.
table "$(rows redcrash 'JT_KNOWN_RED=(P "the finding")
JT_RED_FAILS=(P "exit 1, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit139; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"*"not for the stated reason"* ]]
check "a known-red row failing on something else is a failure" $?

# 8. A known-red row that extra assertions also fail is a failure.
table "$(rows redextra 'JT_KNOWN_RED=(P "the finding")
JT_RED_FAILS=(P "exit 3, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit3; expect_exit 0; expect_log "never printed" }')"
[[ ${rc} == 1 && "${out}" == *"not for the stated reason"* ]]
check "a known-red row with an extra failure is a failure" $?

# 9. A known-red row that now passes is a failure.
table "$(rows redpass 'JT_KNOWN_RED=(P "the finding")
JT_RED_FAILS=(P "exit 3, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"passes now"* ]]
check "a known-red row that passes is reported" $?

# 10. A known-red row must state its failures.
table "$(rows redbare 'JT_KNOWN_RED=(P "the finding")
jt_row P "red"
row_P() { jt_new P; jt_run exit3; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"states no failures"* ]]
check "a known-red row with no stated failures stops the run" $?

# 10b. Stated failures for a row that is not known red are a stale entry.
table "$(rows redstale 'JT_RED_FAILS=(P "exit 3, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit3; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"which is not known red"* ]]
check "stated failures for a row that is not known red stop the run" $?

# 11. The binary gets the row's home and nothing of the caller's environment.
XDG_CONFIG_HOME=/leak JRC_WORKSPACES_ROOT=/leak table "$(rows env 'jt_row P "env"
row_P() {
  jt_new P
  jt_run dumpenv
  expect_log "^HOME=${ROW_ROOT}/home$"
  expect_log "^CFFIXED_USER_HOME=${ROW_ROOT}/home$"
  expect_log "^JRC_TEST_WORKSPACES_ROOT=${ROW_ROOT}$"
  expect_log "^TMPDIR=${ROW_ROOT}/tmp/$"
  expect_log "^XDG_CONFIG_HOME=<unset>$"
  expect_log "^JRC_WORKSPACES_ROOT=<unset>$"
}')"
[[ ${rc} == 0 && "${out}" == *"1 passed"* ]]
check "the binary sees the row's home and none of the caller's environment" $?

# 12. A row's run folder is new, so a report an earlier run left cannot satisfy a row: two runs on
# a parent of their own leave two folders, one each.
ROOT="${work}/root12" table "$(rows ok2 'jt_row P "passes"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
first=("${work}"/root12/run.*(N/))
ROOT="${work}/root12" table "$(rows ok2 'jt_row P "passes"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
second=("${work}"/root12/run.*(N/))
((${#first} == 1 && ${#second} == 2 && ${#${(@u)second}} == 2))
check "each table run makes a new folder of its own" $?

# 13. With no status file the attention reader prints nothing and returns at once instead of
# reading its input (the pipe stays open for 4 s, so a reader of it takes that long); with one it
# prints the file. A missing function is a failure here, not a quick return.
mkdir -p "${work}/ws/automation"
result="$( (sleep 4) | zsh -c 'source "$1"; WS="$2"
  (($+functions[jt_attention_text])) || { print "no jt_attention_text"; exit 9 }
  s=$SECONDS; jt_attention_text; print "rc=$? after $((SECONDS - s))s"' _ "${lib}" "${work}/ws")"
[[ "${result}" == "rc=0 after "[01]"s" ]]
check "the attention reader returns at once and prints nothing when no status file exists" $?
print -r -- '{"items":["an item"]}' >"${work}/ws/automation/a_status.json"
shown="$(zsh -c 'source "$1"; WS="$2"; jt_attention_text' _ "${lib}" "${work}/ws" </dev/null)"
[[ "${shown}" == *'"an item"'* ]]
check "the attention reader prints the status file when there is one" $?

# 14. A binary that ignores JRC_TEST_WORKSPACES_ROOT (a release build) stops the table before any
# row runs, naming the variable.
BIN="${work}/stub-release" table "$(rows rel 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"does not honour JRC_TEST_WORKSPACES_ROOT"* && "${out}" != *"pass P"* ]]
check "a binary that ignores the isolation variable stops the table" $?

trash "${work}" 2>/dev/null
((failures == 0)) && print "journey table self-test: all cases held" || print "journey table self-test: ${failures} failed"
((failures == 0))
