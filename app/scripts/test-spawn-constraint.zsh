#!/bin/zsh
# Tests for scripts/lib/spawn-constraint.zsh against a copy of the tick plist and a scratch
# bundle signed ad hoc. Needs macOS (plutil, codesign); nothing is installed or registered.
#
# Usage: zsh app/scripts/test-spawn-constraint.zsh   (works from any directory)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source-path=SCRIPTDIR source=lib/spawn-constraint.zsh
source "${SCRIPT_DIR}/lib/spawn-constraint.zsh"
# shellcheck source-path=SCRIPTDIR source=lib/bundle-layout.zsh
source "${SCRIPT_DIR}/lib/bundle-layout.zsh"

passed=0
failed=0
expect() {
  if [[ "$3" == "$2" ]]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'FAIL  %s\n      expected: [%s]\n      actual:   [%s]\n' "$1" "$2" "$3"
  fi
}

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT
src="${APP_DIR}/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist"
plist="${work}/tick.plist"

expect "team from a Developer ID subject" "ABCDE12345" \
  "$(jr_team_id_from_subject 'UID=ABCDE12345,CN=Developer ID Application: A B (ABCDE12345),OU=ABCDE12345,O=A B,C=US')"
expect "team from a multiline subject" "ABCDE12345" \
  "$(jr_team_id_from_subject 'subject= /UID=X/CN=n/OU=ABCDE12345/O=o/C=US')"
expect "no OU, no team" "" "$(jr_team_id_from_subject 'CN=nobody,O=o')"
# The caller runs `set -euo pipefail`; an identity the keychain does not hold must still fall
# back to the trailing "(TEAMID)" in its name instead of ending the build with no message.
expect "unknown identity under set -e falls back to the name" "ABCDE12345" \
  "$(zsh -c 'set -euo pipefail; source "$1"; jr_identity_team_id "Developer ID Application: Nobody Here (ABCDE12345)"' \
    _ "${SCRIPT_DIR}/lib/spawn-constraint.zsh" 2>/dev/null)"
expect "unknown identity with no team in its name prints nothing and succeeds" "0:" \
  "$(zsh -c 'set -euo pipefail; source "$1"; t="$(jr_identity_team_id "NoSuchIdentity")"; echo "0:$t"' \
    _ "${SCRIPT_DIR}/lib/spawn-constraint.zsh" 2>/dev/null)"

cp "$src" "$plist"
jr_add_spawn_constraint "$plist" ABCDE12345 com.tonyyo.jamfreports
expect "lints" "0" "$(plutil -lint "$plist" >/dev/null 2>&1; echo $?)"
expect "team key" "ABCDE12345" "$(plutil -extract SpawnConstraint.team-identifier raw -o - "$plist")"
expect "identifier key" "com.tonyyo.jamfreports" \
  "$(plutil -extract SpawnConstraint.signing-identifier raw -o - "$plist")"
expect "Label kept" "com.github.tonyyo11.jamf-reports-community.tick" \
  "$(plutil -extract Label raw -o - "$plist")"
expect "BundleProgram kept" "Contents/MacOS/Junco" \
  "$(plutil -extract BundleProgram raw -o - "$plist")"
jr_add_spawn_constraint "$plist" ZZZZZ99999 com.example.other
expect "second call replaces" "ZZZZZ99999" "$(plutil -extract SpawnConstraint.team-identifier raw -o - "$plist")"

expect "short team ID refused" "1" "$(jr_add_spawn_constraint "$plist" ABC com.x 2>/dev/null; echo $?)"
expect "lowercase team ID refused" "1" "$(jr_add_spawn_constraint "$plist" abcde12345 com.x 2>/dev/null; echo $?)"
expect "identifier with a quote refused" "1" \
  "$(jr_add_spawn_constraint "$plist" ABCDE12345 'a"b' 2>/dev/null; echo $?)"
expect "missing plist refused" "1" \
  "$(jr_add_spawn_constraint "${work}/none.plist" ABCDE12345 com.x 2>/dev/null; echo $?)"

# An ad-hoc bundle has no team: a constrained plist must fail "required", an unconstrained
# one must fail "required" too (nothing to enforce) and pass "none".
app="${work}/T.app"
mkdir -p "${app}/Contents/MacOS" "${app}/Contents/Library/LaunchAgents"
cp /bin/echo "${app}/Contents/MacOS/Junco"
ln -s Junco "${app}/Contents/MacOS/JamfReports"
cat > "${app}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.t</string>
<key>CFBundleExecutable</key><string>Junco</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
tickplist="${app}/Contents/Library/LaunchAgents/$(basename "$src")"
verify() { jr_verify_spawn_constraint "$app" "$1" >/dev/null 2>&1; echo $?; }

expect "no tick plist fails required" "1" "$(verify required)"
expect "no tick plist fails none" "1" "$(verify none)"
cp "$src" "$tickplist"
codesign --force --sign - "$app" >/dev/null 2>&1
expect "unconstrained passes none" "0" "$(verify none)"
expect "unconstrained fails required" "1" "$(verify required)"
expect "bad mode refused" "1" "$(verify maybe)"
jr_add_spawn_constraint "$tickplist" ABCDE12345 com.example.t
expect "constrained fails none" "1" "$(verify none)"
expect "constrained ad-hoc bundle fails required" "1" "$(verify required)"

# The program layout: each way a bundle can get it wrong is refused.
cp "$src" "$tickplist"
layout() { jr_verify_layout "$app" >/dev/null 2>&1; echo $?; }
macos="${app}/Contents/MacOS"
expect "layout as built" "0" "$(layout)"
mv "$macos/Junco" "${work}/Junco.kept"
expect "layout with no program" "1" "$(layout)"
mv "${work}/Junco.kept" "$macos/Junco"
rm "$macos/JamfReports"
expect "layout with no link" "1" "$(layout)"
ln -s /bin/echo "$macos/JamfReports"
expect "layout with a link elsewhere" "1" "$(layout)"
rm "$macos/JamfReports"
cp /bin/echo "$macos/JamfReports"
expect "layout with a second program for the link" "1" "$(layout)"
rm "$macos/JamfReports"
mv "$macos/Junco" "$macos/real"
ln -s real "$macos/Junco"
ln -s Junco "$macos/JamfReports"
expect "layout with a link for the program" "1" "$(layout)"
rm "$macos/Junco"
mv "$macos/real" "$macos/Junco"
expect "layout restored" "0" "$(layout)"
plutil -replace CFBundleExecutable -string JamfReports "${app}/Contents/Info.plist"
expect "layout with the old name in Info.plist" "1" "$(layout)"
plutil -replace CFBundleExecutable -string Junco "${app}/Contents/Info.plist"
plutil -replace BundleProgram -string Contents/MacOS/JamfReports "$tickplist"
expect "layout with the old path in the tick plist" "1" "$(layout)"
cp "$src" "$tickplist"
plutil -replace ProgramArguments.0 -string JamfReports "$tickplist"
expect "layout with the old name in the tick arguments" "1" "$(layout)"

# The seal covers the link: a copy that turns it into a file does not verify.
seal() { jr_verify_seal "$1" >/dev/null 2>&1; echo $?; }
codesign --force --sign - "$app" >/dev/null 2>&1
expect "seal as signed" "0" "$(seal "$app")"
cp -R "$app" "${work}/Plain.app"
expect "seal of a plain copy" "0" "$(seal "${work}/Plain.app")"
cp -R -L "$app" "${work}/Deref.app"
deref="${work}/Deref.app/Contents/MacOS/JamfReports"
expect "the other copy holds a file for the link" "yes" \
  "$([ -f "$deref" ] && [ ! -L "$deref" ] && echo yes || echo no)"
expect "seal of a copy with the link turned into a file" "1" "$(seal "${work}/Deref.app")"

# With --known-bad this check must fail: a run that passes with it has stopped checking.
[[ "${1:-}" == --known-bad ]] && expect "known bad case (--known-bad)" 0 1

printf '%d passed, %d failed\n' "$passed" "$failed"
(( failed == 0 ))
