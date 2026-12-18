#!/bin/zsh
# Run a swift build/test command with this checkout's lock and one of N machine-wide slots.
#   swift-test-slot.zsh [--slots N] -- <command...>   (cwd of the command: <worktree>/app)
#   swift-test-slot.zsh --status
# Two runs in one app/.build deadlock, and too many suites at once starve the CPU. The checkout
# lock is taken first and held while waiting for a slot, so a slot is never held while queued.
# The locks sit on file descriptors 8 (checkout) and 9 (slot) of this process, which then execs
# the command: no helper process survives a kill, and the kernel drops both locks when the
# command and its children exit. (`lockf file cmd` forks and does not forward signals, so a
# killed lockf left the command running with the lock.)
set -euo pipefail

slot_dir="${JRC_SWIFT_SLOT_DIR:-/tmp/jrc-swift-slots-${UID}}"
slots="${JRC_SWIFT_SLOTS:-2}"

die() {
  print -u2 -- "swift-test-slot: $*"
  exit 2
}

# Held means some process has the lock file open (only holders keep it open).
holders() { lsof -t -- "${1}" 2>/dev/null | sort -un | tr '\n' ' ' || true; }

app_dir() {
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git worktree (cwd ${PWD})"
  [[ -d "${top}/app" ]] || die "no app/ folder in worktree ${top}"
  print -r -- "${top}/app"
}

if [[ "${1:-}" == --status ]]; then
  print -- "slot dir: ${slot_dir}"
  for ((i = 1; i <= slots; i++)); do
    f="${slot_dir}/slot-${i}.lock"
    [[ -e "${f}" ]] || continue
    h="$(holders "${f}")"
    print -- "${f:t}: ${h:+held by pid ${h}}${h:-free}"
  done
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  f="${top}/app/.build/swift-test-slot.lock"
  if [[ -n "${top}" && -e "${f}" ]]; then
    h="$(holders "${f}")"
    print -- "checkout lock (${top:t}): ${h:+held by pid ${h}}${h:-free}"
  else
    print -- "checkout lock: free (no lock file)"
  fi
  exit 0
fi

while (($#)); do
  case "${1}" in
  --slots)
    [[ -n "${2:-}" ]] || die "--slots needs a value"
    slots="${2}"
    shift 2
    ;;
  --)
    shift
    break
    ;;
  *) die "unknown argument '${1}'; usage: swift-test-slot.zsh [--slots N] -- <command...>" ;;
  esac
done
(($#)) || die "no command given; usage: swift-test-slot.zsh [--slots N] -- <command...>"
[[ "${slots}" =~ ^[1-9][0-9]*$ ]] || die "--slots / JRC_SWIFT_SLOTS must be a positive integer, got '${slots}'"

app="$(app_dir)"
mkdir -p "${app}/.build" || die "cannot create ${app}/.build"
mkdir -p "${slot_dir}" || die "cannot create slot folder ${slot_dir}"
cd "${app}"

exec 8>>"${app}/.build/swift-test-slot.lock" || die "cannot open checkout lock in ${app}/.build"
lockf 8 || die "cannot lock ${app}/.build/swift-test-slot.lock"

waited=0
while true; do
  for ((i = 1; i <= slots; i++)); do
    exec 9>>"${slot_dir}/slot-${i}.lock" || die "cannot open ${slot_dir}/slot-${i}.lock"
    rc=0
    lockf -s -t 0 9 || rc=$?
    if ((rc == 0)); then exec "$@"; fi
    exec 9>&-
    ((rc == 75)) || die "lockf failed (exit ${rc}) on ${slot_dir}/slot-${i}.lock"
  done
  if ((! waited)); then
    print -u2 -- "swift-test-slot: waiting for one of ${slots} swift slots (see --status)"
    waited=1
  fi
  sleep 3
done
