#!/usr/bin/env zsh
# Tests for the package's preinstall (scripts/pkg-scripts). Runs its functions against a fake
# root; codesign is the one tool replaced. macOS only: the script uses BSD `mv` and `ln` flags.
emulate -L zsh
setopt no_unset

readonly HERE=${0:A:h}
source "${HERE}/pkg-scripts/rename-lib.zsh" || exit 1
# Kept under another name, so the stand-ins below still run the real one.
functions -c jr_stage jr_stage_real
functions -c jr_lsof jr_lsof_real 2>/dev/null
functions -c jr_ps jr_ps_real 2>/dev/null
# This Mac's own processes must not decide a case: a copy of the app may be running on it.
jr_ps_stub() { print -rl -- launchd JamfReportsHelper Junco; }
functions -c jr_ps_stub jr_ps
# The process table as it is, for the one child a case started: another copy of the app running
# on this Mac must not answer for it.
jr_ps_child() { /bin/ps -o ucomm= -p $running; }

readonly TEAM=TEAMABCDEF
failures=0
root=""
take_old_name=0
take_new_name=""
swap_for_link=0
take_old_after_rename=0
asked_requirement=""

# A bundle "verifies" when its identifier and team match what the requirement text asks for,
# the text parses and asks for Apple's chain, and the whole bundle is checked.
jr_codesign() {
  (( take_old_name )) && mkdir -p "$old"
  [[ $take_new_name == folder ]] && mkdir -p "$new"
  [[ $take_new_name == link ]] && ln -s "$root/elsewhere" "$new"
  local bundle=${argv[-1]} requirement=${argv[(r)-R=*]}
  requirement=${requirement#-R=}
  asked_requirement=$requirement
  [[ "$*" == "--verify --deep --strict "* ]] || return 2
  [[ $requirement == *"anchor apple generic"* ]] || return 2
  /usr/bin/csreq -r="$requirement" -t > /dev/null || return 2
  local identifier=$(<"$bundle/identifier") team=$(<"$bundle/team")
  [[ $requirement == *"identifier \"${identifier}\""* ]] || return 3
  [[ -n $team && $requirement == *"subject.OU] = \"${team}\""* ]] || return 3
}

# Stands for the moment between the look at the old app and its move.
jr_stage() {
  (( swap_for_link )) && mv "$old" "$root/real.app" && ln -s "$root/real.app" "$old"
  jr_stage_real "$1"
}

jr_log() {
  print -r -- "junco-rename: $*"
  # Stands for something taking the old name once the app has left it.
  (( take_old_after_rename )) && [[ $1 == renamed* ]] && mkdir "$old"
  return 0
}

make_app() {  # <path> [identifier] [team]
  mkdir -p "$1/Contents/MacOS"
  print -r -- "${2-com.tonyyo.jamfreports}" > "$1/identifier"
  print -rn -- "${3-$TEAM}" > "$1/team"
  print -r -- app > "$1/Contents/MacOS/JamfReports"
}

# Every fake root is made in one folder, which goes when the script ends.
roots=$(mktemp -d "${TMPDIR:-/tmp}/preinstall.XXXXXX") || exit 1
trap 'rm -rf "$roots"' EXIT

fresh_root() {
  root=$(mktemp -d "$roots/root.XXXXXX") || exit 1
  mkdir -p "$root/Applications" "$root/bin" "$root/holding"
  old="$root/Applications/JamfReports.app"
  new="$root/Applications/Junco.app"
  link="$root/bin/jamf-reports"
  junco_link="$root/bin/junco"
  chmod 755 "$root/bin"
}

run() {  # [target volume]
  jr_rename_old "${1:-/}" "$old" "$new" "$link" "$root/holding" "$TEAM" > "$root/log" 2>&1
}

check() {  # <description> <command...>
  local name=$1; shift
  if ! "$@"; then
    print -r -- "FAIL: ${name}"
    print -r -- "  log: $(<"$root/log")"
    (( failures++ ))
  fi
}

is_link_to() { [[ -L $1 && $(readlink "$1") == "$2" ]]; }
is_app() { [[ -d $1 && ! -L $1 && -f $1/Contents/MacOS/JamfReports ]]; }
absent() { [[ ! -e $1 && ! -L $1 ]]; }
holding_is_empty() { [[ -z "$(ls -A "$root/holding")" ]]; }
holding_is_kept() { [[ -n "$(find "$root/holding" -name 'junco.*' -type d -empty)" ]]; }
logged() { grep -q -- "$1" "$root/log"; }
no_junco_lines() { [[ $(grep -c -- 'no junco added' "$root/log") == "$1" ]]; }
skipped_as_not_ours() {
  logged "no junco added beside ${link}: it does not point to ${old}/Contents/MacOS/JamfReports"
}
held_app() {
  [[ -n "$(find "$root/holding" -path '*/junco.*/app/Contents/MacOS/JamfReports')" ]]
}

fresh_root
make_app "$old"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
run
check "the old app is renamed" is_app "$new"
check "a link is left at the old name" is_link_to "$old" Junco.app
check "the command link follows the app" is_link_to "$link" "$new/Contents/MacOS/JamfReports"
check "nothing is left in the holding folder" holding_is_empty
check "junco is added beside the command link" \
  is_link_to "$junco_link" "$new/Contents/MacOS/Junco"
check "adding junco is logged" logged "added ${junco_link}"
# A second install of the same package finds a link at the old name.
run
check "a second run changes nothing" is_link_to "$old" Junco.app
check "a second run says why" logged "no app folder"
check "a second run, both names there: no word of junco" no_junco_lines 0

# The whole text: by its parts, an "or" in place of an "and" would pass.
fresh_root
make_app "$old"
run
expected="identifier \"com.tonyyo.jamfreports\" and anchor apple generic"
expected+=" and certificate leaf[subject.OU] = \"${TEAM}\""
check "the old app is asked for all three at once" test "$asked_requirement" = "$expected"

fresh_root
stage=$(jr_stage_real "$root/holding")
check "the holding folder is where it was asked for" test "${stage:h}" = "$root/holding"
# Owned by whoever runs the script, root under Installer, so what is held has no path for others.
check "the holding folder is closed to everyone else" \
  test "$(/usr/bin/stat -f '%Lp %u' "$stage")" = "700 $EUID"

fresh_root
make_app "$old"
jr_rename_old / "$old" "$new" "$link" "$root/absent" "$TEAM" > "$root/log" 2>&1
check "no holding folder: the app stays" is_app "$old"
check "no holding folder: nothing new" absent "$new"
check "no holding folder is the reason" logged "no holding folder"

fresh_root
make_app "$old"
chmod a-w "$root/Applications"
run
chmod u+w "$root/Applications"
check "a move that fails: the app stays" is_app "$old"
check "a move that fails: nothing new" absent "$new"
check "a move that fails is logged" logged "could not move"
check "a move that fails: nothing is left in the holding folder" holding_is_empty

fresh_root
make_app "$old"
run /Volumes/Other
check "another volume: the app stays" is_app "$old"
check "another volume: nothing new" absent "$new"
check "another volume says why" logged "not the startup volume"

fresh_root
make_app "$root/elsewhere.app"
ln -s "$root/elsewhere.app" "$old"
run
check "a link at the old name stays" is_link_to "$old" "$root/elsewhere.app"
check "a link at the old name: nothing new" absent "$new"

# A 2.x copy put back beside the installed app is removed, and the old name becomes a link.
fresh_root
make_app "$old"
make_app "$new"
print -r -- newer > "$new/marker"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
run
check "an old copy beside the new app is removed" is_link_to "$old" Junco.app
check "an old copy beside the new app: the new one is untouched" test "$(<"$new/marker")" = newer
check "an old copy beside the new app: the command link follows" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"
check "an old copy beside the new app: nothing is left held" holding_is_empty
check "an old copy beside the new app is logged" logged "removed the old app"
check "an old copy beside the new app: junco is added" \
  is_link_to "$junco_link" "$new/Contents/MacOS/Junco"

# What is at the new name is not our app: the old one is all there is, and it stays.
kept() {  # <case> <new identifier> <new team>
  fresh_root
  make_app "$old"
  make_app "$new" "$2" "$3"
  run
  check "$1: the old app stays" is_app "$old"
  check "$1: the new name is untouched" is_app "$new"
  check "$1 is the reason" logged "something is already at"
}
kept "another app at the new name" com.example.other "$TEAM"
kept "another team's app at the new name" com.tonyyo.jamfreports OTHERTEAM0

fresh_root
make_app "$old"
make_app "$root/elsewhere.app"
ln -s "$root/elsewhere.app" "$new"
run
check "a link at the new name: the old app stays" is_app "$old"
check "a link at the new name is the reason" logged "something is already at"

fresh_root
make_app "$old" com.example.other
rm "$old/Contents/MacOS/JamfReports"
make_app "$new"
run
check "a folder without our executable is moved back" test -d "$old" -a ! -L "$old"
check "a folder without our executable is named as not ours" logged "not our app"

fresh_root
make_app "$old" com.example.other
make_app "$new"
run
check "another app at the old name stays" is_app "$old"
check "another app at the old name: nothing is left held" holding_is_empty
check "another app at the old name is logged" logged "not our app"

check "the real process list names a running program" \
  test -n "$(jr_ps_real | grep -x 'zsh[[:space:]]*')"

# A run under way keeps its app until the next install. This shell holds the file as one would,
# and nothing is moved.
beside() { fresh_root; make_app "$old"; make_app "$new"; }
beside
exec {in_use}< "$old/Contents/MacOS/JamfReports"
run
exec {in_use}<&-
check "an old copy in use stays" is_app "$old"
check "an old copy in use is logged" logged "is running, ${old} left"
check "an old copy in use is not moved" test -z "$(grep 'moved back' "$root/log")"
check "an old copy in use: nothing is left held" holding_is_empty

# A run under way as a process: its executable is mapped, not open on a descriptor.
beside
print -r -- '#include <unistd.h>
int main(void) { sleep(20); return 0; }' \
  | /usr/bin/clang -x c - -o "$old/Contents/MacOS/JamfReports" || exit 1
(exec -a other-name "$old/Contents/MacOS/JamfReports" --tick) &
running=$!
sleep 1
run
check "a running old app stays" is_app "$old"
check "a running old app is logged" logged "is running, ${old} left"
# `lsof` says nothing, with the same status, for a process it cannot look into: the real process
# table is the second sign, by the program file's name and not the one the process gives itself.
jr_lsof() { return 1; }
functions -c jr_ps_child jr_ps
run
functions -c jr_ps_stub jr_ps
kill $running
wait $running 2>/dev/null
check "a running old app that lsof does not see stays" is_app "$old"
check "a running old app that lsof does not see is logged" \
  logged "a program named JamfReports is running, ${old} left"
functions -c jr_lsof_real jr_lsof

# A copy of the new layout at the old name: its program is `Junco`, reached through the link, and
# that is the name the process table shows.
beside
rm "$old/Contents/MacOS/JamfReports"
print -r -- '#include <unistd.h>
int main(void) { sleep(20); return 0; }' \
  | /usr/bin/clang -x c - -o "$old/Contents/MacOS/Junco" || exit 1
ln -s Junco "$old/Contents/MacOS/JamfReports"
(exec -a other-name "$old/Contents/MacOS/JamfReports" --tick) &
running=$!
sleep 1
jr_lsof() { return 1; }
functions -c jr_ps_child jr_ps
run
check "a running program behind the in-bundle link stays" is_app "$old"
check "a running program behind the in-bundle link is logged" \
  logged "a program named Junco is running, ${old} left"
# By `lsof` alone: it follows the link to the program that is mapped.
functions -c jr_lsof_real jr_lsof
jr_ps() { print -r -- launchd; }
run
functions -c jr_ps_stub jr_ps
kill $running
wait $running 2>/dev/null
check "lsof sees a program behind the in-bundle link" is_app "$old"
check "lsof's answer is logged" logged "the old app is running, ${old} left"

# The link goes in while the copy is still there, so a delete cut short leaves the runs a way in.
beside
functions -c jr_leave_link jr_leave_link_real
jr_leave_link() {
  find "$root/holding" -path '*/junco.*/app' > "$root/held-at-link"
  jr_leave_link_real "$@"
}
run
functions -c jr_leave_link_real jr_leave_link
check "the link is made before the delete" test -s "$root/held-at-link"

# No link, no delete: the old name is taken once the app has left it.
beside
jr_leave_link() { mkdir "$old"; jr_leave_link_real "$@"; }
run
functions -c jr_leave_link_real jr_leave_link
check "no link: the old app is kept" held_app
check "no link is logged" logged "no link left, left in ${root}/holding/"
run
check "no link: a later run does not delete it" held_app

# No link and the old name still free: the app goes back, or the runs naming it cannot start.
beside
function /bin/ln { return 1; }
run
unfunction /bin/ln
check "a link that fails: the old app is back" is_app "$old"
check "a link that fails: nothing is held" holding_is_empty
check "a link that fails is logged" logged "no link left, moved back to ${old}"

beside
function /bin/ln { return 1; }
function /bin/mv { [[ ${argv[-1]} == $old ]] && return 1; command /bin/mv "$@"; }
run
unfunction /bin/ln /bin/mv
check "a move back that fails: the old app is kept" held_app
check "a move back that fails is logged" logged "no link left, left in"

# A run that starts between the two looks: the second one, at the held app, puts it back.
beside
jr_lsof() { [[ ${argv[-1]} == "$root"/holding/* ]] && { print 4242; return 0; }; return 1; }
run
check "a run that starts during the move: the app is back" is_app "$old"
check "a run that starts during the move is logged" logged "is running, moved back"
check "a run that starts during the move: nothing is left held" holding_is_empty

# No answer that reads as "none" is not "none": lsof exits 1 for an error too.
cannot_tell() {  # <case> <log text>
  beside
  run
  check "$1: the old app stays" is_app "$old"
  check "$1: nothing is left held" holding_is_empty
  check "$1 is logged" logged "$2"
}
jr_lsof() { print -u2 "lsof: status error"; return 1; }
cannot_tell "lsof failing" "cannot tell .* lsof exit 1: lsof: status error"
jr_lsof() { return 127; }
cannot_tell "lsof missing" "cannot tell .* lsof exit 127"
jr_lsof() { return 1; }
jr_ps() { print -r -- launchd; return 1; }
cannot_tell "ps failing" "cannot tell .* ps did not answer"
# The match needs no file: a temporary folder it cannot write to must not read as "none".
jr_ps() { print -rl -- launchd JamfReports; }
tmp_prefix=$TMPPREFIX
TMPPREFIX=/nonexistent/x
cannot_tell "no temporary file for the match" "a program named JamfReports is running"
TMPPREFIX=$tmp_prefix
jr_ps() { :; }
cannot_tell "ps saying nothing" "cannot tell .* ps did not answer"
# A run `lsof` does not see that starts during the move: the second look puts the app back.
beside
jr_ps() { [[ -e "$root/asked" ]] && print JamfReports || print launchd; : > "$root/asked"; }
run
check "an unseen run that starts during the move: the app is back" is_app "$old"
check "an unseen run that starts during the move is logged" \
  logged "a program named JamfReports is running, moved back"
functions -c jr_ps_stub jr_ps
jr_lsof_limit=1
jr_lsof() { exec /bin/sleep 4; }
began=$SECONDS
cannot_tell "lsof hanging" "lsof did not answer"
check "lsof hanging is given up on" test $(( SECONDS - began )) -lt 4
# A call that never returns is stopped, not left running as root. The real function, with a
# tool that hangs in place of lsof.
jr_lsof_limit=1
fresh_root
: > "$root/log"
printf '%s\n' '#!/bin/sh' "echo \$\$ > '$root/pid'" 'exec /bin/sleep 30' > "$root/hang-tool"
chmod +x "$root/hang-tool"
functions -c jr_lsof_real jr_lsof
jr_lsof_path="$root/hang-tool"
began=$SECONDS
jr_unused /etc/hosts
answer=$?
sleep 0.5
check "a call that never returns ends within the bound" test $(( SECONDS - began )) -lt 5
check "a call that never returns reads as cannot tell" \
  test "$answer $jr_why" = "1 cannot tell whether the old app is running, lsof did not answer"
check "a call that never returns is not left running" \
  eval '[[ -n $(<"$root/pid") ]] && ! builtin kill -0 $(<"$root/pid") 2>/dev/null'
jr_lsof_limit=30
jr_lsof_path=/usr/sbin/lsof

# A stand-in for `kill` records what it is asked: only a process id may ever reach the real one.
zmodload zsh/system
functions -c jr_lsof_real jr_lsof
jr_lsof() { /bin/sleep 0.5; print -r -- "pid x"; exec /bin/sleep 3; }
kill() { print -r -- "$*" >> "$root/killed"; }
jr_lsof_limit=1
fresh_root
: > "$root/log"
jr_unused /etc/hosts
check "only a process id is ever killed" test ! -e "$root/killed"
unfunction kill
jr_lsof_limit=30

# zsh lowers a background job's priority by default, and prints an error where it may not.
jr_lsof() { [[ -o bg_nice ]] || : > "$root/no-nice"; return 1; }
fresh_root
: > "$root/log"
jr_unused /etc/hosts
check "the check does not run at a lowered priority" test -e "$root/no-nice"
functions -c jr_lsof_real jr_lsof

# Installer reads both streams to their end: a call that cannot be stopped must hold neither.
# `kill` does nothing here, as for a call the kernel will not let go of.
printf '%s\n' 'source "$1"; jr_lsof_limit=1; jr_lsof() { exec /bin/sleep 6; }' \
  'kill() { :; }; jr_unused /etc/hosts' > "$root/hang.zsh"
began=$SECONDS
zsh -f "$root/hang.zsh" "${HERE}/pkg-scripts/rename-lib.zsh" 2>&1 | cat > "$root/log"
check "a hung lsof keeps no reader of the output waiting" test $(( SECONDS - began )) -lt 5
jr_lsof_limit=30

beside
jr_lsof() { [[ ${argv[-1]} == "$root"/holding/* ]] && { print -u2 "lsof: broken"; return 1; }; return 1; }
run
check "lsof failing after the move: the app is back" is_app "$old"
check "lsof failing after the move is logged" logged "cannot tell .*, moved back"

# The old name is taken while the app is held: it is left held, never deleted.
beside
jr_lsof() {
  [[ ${argv[-1]} == "$root"/holding/* ]] || return 1
  mkdir "$old"
  print 4242
}
run
check "a put-back that fails: the app is kept in the holding folder" held_app
check "a put-back that fails is logged" logged "is running, left in ${root}/holding/"
check "a put-back that fails: no link is made" test -d "$old" -a ! -L "$old"
functions -c jr_lsof_real jr_lsof 2>/dev/null

fresh_root
make_app "$old"
make_app "$new"
chmod a-w "$root/Applications"
run
chmod u+w "$root/Applications"
check "an old copy that cannot move stays" is_app "$old"
check "an old copy that cannot move is logged" logged "could not move"

fresh_root
make_app "$old"
make_app "$new"
chflags uchg "$old/Contents/MacOS/JamfReports"
run
chflags -R nouchg "$root"
check "a delete that fails is logged" logged "could not delete"
check "a delete that fails still leaves the link" is_link_to "$old" Junco.app
run
check "a failed delete is finished by the next run" holding_is_empty
check "a finished delete is logged" logged "removed an old app left in"

beside
chflags uchg "$old/Contents/MacOS/JamfReports"
run
run
check "a delete that fails again is logged" logged "an old app is still held in"
chflags -R nouchg "$root"

# A restart during the delete leaves part of the copy, marked: nothing about it is checked again.
cut_short() {
  fresh_root
  make_app "$new"
  mkdir -p "$root/holding/junco.left/gone/Contents"
  chmod 700 "$root/holding/junco.left"  # as `mktemp -d` leaves it
  ln -s "$old/Contents/MacOS/JamfReports" "$link"
}
cut_short
run
check "a delete cut short is finished" holding_is_empty
check "a delete cut short before the links: old name" is_link_to "$old" Junco.app
check "a delete cut short before the links: command" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"

cut_short
ln -s Junco.app "$old"
run
check "a delete cut short after the links is finished" holding_is_empty
check "a delete cut short after the links: the link stays" is_link_to "$old" Junco.app

# The retry finds its target under the holding folder only, and only in one made as above.
cut_short
chmod 755 "$root/holding/junco.left"
run
check "a holding folder open to others is not deleted from" test -d "$root/holding/junco.left/gone"
check "it is logged as not the script's" logged "is not a folder this script made"

cut_short
mkdir "$root/outside"; print -r -- keep > "$root/outside/marker"
rm -r "$root/holding/junco.left/gone"
ln -s "$root/outside" "$root/holding/junco.left/gone"
run
check "a link in the holding folder is not deleted through" test -f "$root/outside/marker"

cut_short
rm -r "$root/holding/junco.left"
mkdir -p "$root/outside/gone"
ln -s "$root/outside" "$root/holding/junco.left"
run
check "a linked holding folder is not deleted from" test -d "$root/outside/gone"

fresh_root
make_app "$old"
ln -s "$root/nowhere" "$new"
run
check "a dangling link at the new name: the old app stays" is_app "$old"
check "a dangling link at the new name is untouched" is_link_to "$new" "$root/nowhere"
check "a dangling link at the new name is the reason" logged "something is already at"

refused() {  # <case> <identifier> <team>
  fresh_root
  make_app "$old" "$2" "$3"
  ln -s "$old/Contents/MacOS/JamfReports" "$link"
  run
  check "$1: the app is moved back" is_app "$old"
  check "$1: nothing new" absent "$new"
  check "$1: the command link is untouched" is_link_to "$link" "$old/Contents/MacOS/JamfReports"
  check "$1: nothing is left in the holding folder" holding_is_empty
  check "$1: the log gives codesign's exit" logged "codesign exit 3"
}
refused "another identifier" com.example.other "$TEAM"
refused "no team" com.tonyyo.jamfreports ""
refused "another team" com.tonyyo.jamfreports OTHERTEAM0

fresh_root
make_app "$old"
ln -s /usr/bin/true "$link"
run
check "a command link to another program stays" is_link_to "$link" /usr/bin/true
check "a command link to another program: no junco" absent "$junco_link"
check "a command link to another program: the skip is logged" skipped_as_not_ours

fresh_root
make_app "$old"
run
check "no command link: none is made" absent "$link"
check "no command link: no junco" absent "$junco_link"
check "no command link: no word of junco" no_junco_lines 0

fresh_root
make_app "$old"
ln -s "$root/Other.app/Contents/MacOS/JamfReports" "$link"
run
check "a command link into another bundle stays" \
  is_link_to "$link" "$root/Other.app/Contents/MacOS/JamfReports"
check "a command link into another bundle: no junco" absent "$junco_link"
check "a command link into another bundle: the skip is logged" skipped_as_not_ours

# Something takes the old name while the app is held: it is left where it is, never deleted.
fresh_root
make_app "$old" com.example.other
take_old_name=1
run
take_old_name=0
check "an old name taken again: the app is kept in the holding folder" held_app
check "an old name taken again is logged" logged "left in"

# A restart between the two moves leaves the app held and nothing at either name.
held_by_a_restart() {  # [identifier]
  fresh_root
  mkdir "$root/holding/junco.left"
  make_app "$root/holding/junco.left/app" "${1-com.tonyyo.jamfreports}"
  ln -s "$old/Contents/MacOS/JamfReports" "$link"
}

held_by_a_restart
run
check "an interrupted rename is finished" is_app "$new"
check "an interrupted rename: a link is left at the old name" is_link_to "$old" Junco.app
check "an interrupted rename: the command link follows" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"
check "an interrupted rename: nothing is left in the holding folder" holding_is_empty
check "an interrupted rename is logged" logged "interrupted run"

# Each guard of the finisher by its own case.
renamed_then_restarted_early() { fresh_root; make_app "$new"; mkdir "$root/holding/junco.left"; }
renamed_then_restarted_early
ln -s Junco.app "$old"
run
check "an empty holding folder goes while the old name is there" holding_is_empty

held_by_a_restart
run /Volumes/Other
check "another volume: nothing is recovered" held_app
check "another volume: nothing at the new name" absent "$new"

renamed_then_restarted_early
# Another app, which the removal leaves: ours would be removed and re-linked by that step.
make_app "$old" com.example.other
ln -s "$old/Contents/MacOS/JamfReports" "$link"
run
check "an app at the old name: no links are redone" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"

held_by_a_restart
mv "$root/holding/junco.left/app" "$root/real.app"
ln -s "$root/real.app" "$root/holding/junco.left/app"
run
check "a linked held app is not put back" absent "$old"

renamed_then_restarted_early
mv "$new" "$root/real.app"
ln -s "$root/real.app" "$new"
run
check "a linked app at the new name gets no links" absent "$old"

held_by_a_restart
mkdir "$root/holding/junco.a"
make_app "$root/holding/junco.a/app" com.example.other
run
check "a held app that is not ours does not stop the search" is_app "$new"

held_by_a_restart com.example.other
run
check "a held app that is not ours stays held" held_app
check "a held app that is not ours: nothing at the old name" absent "$old"
check "a held app that is not ours: it is logged" logged "holding folder is left"

# The held app goes back to its own name whatever is at the new one.
held_by_a_restart
make_app "$new" com.example.other
run
check "a held app goes back beside another app" is_app "$old"
check "another app at the new name is left" is_app "$new"

held_by_a_restart
make_app "$new"
run
check "an interrupted removal is finished" is_link_to "$old" Junco.app
check "an interrupted removal: nothing is left held" holding_is_empty
check "an interrupted removal: the command link follows" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"

held_by_a_restart
make_app "$old"
run
check "an app at the old name too: the held one stays" held_app
check "an app at the old name too: it is logged" logged "holding folder is left"

renamed_then_restarted_early
ln -s "$root/nowhere" "$old"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
run
check "a dangling link at the old name: no links are redone" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"

held_by_a_restart
ln -s "$root/nowhere" "$new"
run
check "a dangling link at the new name: the held one goes back" is_app "$old"
check "a dangling link at the new name: it is untouched" is_link_to "$new" "$root/nowhere"

# A restart after the rename and before the links: the app is at the new name and the run's
# holding folder is still there, empty.
renamed_then_restarted() {  # [identifier]
  fresh_root
  make_app "$new" "${1-com.tonyyo.jamfreports}"
  mkdir "$root/holding/junco.left"
  ln -s "$old/Contents/MacOS/JamfReports" "$link"
}

renamed_then_restarted
run
check "the links of an interrupted rename are made: old name" is_link_to "$old" Junco.app
check "the links of an interrupted rename are made: command" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"
check "the links of an interrupted rename: nothing is left held" holding_is_empty
check "the links of an interrupted rename: junco is added" \
  is_link_to "$junco_link" "$new/Contents/MacOS/Junco"

renamed_then_restarted com.example.other
run
check "an app that is not ours gets no link" absent "$old"
check "an app that is not ours: the command link stays" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"

renamed_then_restarted
: > "$root/holding/junco.left/.left"
run
check "a holding folder with anything in it is not an empty one" absent "$old"

# No holding folder left behind: the app removed the old name itself, and it stays removed.
fresh_root
make_app "$new"
run
check "a later install makes no link at the old name" absent "$old"

# A link swapped in for the app must not become the new name: the package would then install
# through it.
fresh_root
make_app "$old"
swap_for_link=1
run
swap_for_link=0
check "a link swapped in: it is moved back" is_link_to "$old" "$root/real.app"
check "a link swapped in: nothing new" absent "$new"
check "a link swapped in is logged" logged "not an app folder"

# `mv` moves into a folder that appeared at the new name, and renames over a link unless told
# not to follow it.
fresh_root
make_app "$old"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
take_new_name=folder
run
take_new_name=""
check "a folder appearing at the new name: the app is back" is_app "$old"
check "a folder appearing at the new name: the command link stays" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"
check "a folder appearing at the new name is logged" logged "appeared at"
check "a folder appearing at the new name: no junco" absent "$junco_link"

fresh_root
make_app "$old"
mkdir "$root/elsewhere"
take_new_name=link
run
take_new_name=""
check "a link appearing at the new name: the app is back" is_app "$old"
check "a link appearing at the new name is not followed" absent "$root/elsewhere/app"
check "a link appearing at the new name is logged" logged "could not rename"

fresh_root
make_app "$old"
take_old_after_rename=1
run
take_old_after_rename=0
check "an old name taken after the rename: the app is renamed" is_app "$new"
check "an old name taken after the rename: no link is put inside it" absent "$old/Junco.app"
check "an old name taken after the rename is logged" logged "no link left"
check "an old name taken after the rename: the holding folder is kept" holding_is_kept
run
check "a later install drops the empty holding folder" holding_is_empty

# No link after a rename, and the old name still free: the app goes back, so the runs naming it
# start and the payload installs beside it.
fresh_root
make_app "$old"
print -r -- mine > "$old/marker"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
# Only the link at the old name fails, so a re-point of the command link would still happen.
function /bin/ln { [[ ${argv[-1]} == $old ]] && return 1; command /bin/ln "$@"; }
run
unfunction /bin/ln
check "a rename with no link: the old app is back" is_app "$old"
check "a rename with no link: it is the same app" test "$(<"$old/marker")" = mine
check "a rename with no link: nothing is at the new name" absent "$new"
check "a rename with no link: nothing is held" holding_is_empty
check "a rename with no link: the command link still reads the old path" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"
check "a rename with no link is logged" logged "no link left, moved back to ${old}"
check "a rename with no link: no junco" absent "$junco_link"

# The move back fails too: the app stays at the new name, the command link follows it, and the
# empty holding folder is the sign the next install reads.
fresh_root
make_app "$old"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
function /bin/ln { [[ ${argv[-1]} == $old ]] && return 1; command /bin/ln "$@"; }
function /bin/mv { [[ ${argv[-1]} == $old ]] && return 1; command /bin/mv "$@"; }
run
unfunction /bin/mv
check "no link and no move back: the app is at the new name" is_app "$new"
check "no link and no move back: the old name is free" absent "$old"
check "no link and no move back: the command link follows the app" \
  is_link_to "$link" "$new/Contents/MacOS/JamfReports"
check "no link and no move back is logged" logged "no link left, left in ${new}"
check "no link and no move back: junco is added" \
  is_link_to "$junco_link" "$new/Contents/MacOS/Junco"
check "no link and no move back: the holding folder is kept" holding_is_kept
# Twice running still leaves the sign that a third install reads.
run
unfunction /bin/ln
check "two links that fail: the holding folder is kept" holding_is_kept
run
check "a third install makes the link" is_link_to "$old" Junco.app
check "a third install: nothing is left held" holding_is_empty

# Something else takes the new name before the move back: it stays where it is.
for swapped in folder link; do
  fresh_root
  make_app "$old"
  function /bin/ln {
    [[ ${argv[-1]} == $old ]] || { command /bin/ln "$@"; return; }
    /bin/mv "$new" "$root/aside"
    if [[ $swapped == folder ]]; then mkdir "$new"; else command /bin/ln -s "$root/aside" "$new"; fi
    return 1
  }
  run
  unfunction /bin/ln
  check "a ${swapped} at the new name is not moved to the old one" absent "$old"
  check "a ${swapped} at the new name is logged" logged "no longer our app at ${new}, left"
done

# A folder takes the old name between the look and the move back: the app returns to the new one.
fresh_root
make_app "$old"
function /bin/ln { [[ ${argv[-1]} == $old ]] && return 1; command /bin/ln "$@"; }
function /bin/mv { [[ ${argv[-1]} == $old ]] && mkdir "$old"; command /bin/mv "$@"; }
run
unfunction /bin/ln /bin/mv
check "a folder taking the old name: the app is at the new name" is_app "$new"
check "a folder taking the old name: nothing is inside it" absent "$old/Junco.app"
check "a folder taking the old name is logged" logged "something appeared at ${old}, left in"

# Only what the script itself moved is moved back: the folder below stays where it is each time.
with_folder() { mkdir -p "$1/app"; print -r -- keep > "$1/app/marker"; }

fresh_root
make_app "$old" com.example.other
with_folder "$old"
run
check "only what was moved goes back, 1: the folder stays" test -f "$old/app/marker"
check "only what was moved goes back, 1: nothing is held" holding_is_empty

fresh_root
make_app "$old"
with_folder "$old"
swap_for_link=1
run
swap_for_link=0
check "only what was moved goes back, 2: the folder stays" test -f "$root/real.app/app/marker"
check "only what was moved goes back, 2: nothing is held" holding_is_empty

fresh_root
make_app "$old"
with_folder "$root/other"
function /bin/mv {
  command /bin/mv "$@" || return
  [[ ${argv[-1]} == $new ]] || return 0
  command /bin/mv "$new" "$root/aside" && command /bin/ln -s "$root/other" "$new"
}
run
unfunction /bin/mv
check "only what was moved goes back, 3: the folder stays" test -f "$root/other/app/marker"
check "only what was moved goes back, 3: nothing is held" holding_is_empty

fresh_root
make_app "$old" com.example.other
mkdir "$root/other"
function /bin/mv {
  command /bin/mv "$@" || return
  [[ ${argv[-1]} == $old ]] || return 0
  command /bin/mv "$old" "$root/other/app" && command /bin/ln -s "$root/other" "$old"
}
run
unfunction /bin/mv
check "only what was moved goes back, 4: the folder stays" test -d "$root/other/app"
check "only what was moved goes back, 4: nothing is held" holding_is_empty

fresh_root
make_app "$old"
mkdir "$root/other"
function /bin/mv {
  command /bin/mv "$@" || return
  [[ ${argv[-1]} == $new ]] || return 0
  command /bin/mv "$new" "$root/other/app" && command /bin/ln -s "$root/other" "$new"
}
run
unfunction /bin/mv
check "only what was moved goes back, 5: the folder stays" test -d "$root/other/app"
check "only what was moved goes back, 5: nothing is held" holding_is_empty

renamed_then_restarted
function /bin/ln { return 1; }
run
unfunction /bin/ln
check "a finished rename with no link: the holding folder is kept" holding_is_kept

fresh_root
run
check "nothing installed: nothing appears" absent "$new"

# `junco` is added beside a command link of our 2.x app, and nowhere else.
linked() { fresh_root; make_app "$old"; ln -s "$old/Contents/MacOS/JamfReports" "$link"; }
beside_linked() { beside; ln -s "$old/Contents/MacOS/JamfReports" "$link"; }
junco_is_ours() { is_link_to "$junco_link" "$new/Contents/MacOS/Junco"; }
junco_lines() { [[ $(grep -c -- "$junco_link" "$root/log") == "$1" ]]; }
follows() { is_link_to "$link" "$new/Contents/MacOS/JamfReports"; }

# The old app is kept and still answers for `jamf-reports`: no `junco`.
beside_linked
exec {in_use}< "$old/Contents/MacOS/JamfReports"
run
exec {in_use}<&-
check "an old copy in use: no junco" absent "$junco_link"
beside_linked
jr_lsof() { [[ ${argv[-1]} == "$root"/holding/* ]] && { print 4242; return 0; }; return 1; }
run
functions -c jr_lsof_real jr_lsof
check "a run that starts during the move: no junco" absent "$junco_link"
linked
make_app "$new" com.example.other
run
check "another app at the new name: no junco" absent "$junco_link"
fresh_root
make_app "$old" com.example.other
ln -s "$old/Contents/MacOS/JamfReports" "$link"
run
check "an old app that is not ours: no junco" absent "$junco_link"
linked
chmod a-w "$root/Applications"
run
chmod u+w "$root/Applications"
check "a move that fails: no junco" absent "$junco_link"

beside
ln -s "$new/Contents/MacOS/JamfReports" "$link"
run
check "a command link already on the new app adds nothing" absent "$junco_link"
check "a command link already on the new app: the skip is logged" skipped_as_not_ours

linked
ln -s "$new/Contents/MacOS/Junco" "$junco_link"
run
check "junco already ours is left" junco_is_ours
check "junco already ours is not mentioned" junco_lines 0
check "junco already ours: the command link follows" follows

# Something else has the name. The write is recorded: `ln` would refuse most of these by itself.
for taken in file folder link dangling; do
  linked
  case $taken in
    file) print -r -- mine > "$junco_link" ;;
    folder) mkdir "$junco_link" ;;
    link) ln -s /usr/bin/true "$junco_link" ;;
    dangling) ln -s "$root/nowhere" "$junco_link" ;;
  esac
  function /bin/ln { [[ ${argv[-1]} == */junco ]] && : >> "$root/asked"; command /bin/ln "$@"; }
  run
  unfunction /bin/ln
  check "a ${taken} at junco: no write is tried" test ! -e "$root/asked"
  check "a ${taken} at junco is logged as in use" logged "${junco_link} is in use, left"
  check "a ${taken} at junco: the command link follows" follows
  case $taken in
    file) check "a file at junco is unchanged" test "$(<"$junco_link")" = mine ;;
    folder) check "a folder at junco stays empty" test -d "$junco_link" -a -z "$(ls -A "$junco_link")" ;;
    link) check "a link at junco is unchanged" is_link_to "$junco_link" /usr/bin/true ;;
    dangling) check "a dangling link at junco is unchanged" is_link_to "$junco_link" "$root/nowhere" ;;
  esac
done

# Either folder above the command writable by group or others.
for open in "g+w bin" "o+w bin" "g+w ." "o+w ."; do
  linked
  chmod ${open% *} "$root/${open#* }"
  run
  check "${open}: no junco" absent "$junco_link"
  check "${open} is logged" logged "is not only root's, no ${junco_link}"
  check "${open}: the command link follows" follows
done

linked
mv "$root/bin" "$root/real-bin"
ln -s real-bin "$root/bin"
run
check "a linked command folder: no junco" absent "$root/real-bin/junco"
check "a linked command folder is logged" logged "is not only root's, no ${junco_link}"

linked
mkdir -p "$root/real/bin"
chmod 755 "$root/real" "$root/real/bin"
mv "$link" "$root/real/bin/jamf-reports"
ln -s real "$root/alias"
link="$root/alias/bin/jamf-reports"
junco_link="$root/alias/bin/junco"
run
check "a linked folder above the command folder: no junco" absent "$junco_link"
check "a linked folder above is logged" logged "is not only root's, no ${junco_link}"

# A folder of another account. The write only records: nothing may reach /usr/bin.
if (( EUID )); then
  fresh_root
  function /bin/ln { : >> "$root/asked"; }
  jr_add_command /usr/bin/jamf-reports "$new" > "$root/log" 2>&1
  check "another account's folder: status 0" test $? -eq 0
  unfunction /bin/ln
  check "another account's folder: no write is tried" test ! -e "$root/asked"
  check "another account's folder is logged" logged "is not only root's, no /usr/bin/junco"
fi

# A write that goes wrong is one line, and the command link is still re-pointed.
linked
function /bin/ln { [[ ${argv[-1]} == */junco ]] && return 1; command /bin/ln "$@"; }
run
unfunction /bin/ln
check "a write of junco that fails is logged" logged "could not add ${junco_link}"
check "a write of junco that fails is one line" junco_lines 1
check "a write of junco that fails: the command link follows" follows
check "a write of junco that fails: the app is renamed" is_app "$new"

linked
function /bin/ln { [[ ${argv[-1]} == */junco ]] && mkdir "${argv[-1]}"; command /bin/ln "$@"; }
run
unfunction /bin/ln
check "a folder appearing at junco is not reported as added" logged "could not add ${junco_link}"

linked
mkdir "$root/other"
function /bin/ln {
  [[ ${argv[-1]} == */junco ]] && command /bin/ln -s "$root/other" "${argv[-1]}"
  command /bin/ln "$@"
}
run
unfunction /bin/ln
check "a link to a folder appearing at junco is not followed" absent "$root/other/Junco"
check "a link to a folder appearing at junco is logged" logged "could not add ${junco_link}"

# With the old app gone, a `jamf-reports` link that has no `junco` beside it is told why.
old_app_gone() {
  fresh_root
  make_app "$new"
  ln -s "$old/Contents/MacOS/JamfReports" "$link"
}
old_app_gone
run
check "old app gone: the skip is logged" \
  logged "no junco added beside ${link}: no app folder at ${old}"
check "old app gone: one line" no_junco_lines 1
check "old app gone: no junco" absent "$junco_link"
old_app_gone
rm "$link"
print -r -- mine > "$link"
run
check "a file at jamf-reports: no word of junco" no_junco_lines 0
for taken in file dangling; do
  old_app_gone
  case $taken in
    file) print -r -- mine > "$junco_link" ;;
    dangling) ln -s "$root/nowhere" "$junco_link" ;;
  esac
  run
  check "old app gone, a ${taken} at junco: no word of junco" no_junco_lines 0
done

# The finisher has its say about `junco`; the look for the old app after it adds none.
renamed_then_restarted_early
ln -s /usr/bin/true "$link"
run
check "a finished run, a link not ours: the skip is logged" skipped_as_not_ours
check "a finished run, a link not ours: one line" no_junco_lines 1

renamed_then_restarted_early
ln -s "$old/Contents/MacOS/JamfReports" "$link"
chmod g+w "$root/bin"
run
check "a finished run, an open folder: the folder is the reason" \
  logged "is not only root's, no ${junco_link}"
check "a finished run, an open folder: no second reason" no_junco_lines 0

# A mode that cannot be read is its own reason, and nothing is written.
linked
function /usr/bin/stat {
  [[ $# == 3 && $2 == '%Lp' && $3 == "$root/bin" ]] && return 1
  command /usr/bin/stat "$@"
}
function /bin/ln { [[ ${argv[-1]} == */junco ]] && : >> "$root/asked"; command /bin/ln "$@"; }
run
unfunction /usr/bin/stat /bin/ln
check "an unreadable mode is the reason" \
  logged "cannot read the mode of ${root}/bin, no ${junco_link}"
check "an unreadable mode: no write is tried" test ! -e "$root/asked"
check "an unreadable mode: the command link follows" follows

# A folder at the old name when the link is made: no link is there, so none is reported.
folder_at_the_old_name() {
  function /bin/ln { [[ ${argv[-1]} == "$old" ]] && mkdir "$old"; command /bin/ln "$@"; }
  run
  unfunction /bin/ln
}
linked
folder_at_the_old_name
check "a folder at the old name is not logged as a link" logged "no link left at ${old}"
check "a folder at the old name: the holding folder is kept" holding_is_kept
mv "$old" "$root/aside"
run
check "a folder at the old name, moved away: the next install links" is_link_to "$old" Junco.app
beside_linked
folder_at_the_old_name
check "a folder at the old name: the old copy is not deleted" held_app
mv "$old" "$root/aside"
run
check "a folder at the old name, old copy held: the next install links" \
  is_link_to "$old" Junco.app
check "a folder at the old name, old copy held: nothing is left held" holding_is_empty

# A stop after the add and before the re-point, on the route that removes an old copy.
added_then_stopped() {
  held_by_a_restart
  make_app "$new"
  ln -s "$new/Contents/MacOS/Junco" "$junco_link"
}
added_then_stopped
run
check "a rerun after a stop finishes the removal" follows
check "a rerun after a stop: junco stays" junco_is_ours
check "a rerun after a stop says nothing of junco" junco_lines 0

# The same stop, then a run of the old copy: it goes back and is kept, so the names differ.
added_then_stopped
jr_lsof() { print 4242; }
run
functions -c jr_lsof_real jr_lsof
check "stopped then in use: the old app is kept" is_app "$old"
check "stopped then in use: jamf-reports runs the old app" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"
check "stopped then in use: junco runs the new one" junco_is_ours

# The same stop on the rename route: the old name is a link by then, and a rerun changes nothing.
fresh_root
make_app "$new"
ln -s Junco.app "$old"
ln -s "$old/Contents/MacOS/JamfReports" "$link"
ln -s "$new/Contents/MacOS/Junco" "$junco_link"
run
check "a rerun on the rename route leaves the command link" \
  is_link_to "$link" "$old/Contents/MacOS/JamfReports"
check "a rerun on the rename route leaves junco" junco_is_ours

# The script itself, beside a library that only prints what it is given: the target volume
# is Installer's third argument, and the paths are the ones the app knows.
fresh_root
cp "${HERE}/pkg-scripts/preinstall" "$root/preinstall"
print -r -- 'jr_rename_old() { print -rl -- "$@" }' > "$root/rename-lib.zsh"
zsh -f "$root/preinstall" pkg /Applications /Volumes/Other > "$root/log" 2>&1
check "the script exits 0" test $? -eq 0
expected=(/Volumes/Other /Applications/JamfReports.app /Applications/Junco.app
  /usr/local/bin/jamf-reports /private/var/root @TEAM_ID@)
check "the script passes the volume and the paths" test "$(<"$root/log")" = "$(print -rl -- "${expected[@]}")"

# A script that failed would mark the whole install failed.
fresh_root
cp "${HERE}/pkg-scripts/preinstall" "$root/preinstall"
zsh -f "$root/preinstall" pkg /Applications / > "$root/log" 2>&1
check "a missing library: the script exits 0" test $? -eq 0
check "a missing library is logged" logged "library missing"

# With --known-bad this check must fail: a run that passes with it has stopped checking.
[[ "${1:-}" == --known-bad ]] && check "known bad case (--known-bad)" false

if (( failures )); then
  print -r -- "test-preinstall: ${failures} failed"
  exit 1
fi
print -r -- "test-preinstall: ok"
