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

# A binary that never reads the test root, as a release build; it leaves a mark when it runs,
# because a release build must not be run at all.
printf '#!/bin/zsh\ntouch "%s"\nprint "no hand-built schedules"\n' "${work}/release-ran" >"${work}/stub-release"
chmod +x "${work}/stub-release"

# A binary that names the variable but never reads it (a debug build older than the isolation).
printf '#!/bin/zsh\n# JRC_TEST_WORKSPACES_ROOT\nprint "no hand-built schedules"\n' >"${work}/stub-deaf"
chmod +x "${work}/stub-deaf"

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

# 14. A binary that does not name JRC_TEST_WORKSPACES_ROOT (a release build compiles it out) stops
# the table before any row runs, and is never run, not even by the probe.
BIN="${work}/stub-release" table "$(rows rel 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"does not name JRC_TEST_WORKSPACES_ROOT"* && "${out}" != *"pass P"* ]]
check "a binary without the isolation variable stops the table" $?
[[ ! -e "${work}/release-ran" ]]
check "a binary without the isolation variable is not run" $?

# 14b. A binary that names the variable but ignores it is caught by the probe run.
BIN="${work}/stub-deaf" table "$(rows deaf 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"does not honour JRC_TEST_WORKSPACES_ROOT"* && "${out}" != *"pass P"* ]]
check "a binary that ignores the isolation variable stops the table" $?

# 15. A row id registered twice would run one row's function twice and never the other's.
table "$(rows dup 'jt_row P "one"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }
jt_row P "two"')"
[[ ${rc} == 1 && "${out}" == *"row P is registered twice"* ]]
check "a row id registered twice stops the run" $?

# 16. A row function nothing registers never runs, so its assertions are never made.
table "$(rows unreg 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }
row_Q() { jt_new Q; jt_run exit3; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"row_Q is defined and no jt_row registers it"* ]]
check "a row function that is not registered stops the run" $?

# 17. A command that does not exist and has no expect_ or jt_ prefix is not caught at load; it must
# fail the row instead of printing to stderr and passing.
table "$(rows notfound 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; exect_exit 0 }
jt_row Q "clean"
row_Q() { jt_new Q; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"* && "${out}" == *"exect_exit"* && "${out}" == *"pass Q"* ]]
check "a row that calls a command that does not exist fails, and only that row" $?

# 17b. The same outside any row: a command missing while the rows file loads stops the run.
table "$(rows toplevel 'no-such-setup
jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"while the files loaded: no-such-setup"* && "${out}" != *"pass P"* &&
  "${out}" != *"FAIL P"* ]]
check "a missing command at the top of the rows file stops the run before any row" $?

# 17b2. A command named by a path has no handler; zsh reports it and goes on.
table "$(rows toppath '/no/such/setup
jt_row P "x"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"while the files loaded: /no/such/setup"* && "${out}" != *"pass P"* ]]
check "a missing command path at the top of the rows file stops the run" $?
table "$(rows rowpath 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; /no/such/helper; expect_exit 0 }
jt_row G "guarded"
row_G() { jt_new G; jt_run exit0; /no/such/guarded || true; expect_exit 0 }
jt_row X "not executable"
row_X() { jt_new X; jt_run exit0; /etc/hosts; expect_exit 0 }
jt_row M "on a line of its own"
row_M() {
  jt_new M
  jt_run exit0
  /no/such/indented
}
jt_row W "a write that fails"
row_W() { jt_new W; jt_run exit0; print x >/no/such/dir/file; expect_exit 0 }
jt_row Q "clean"
row_Q() { jt_new Q; jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"*"/no/such/helper"* && "${out}" == *"FAIL G"*"/no/such/guarded"* &&
  "${out}" == *"FAIL X"*"/etc/hosts"* && "${out}" == *"FAIL M"*"/no/such/indented"* &&
  "${out}" == *"FAIL W"*"/no/such/dir/file"* && "${out}" == *"pass Q"* ]]
check "a row that calls a missing command by its path fails, and only that row" $?

# 17e. A row that runs nothing is not judged on the row before it.
table "$(rows ran 'jt_row P "runs"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }
jt_row Q "runs nothing"
row_Q() { jt_new Q; expect_exit 0 }
jt_row R "makes no workspace"
row_R() { expect_log "no hand-built" }')"
[[ ${rc} == 1 && "${out}" == *"pass P"* && "${out}" == *"FAIL Q"*"the row ran no command"* &&
  "${out}" == *"FAIL R"*"the row ran no command"* ]]
check "a row that runs no command fails" $?

# 17f. A row that stops the shell still shows why.
table "$(rows abort 'jt_row P "x"
row_P() { jt_new P; print -r -- "${unset_thing}" }')"
[[ ${rc} != 0 && "${out}" == *"unset_thing: parameter not set"* ]]
check "a row that stops the shell shows why" $?

# 17g. A byte that is not text on stderr does not hide what follows it.
LC_ALL=en_US.UTF-8 table "$(rows bytes 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; print -u2 -- "caf$(printf "\351")"; /no/such/after; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"*"/no/such/after"* ]]
check "a stray byte on stderr does not hide a missing command" $?

# 17h. The other ways zsh reports a command or a write that did not happen.
table "$(rows reports 'jt_row I "no interpreter"
row_I() {
  jt_new I
  jt_run exit0
  print -r -- "#!/no/such/interpreter" >"${ROW_ROOT}/bad"
  chmod +x "${ROW_ROOT}/bad"
  "${ROW_ROOT}/bad"
}
jt_row L "a link loop"
row_L() { jt_new L; jt_run exit0; ln -s loop "${ROW_ROOT}/loop"; print x >"${ROW_ROOT}/loop/x" }
jt_row N "a name too long"
row_N() { jt_new N; jt_run exit0; print x >"${ROW_ROOT}/${(l:300::a:):-}" }
jt_row D "a folder"
row_D() { jt_new D; jt_run exit0; print x >"${ROW_ROOT}" }
jt_row T "a file for a folder"
row_T() { jt_new T; jt_run exit0; print x >/etc/hosts/x }')"
[[ ${rc} == 1 && "${out}" == *"FAIL I"*"/no/such/interpreter"* && "${out}" == *"FAIL L"*"/loop/x"* &&
  "${out}" == *"FAIL N"*"/aaaa"* && "${out}" == *"FAIL D"* && "${out}" == *"FAIL T"*"/etc/hosts/x"* ]]
check "a row whose interpreter or redirect fails is a failure" $?

# 17i. What a row writes on stderr is still shown.
table "$(rows echoed 'jt_row P "x"
row_P() { jt_new P; jt_run exit0; print -u2 from-the-row; expect_exit 0 }')"
[[ ${rc} == 0 && "${out}" == *"from-the-row"* && "${out}" == *"pass P"* ]]
check "what a row writes on stderr is shown" $?

# 17j. A row with no workspace of its own does not run in the last row's.
table "$(rows nonew 'jt_row P "runs"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }
jt_row Q "makes no workspace"
row_Q() { jt_run exit0; expect_exit 0 }')"
[[ ${rc} == 1 && "${out}" == *"pass P"* && "${out}" == *"FAIL Q"*"before jt_new"* ]]
check "a command before jt_new is refused" $?

# 17c. A skip does not drop a failure the row already has; a skip with none is still a skip.
table "$(rows skipfail 'jt_row P "x"
row_P() { jt_new P; misspelt-probe || { jt_skip "cannot stage"; return } }')"
[[ ${rc} == 1 && "${out}" == *"FAIL P"* && "${out}" == *"misspelt-probe"* ]]
check "a row that skips after a failure is a failure" $?
table "$(rows skiponly 'jt_row P "x"
row_P() { jt_new P; jt_skip "cannot stage" }')"
[[ ${rc} == 0 && "${out}" == *"skip P  cannot stage"* ]]
check "a row that only skips is a skip" $?

# 17d. A rows file that registers nothing has nothing to pass.
table "$(rows none '# no rows')"
[[ ${rc} == 1 && "${out}" == *"registers no rows"* ]]
check "a rows file with no rows stops the run" $?

# 18. A JT_BIN, JT_ROOT or JT_ROWS_FILE left in the shell makes the table run something else, so
# each is named when it is set.
table "$(rows ok3 'jt_row P "passes"
row_P() { jt_new P; jt_run exit0; expect_exit 0 }')"
[[ "${out}" == *"JT_BIN is set in the environment: ${work}/stub"* &&
  "${out}" == *"JT_ROOT is set in the environment: ${work}/root"* &&
  "${out}" == *"JT_ROWS_FILE is set in the environment: ${work}/ok3.zsh"* ]]
check "an override of the binary, the root or the rows file is named" $?

# 19. The stated failures of a known-red row match whatever order the row fails them in.
table "$(rows redorder 'JT_KNOWN_RED=(P "the finding")
JT_RED_FAILS=(P "no workbook written
log has no line matching: never printed
exit 3, expected 0")
jt_row P "red"
row_P() { jt_new P; jt_run exit3; expect_workbook; expect_exit 0; expect_log "never printed" }')"
[[ ${rc} == 0 && "${out}" == *"xfail P"* ]]
check "a known-red row's stated failures match in any order" $?

# With --known-bad this check must fail: a run that passes with it has stopped checking.
[[ "${1:-}" == --known-bad ]] && check "known bad case (--known-bad)" 1

trash "${work}" 2>/dev/null
((failures == 0)) && print "journey table self-test: all cases held" || print "journey table self-test: ${failures} failed"
((failures == 0))
