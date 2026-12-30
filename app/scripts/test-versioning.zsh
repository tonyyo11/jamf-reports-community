#!/bin/zsh
# Behavioural tests for scripts/lib/versioning.zsh: the release channel, build
# number and artifact names that build-app.sh, build-pkg.sh and package-dmg.sh
# share. Needs only zsh and git (no Xcode, no macOS), so CI runs it on every
# push from the ubuntu shellcheck job.
#
# Usage: zsh app/scripts/test-versioning.zsh   (works from any directory)
# Prints each failing check and a summary; exits 1 if any check fails.

# No -e: a failing check is counted and reported instead of ending the run.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source-path=SCRIPTDIR source=lib/versioning.zsh
source "${SCRIPT_DIR}/lib/versioning.zsh"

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

# verdict <command...>: prints "accept" when the command succeeds, else "reject".
verdict() {
  if "$@" >/dev/null 2>&1; then
    printf 'accept\n'
  else
    printf 'reject\n'
  fi
}

# --- Release channel: only exactly "1" makes a release -------------------------
# channel_row <RELEASE value> <expected channel>
channel_row() { expect "jr_release_channel '$1'" "$2" "$(jr_release_channel "$1")"; }
channel_row 1 release
channel_row 0 beta
channel_row "" beta
channel_row true beta
channel_row yes beta
channel_row TRUE beta
channel_row 01 beta
channel_row " 1" beta
channel_row release beta
expect "jr_release_channel with no argument" beta "$(jr_release_channel)"
# build-app.sh passes "${RELEASE:-0}", so an unset RELEASE is a beta build.
expect "RELEASE unset" beta "$(unset RELEASE; jr_release_channel "${RELEASE:-0}")"

# --- RELEASE_CHANNEL for release.sh: the RELEASE value each channel builds with --
# flag_row <channel> <expected flag>
flag_row() { expect "jr_release_flag '$1'" "$2" "$(jr_release_flag "$1" 2>/dev/null)"; }
flag_row release 1
flag_row beta 0
# Anything else stops the pipeline instead of building a release (or a beta) by guess.
for bad_channel in "" Release BETA rc 1 0 true; do
  expect "jr_release_flag '$bad_channel' is rejected" reject "$(verdict jr_release_flag "$bad_channel")"
done
expect "jr_release_flag with no argument is rejected" reject "$(verdict jr_release_flag)"
# The orchestrator's chain: RELEASE_CHANNEL -> RELEASE -> JRReleaseChannel -> artifact name.
expect "RELEASE_CHANNEL=beta builds as a beta" beta \
  "$(jr_release_channel "$(jr_release_flag beta)")"
expect "RELEASE_CHANNEL=release builds as a release" release \
  "$(jr_release_channel "$(jr_release_flag release)")"
expect "RELEASE_CHANNEL=beta names the DMG X.Y.Z-beta<build>" \
  /tmp/app/build/Junco-3.0.0-beta812.dmg \
  "$(jr_artifact_path /tmp/app/build 3.0.0 812 "$(jr_release_channel "$(jr_release_flag beta)")" dmg)"
expect "RELEASE_CHANNEL=release names the DMG X.Y.Z" /tmp/app/build/Junco-3.0.0.dmg \
  "$(jr_artifact_path /tmp/app/build 3.0.0 812 "$(jr_release_channel "$(jr_release_flag release)")" dmg)"

# --- Build number: BUILD_NUMBER, else the git commit count, else 0 -------------
tmp_root="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp_root"' EXIT
# Git must look only at the repositories made here, whatever the caller exported.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# Git with no identity (CI runners have none) and no commit signing (a
# developer's global config may require it).
tgit() {
  git -c user.name=versioning-test -c user.email=versioning-test@example.com \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}

repo="${tmp_root}/repo"
empty_repo="${tmp_root}/empty-repo"
plain_dir="${tmp_root}/plain"
mkdir -p "$repo" "$empty_repo" "$plain_dir"
tgit -C "$repo" init -q
for n in 1 2 3; do
  tgit -C "$repo" commit -q --allow-empty -m "commit $n"
done
tgit -C "$empty_repo" init -q

# build_number_in <dir> [BUILD_NUMBER value]: jr_build_number run in <dir>, with
# BUILD_NUMBER set to the value when one is given and unset otherwise.
build_number_in() {
  (
    cd "$1" || exit 1
    unset BUILD_NUMBER
    if (( $# > 1 )); then
      export BUILD_NUMBER="$2"
    fi
    # Stop git searching above the temp dir for a repository.
    export GIT_CEILING_DIRECTORIES="$tmp_root"
    jr_build_number
  )
}
expect "BUILD_NUMBER unset: commit count" 3 "$(build_number_in "$repo")"
expect "BUILD_NUMBER empty: commit count" 3 "$(build_number_in "$repo" "")"
expect "BUILD_NUMBER=4242 overrides the count" 4242 "$(build_number_in "$repo" 4242)"
expect "BUILD_NUMBER=0 is honoured" 0 "$(build_number_in "$repo" 0)"
expect "repository with no commits: 0" 0 "$(build_number_in "$empty_repo")"
expect "outside any repository: 0" 0 "$(build_number_in "$plain_dir")"
expect "outside any repository, BUILD_NUMBER=77" 77 "$(build_number_in "$plain_dir" 77)"

# A shallow clone counts only the commits it fetched, so its "build number" would
# repeat across builds. jr_build_number refuses it and names the fix.
shallow="${tmp_root}/shallow"
tgit clone -q --depth 1 "file://${repo}" "$shallow"
expect "the test clone is shallow" true \
  "$(git -C "$shallow" rev-parse --is-shallow-repository)"
expect "shallow clone: no build number" "" "$(build_number_in "$shallow" 2>/dev/null)"
expect "shallow clone: rejected" reject "$(verdict build_number_in "$shallow")"
shallow_msg="$(build_number_in "$shallow" 2>&1 >/dev/null)"
expect "shallow clone: message names git fetch --unshallow" yes \
  "$([[ "$shallow_msg" == *"git fetch --unshallow"* ]] && echo yes || echo no)"
expect "shallow clone: message names BUILD_NUMBER" yes \
  "$([[ "$shallow_msg" == *BUILD_NUMBER* ]] && echo yes || echo no)"
expect "shallow clone, BUILD_NUMBER=4242 is honoured" 4242 "$(build_number_in "$shallow" 4242)"
git -C "$shallow" fetch -q --unshallow
expect "unshallowed clone: full commit count" 3 "$(build_number_in "$shallow")"

# --- Validators ----------------------------------------------------------------
# marketing_row <value> <accept|reject>
marketing_row() {
  expect "marketing version '$1'" "$2" "$(verdict jr_is_valid_marketing_version "$1")"
}
marketing_row 2.8.0 accept
marketing_row 10.12.3 accept
marketing_row 2.8 accept          # build-pkg.sh has always taken N.N
marketing_row 2.8.0-beta1 reject
marketing_row 2.8.0-beta812 reject
marketing_row v2.8.0 reject
marketing_row 2.8.0.1 reject
marketing_row 2 reject
marketing_row 2.8. reject
marketing_row "" reject
marketing_row " 2.8.0" reject
marketing_row "2.8.0 " reject
marketing_row 2x8 reject          # an inline \. in zsh matched any character
marketing_row 2x8x0 reject

# build_row <value> <accept|reject>
build_row() { expect "build number '$1'" "$2" "$(verdict jr_is_valid_build_number "$1")"; }
build_row 812 accept
build_row 0 accept
build_row "" reject
build_row abc reject
build_row 812a reject
build_row 8.1 reject
build_row 2.8.0 reject
build_row -1 reject
build_row " 812" reject

# --- Artifact version and names ------------------------------------------------
# version_row <expected> <marketing-version> <build> <channel>
version_row() {
  expect "jr_artifact_version $2 $3 '$4'" "$1" "$(jr_artifact_version "$2" "$3" "$4")"
}
version_row 2.8.0-beta812 2.8.0 812 beta
version_row 2.8.0 2.8.0 812 release
version_row 2.8.0-beta812 2.8.0 812 ""

# name_row <expected> <marketing-version> <build> <channel> <extension>
name_row() {
  expect "jr_artifact_name $2 $3 '$4' $5" "$1" "$(jr_artifact_name "$2" "$3" "$4" "$5")"
}
name_row Junco-2.8.0-beta812.pkg 2.8.0 812 beta pkg
name_row Junco-2.8.0-beta812.dmg 2.8.0 812 beta dmg
name_row Junco-2.8.0.pkg 2.8.0 812 release pkg
name_row Junco-2.8.0.dmg 2.8.0 812 release dmg
# An .app without JRReleaseChannel reads back as "beta". An empty or unknown
# value is never a release either: only exactly "release" drops the suffix.
name_row Junco-2.8.0-beta812.pkg 2.8.0 812 "" pkg
name_row Junco-2.8.0-beta812.dmg 2.8.0 812 "" dmg
name_row Junco-2.8.0-beta812.pkg 2.8.0 812 Release pkg
name_row Junco-2.8.0-beta812.pkg 2.8.0 812 releases pkg

expect "jr_artifact_path build/" build/Junco-2.8.0-beta812.pkg \
  "$(jr_artifact_path build 2.8.0 812 beta pkg)"
expect "jr_artifact_path strips a trailing slash" /tmp/app/build/Junco-2.8.0.dmg \
  "$(jr_artifact_path /tmp/app/build/ 2.8.0 812 release dmg)"
expect "jr_artifact_version with 2 args fails" reject "$(verdict jr_artifact_version 2.8.0 812)"
expect "jr_artifact_name with 3 args fails" reject "$(verdict jr_artifact_name 2.8.0 812 beta)"
expect "jr_artifact_path with 4 args fails" reject \
  "$(verdict jr_artifact_path build 2.8.0 812 beta)"

# package_row <expected> <configuration> <app channel>
package_row() {
  expect "jr_package_channel '$2' '$3'" "$1" "$(jr_package_channel "$2" "$3")"
}
package_row release release release
package_row beta release beta
# build-pkg.sh defaults to the debug configuration, which neither verifies the
# signature nor notarizes, so it never names a package like a release.
package_row beta debug release
package_row beta debug beta
package_row beta "" release
package_row beta Release release
package_row beta release ""
package_row beta release Release
expect "jr_package_channel with 1 arg fails" reject "$(verdict jr_package_channel release)"
expect "debug packaging of a release-channel app is named as a beta" \
  Junco-2.8.0-beta812.pkg \
  "$(jr_artifact_name 2.8.0 812 "$(jr_package_channel debug release)" pkg)"
expect "release packaging of a release-channel app is named as a release" \
  Junco-2.8.0.pkg \
  "$(jr_artifact_name 2.8.0 812 "$(jr_package_channel release release)" pkg)"

# The whole chain: RELEASE at build time, JRReleaseChannel read back at packaging.
expect "RELEASE=1 build packages as a release" Junco-2.8.0.pkg \
  "$(jr_artifact_name 2.8.0 812 "$(jr_release_channel 1)" pkg)"
expect "RELEASE unset build packages as a beta" Junco-2.8.0-beta812.dmg \
  "$(jr_artifact_name 2.8.0 812 "$(jr_release_channel 0)" dmg)"

# --- Swift toolchain -----------------------------------------------------------
# build-app.sh warns on a release build below Swift 6.4, the first toolchain that
# compiles the FoundationModels (AI Insights) code. The text is `swift --version`.
# swift_row <accept|reject> <swift --version text>
swift_row() {
  expect "jr_swift_at_least 6.4 '${2%%$'\n'*}'" "$1" "$(verdict jr_swift_at_least 6.4 "$2")"
}
# The two-line text Xcode 27's `swift --version` prints, driver prefix included.
xcode27_text=$'swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1)\n'
xcode27_text+=$'Target: arm64-apple-macosx27.0.0'
swift_row accept "$xcode27_text"
swift_row accept "Apple Swift version 6.4.1 (swiftlang-6.4.1.2)"
swift_row accept "Apple Swift version 6.10 (swiftlang-6.10.0.1)"  # 10 > 4, not "1" < "4"
swift_row accept "Apple Swift version 7.0 (swiftlang-7.0.0.1)"
swift_row accept "Swift version 6.4-dev (LLVM abc, Swift def)"
swift_row reject "Apple Swift version 6.3.1 (swiftlang-6.3.1.1.2)"
swift_row reject "Apple Swift version 6.2 (swiftlang-6.2.0.17.14)"
swift_row reject "Apple Swift version 6.1.2 (swiftlang-6.1.2.1.2)"
swift_row reject "Swift version 5.10 (swift-5.10-RELEASE)"
# Text with no readable version is status 2, so the caller can tell it from "older".
swift_status() { jr_swift_at_least "$@" >/dev/null 2>&1; echo $?; }
expect "jr_swift_at_least: older is status 1" 1 "$(swift_status 6.4 "Apple Swift version 6.1.2")"
expect "jr_swift_at_least: newer is status 0" 0 "$(swift_status 6.4 "Apple Swift version 6.4")"
expect "jr_swift_at_least: no version text is status 2" 2 \
  "$(swift_status 6.4 "swift: command not found")"
expect "jr_swift_at_least: empty text is status 2" 2 "$(swift_status 6.4 "")"
expect "jr_swift_at_least: 'Swift version' with no number is status 2" 2 \
  "$(swift_status 6.4 "Apple Swift version unknown")"
expect "jr_swift_at_least: a bare major is status 2" 2 \
  "$(swift_status 6.4 "Apple Swift version 6 (x)")"
expect "jr_swift_at_least: a malformed minimum is status 2" 2 \
  "$(swift_status six "Apple Swift version 6.4")"
expect "jr_swift_at_least: one argument is status 2" 2 "$(swift_status 6.4)"

# --- Info.plist termination keys -----------------------------------------------
# With either key true, macOS may end the app mid-run when it looks idle, and
# nothing wraps a GUI collect or generate in an activity that would prevent it.
# plist_value <key>: the line after <key> in the Info.plist build-app.sh writes.
plist_value() {
  awk -v key="<key>$1</key>" \
    'index($0, key) { getline; gsub(/^[ \t]+|[ \t]+$/, ""); print; exit }' \
    "${APP_DIR}/build-app.sh"
}
expect "Info.plist NSSupportsAutomaticTermination" "<false/>" \
  "$(plist_value NSSupportsAutomaticTermination)"
expect "Info.plist NSSupportsSuddenTermination" "<false/>" \
  "$(plist_value NSSupportsSuddenTermination)"
expect "plist_value reads a key that is present (LSUIElement)" "<false/>" \
  "$(plist_value LSUIElement)"
expect "plist_value reads a string key (JRReleaseChannel)" "<string>\${RELEASE_CHANNEL}</string>" \
  "$(plist_value JRReleaseChannel)"
expect "plist_value of an absent key is empty" "" "$(plist_value NoSuchKeyInThePlist)"

# --- Wiring --------------------------------------------------------------------
# The checks above only matter while the scripts use the library, so each one
# must source it, call the functions it needs, and keep no -beta naming of its own.
# wired <script> <function...>
wired() {
  local script="$1" file="${APP_DIR}/$1" fn
  shift
  expect "$script sources lib/versioning.zsh" yes "$(
    grep -qE '^[[:space:]]*source .*lib/versioning\.zsh' "$file" && echo yes || echo no)"
  for fn in "$@"; do
    expect "$script calls $fn" yes "$(grep -qw "$fn" "$file" && echo yes || echo no)"
  done
  expect "$script has no inline -beta naming" no "$(
    grep -qF -e "-beta\${" "$file" && echo yes || echo no)"
}
wired build-app.sh jr_build_number jr_release_channel jr_swift_at_least
wired build-pkg.sh jr_is_valid_marketing_version jr_is_valid_build_number \
  jr_package_channel jr_artifact_path jr_artifact_version
wired scripts/package-dmg.sh jr_is_valid_marketing_version jr_is_valid_build_number \
  jr_artifact_path
wired scripts/release.sh jr_artifact_path jr_release_channel jr_release_flag
# release.sh once passed RELEASE=1 itself, which made a beta impossible.
expect "scripts/release.sh does not hardcode RELEASE=1 for the build" no "$(
  grep -qE '^[^#]*RELEASE=1' "${APP_DIR}/scripts/release.sh" && echo yes || echo no)"

# The bundle layout checks too: no build or packaging script runs in CI, so a call taken out of
# one would leave every other check green.
# checks_layout <script> <function...>
checks_layout() {
  local script="$1" file="${APP_DIR}/$1" fn
  shift
  expect "$script sources lib/bundle-layout.zsh" yes "$(
    grep -qE '^[[:space:]]*source .*lib/bundle-layout\.zsh' "$file" && echo yes || echo no)"
  for fn in "$@"; do
    expect "$script runs $fn" yes "$(
      grep -qE "^[[:space:]]*${fn} .*\|\| exit 1" "$file" && echo yes || echo no)"
  done
}
checks_layout build-app.sh jr_verify_layout jr_verify_seal
checks_layout build-pkg.sh jr_verify_layout jr_verify_seal
checks_layout scripts/package-dmg.sh jr_verify_layout jr_verify_seal
checks_layout scripts/sign-release.sh jr_verify_layout
expect "build-app.sh names Junco as CFBundleExecutable" yes "$(
  grep -A1 -F '<key>CFBundleExecutable</key>' "${APP_DIR}/build-app.sh" \
    | grep -qF '<string>Junco</string>' && echo yes || echo no)"

# --- No path from the build Mac in what ships ----------------------------------
# No build runs in CI, so the two release checks are run here on plain files, with xcrun replaced.
leaks="${tmp_root}/leaks"
checkout="${leaks}/checkout"
mkdir -p "$checkout"

# bundle <text>: makes a bundle whose program holds the text, and prints its folder.
bundle() {
  local dir
  dir="$(mktemp -d "${leaks}/XXXXXX")/Junco.app"
  mkdir -p "$dir/Contents/MacOS"
  printf 'x\0%s\0y\n' "$1" > "$dir/Contents/MacOS/Junco"
  printf '%s\n' "$dir"
}

# path_row <label> <verdict> <text in the program> [checkout folder]
path_row() {
  expect "jr_verify_no_build_paths: $1" "$2" "$(
    HOME=/nonexistent
    verdict jr_verify_no_build_paths "$(bundle "$3")" "${4-$checkout}")"
}
path_row "a clean program" accept "nothing from this Mac"
path_row "a home folder path" reject "/Users/someone/work/app/Sources/Main.swift"
path_row "the checkout, outside /Users" reject "$checkout/app/.build/release/Main.swift.o"
path_row "a home folder with nothing under it" accept "/Users/jdoe and /Users/Shared"
path_row "the redaction expression" accept '(/Users/)([A-Za-z0-9._-]+)'
ln -s "$checkout" "${leaks}/link"
path_row "the checkout behind a link" reject "$(cd -- "$checkout" && pwd -P)/app/x.o" "${leaks}/link"
path_row "the checkout as given, through a link" reject "${leaks}/link/app/x.o" "${leaks}/link"
path_row "no checkout folder" reject "nothing from this Mac" ""
path_row "/ as the checkout folder" reject "nothing from this Mac" "/"
expect "jr_verify_no_build_paths: a HOME outside /Users" reject "$(
  HOME=/var/build-home
  verdict jr_verify_no_build_paths "$(bundle "/var/build-home/cache/x.o")" "$checkout")"
expect "jr_verify_no_build_paths: a HOME with a trailing slash" reject "$(
  HOME=/var/build-home/
  verdict jr_verify_no_build_paths "$(bundle "/var/build-home/cache/x.o")" "$checkout")"
mkdir -p "${leaks}/real-home"
ln -s "${leaks}/real-home" "${leaks}/linked-home"
expect "jr_verify_no_build_paths: a HOME behind a link" reject "$(
  HOME="${leaks}/linked-home"
  text="$(cd -- "${leaks}/real-home" && pwd -P)/cache/x.o"
  verdict jr_verify_no_build_paths "$(bundle "$text")" "$checkout")"
expect "jr_verify_no_build_paths: a missing bundle" reject \
  "$(verdict jr_verify_no_build_paths "${leaks}/none.app" "$checkout")"
for failing in -E -F; do
  expect "jr_verify_no_build_paths: a read error from grep $failing" reject "$(
    clean="$(bundle "nothing from this Mac")"
    grep() { [[ " $* " == *" $failing "* ]] && return 2; command grep "$@"; }
    verdict jr_verify_no_build_paths "$clean" "$checkout")"
done
linked="$(bundle "nothing from this Mac")"
printf '/Users/someone/x/y\n' > "${leaks}/outside"
ln -s "${leaks}/outside" "$linked/Contents/MacOS/JamfReports"
expect "jr_verify_no_build_paths: a link is not followed" accept \
  "$(verdict jr_verify_no_build_paths "$linked" "$checkout")"
said="$(jr_verify_no_build_paths "$(bundle "/Users/someone/work/x.swift")" "$checkout" 2>&1)"
for part in "Contents/MacOS/Junco" "/Users/someone/work/x.swift" "build-app.sh release" "#fileID"; do
  expect "jr_verify_no_build_paths: the message has '$part'" yes \
    "$([[ "$said" == *"$part"* ]] && echo yes || echo no)"
done

for holder in Junco other; do
  two="$(bundle "nothing from this Mac")"
  cp "$two/Contents/MacOS/Junco" "$two/Contents/MacOS/other"
  printf '/Users/someone/work/x\n' > "$two/Contents/MacOS/$holder"
  expect "jr_verify_no_build_paths: a path in $holder, one of two files" reject \
    "$(verdict jr_verify_no_build_paths "$two" "$checkout")"
done

# dsym_row <label> <verdict> <dsymutil output> <program UUID> <dSYM UUID> <compile units>
#          [which dwarfdump read fails: uuid or units]
dsym_row() {
  expect "jr_verify_dsym: $1" "$2" "$(
    # Named apart from the function's own locals, which would otherwise shadow these.
    stub_program="$4" stub_dsym="$5" stub_units="$6" stub_fails="${7-}"
    xcrun() {
      local i
      if [[ "$2" == --uuid ]]; then
        # Like dwarfdump, no "UUID:" line at all for a file without one.
        if [[ "$3" == *.dSYM ]]; then
          [[ -n "$stub_dsym" ]] && echo "UUID: $stub_dsym (arm64) $3"
        elif [[ -n "$stub_program" ]]; then echo "UUID: $stub_program (arm64) $3"; fi
      elif [[ "$4" == *.dSYM ]]; then
        for ((i = 0; i < stub_units; i++)); do echo "0x0000000b: DW_TAG_compile_unit"; done
      fi
      # A read that fails after printing what it could.
      [[ ! ("$2" == --uuid && "$stub_fails" == uuid) &&
        ! ("$2" == --debug-info && "$stub_fails" == units) ]]
    }
    verdict jr_verify_dsym build/Junco build/Junco.dSYM "$3")"
}
dsym_row "compile units and the program's UUID" accept "" A A 2
dsym_row "an object file that could not be opened" reject \
  "warning: /x.o unable to open object file: No such file or directory" A A 2
dsym_row "another program's dSYM" reject "" A B 2
dsym_row "no compile units" reject "" A A 0
dsym_row "no UUID read" reject "" "" "" 2
dsym_row "a warning that symbols are missing" reject \
  "warning: (arm64) could not find symbol '_x' in object file '/x.o'" A A 2
dsym_row "a warning after another line" reject $'note: x\nwarning: y' A A 2
dsym_row "an error line" reject "error: cannot parse '/x.o'" A A 2
dsym_row "a note alone" accept "note: nothing to do" A A 2
dsym_row "a UUID read that fails" reject "" A A 2 uuid
dsym_row "a compile unit read that fails" reject "" A A 2 units
said="$(jr_verify_dsym build/Junco build/Junco.dSYM "note: shown to the person" 2>&1)"
expect "jr_verify_dsym: what dsymutil printed is shown" yes \
  "$([[ "$said" == *"note: shown to the person"* ]] && echo yes || echo no)"

# runs_check <script> <function>: the call stops the script when it fails.
runs_check() {
  expect "$1 runs $2" yes "$(
    grep -qE "^[[:space:]]*$2 .*\|\| exit 1" "${APP_DIR}/$1" && echo yes || echo no)"
}
runs_check build-app.sh jr_verify_dsym
runs_check build-app.sh jr_verify_no_build_paths
runs_check build-pkg.sh jr_verify_no_build_paths
runs_check scripts/package-dmg.sh jr_verify_no_build_paths

calls() {
  expect "$1 calls: $2" yes "$(grep -qxF -- "$2" "${APP_DIR}/$1" && echo yes || echo no)"
}
calls build-app.sh \
  '  jr_verify_dsym "$APP_OUT/Contents/MacOS/Junco" "$DSYM_OUT" "$DSYM_LOG" || exit 1'
calls build-app.sh \
  '  DSYM_LOG="$(xcrun dsymutil "$APP_OUT/Contents/MacOS/Junco" -o "$DSYM_OUT" 2>&1)" || {'
calls build-app.sh '  jr_verify_no_build_paths "$APP_OUT" "${PWD%/*}" || exit 1'
calls build-pkg.sh \
  'jr_verify_no_build_paths "$PKG_STAGING/Junco.app" "${PWD%/*}" || exit 1'
calls scripts/package-dmg.sh \
  'jr_verify_no_build_paths "$STAGING_DIR/Junco.app" "${WORK_DIR%/*}" || exit 1'
# One dSYM per build: a later build must not remove the symbols of one that shipped.
calls build-app.sh 'rm -rf "$APP_OUT"'
calls build-app.sh \
  '  DSYM_OUT="build/dSYMs/Junco-${MARKETING_VERSION}-${BUILD_NUMBER}-${DSYM_UUID}.dSYM"'
before() {
  local check pack
  check="$(grep -nE '^jr_verify_no_build_paths ' "${APP_DIR}/$1" | head -n 1 | cut -d: -f1)"
  pack="$(grep -nE "$2" "${APP_DIR}/$1" | head -n 1 | cut -d: -f1)"
  expect "$1 checks before it packages" yes \
    "$( (( ${check:-0} > 0 && ${check:-0} < ${pack:-0} )) && echo yes || echo no)"
}
before build-pkg.sh '^pkgbuild '
before scripts/package-dmg.sh '^[^#]*hdiutil create'
# A package that is refused must leave the image made before it: hdiutil's -ov replaces it.
expect "scripts/package-dmg.sh leaves the old image to hdiutil -ov" yes "$(
  ! grep -qE '^[^#]*rm [^#]*"\$DMG_PATH"' "${APP_DIR}/scripts/package-dmg.sh" &&
    grep -qE '^ *-ov ' "${APP_DIR}/scripts/package-dmg.sh" && echo yes || echo no)"

# Symbols are saved before they are stripped, and the check sees what gets signed.
line_of() { grep -nE "$1" "${APP_DIR}/build-app.sh" | head -n 1 | cut -d: -f1; }
dsymutil_at="$(line_of '^[^#]*xcrun dsymutil')"
dsym_check_at="$(line_of '^[[:space:]]*jr_verify_dsym ')"
strip_at="$(line_of '^[^#]*xcrun strip -S')"
path_check_at="$(line_of '^[[:space:]]*jr_verify_no_build_paths ')"
sign_at="$(line_of '^[^#]*codesign --force')"
expect "build-app.sh: dSYM, its check, strip, path check and signing, in that order" yes "$(
  (( ${dsymutil_at:-0} > 0 && ${dsymutil_at:-0} < ${dsym_check_at:-0}
    && ${dsym_check_at:-0} < ${strip_at:-0} && ${strip_at:-0} < ${path_check_at:-0}
    && ${path_check_at:-0} < ${sign_at:-0} )) && echo yes || echo no)"
# Keyed on the configuration, so that beta builds are stripped too.
stripping="$(awk '/^[[:space:]]*#/ { next }
  /^if /{ block = $0; open = 1; next }
  open { block = block "\n" $0 }
  open && /^fi$/ { if (block ~ /xcrun dsymutil/) print block; open = 0 }' "${APP_DIR}/build-app.sh")"
expect "build-app.sh strips on the release configuration, not the release channel" \
  'if [[ "$CONFIG" == "release" ]]; then' "${stripping%%$'\n'*}"
expect "build-app.sh: the strip and the path check are in that block" yes "$(
  [[ "$stripping" == *"xcrun strip -S"* && "$stripping" == *jr_verify_no_build_paths* ]] &&
    echo yes || echo no)"

# With --known-bad this check must fail: a run that passes with it has stopped checking.
[[ "${1:-}" == --known-bad ]] && expect "known bad case (--known-bad)" 0 1

# --- Summary -------------------------------------------------------------------
total=$((passed + failed))
if (( failed > 0 )); then
  printf '\nversioning: %d of %d checks failed\n' "$failed" "$total"
  exit 1
fi
printf 'versioning: all %d checks passed\n' "$total"
