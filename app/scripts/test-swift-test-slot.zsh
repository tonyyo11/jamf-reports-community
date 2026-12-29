#!/bin/zsh
# Behavioural tests for scripts/swift-test-slot.zsh: exit-code passthrough, argument checks, the
# missing-command check, slot and checkout serialization, and the --status output. Uses a scratch
# slot folder and scratch git repos, so it never touches real locks. Needs zsh, git, lockf and
# lsof (macOS); it skips with a notice where lockf is missing.
#
# Usage: zsh app/scripts/test-swift-test-slot.zsh   (works from any directory)
# Prints each failing check and a summary; exits 1 if any check fails.

# No -e: a failing check is counted and reported instead of ending the run.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/swift-test-slot.zsh"

if ! command -v lockf >/dev/null || ! command -v lsof >/dev/null; then
  print -- "SKIP: lockf or lsof not found; swift-test-slot.zsh runs on macOS only"
  exit 0
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "${tmp}"' EXIT
export JRC_SWIFT_SLOT_DIR="${tmp}/slots"
unset JRC_SWIFT_SLOTS JRC_SWIFT_SLOT_HELD SWIFTPM_BUILD_DIR

# Two scratch checkouts: each is a git repo with an app/ folder.
for r in a b c; do
  mkdir -p "${tmp}/${r}/app"
  git -C "${tmp}/${r}" init -q
done

passed=0
failed=0

# expect <label> <expected> <actual>
expect() {
  if [[ "$3" == "$2" ]]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'FAIL  %s\n      expected: [%s]\n      actual:   [%s]\n' "$1" "$2" "$3"
  fi
}

# slot <repo> <args...>: run the script from inside a scratch checkout; prints its exit code.
slot() {
  local repo="$1"
  shift
  (cd "${tmp}/${repo}" && zsh "${SCRIPT}" "$@" >/dev/null 2>&1)
  print -r -- "$?"
}

# --- Exit codes pass through the exec ------------------------------------------
for rc in 0 1 7 75; do
  expect "exit ${rc} passes through" "${rc}" "$(slot a -- /bin/sh -c "exit ${rc}")"
done

# --- Argument checks -------------------------------------------------------------
expect "--slots 0 rejected" 2 "$(slot a --slots 0 -- true)"
expect "--slots abc rejected" 2 "$(slot a --slots abc -- true)"
expect "--slots 0 --status rejected" 2 "$(slot a --slots 0 --status)"
expect "JRC_SWIFT_SLOTS=abc --status rejected" 2 "$(JRC_SWIFT_SLOTS=abc slot a --status)"
expect "no command rejected" 2 "$(slot a --)"
expect "--status with a command is refused" "2 unrun" \
  "$(slot a --status -- touch "${tmp}/status-ran") $([[ -e "${tmp}/status-ran" ]] && print ran || print unrun)"
expect "--status with a bare -- still reports" 0 "$(slot a --status --)"

# --- Missing command: rc 127, names the command, no lock taken ---------------------
msg="$(cd "${tmp}/c" && JRC_SWIFT_SLOT_DIR="${tmp}/empty" zsh "${SCRIPT}" -- no-such-cmd-xyz 2>&1)"
rc=$?
expect "missing command rc" 127 "${rc}"
expect "missing command message" "swift-test-slot: command not found: no-such-cmd-xyz" "${msg}"
expect "missing command takes no lock" 0 "$(ls "${tmp}/empty" 2>/dev/null | grep -c lock)"

# --- --package-path stays inside this checkout ------------------------------------
# The lock is this checkout's, so a build of another tree under it would meet that tree's own run.
# pkg_run <args...>: from checkout a, a command that only echoes them; prints output, then rc.
pkg_run() {
  (cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/pkg-slots" zsh "${SCRIPT}" -- echo "$@" 2>/dev/null)
  print -r -- "$?"
}
expect "a relative package path in this checkout runs" $'--package-path .\n0' \
  "$(pkg_run --package-path .)"
expect "an absolute package path in this checkout runs" $'--package-path='"${tmp}/a/app"$'\n0' \
  "$(pkg_run "--package-path=${tmp}/a/app")"
expect "a package path in another checkout is refused" 2 "$(pkg_run --package-path "${tmp}/b/app")"
expect "a relative path into another checkout is refused" 2 "$(pkg_run --package-path ../../b/app)"
expect "a parent path is read from app/, the command's folder" $'--package-path ..\n0' \
  "$(pkg_run --package-path ..)"
expect "the equals form is refused too" 2 "$(pkg_run "--package-path=${tmp}/b/app")"
msg="$(cd "${tmp}/a" &&
  JRC_SWIFT_SLOT_DIR="${tmp}/pkg-refused" zsh "${SCRIPT}" -- \
    echo --package-path "${tmp}/b/app" 2>&1)"
expect "the refusal says why" 1 "$(print -r -- "${msg}" | grep -c 'is not in this checkout')"
expect "a refused run takes no lock" 0 "$(ls "${tmp}/pkg-refused" 2>/dev/null | grep -c lock)"

# A build folder need not exist yet (swift makes it): the nearest folder that does decides.
expect "a scratch path not made yet in this checkout runs" $'--scratch-path .build/opt\n0' \
  "$(pkg_run --scratch-path .build/opt)"
expect "a build path not made yet in this checkout runs" $'--build-path=.build\n0' \
  "$(pkg_run --build-path=.build)"
expect "a scratch path in another checkout is refused" 2 \
  "$(pkg_run --scratch-path "${tmp}/b/app/.build")"
expect "a scratch path outside any checkout is refused" 2 \
  "$(pkg_run "--scratch-path=${tmp}/nowhere/build")"
expect "the old --build-path name is refused too" 2 "$(pkg_run --build-path ../../b/app/.build)"
msg="$(cd "${tmp}/a" &&
  JRC_SWIFT_SLOT_DIR="${tmp}/pkg-refused" zsh "${SCRIPT}" -- \
    echo "--build-path=${tmp}/b/app/.build" 2>&1)"
expect "the refusal names the flag it refused" 1 \
  "$(print -r -- "${msg}" | grep -c '^swift-test-slot: --build-path .* is not in this checkout')"

# A second bare -- belongs to the command, whose own options are held to the rule too.
expect "a package path after a bare -- is refused too" 2 "$(pkg_run -- --package-path "${tmp}/b/app")"
# A checkout nested inside this one is another tree with its own lock.
mkdir -p "${tmp}/a/nested/app"
git -C "${tmp}/a/nested" init -q
expect "a checkout inside this one is refused" 2 "$(pkg_run --package-path ../nested/app)"

# SwiftPM takes SWIFTPM_BUILD_DIR ahead of --scratch-path, so it is held to the same rule.
expect "SWIFTPM_BUILD_DIR into another checkout is refused" 2 \
  "$(SWIFTPM_BUILD_DIR="${tmp}/b/app/.build" pkg_run)"
expect "SWIFTPM_BUILD_DIR as the command's own setting is refused too" 2 \
  "$(pkg_run "SWIFTPM_BUILD_DIR=${tmp}/b/app/.build")"
expect "SWIFTPM_BUILD_DIR inside this checkout runs" $'\n0' "$(SWIFTPM_BUILD_DIR=.build pkg_run)"

# elapsed <repo> <repo> <slots>: start two 2-second runs together; prints whole seconds taken.
elapsed() {
  local start=$SECONDS
  (cd "${tmp}/$1" && zsh "${SCRIPT}" --slots "$3" -- sleep 2) \
    2>/dev/null &
  local p1=$!
  sleep 0.5
  (cd "${tmp}/$2" && zsh "${SCRIPT}" --slots "$3" -- sleep 2) \
    2>/dev/null &
  local p2=$!
  wait "${p1}" "${p2}"
  print -r -- $((SECONDS - start))
}

# Runs that must serialize take at least two runs' worth (the wait loop polls every 3 s).
verdict() { if (($1 >= 4)); then print -r -- serialized; else print -r -- "overlapped (${1}s)"; fi; }

expect "two checkouts, --slots 1 serialize" serialized "$(verdict "$(elapsed a b 1)")"
expect "same checkout queues with free slots" serialized "$(verdict "$(elapsed a a 2)")"

# --- --status shows one pid per held lock and names the checkout -------------------
(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 -- sleep 30) &
holder=$!
# A loaded machine starts the holder late and lsof can take seconds: the holder lives until it is
# stopped below, and the check waits for its lock instead of a fixed second.
for _ in {1..20}; do
  out="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
  # Settled: one pid on each line (a lock taken a moment ago can still list the helper too).
  print -r -- "${out}" | grep -qE '^slot-1\.lock: held by pid [0-9]+$' &&
    print -r -- "${out}" | grep -qE '^checkout a \(this checkout\): held by pid [0-9]+$' && break
  sleep 0.5
done
slot_line="$(print -r -- "${out}" | grep '^slot-1.lock:')"
checkout_line="$(print -r -- "${out}" | grep '^checkout a')"
expect "status slot line has one pid" 1 "$(print -r -- "${slot_line}" | grep -cE '^slot-1\.lock: held by pid [0-9]+$')"
expect "status checkout line names this checkout" 1 "$(print -r -- "${checkout_line}" | grep -cE '^checkout a \(this checkout\): held by pid [0-9]+$')"
kill "${holder}"
wait "${holder}" 2>/dev/null
out="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
expect "status after the run shows every lock free" 3 "$(print -r -- "${out}" | grep -c ': free$')"

# --- A run nested in a held slot of the same checkout takes no lock ----------------
# The parent shell stays alive (a command follows the nested run, so it forks instead of exec-ing),
# which is what keeps its copy of the locks open: before the guard the inner run waited on locks
# its own parent held and never returned. A timer kills the whole process group (142 is the alarm),
# so a failure is reported instead of leaving an orphan that holds the output pipe open.
bounded() {
  (cd "${tmp}/$1" && shift && /usr/bin/perl -e '
    my $pid = fork;
    if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$pid; exit 142 };
    alarm($ENV{BOUND} || 20); waitpid($pid, 0); my $st = $?;
    exit($st & 127 ? 128 + ($st & 127) : $st >> 8)' "$@" 2>&1)
}
bounded a /bin/sh -c 'kill -KILL $$' >/dev/null
expect "the bounded helper reports a command killed by a signal" 137 "$?"
nested() { bounded a zsh "${SCRIPT}" --slots 1 -- /bin/sh -c "$1" "${SCRIPT}"; }
out="$(nested 'zsh "$0" --slots 1 -- /bin/sh -c "exit 7"; r=$?; echo nested-done; exit $r')"
expect "a nested run in the same checkout returns" 7 "$?"
expect "the parent carries on after it" 1 "$(print -r -- "${out}" | grep -c '^nested-done$')"
expect "a nested run says it takes no lock of its own" 1 \
  "$(print -r -- "${out}" | grep -c 'running inside the slot its parent holds')"
nested 'zsh "$0" --slots 1 -- /bin/sh -c "zsh \"$0\" --slots 1 -- true; exit \$?"; r=$?; exit $r' "${SCRIPT}" >/dev/null
expect "two levels of nesting return" 0 "$?"
# A child that closed the lock's descriptor (as Process does) is let through on the marker's pid.
closed="$(nested 'zsh "$0" --slots 1 -- echo ran-closed 8>&-; r=$?; exit $r')"
closed_rc=$?
expect "a nested run that closed the lock still runs under its parent" "0 1" \
  "${closed_rc} $(print -r -- "${closed}" | grep -c '^ran-closed$')"

# A run let through on its parent's locks still builds only this checkout.
outside="$(nested 'zsh "$0" --slots 1 -- echo --package-path ../../b/app; r=$?; exit $r')"
outside_rc=$?
expect "a nested run is held to the folder rule" "2 1" \
  "${outside_rc} $(print -r -- "${outside}" | grep -c 'is not in this checkout')"

# A run in another checkout is not let through on the parent's marker: with that checkout's lock
# held by someone else it queues behind it (two slots here, so it finishes) and says nothing.
(cd "${tmp}/b" && zsh "${SCRIPT}" --slots 2 -- sleep 3) &
other_holder=$!
sleep 1
other="$(bounded a zsh "${SCRIPT}" --slots 2 -- /bin/sh -c "cd '${tmp}/b' && zsh '${SCRIPT}' --slots 2 -- echo ran-in-b")"
other_rc=$?
expect "a run in another checkout takes its own locks" 0 \
  "$(print -r -- "${other}" | grep -c 'running inside the slot its parent holds')"
expect "a run in another checkout still runs its command" "0 1" \
  "${other_rc} $(print -r -- "${other}" | grep -c '^ran-in-b$')"
wait "${other_holder}"

# A marker with no lock held (a process that outlived its slot) queues and locks as usual. The
# path is the resolved one, as the script compares it with git's.
stale="$(JRC_SWIFT_SLOT_HELD="${tmp:A}/a" bounded a zsh "${SCRIPT}" --slots 1 -- echo ran-stale)"
stale_rc=$?
expect "a marker without a held lock takes the locks again" 0 \
  "$(print -r -- "${stale}" | grep -c 'running inside the slot its parent holds')"
expect "a marker without a held lock still runs its command" "0 1" \
  "${stale_rc} $(print -r -- "${stale}" | grep -c '^ran-stale$')"

# A leftover marker while another run holds checkout a's lock: the run queues behind the holder
# instead of running beside it. No fixed wait: the loop ends when the run has either run its command
# or joined the lock's queue (the status line lists more than the holder's one pid), and a run that
# did neither leaves "?" and fails. Sets queued="<ran early> <ran at all> <ran in parent's slot>".
leftover_run_queues() {
  local word=leftover holder holder_pid="" early="?" run line out="${tmp}/leftover.out"
  (cd "${tmp}/a" && zsh "${SCRIPT}" --slots 2 -- sleep 600) &
  holder=$!
  for _ in {1..60}; do
    holder_pid="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 2 --status 2>&1 |
      sed -n 's/^checkout a (this checkout): held by pid \([0-9][0-9]*\)$/\1/p')"
    [[ -n "${holder_pid}" ]] && break
    sleep 0.5
  done
  (BOUND=600 JRC_SWIFT_SLOT_HELD="${tmp:A}/a" \
    bounded a zsh "${SCRIPT}" --slots 2 -- echo "ran-${word}" >"${out}" 2>&1) &
  run=$!
  if [[ -n "${holder_pid}" ]]; then
    for _ in {1..240}; do
      grep -q "^ran-${word}\$" "${out}" 2>/dev/null && { early=1; break; }
      line="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 2 --status 2>&1 | grep '^checkout a')"
      [[ "${line}" == *"held by pid "*" "* ]] && { early=0; break; }
      sleep 0.5
    done
  fi
  kill "${holder}"
  wait "${holder}" 2>/dev/null
  wait "${run}"
  queued="${early} $(grep -c "^ran-${word}\$" "${out}") $(grep -c 'running inside the slot its parent holds' "${out}")"
}

# No process above this run holds the lock.
leftover_run_queues
expect "a marker under no holder of the lock queues behind the holder" "0 1 0" "${queued}"

# Runs a command under an alarm that kills its whole process group (exit 142), so a nested run that
# queues behind itself fails a case instead of hanging the test.
cat >"${tmp}/alarmed.pl" <<'EOF'
my $pid = fork;
if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127 }
$SIG{ALRM} = sub { kill "KILL", -$pid; exit 142 };
alarm 20; waitpid($pid, 0); my $st = $?;
exit($st & 127 ? 128 + ($st & 127) : $st >> 8);
EOF

# Without `ps` (a sandbox refuses it) a nested run still knows its parent's lock.
mkdir -p "${tmp}/no-ps"
printf '#!/bin/sh\nexit 1\n' >"${tmp}/no-ps/ps"
chmod +x "${tmp}/no-ps/ps"
# A command follows the nested run, or sh would exec it under the pid that holds the lock.
out="$(PATH="${tmp}/no-ps:${PATH}" nested 'zsh "$0" --slots 1 -- echo ran-no-ps; r=$?; exit $r')"
no_ps_rc=$?
expect "a nested run returns when ps cannot be run" "0 1" \
  "${no_ps_rc} $(print -r -- "${out}" | grep -c '^ran-no-ps$')"

# With the descriptor closed the parent's pid is all there is, and it cannot be traced without ps:
# the run stops, since queuing could wait on its own parent.
out="$(PATH="${tmp}/no-ps:${PATH}" \
  nested 'zsh "$0" --slots 1 -- echo ran-unknown 8>&- 9>&-; r=$?; exit $r')"
unknown_rc=$?
expect "a nested run that cannot read the process list stops" "2 0 1" \
  "${unknown_rc} $(print -r -- "${out}" | grep -c '^ran-unknown$') $(
    print -r -- "${out}" | grep -c 'ps failed')"

# A process that outlives the slot's command but kept its lock descriptor still holds the checkout
# lock, so a slot run it starts must not queue behind itself. Its parent pid no longer leads to the
# holder.
cat >"${tmp}/orphan.zsh" <<'EOF'
sleep 1
perl "$2" zsh "$1" --slots 1 -- echo ran-orphan
echo "done $?"
EOF
orphan_out="${tmp}/orphan.out"
(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 -- /bin/sh -c 'zsh "$0" "$1" "$2" >"$3" 2>&1 &' \
  "${tmp}/orphan.zsh" "${SCRIPT}" "${tmp}/alarmed.pl" "${orphan_out}")
for _ in {1..120}; do grep -q '^done ' "${orphan_out}" 2>/dev/null && break; sleep 0.5; done
expect "a leftover that still holds the lock is not queued behind itself" "done 0 1" \
  "$(grep '^done ' "${orphan_out}") $(grep -c '^ran-orphan$' "${orphan_out}")"

# The slot's command has exited, a process it left holds the lock, and that process starts a run
# with both descriptors closed. The run descends from the holder, so queuing would never end.
cat >"${tmp}/survivor.zsh" <<'EOF'
sleep 1
perl "$2" zsh "$1" --slots 1 -- echo ran-survivor 8>&- 9>&-
echo "done $?"
EOF
survivor_out="${tmp}/survivor.out"
(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 -- /bin/sh -c 'zsh "$0" "$1" "$2" >"$3" 2>&1 &' \
  "${tmp}/survivor.zsh" "${SCRIPT}" "${tmp}/alarmed.pl" "${survivor_out}")
for _ in {1..120}; do grep -q '^done ' "${survivor_out}" 2>/dev/null && break; sleep 0.5; done
expect "a run under a surviving lock holder is not queued behind it" "done 0 1" \
  "$(grep '^done ' "${survivor_out}") $(grep -c '^ran-survivor$' "${survivor_out}")"

# `lsof` lists nobody when it fails, and in a sandbox leaves other programs' processes out. A held
# lock must then not read as free: a nested run that closed the descriptor stops instead of queuing
# behind its own parent.
mkdir -p "${tmp}/no-lsof"
printf '#!/bin/sh\nexit 1\n' >"${tmp}/no-lsof/lsof"
chmod +x "${tmp}/no-lsof/lsof"
out="$(PATH="${tmp}/no-lsof:${PATH}" \
  nested 'zsh "$0" --slots 1 -- echo ran-blind 8>&- 9>&-; r=$?; exit $r')"
blind_rc=$?
expect "a nested run that cannot see the holder stops instead of waiting" "2 0 1" \
  "${blind_rc} $(print -r -- "${out}" | grep -c '^ran-blind$') $(
    print -r -- "${out}" | grep -c 'lsof lists no holder')"
free="$(PATH="${tmp}/no-lsof:${PATH}" JRC_SWIFT_SLOT_HELD="${tmp:A}/a" \
  bounded a zsh "${SCRIPT}" --slots 1 -- echo ran-free)"
free_rc=$?
expect "a lock that is free is taken as usual when lsof lists nobody" "0 1" \
  "${free_rc} $(print -r -- "${free}" | grep -c '^ran-free$')"

# --status ignores the marker, with the checkout's lock held (the case where a run would be let
# through on it): the output is the same with and without it.
(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 -- sleep 30) &
status_holder=$!
for _ in {1..20}; do
  plain="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
  # Settled: one pid on the slot line and on the checkout line (a lock mid-exec can list two).
  print -r -- "${plain}" | grep -qE '^slot-1\.lock: held by pid [0-9]+$' &&
    print -r -- "${plain}" | grep -qE '^checkout a \(this checkout\): held by pid [0-9]+$' && break
  sleep 0.5
done
marked="$(cd "${tmp}/a" && JRC_SWIFT_SLOT_HELD="${tmp:A}/a" zsh "${SCRIPT}" --slots 1 --status 2>&1)"
expect "status names the held checkout lock" 1 \
  "$(print -r -- "${plain}" | grep -cE '^checkout a \(this checkout\): held by pid [0-9]+$')"
expect "status ignores the marker" "${plain}" "${marked}"
blind="$(cd "${tmp}/a" && PATH="${tmp}/no-lsof:${PATH}" zsh "${SCRIPT}" --slots 1 --status 2>&1)"
expect "status reports a held lock that lsof does not list" 2 \
  "$(print -r -- "${blind}" | grep -cE ': held, holder unknown')"
kill "${status_holder}"
wait "${status_holder}" 2>/dev/null
after="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
blind_after="$(cd "${tmp}/a" &&
  PATH="${tmp}/no-lsof:${PATH}" zsh "${SCRIPT}" --slots 1 --status 2>&1)"
expect "status reports a free lock as free when lsof lists nobody" "${after}" "${blind_after}"

# --- The slot folder is this user's own -------------------------------------------------
# A link, or a folder another account owns, is refused; one this user owns ends up private.
real="${tmp}/real-slots"
mkdir -p "${real}"
ln -s "${real}" "${tmp}/link-slots"
linked="$(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/link-slots" zsh "${SCRIPT}" --slots 1 -- echo ran-linked 2>&1)"
linked_rc=$?
expect "a slot folder that is a link is refused" "2 0 0" \
  "${linked_rc} $(print -r -- "${linked}" | grep -c '^ran-linked$') $(ls "${real}" | wc -l | tr -d ' ')"
expect "the refusal says why" 1 "$(print -r -- "${linked}" | grep -c 'is a link or is not owned by this user')"
slashed="$(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/link-slots/" zsh "${SCRIPT}" --slots 1 -- echo ran-slashed 2>&1)"
slashed_rc=$?
expect "a slot folder that is a link, named with a trailing slash, is refused" "2 0" \
  "${slashed_rc} $(print -r -- "${slashed}" | grep -c '^ran-slashed$')"
(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/link-slots" zsh "${SCRIPT}" --status >/dev/null 2>&1)
expect "status refuses a slot folder that is a link" 2 "$?"
# Two more spellings that follow the link when the name is read as written.
for spelled in "${tmp}/link-slots//" "${tmp}/link-slots/."; do
  out="$(cd "${tmp}/a" &&
    JRC_SWIFT_SLOT_DIR="${spelled}" zsh "${SCRIPT}" --slots 1 -- echo ran-spelled 2>&1)"
  spelled_rc=$?
  expect "a linked slot folder spelled ${spelled#${tmp}/} is refused" "2 0" \
    "${spelled_rc} $(print -r -- "${out}" | grep -c '^ran-spelled$')"
done
# A relative name is another folder from each starting directory, with locks of its own.
out="$(cd "${tmp}/a" &&
  JRC_SWIFT_SLOT_DIR=rel-slots zsh "${SCRIPT}" --slots 1 -- echo ran-relative 2>&1)"
relative_rc=$?
expect "a relative slot folder is refused" "2 0" \
  "${relative_rc} $(print -r -- "${out}" | grep -c '^ran-relative$')"
# Root owns every folder it is shown, and the script would close /private/var/tmp to everyone.
if ((EUID != 0)); then
  foreign="$(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR=/private/var/tmp zsh "${SCRIPT}" --slots 1 -- echo ran-foreign 2>&1)"
  foreign_rc=$?
  expect "a slot folder another account owns is refused" "2 0" \
    "${foreign_rc} $(print -r -- "${foreign}" | grep -c '^ran-foreign$')"
fi
mkdir -m 755 "${tmp}/open-slots"
(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/open-slots" zsh "${SCRIPT}" --slots 1 -- true)
(cd "${tmp}/a" && JRC_SWIFT_SLOT_DIR="${tmp}/fresh-slots" zsh "${SCRIPT}" --slots 1 -- true)
expect "a slot folder this user owns ends up private" "700 700" \
  "$(stat -f %Lp "${tmp}/open-slots") $(stat -f %Lp "${tmp}/fresh-slots")"

# With --known-bad this check must fail: a run that passes with it has stopped checking.
[[ "${1:-}" == --known-bad ]] && expect "known bad case (--known-bad)" 0 1

printf '%d passed, %d failed\n' "${passed}" "${failed}"
((failed == 0))
