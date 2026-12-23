#!/bin/zsh
# Run a swift build/test command with this checkout's lock and one of N machine-wide slots.
#   swift-test-slot.zsh [--slots N] -- <command...>   (cwd of the command: <worktree>/app)
#   A --package-path, --scratch-path or --build-path in the command, and SWIFTPM_BUILD_DIR, must be
#   inside this checkout.
#   swift-test-slot.zsh --status
# Two runs in one app/.build deadlock, and too many suites at once starve the CPU. The checkout
# lock (checkout-<hash of toplevel>.lock in the slot folder) is taken first and held while waiting for a slot, so a slot is never held while queued.
# The locks sit on file descriptors 8 (checkout) and 9 (slot) of this process, which then execs
# the command: no helper process survives a kill, and the kernel drops both locks when the
# command and its children exit. (`lockf file cmd` forks and does not forward signals, so a
# killed lockf left the command running with the lock.)
#
# The command runs with JRC_SWIFT_SLOT_HELD set to this checkout's path and JRC_SWIFT_SLOT_PID to
# its own pid (the exec keeps this process's pid). A run of this script in the same checkout under
# that command (the journey table builds through it and is itself run through it) takes no lock
# and runs its command: it would wait on the locks its own parent holds. A run in another checkout
# still queues, so it can wait on a slot its parent holds when every slot is taken; nest across
# checkouts only with a slot to spare. A command that still has the checkout lock's descriptor open
# holds the lock and is let through; one that closed it needs that pid to hold the lock and to be an
# ancestor. So a process that outlived its slot and its descriptor queues again.
# Only this script sets the variables; `--status` ignores them.
set -euo pipefail

slot_dir="${JRC_SWIFT_SLOT_DIR:-/tmp/jrc-swift-slots-${UID}}"
# Normalised once, so the folder checked is the folder used: a trailing slash or /. left in the
# name would follow a link.
slot_dir="${slot_dir:a}"
slots="${JRC_SWIFT_SLOTS:-2}"

die() {
  print -u2 -- "swift-test-slot: $*"
  exit 2
}

# A relative name would be another folder from each starting directory, with locks of its own.
[[ "${JRC_SWIFT_SLOT_DIR:-/}" == /* ]] ||
  die "JRC_SWIFT_SLOT_DIR must be an absolute path, got '${JRC_SWIFT_SLOT_DIR}'"

# The slot folder is used only when this user owns it and it is no link. One lstat answers both.
check_slot_dir() {
  [[ "$(/usr/bin/stat -f '%u %HT' -- "${slot_dir}" 2>/dev/null)" == "${EUID} Directory" ]] ||
    die "slot folder ${slot_dir} is a link or is not owned by this user"
}

# The pids that have the lock file open, waiters included. lsof lists none when it fails and, in a
# sandbox, leaves other programs' processes out, so an empty list does not say the lock is free.
holders() { lsof -t -- "${1}" 2>/dev/null | sort -un | paste -sd' ' - || true; }
# The lock itself answers that: it can be taken (and is dropped with the subshell) or it cannot.
lock_free() { (exec 7>>"${1}" && lockf -s -t 0 7) 2>/dev/null; }

app_dir() {
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git worktree (cwd ${PWD})"
  [[ -d "${top}/app" ]] || die "no app/ folder in worktree ${top}"
  print -r -- "${top}/app"
}

# Lock names carry a hash of the checkout path; the path itself is stored in the file for --status.
checkout_lock() { print -r -- "${slot_dir}/checkout-$(print -rn -- "${1}" | cksum | cut -d' ' -f1).lock"; }

state() {
  local pids
  pids="$(holders "${1}")"
  if [[ -n "${pids}" ]]; then
    print -r -- "held by pid ${pids}"
  elif lock_free "${1}"; then
    print -r -- free
  else
    print -r -- "held, holder unknown (lsof lists none)"
  fi
}

show_status=0
while (($#)); do
  case "${1}" in
  --status)
    show_status=1
    shift
    ;;
  --slots)
    [[ -n "${2:-}" ]] || die "--slots needs a value"
    slots="${2}"
    shift 2
    ;;
  --)
    shift
    break
    ;;
  *) die "unknown argument '${1}'; usage: swift-test-slot.zsh [--slots N] -- <command...> | --status" ;;
  esac
done
[[ "${slots}" =~ ^[1-9][0-9]*$ ]] || die "--slots / JRC_SWIFT_SLOTS must be a positive integer, got '${slots}'"

if ((show_status)); then
  # A command here would never run while the exit code said it had passed.
  (($# == 0)) || die "--status runs no command; got: $*"
  [[ -e "${slot_dir}" || -L "${slot_dir}" ]] && check_slot_dir
  print -- "slot dir: ${slot_dir}"
  for ((i = 1; i <= slots; i++)); do
    f="${slot_dir}/slot-${i}.lock"
    [[ -e "${f}" ]] || continue
    print -- "${f:t}: $(state "${f}")"
  done
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  found=0
  setopt null_glob
  for f in "${slot_dir}"/checkout-*.lock; do
    found=1
    owner="$(head -n 1 -- "${f}")"
    here=""
    [[ -n "${top}" && "${owner}" == "${top}" ]] && here=" (this checkout)"
    print -- "checkout ${owner:t}${here}: $(state "${f}")"
  done
  ((found)) || print -- "checkout locks: none"
  exit 0
fi

(($#)) || die "no command given; usage: swift-test-slot.zsh [--slots N] -- <command...>"

app="$(app_dir)"
mkdir -p -m 700 -- "${slot_dir}" || die "cannot create slot folder ${slot_dir}"
check_slot_dir
chmod -- 700 "${slot_dir}"
cd "${app}"

# Before any lock, so a typo never queues behind a long run.
# exec runs only programs, so a shell function or alias counts as missing.
if [[ "${1}" == */* ]]; then [[ -x "${1}" && ! -d "${1}" ]] || missing=1; else whence -p -- "${1}" >/dev/null || missing=1; fi
if ((${missing:-0})); then
  print -u2 -- "swift-test-slot: command not found: ${1}"
  exit 127
fi

# The locks are this checkout's, so a build of another tree, or into another tree's build folder,
# would meet that tree's own run. These folders must stay here; a relative one is read from app/,
# the command's cwd. --build-path is SwiftPM's hidden older name for --scratch-path, and SwiftPM
# takes SWIFTPM_BUILD_DIR, from the environment or a command's own `env`, ahead of both.
args=("$@")
[[ -z "${SWIFTPM_BUILD_DIR:-}" ]] || args+=("SWIFTPM_BUILD_DIR=${SWIFTPM_BUILD_DIR}")
for ((i = 1; i <= $#args; i++)); do
  case "${args[i]}" in
    --package-path | --scratch-path | --build-path) flag="${args[i]}" dir="${args[i + 1]:-}" ;;
    --package-path=* | --scratch-path=* | --build-path=* | SWIFTPM_BUILD_DIR=*)
      flag="${args[i]%%=*}" dir="${args[i]#*=}" ;;
    *) continue ;;
  esac
  # A build folder need not exist yet (swift makes it): the nearest folder that does decides.
  at="${dir:a}"
  while [[ ! -d "${at}" ]]; do at="${at:h}"; done
  top="$(cd -- "${at}" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)" || top=""
  [[ "${top}" == "${app:h}" ]] ||
    die "${flag} ${dir} is not in this checkout (${app:h}), the only one this run locks"
done

# The marker alone is not enough: a process that outlives its slot keeps it, and must queue again,
# even when another run holds the lock now. A process that still has the holder's descriptor open on
# the checkout lock holds that lock itself, so it is let through. One that closed it (a child of
# Process or subprocess) must name a pid that holds the lock and is this process or an ancestor, and
# the run stops when ps or lsof cannot say: queuing there could wait on its own parent.
ancestor_or_self() {
  local want="$1" pid="$$" parent
  while ((pid > 1)); do
    [[ "${pid}" == "${want}" ]] && return 0
    parent="$(ps -o ppid= -p "${pid}" 2>/dev/null | tr -d ' ')" || true
    [[ "${parent}" =~ ^[0-9]+$ ]] || die "cannot read the parent of pid ${pid} (ps failed)"
    pid="${parent}"
  done
  return 1
}
holds_parent_slot() {
  local lock pids
  [[ "${JRC_SWIFT_SLOT_HELD:-}" == "${app:h}" ]] || return 1
  lock="$(checkout_lock "${app:h}")"
  [[ /dev/fd/8 -ef "${lock}" ]] && return 0
  [[ "${JRC_SWIFT_SLOT_PID:-}" =~ ^[0-9]+$ ]] || return 1
  pids="$(holders "${lock}")"
  if [[ -z "${pids}" ]]; then
    lock_free "${lock}" ||
      die "the checkout lock is held and lsof lists no holder, so a nested run cannot be told"
    return 1
  fi
  [[ " ${pids} " == *" ${JRC_SWIFT_SLOT_PID} "* ]] && ancestor_or_self "${JRC_SWIFT_SLOT_PID}"
}
if holds_parent_slot; then
  print -u2 -- "swift-test-slot: running inside the slot its parent holds; taking no lock"
  exec "$@"
fi

# Outside app/.build so `swift package clean` or `rm -rf .build` cannot delete a held lock.
checkout_file="$(checkout_lock "${app:h}")"
exec 8>>"${checkout_file}" || die "cannot open checkout lock ${checkout_file}"
lockf 8 || die "cannot lock ${checkout_file}"
print -r -- "${app:h}" >|"${checkout_file}"

waited=0
while true; do
  for ((i = 1; i <= slots; i++)); do
    exec 9>>"${slot_dir}/slot-${i}.lock" || die "cannot open ${slot_dir}/slot-${i}.lock"
    rc=0
    lockf -s -t 0 9 || rc=$?
    if ((rc == 0)); then
      export JRC_SWIFT_SLOT_HELD="${app:h}" JRC_SWIFT_SLOT_PID="$$"
      exec "$@"
    fi
    exec 9>&-
    ((rc == 75)) || die "lockf failed (exit ${rc}) on ${slot_dir}/slot-${i}.lock"
  done
  if ((! waited)); then
    print -u2 -- "swift-test-slot: waiting for one of ${slots} swift slots (see --status)"
    waited=1
  fi
  sleep 3
done
