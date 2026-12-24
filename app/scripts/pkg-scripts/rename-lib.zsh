# The functions of the package's preinstall, kept apart so scripts/test-preinstall.zsh can
# run them against a fake root. build-pkg.sh copies this folder into the package.
#
# The script runs as root. It names only the paths it is given, deletes nothing (rmdir only
# removes an empty folder) and reports every outcome as one line in the installer log.

jr_log() { print -r -- "junco-rename: $*"; }

jr_codesign() { /usr/bin/codesign "$@"; }
jr_stage() { /usr/bin/mktemp -d "$1/junco.XXXXXX"; }

# jr_verify_old <bundle> <team id>: intact, signed by Apple's chain for our team, and ours.
jr_verify_old() {
  local requirement="identifier \"com.tonyyo.jamfreports\" and anchor apple generic"
  requirement+=" and certificate leaf[subject.OU] = \"$2\""
  jr_codesign --verify --deep --strict -R="${requirement}" "$1" \
    || { jr_log "codesign exit $? for $1"; return 1; }
}

# jr_rename_old <target volume> <old app> <new app> <command link> <holding folder> <team id>
jr_rename_old() {
  local volume=$1 old=$2 new=$3 link=$4 holding=$5 team=$6 stage

  [[ $volume == / ]] || { jr_log "not the startup volume, nothing to rename"; return 0; }
  [[ -d $old && ! -L $old ]] || { jr_log "no app folder at ${old}"; return 0; }
  [[ ! -e $new && ! -L $new ]] || { jr_log "something is already at ${new}, ${old} left"; return 0; }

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
  elif ! /bin/mv -h "$stage/app" "$new"; then
    jr_put_back "$stage/app" "$old" "could not rename"
  elif [[ -e $new/app ]]; then
    jr_put_back "$new/app" "$old" "something appeared at ${new}"
  else
    jr_log "renamed ${old} to ${new}"
    jr_repoint "$link" "$old" "$new"
    # Scheduled runs keep the old path until the app is opened once, so leave a link there.
    if [[ ! -e $old && ! -L $old ]] && /bin/ln -sh "${new:t}" "$old"; then
      jr_log "left a link at ${old}"
    else
      jr_log "no link left at ${old}"
    fi
  fi
  /bin/rmdir "$stage" 2>/dev/null
  return 0
}

# jr_put_back <held app> <old app> <why>
jr_put_back() {
  if [[ ! -e $2 && ! -L $2 ]] && /bin/mv -h "$1" "$2"; then
    jr_log "$3, moved back to $2"
  else
    jr_log "$3, left in $1"
  fi
}

# jr_repoint <command link> <old app> <new app>: only the link the app wrote to the old
# bundle, matched on its exact text without following it.
jr_repoint() {
  local executable=Contents/MacOS/JamfReports
  [[ -L $1 && $(/usr/bin/readlink "$1") == "$2/$executable" ]] || return 0
  if /bin/ln -sfn "$3/$executable" "$1"; then
    jr_log "re-pointed $1"
  else
    jr_log "could not re-point $1"
  fi
}
