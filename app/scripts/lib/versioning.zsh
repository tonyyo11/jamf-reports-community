#!/bin/zsh
# Version, release-channel and artifact-naming rules shared by build-app.sh
# (the build number and channel it stamps into Info.plist, and its Swift
# toolchain check), build-pkg.sh and scripts/package-dmg.sh (the names they give
# the .pkg and .dmg), and scripts/release.sh (the channel it builds and the DMG path
# it prints). Also the checks a release build makes on what it ships: that its dSYM has symbols,
# and that no file carries a path from the build Mac. One copy,
# so they cannot drift apart; scripts/test-versioning.zsh covers it in CI.
#
# Sourced, never executed. It defines jr_* functions and nothing else (no
# variables, no `set` options), so the caller's shell is left as it was. It
# sticks to syntax bash also parses, because CI lints it with
# `shellcheck --shell=bash`.

# jr_release_channel <RELEASE value>
# Prints "release" when the value is exactly "1" and "beta" for anything else,
# including empty, "0", "true" and "yes", so a release is never cut by accident.
jr_release_channel() {
  if [[ "${1-}" == "1" ]]; then
    printf 'release\n'
  else
    printf 'beta\n'
  fi
}

# jr_release_flag <channel>
# Prints the RELEASE value that builds <channel>: 1 for "release", 0 for "beta".
# Anything else (including empty) fails with status 2, so a typo in
# RELEASE_CHANNEL stops release.sh instead of cutting a release by accident.
jr_release_flag() {
  case "${1-}" in
    release) printf '1\n' ;;
    beta) printf '0\n' ;;
    *)
      printf 'jr_release_flag: channel must be "release" or "beta", got "%s"\n' "${1-}" >&2
      return 2
      ;;
  esac
}

# jr_package_channel <build configuration> <app channel>
# Prints the channel a package is named by: "release" only for the "release"
# configuration of a release-channel app, "beta" for anything else. A
# non-release package is neither signature-checked nor notarized, so it must
# not carry a release name just because the app it wraps was built with RELEASE=1.
jr_package_channel() {
  if (( $# != 2 )); then
    printf 'jr_package_channel: want 2 args (configuration channel), got %d\n' "$#" >&2
    return 2
  fi
  if [[ "$1" == "release" && "$2" == "release" ]]; then
    printf 'release\n'
  else
    printf 'beta\n'
  fi
}

# jr_build_number
# Prints the build number (CFBundleVersion): $BUILD_NUMBER when it is set and
# non-empty, otherwise the commit count of the git repository around the
# current directory, otherwise 0. Fails (status 1, message on stderr) in a
# shallow clone, whose commit count is the fetched depth and not the history.
jr_build_number() {
  if [[ -n "${BUILD_NUMBER:-}" ]]; then
    printf '%s\n' "$BUILD_NUMBER"
    return 0
  fi
  # Prints "false" outside a shallow repository and nothing (an error) outside
  # any repository, which falls through to 0 below.
  if [[ "$(git rev-parse --is-shallow-repository 2>/dev/null)" == "true" ]]; then
    printf 'jr_build_number: %s is a shallow clone, so its commit count is not\n' "$PWD" >&2
    printf 'the build number; run "git fetch --unshallow" or set BUILD_NUMBER\n' >&2
    return 1
  fi
  local count
  if count="$(git rev-list --count HEAD 2>/dev/null)" && [[ -n "$count" ]]; then
    printf '%s\n' "$count"
  else
    printf '0\n'
  fi
}

# jr_is_valid_marketing_version <version>
# Succeeds for N.N or N.N.N, digits only (CFBundleShortVersionString). The dots
# are written [.] rather than \. on purpose: zsh strips the backslash from an
# inline =~ pattern, so \. matched any character and "2x8" passed.
jr_is_valid_marketing_version() {
  [[ "${1-}" =~ ^[0-9]+[.][0-9]+([.][0-9]+)?$ ]]
}

# jr_is_valid_build_number <build>
# Succeeds for a non-negative integer (CFBundleVersion).
jr_is_valid_build_number() {
  [[ "${1-}" =~ ^[0-9]+$ ]]
}

# jr_artifact_version <marketing-version> <build> <channel>
# Prints the version an artifact carries: "2.8.0" on the release channel and
# "2.8.0-beta812" on any other, including an empty or unknown channel. Only
# the exact string "release" counts as the release channel.
jr_artifact_version() {
  if (( $# != 3 )); then
    printf 'jr_artifact_version: want 3 args (version build channel), got %d\n' "$#" >&2
    return 2
  fi
  if [[ "$3" == "release" ]]; then
    printf '%s\n' "$1"
  else
    printf '%s-beta%s\n' "$1" "$2"
  fi
}

# jr_artifact_name <marketing-version> <build> <channel> <extension>
# Prints the artifact file name, e.g. Junco-2.8.0-beta812.pkg or
# Junco-2.8.0.dmg.
jr_artifact_name() {
  if (( $# != 4 )); then
    printf 'jr_artifact_name: want 4 args (version build channel ext), got %d\n' "$#" >&2
    return 2
  fi
  local version
  version="$(jr_artifact_version "$1" "$2" "$3")" || return
  printf 'Junco-%s.%s\n' "$version" "$4"
}

# jr_artifact_path <directory> <marketing-version> <build> <channel> <extension>
# Prints <directory>/<artifact name>, e.g. build/Junco-2.8.0.pkg.
jr_artifact_path() {
  if (( $# != 5 )); then
    printf 'jr_artifact_path: want 5 args (dir version build channel ext), got %d\n' "$#" >&2
    return 2
  fi
  local name
  name="$(jr_artifact_name "$2" "$3" "$4" "$5")" || return
  printf '%s/%s\n' "${1%/}" "$name"
}

# jr_verify_dsym <program> <dSYM> <what dsymutil printed>
# Run before the program is stripped: afterwards nothing can make its symbols again. dsymutil
# exits 0 with a matching UUID even when it could not open an object file or find a symbol,
# so any warning stops the build.
jr_verify_dsym() {
  local program="${1-}" dsym="${2-}" log="${3-}"
  local program_dump dsym_dump unit_dump program_id dsym_id units
  [[ -z "$log" ]] || printf '%s\n' "$log" >&2
  if [[ "$log" == *"warning:"* || "$log" == *"error:"* ]]; then
    echo "✗ dSYM check: dsymutil reported a problem, so $dsym may be short of symbols." \
      "Build again from a clean .build." >&2
    return 1
  fi
  # Each status is checked here: callers use '|| exit 1', which turns errexit off.
  program_dump="$(xcrun dwarfdump --uuid "$program")" &&
    dsym_dump="$(xcrun dwarfdump --uuid "$dsym")" &&
    unit_dump="$(xcrun dwarfdump --debug-info --recurse-depth=0 "$dsym")" || {
    echo "✗ dSYM check: dwarfdump could not read $program or $dsym" >&2
    return 1
  }
  program_id="$(awk '{print $2}' <<< "$program_dump")"
  dsym_id="$(awk '{print $2}' <<< "$dsym_dump")"
  if [[ -z "$program_id" || "$program_id" != "$dsym_id" ]]; then
    echo "✗ dSYM check: $dsym (UUID '$dsym_id') is not for $program (UUID '$program_id')" >&2
    return 1
  fi
  units="$(grep -c DW_TAG_compile_unit <<< "$unit_dump")"
  if (( units == 0 )); then
    echo "✗ dSYM check: $dsym has no compile units" >&2
    return 1
  fi
}

# jr_verify_no_build_paths <app> <checkout folder>
# Fails when a file in the bundle carries a path from the Mac that built it: anything under a
# home folder in /Users, the checkout, or this user's home. Links are not followed.
jr_verify_no_build_paths() {
  local app="${1-}" checkout="${2-}" physical files file homes literals found code bad=0
  if [[ ! -d "$app" || -z "$checkout" || "$checkout" == "/" ]]; then
    echo "✗ build path check: want a bundle and a checkout folder, got '$app' '$checkout'" >&2
    return 1
  fi
  physical="$(cd -- "$checkout" && pwd -P)" || return 1
  local wanted=(-e "$checkout/" -e "$physical/") home="${HOME:-}"
  home="${home%/}"
  if [[ -n "$home" ]]; then
    wanted+=(-e "$home/")
    [[ ! -d "$home" ]] || wanted+=(-e "$(cd -- "$home" && pwd -P)/")
  fi
  files="$(find "$app" -type f)" || return 1
  if [[ -z "$files" ]]; then
    echo "✗ build path check: no files in $app" >&2
    return 1
  fi
  while IFS= read -r file; do
    # grep exits 1 when it finds nothing; anything above that is a failure to look.
    code=0
    homes="$(LC_ALL=C grep -a -o -E '/Users/[A-Za-z0-9._-]+/[[:alnum:]._/ -]*' "$file")" ||
      code=$?
    if (( code <= 1 )); then
      code=0
      literals="$(LC_ALL=C grep -a -o -F "${wanted[@]}" "$file")" || code=$?
    fi
    if (( code > 1 )); then
      echo "✗ build path check: could not search $file" >&2
      return 1
    fi
    found="${homes:-$literals}"
    if [[ -n "$found" ]]; then
      echo "✗ build path check: $file holds $(grep -c '' <<< "$found") path(s) from the Mac" \
        "that built it, such as ${found%%$'\n'*}" >&2
      bad=1
    fi
  done <<< "$files"
  if (( bad )); then
    echo "  Build it with 'build-app.sh release', which strips the program. If a path is still" \
      "there, a source literal holds it (#filePath, or Bundle.module outside #if DEBUG):" \
      "use #fileID or Bundle.main." >&2
    return 1
  fi
}

# jr_swift_at_least <major.minor> <swift --version text>
# Succeeds when the "Swift version N.M" in the text is at least <major.minor>,
# fails with status 1 when it is older, and with status 2 when the text has no
# readable version or the arguments are wrong, so a caller can tell "old" from
# "could not tell". Works on text, not on the `swift` binary, so it is testable.
jr_swift_at_least() {
  if (( $# != 2 )); then
    printf 'jr_swift_at_least: want 2 args (major.minor text), got %d\n' "$#" >&2
    return 2
  fi
  local want="$1" text="$2" rest ver major minor
  [[ "$want" =~ ^[0-9]+[.][0-9]+$ ]] || return 2
  rest="${text#*Swift version }"
  [[ "$rest" != "$text" ]] || return 2
  ver="${rest%%[!0-9.]*}"
  [[ "$ver" =~ ^[0-9]+[.][0-9]+ ]] || return 2
  major="${ver%%.*}"
  minor="${ver#*.}"
  minor="${minor%%.*}"
  (( major > ${want%%.*} || (major == ${want%%.*} && minor >= ${want#*.}) ))
}
