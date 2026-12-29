# The functions of the package's preinstall, kept apart so scripts/test-preinstall.zsh can
# run them against a fake root. build-pkg.sh copies this folder into the package.
#
# The script runs as root. It names only the paths it is given, and `junco` beside the command
# link, and reports every outcome as one line in the installer log. The one thing it deletes is
# a checked old copy of this app, from its own holding folder, when the new app is already
# installed.

jr_log() { print -r -- "junco-rename: $*"; }

jr_codesign() { /usr/bin/codesign "$@"; }
# Only ever run in the background: `exec` makes its process id lsof's own.
jr_lsof() { exec $jr_lsof_path "$@"; }
jr_lsof_path=/usr/sbin/lsof
jr_lsof_limit=30  # seconds without a line before the answer is given up on
# Every process by its program file's name, whatever it calls itself. No time limit: it reads
# the kernel's process list and waits on no other process.
jr_ps() { /bin/ps -axo ucomm=; }
jr_stage() { /usr/bin/mktemp -d "$1/junco.XXXXXX"; }

# jr_id <path>: which item is there; the same before and after a move.
jr_id() { /usr/bin/stat -f '%d:%i' "$1" 2>/dev/null; }

# jr_verify_old <bundle> <team id>: intact, signed by Apple's chain for our team, and ours.
jr_verify_old() {
  local requirement="identifier \"com.tonyyo.jamfreports\" and anchor apple generic"
  requirement+=" and certificate leaf[subject.OU] = \"$2\""
  jr_codesign --verify --deep --strict -R="${requirement}" "$1" \
    || { jr_log "codesign exit $? for $1"; return 1; }
}

# jr_rename_old <target volume> <old app> <new app> <command link> <holding folder> <team id>
jr_rename_old() {
  local volume=$1 old=$2 new=$3 link=$4 holding=$5 team=$6 stage id beside=0
  jr_repointed=0  # set by jr_repoint, which says what it does about `junco`

  [[ $volume == / ]] || { jr_log "not the startup volume, nothing to rename"; return 0; }
  jr_finish_earlier "$old" "$new" "$link" "$holding" "$team"
  [[ -d $old && ! -L $old ]] || {
    jr_log "no app folder at ${old}"
    (( jr_repointed )) || jr_no_junco "$link" "no app folder at ${old}"
    return 0
  }
  if [[ -e $new || -L $new ]]; then
    [[ -d $new && ! -L $new ]] && jr_verify_old "$new" "$team" \
      || { jr_log "something is already at ${new}, ${old} left"; return 0; }
    # Looked at before anything moves: a run under way loads its files by the old path.
    # A folder without the executable runs nothing: the signature check names it.
    [[ ! -e $old/Contents/MacOS/JamfReports ]] || jr_unused "$old/Contents/MacOS/JamfReports" \
      || { jr_log "${jr_why}, ${old} left"; return 0; }
    beside=1
  fi

  # The app is checked after it has moved somewhere only root can write, so its path cannot be
  # swapped between the check and the rename.
  stage=$(jr_stage "$holding") \
    || { jr_log "no holding folder in ${holding}, ${old} left"; return 0; }

  # /Applications is writable by admins, so both ends are looked at again after each move:
  # `codesign` follows a link, and `mv` moves into a folder that appeared at the new name
  # (-h: never into a link to one).
  if ! /bin/mv -h "$old" "$stage/app"; then
    jr_log "could not move ${old}"
  elif [[ -L $stage/app || ! -d $stage/app ]]; then
    jr_put_back "$stage/app" "$old" "not an app folder"
  elif ! jr_verify_old "$stage/app" "$team"; then
    jr_put_back "$stage/app" "$old" "not our app"
  elif (( beside )); then
    jr_remove_old "$stage/app" "$old" "$new" "$link"
  elif ! { id=$(jr_id "$stage/app"); /bin/mv -h "$stage/app" "$new"; }; then
    jr_put_back "$stage/app" "$old" "could not rename"
  elif [[ -n $id && ! -L $new && $(jr_id "$new/app") == "$id" ]]; then
    jr_put_back "$new/app" "$old" "something appeared at ${new}"
  else
    jr_log "renamed ${old} to ${new}"
    # Without the link the runs naming the old path have nothing to start, so the app goes back
    # and the payload installs beside it. Where it cannot go back, the empty holding folder
    # stays, so a later install makes the link.
    if jr_leave_link "$old" "$new"; then
      jr_repoint "$link" "$old" "$new"
    elif [[ -d $new && ! -L $new ]] && jr_verify_old "$new" "$team"; then
      jr_put_back "$new" "$old" "no link left" || { jr_repoint "$link" "$old" "$new"; return 0; }
    else
      jr_log "no longer our app at ${new}, left"
      return 0
    fi
  fi
  /bin/rmdir "$stage" 2>/dev/null || jr_log "the holding folder is left: ${stage}"
  return 0
}

# jr_remove_old <held app> <old app> <new app> <command link>: an old copy beside the installed
# app, looked at again for a run that started before it moved. The link goes in first: without
# it nothing is deleted, and an interrupted delete still leaves the scheduled runs a way to the
# new app.
jr_remove_old() {
  local held=$1 old=$2 new=$3 link=$4
  if ! jr_unused "$held/Contents/MacOS/JamfReports"; then
    jr_put_back "$held" "$old" "$jr_why"
    return 0
  fi
  jr_repoint "$link" "$old" "$new"
  # No link, no delete. While the old name is free the copy goes back, or the runs that still
  # name it have nothing to start.
  jr_leave_link "$old" "$new" || { jr_put_back "$held" "$old" "no link left"; return 0; }
  # Marked for deletion: a delete cut short from here on is finished by the next run.
  local gone=${held:h}/gone
  /bin/mv -h "$held" "$gone" || gone=$held
  if /bin/rm -rfx "$gone"; then
    jr_log "removed the old app at ${old}"
  else
    jr_log "could not delete all of the old app, left in ${gone}"
  fi
}

# jr_unused <executable>: true only when lsof says no process has it and no process runs a
# program of its name, else jr_why says why. lsof goes by the open file, since the scheduled
# job's arguments do not carry its path. It exits 1 both for none and for an error, and says
# nothing of a process it cannot look into, so its output decides and the process table is asked
# too. No -b: with it lsof cannot look up a path at all. A call that stops answering is killed
# and not waited for.
jr_unused() {
  local line text="" code="" pid=""
  local -i fd
  # Both streams into the pipe: what cannot be killed must not hold the ones Installer reads.
  # zsh would renice the call, and where that is refused its message would be read as lsof's.
  exec {fd}< <(unsetopt bg_nice; exec < /dev/null 2>&1
    jr_lsof -w -t -- "$1" & print -r -- "pid $!"; wait $!
    print -r -- "exit $?")
  while read -r -t $jr_lsof_limit -u $fd line; do
    case $line in
      "pid "*) pid=${line#pid } ;;
      "exit "*) code=${line#exit }; break ;;
      *) text+=$line$'\n' ;;
    esac
  done
  exec {fd}<&-
  # Digits only: `kill -9 -1` would reach every process.
  [[ -n $code || -z $pid || -n ${pid//[0-9]/} ]] || kill -9 $pid 2>/dev/null
  # The name the path leads to: in a 3.0 copy the old name is a link to `Junco`, and the process
  # table shows the file that runs.
  local names program=${1:A:t}
  if [[ -n $text && -z ${text//[0-9$'\n']/} ]]; then
    jr_why="the old app is running"
  elif [[ -z $code ]]; then
    jr_why="cannot tell whether the old app is running, lsof did not answer"
  elif [[ -n $text || $code != 1 ]]; then
    jr_why="cannot tell whether the old app is running, lsof exit ${code}: ${text%%$'\n'*}"
  elif ! names=$(jr_ps) || [[ -z $names ]]; then
    jr_why="cannot tell whether the old app is running, ps did not answer"
  # Matched here, with no child and no temporary file: either could fail and read as "none".
  elif [[ $'\n'$names$'\n' == *$'\n'"$program"[[:space:]]* ]]; then
    jr_why="cannot tell whether the old app is running, a program named $program is running"
  else
    return 0
  fi
  return 1
}

# jr_finish_earlier <old app> <new app> <command link> <holding folder> <team id>: a run that a
# restart cut short, or one that could neither leave its link nor put the app back, leaves its
# holding folder behind. One
# that still holds our app, with nothing at the old name, gives it back and the run goes on. An
# empty one, with our app already at the new name, still owes the two links.
jr_finish_earlier() {
  local old=$1 new=$2 link=$3 holding=$4 team=$5 stage
  local -a left
  # `gone` was checked and meant for deletion, so only the delete is owed. Where the old name
  # is free, the loop below makes the links.
  for stage in "$holding"/junco.*(N/); do
    stage=$stage/gone
    [[ -d $stage && ! -L $stage ]] || continue
    # `mktemp -d` makes these closed and owned by whoever runs this; anything else is left.
    [[ $(/usr/bin/stat -f '%Lp %u' "${stage:h}") == "700 $EUID" ]] \
      || { jr_log "${stage:h} is not a folder this script made, left"; continue; }
    if /bin/rm -rfx "$stage"; then
      jr_log "removed an old app left in ${stage:h}"
      [[ ! -e $old && ! -L $old ]] || /bin/rmdir "${stage:h}" 2>/dev/null
    else
      jr_log "an old app is still held in ${stage}"
    fi
  done
  if [[ -e $old || -L $old ]]; then
    # An empty one left by a cut-short run would later read as links still owed.
    for stage in "$holding"/junco.*(N/); do
      /bin/rmdir "$stage" 2>/dev/null || jr_log "an earlier run's holding folder is left: ${stage}"
    done
    return 0
  fi
  for stage in "$holding"/junco.*(N/); do
    left=("$stage"/*(DN))
    if [[ -d $stage/app && ! -L $stage/app ]]; then
      jr_verify_old "$stage/app" "$team" \
        || { jr_log "an earlier run's holding folder is left: ${stage}"; continue; }
      jr_put_back "$stage/app" "$old" "found the app of an interrupted run"
    elif (( ! ${#left} )) && [[ -d $new && ! -L $new ]] && jr_verify_old "$new" "$team"; then
      jr_log "finishing an interrupted run"
      jr_repoint "$link" "$old" "$new"
      jr_leave_link "$old" "$new" || return 0
    else
      jr_log "an earlier run's holding folder is left: ${stage}"
      continue
    fi
    /bin/rmdir "$stage" 2>/dev/null || jr_log "the holding folder is left: ${stage}"
    return 0
  done
}

# jr_leave_link <old app> <new app>: scheduled runs keep the old path until the app is opened
# once, so leave a link there. False when there is none.
jr_leave_link() {
  if [[ ! -e $1 && ! -L $1 ]] && /bin/ln -sh "${2:t}" "$1" && [[ -L $1 ]]; then
    jr_log "left a link at $1"
  else
    jr_log "no link left at $1"
    return 1
  fi
}

# jr_put_back <held app> <old app> <why>: false when the app stays where it was.
jr_put_back() {
  local id=$(jr_id "$1")
  if [[ ! -e $2 && ! -L $2 ]] && /bin/mv -h "$1" "$2"; then
    # Something that took the old name between the look and the move has the app inside it.
    if [[ -n $id && ! -L $2 && $(jr_id "$2/${1:t}") == "$id" ]]; then
      /bin/mv -h "$2/${1:t}" "$1"
      jr_log "$3, something appeared at $2, left in $1"
      return 1
    fi
    jr_log "$3, moved back to $2"
  else
    jr_log "$3, left in $1"
    return 1
  fi
}

# jr_repoint <command link> <old app> <new app>: only the link the app wrote to the old
# bundle, matched on its exact text without following it.
jr_repoint() {
  local executable=Contents/MacOS/JamfReports
  jr_repointed=1
  [[ -L $1 && $(/usr/bin/readlink "$1") == "$2/$executable" ]] \
    || { jr_no_junco "$1" "it does not point to $2/$executable"; return 0; }
  jr_add_command "$1" "$3"
  if /bin/ln -sfn "$3/$executable" "$1"; then
    jr_log "re-pointed $1"
  else
    jr_log "could not re-point $1"
  fi
}

# jr_no_junco <command link> <why>: one line where a `jamf-reports` link gets no `junco` beside it.
jr_no_junco() {
  [[ -L $1 && ! -e ${1:h}/junco && ! -L ${1:h}/junco ]] || return 0
  jr_log "no junco added beside $1: $2"
}

# jr_add_command <command link> <new app>: the `junco` command beside our 2.x one. Only where
# nothing has the name, and both folders above the link are the running account's (root's under
# Installer), with no write permission for group or others. It replaces, moves and removes
# nothing.
jr_add_command() {
  local name=${1:h}/junco target=$2/Contents/MacOS/Junco folder mode
  [[ -L $name && $(/usr/bin/readlink "$name") == "$target" ]] && return 0
  [[ ! -e $name && ! -L $name ]] || { jr_log "${name} is in use, left"; return 0; }
  for folder in "${1:h:h}" "${1:h}"; do
    mode=$(/usr/bin/stat -f '%Lp' "$folder") \
      || { jr_log "cannot read the mode of ${folder}, no ${name}"; return 0; }
    [[ ! -L $folder && -O $folder ]] && (( ! (8#$mode & 8#022) )) \
      || { jr_log "${folder} is not only root's, no ${name}"; return 0; }
  done
  # -h: a link put at the name since the look is not followed into a folder.
  if /bin/ln -sh "$target" "$name" && [[ -L $name && $(/usr/bin/readlink "$name") == "$target" ]]
  then
    jr_log "added ${name}"
  else
    jr_log "could not add ${name}"
  fi
}
