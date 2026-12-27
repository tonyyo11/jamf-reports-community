#!/bin/zsh
# The program's name inside the bundle (3.0): Contents/MacOS/Junco is the program, and
# Contents/MacOS/JamfReports a link to it for what was made before the rename: background item
# registrations, command links and scripts. Every step that builds, signs or packages the app
# checks it. scripts/test-spawn-constraint.zsh covers it in CI.
#
# Sourced, never executed. It defines jr_* functions and nothing else, and sticks to syntax bash
# also parses, because CI lints it with `shellcheck --shell=bash`.

# jr_verify_layout <app>
jr_verify_layout() {
  local app="${1-}" wrong=""
  local macos="$app/Contents/MacOS" info="$app/Contents/Info.plist"
  local tick="$app/Contents/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist"
  if [[ ! -f "$macos/Junco" || -L "$macos/Junco" ]]; then
    wrong="Contents/MacOS/Junco is not the program"
  elif [[ ! -L "$macos/JamfReports" || "$(readlink "$macos/JamfReports")" != "Junco" ]]; then
    wrong="Contents/MacOS/JamfReports is not a link to Junco"
  elif [[ "$(plutil -extract CFBundleExecutable raw -o - "$info" 2>/dev/null)" != "Junco" ]]; then
    wrong="CFBundleExecutable is not Junco"
  elif [[ "$(plutil -extract BundleProgram raw -o - "$tick" 2>/dev/null)" \
      != "Contents/MacOS/Junco" ]]; then
    wrong="the tick agent's BundleProgram is not Contents/MacOS/Junco"
  elif [[ "$(plutil -extract ProgramArguments.0 raw -o - "$tick" 2>/dev/null)" != "Junco" ]]; then
    wrong="the tick agent's first argument is not Junco"
  fi
  [[ -z "$wrong" ]] && return 0
  echo "✗ bundle layout of $app: $wrong (build it again with build-app.sh)" >&2
  return 1
}

# jr_verify_seal <app>: after signing, and on each staged copy.
jr_verify_seal() {
  codesign --verify --deep --strict "${1-}" && return 0
  echo "✗ the signature of ${1-} does not verify (build and sign it again with build-app.sh)" >&2
  return 1
}
