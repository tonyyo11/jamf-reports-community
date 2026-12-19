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

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export JRC_SWIFT_SLOT_DIR="${tmp}/slots"
unset JRC_SWIFT_SLOTS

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

# --- Missing command: rc 127, names the command, no lock taken ---------------------
msg="$(cd "${tmp}/c" && JRC_SWIFT_SLOT_DIR="${tmp}/empty" zsh "${SCRIPT}" -- no-such-cmd-xyz 2>&1)"
rc=$?
expect "missing command rc" 127 "${rc}"
expect "missing command message" "swift-test-slot: command not found: no-such-cmd-xyz" "${msg}"
expect "missing command takes no lock" 0 "$(ls "${tmp}/empty" 2>/dev/null | grep -c lock)"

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
(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 -- sleep 3) &
holder=$!
sleep 1
out="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
slot_line="$(print -r -- "${out}" | grep '^slot-1.lock:')"
checkout_line="$(print -r -- "${out}" | grep '^checkout a')"
expect "status slot line has one pid" 1 "$(print -r -- "${slot_line}" | grep -cE '^slot-1\.lock: held by pid [0-9]+$')"
expect "status checkout line names this checkout" 1 "$(print -r -- "${checkout_line}" | grep -cE '^checkout a \(this checkout\): held by pid [0-9]+$')"
wait "${holder}"
out="$(cd "${tmp}/a" && zsh "${SCRIPT}" --slots 1 --status 2>&1)"
expect "status after the run shows every lock free" 3 "$(print -r -- "${out}" | grep -c ': free$')"

printf '%d passed, %d failed\n' "${passed}" "${failed}"
((failed == 0))
