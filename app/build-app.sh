#!/bin/zsh
# Build a runnable Junco.app bundle from the SwiftPM executable target.
# Usage: ./build-app.sh [debug|release]   (default: release)

set -euo pipefail

cd "$(dirname "$0")"

# Build-number and channel rules, shared with build-pkg.sh and
# scripts/package-dmg.sh (scripts/test-versioning.zsh covers them in CI).
# shellcheck source-path=SCRIPTDIR source=scripts/lib/versioning.zsh
source "${PWD}/scripts/lib/versioning.zsh"
# The tick agent's SpawnConstraint (scripts/test-spawn-constraint.zsh covers it in CI).
# shellcheck source-path=SCRIPTDIR source=scripts/lib/spawn-constraint.zsh
source "${PWD}/scripts/lib/spawn-constraint.zsh"
# shellcheck source-path=SCRIPTDIR source=scripts/lib/bundle-layout.zsh
source "${PWD}/scripts/lib/bundle-layout.zsh"

CONFIG="${1:-release}"

# Marketing version (CFBundleShortVersionString) — bumped per milestone.
# This is the single source of truth for the user-facing semver; keep it in
# sync with AppVersionState.fallbackVersion (a test enforces this).
MARKETING_VERSION="${MARKETING_VERSION:-3.0.0}"

# Build number (CFBundleVersion). Always a monotonically increasing integer
# (git commit count), independent of the marketing version — this matches
# Apple's CURRENT_PROJECT_VERSION model and keeps every build comparable.
# Do NOT set this to the marketing version for releases (that made a beta's
# integer build look "newer" than its own release to version-comparing tools).
# A non-empty BUILD_NUMBER in the environment wins; outside a git checkout it is 0.
# A shallow clone stops the build (its commit count is not the history); run
# `git fetch --unshallow` or set BUILD_NUMBER.
BUILD_NUMBER="$(jr_build_number)"

# Release channel. Set RELEASE=1 for a public release build; otherwise the
# build is a beta and downstream build-pkg.sh appends -betaN.
# This is stamped into Info.plist (JRReleaseChannel) so the packaging scripts
# read the channel from the .app rather than guessing from the build number.
# Only exactly "1" is a release; "true", "yes" and the like build a beta.
RELEASE_CHANNEL="$(jr_release_channel "${RELEASE:-0}")"

echo "→ version ${MARKETING_VERSION} build ${BUILD_NUMBER} (${RELEASE_CHANNEL})"

# The toolchain decides what the build contains, so every build prints it. The
# FoundationModels code (AI Insights on macOS 27) compiles in only with Swift 6.4,
# which ships with Xcode 27; an older toolchain still builds, without it.
SWIFT_VERSION_TEXT="$(swift --version 2>&1)" || {
  echo "✗ swift --version failed: ${SWIFT_VERSION_TEXT}" >&2
  exit 1
}
# zsh does not expand $'\n' in the replacement half of ${var//pat/repl}, hence NL.
NL=$'\n'
echo "→ swift --version"
echo "    ${SWIFT_VERSION_TEXT//$NL/$NL    }"
XCODE_VERSION_TEXT="$(xcodebuild -version 2>/dev/null)" ||
  XCODE_VERSION_TEXT="none (no full Xcode selected)"
XCODE_DIR="$(xcode-select -p 2>/dev/null || echo "no developer dir")"
echo "→ Xcode: ${XCODE_VERSION_TEXT//$NL/, } (${XCODE_DIR})"
# An unreadable version also warns: a release should not ship unconfirmed.
if [[ "$RELEASE_CHANNEL" == "release" ]] && ! jr_swift_at_least 6.4 "$SWIFT_VERSION_TEXT"; then
  echo "⚠ RELEASE=1 with a Swift toolchain that is not confirmed to be 6.4 or newer." >&2
  echo "  This build will have no AI Insights on macOS 27. Select Xcode 27" >&2
  echo "  (xcode-select -s, or DEVELOPER_DIR) to include them. Continuing." >&2
fi

echo "→ swift build (${CONFIG})"
if [[ "$CONFIG" == "release" ]]; then
  swift build -c release --force-resolved-versions
else
  swift build
fi

# Resolve the built products dir from SwiftPM rather than a hardcoded triple
# path. Xcode 27's SwiftPM defaults to the swiftbuild build system, which places
# products under .build/out/Products/<config> instead of the classic
# .build/<triple>/<config>; --show-bin-path returns the right dir under either.
if [[ "$CONFIG" == "release" ]]; then
  BUILT_DIR="$(swift build -c release --show-bin-path)"
else
  BUILT_DIR="$(swift build --show-bin-path)"
fi
BIN="${BUILT_DIR}/JamfReports"
BUNDLE="${BUILT_DIR}/JamfReports_JamfReports.bundle"

if [[ ! -x "$BIN" ]]; then
  echo "✗ binary not found at $BIN" >&2
  exit 1
fi

APP_OUT="build/Junco.app"
echo "→ packaging $APP_OUT"
rm -rf "$APP_OUT"
mkdir -p "$APP_OUT/Contents/MacOS"
mkdir -p "$APP_OUT/Contents/Resources"

cp "$BIN" "$APP_OUT/Contents/MacOS/Junco"
chmod +x "$APP_OUT/Contents/MacOS/Junco"
# The name before 3.0, for what still uses it. Made before signing, so the seal covers it.
ln -s Junco "$APP_OUT/Contents/MacOS/JamfReports"

# Translations: Text and String(localized:) look in Bundle.main, which is this .app, although the
# code lives in the library target. No Bundle.module, which fatalErrors in a signed bundle.
xcrun xcstringstool compile Localization/Localizable.xcstrings \
  --output-directory "$APP_OUT/Contents/Resources"

# The one SMAppService agent (2.8.0). Lives outside Sources/ so SwiftPM's
# .process("Resources") never rewrites it; signed with the bundle below.
mkdir -p "$APP_OUT/Contents/Library/LaunchAgents"
cp "LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist" \
   "$APP_OUT/Contents/Library/LaunchAgents/"

# Copy bundled resource assets directly into Contents/Resources/ so Bundle.main
# can find them on any Mac. SwiftPM's auto-generated `Bundle.module` accessor
# is incompatible with macOS .app code-signing rules (it expects the resource
# bundle at the .app root, outside Contents/, which violates the "unsealed
# contents" check), so callers use a Bundle.main lookup instead — see
# Theme.swift `FontRegistry.locateFont(named:)` and
# DebugLoggingService.bundledProfileURL. The SwiftPM bundle is deliberately NOT
# copied into the packaged .app.
#
# Search the whole bundle tree, not just its top level: the classic llbuild
# layout puts resources flat at the bundle root, but Xcode 27's swiftbuild emits
# a nested macOS bundle (Contents/Resources/*.ttf). A `-maxdepth 1` here silently
# shipped ZERO fonts under swiftbuild, so IBM Plex Mono never registered and every
# mono label fell back to a wider system font (overflowing segmented controls and
# tracked-label rows). `-type f` + the extension filter keep this to real assets.
# `.txt`/`.md` are the LICENSE, NOTICE and THIRD_PARTY_NOTICES files the
# Acknowledgements window reads; without them it shows "Resource not bundled".
if [[ -d "$BUNDLE" ]]; then
  find "$BUNDLE" -type f \
    \( -name "*.ttf" -o -name "*.otf" -o -name "*.png" -o -name "*.json" \
       -o -name "*.mobileconfig" -o -name "*.txt" -o -name "*.md" \) \
    -print0 | while IFS= read -r -d '' asset; do
    cp "$asset" "$APP_OUT/Contents/Resources/"
  done
fi

# The icon is compiled from iconset/AppIcon.icon by iconset/build-icon.sh and committed:
# Assets.car carries the Liquid Glass icon (macOS 26+) and flat images (macOS 15, via
# CFBundleIconName); AppIcon.icns is the fallback for CFBundleIconFile.
if [[ ! -f "Resources/Assets.car" || ! -f "Resources/AppIcon.icns" ]]; then
  echo "→ app icon missing — running iconset/build-icon.sh"
  ./iconset/build-icon.sh
fi
cp "Resources/Assets.car" "$APP_OUT/Contents/Resources/Assets.car"
cp "Resources/AppIcon.icns" "$APP_OUT/Contents/Resources/AppIcon.icns"

cat > "$APP_OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
      <string>en</string>
      <string>fr</string>
      <string>es</string>
      <string>de</string>
      <string>pt-BR</string>
      <string>it</string>
      <string>ja</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>Junco</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.tonyyo.jamfreports</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Junco</string>
    <key>CFBundleDisplayName</key>
    <string>Junco</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${MARKETING_VERSION}</string>
    <!-- CFBundleVersion is always a monotonic integer (git commit count),
         independent of the marketing version. Release-vs-beta is signalled by
         JRReleaseChannel below, which build-pkg.sh reads. -->
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <!-- Private key: "release" or "beta". The packaging scripts read this to
         decide artifact naming instead of inferring it from the build number. -->
    <key>JRReleaseChannel</key>
    <string>${RELEASE_CHANNEL}</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Tony Young. Released under the project license.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <false/>
        <key>NSAllowsLocalNetworking</key>
        <false/>
    </dict>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <!-- Both off: nothing holds an activity open during a GUI collect or
         generate, so with either on macOS may end the app mid-run. -->
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
PLIST

# The shipped program carries no path from the build Mac. Its symbols go to a dSYM outside the
# bundle (the only way to get line numbers for a crash report: keep it, never ship it), then the
# debug entries, which name the object files by full path, are stripped. Keyed on the
# configuration, so betas are stripped too; a debug build keeps its entries and stays local.
if [[ "$CONFIG" == "release" ]]; then
  # Named by version, build and UUID, so a later build leaves a shipped build's symbols alone.
  DSYM_UUID="$(xcrun dwarfdump --uuid "$APP_OUT/Contents/MacOS/Junco" | awk 'NR == 1 {print $2}')"
  DSYM_OUT="build/dSYMs/Junco-${MARKETING_VERSION}-${BUILD_NUMBER}-${DSYM_UUID}.dSYM"
  [[ -n "$DSYM_UUID" ]] || { echo "✗ no UUID in the built program" >&2; exit 1; }
  mkdir -p build/dSYMs
  echo "→ saving symbols to $DSYM_OUT, then stripping"
  DSYM_LOG="$(xcrun dsymutil "$APP_OUT/Contents/MacOS/Junco" -o "$DSYM_OUT" 2>&1)" || {
    echo "${DSYM_LOG}" >&2
    echo "✗ dsymutil failed" >&2
    exit 1
  }
  jr_verify_dsym "$APP_OUT/Contents/MacOS/Junco" "$DSYM_OUT" "$DSYM_LOG" || exit 1
  xcrun strip -S -no_code_signature_warning "$APP_OUT/Contents/MacOS/Junco" || exit 1
  jr_verify_no_build_paths "$APP_OUT" "${PWD%/*}" || exit 1
fi

# Strip extended attributes (com.apple.quarantine, com.apple.provenance, etc.)
# from the whole .app. Leftover xattrs invalidate the code-signing seal under
# Gatekeeper strict-mode validation on quarantined launches.
xattr -cr "$APP_OUT"

# Resolve signing identity.
#   - Release: prefer SIGNING_IDENTITY env var; otherwise auto-pick the first
#     "Developer ID Application" identity in the login keychain. Falls back to
#     ad-hoc with a warning so dev builds still work without a cert.
#   - Debug: ad-hoc unless SIGNING_IDENTITY is explicitly set.
# When the identity is "-" (ad-hoc), Apple's secure timestamp (TSA) is not
# available and `--timestamp=none` is used everywhere. When a real Developer ID
# identity is in use, `--timestamp` is required for notarization.
if [[ -z "${SIGNING_IDENTITY:-}" ]]; then
  if [[ "$CONFIG" == "release" ]]; then
    if [[ -n "${TEAM_ID:-}" ]]; then
      # TEAM_ID is set — select the identity whose subject contains the Team ID
      # (format: "Developer ID Application: Name (TEAMID)"). Fail loudly if none
      # match so a wrong TEAM_ID doesn't silently fall through to a different cert.
      SIGNING_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application/ {print $2}' \
        | grep "(${TEAM_ID})" | head -1)
      if [[ -z "$SIGNING_IDENTITY" ]]; then
        echo "✗ no Developer ID Application identity found for TEAM_ID=${TEAM_ID}" >&2
        echo "  Available identities:" >&2
        security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" >&2
        exit 1
      fi
    else
      # No TEAM_ID — auto-pick the first available Developer ID Application cert.
      # This is ambiguous when multiple certs are installed; set TEAM_ID to be explicit.
      SIGNING_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application/ {print $2; exit}')
      if [[ -z "$SIGNING_IDENTITY" ]]; then
        echo "⚠ no Developer ID Application identity found; falling back to ad-hoc" >&2
        echo "  (release build will not be notarizable)" >&2
        SIGNING_IDENTITY="-"
      else
        echo "⚠ TEAM_ID not set — auto-selected first Developer ID Application identity" >&2
        echo "  Set TEAM_ID=<your-team-id> to select explicitly and silence this warning" >&2
      fi
    fi
  else
    SIGNING_IDENTITY="-"
  fi
fi

# A public release must never leave here ad-hoc signed, whether the identity was
# missing or set to "-" by hand: build-pkg.sh's codesign --verify passes such a
# bundle and the failure only surfaces at notarization.
if [[ "$RELEASE_CHANNEL" == "release" && "$SIGNING_IDENTITY" == "-" ]]; then
  echo "✗ RELEASE=1 needs a Developer ID Application identity; ad-hoc is refused" >&2
  exit 1
fi

if [[ "$SIGNING_IDENTITY" == "-" ]]; then
  TS_FLAG="--timestamp=none"
else
  TS_FLAG="--timestamp"
fi
echo "→ signing identity: ${SIGNING_IDENTITY}"

# Constrain the tick agent to this signature, before the bundle is sealed. Ad-hoc builds get
# none: they carry no team ID, and a source build must still run its own tick.
TICK_PLIST="$APP_OUT/Contents/Library/LaunchAgents/com.github.tonyyo11.jamf-reports-community.tick.plist"
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
  SPAWN_TEAM="$(jr_identity_team_id "$SIGNING_IDENTITY")"
  SPAWN_TEAM="${SPAWN_TEAM:-${TEAM_ID:-}}"
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_OUT/Contents/Info.plist")"
  if ! jr_add_spawn_constraint "$TICK_PLIST" "$SPAWN_TEAM" "$BUNDLE_ID"; then
    echo "✗ could not constrain the tick agent for identity: ${SIGNING_IDENTITY}" >&2
    exit 1
  fi
  echo "→ tick agent constrained to team ${SPAWN_TEAM}, identifier ${BUNDLE_ID}"
fi

jr_verify_layout "$APP_OUT" || exit 1

ENTITLEMENTS="JamfReports.entitlements"
if [[ -f "$ENTITLEMENTS" ]]; then
  echo "→ signing $APP_OUT"
  if ! codesign --force --sign "$SIGNING_IDENTITY" \
    --options runtime \
    "$TS_FLAG" \
    --entitlements "$ENTITLEMENTS" \
    "$APP_OUT" >/dev/null; then
    echo "✗ codesign failed for $APP_OUT" >&2
    exit 1
  fi
  jr_verify_seal "$APP_OUT" || exit 1
  if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    jr_verify_spawn_constraint "$APP_OUT" none || exit 1
  else
    jr_verify_spawn_constraint "$APP_OUT" required || exit 1
  fi
else
  echo "✗ $ENTITLEMENTS missing — refusing to sign without entitlements" >&2
  exit 1
fi

# Notarize + staple when:
#   - building release, AND
#   - a real Developer ID identity was used (ad-hoc cannot be notarized), AND
#   - SKIP_NOTARIZE is not set (escape hatch for fast local iteration).
# Auth: set NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER for keychain-free App Store
# Connect API-key auth (CI / non-interactive); otherwise uses the keychain profile
# stored via `xcrun notarytool store-credentials`.
NOTARY_PROFILE="${NOTARY_PROFILE:-JamfReports-Notary}"
if [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
  : "${NOTARY_KEY_ID:?NOTARY_KEY_ID must be set when NOTARY_KEY_PATH is set}"
  : "${NOTARY_ISSUER:?NOTARY_ISSUER must be set when NOTARY_KEY_PATH is set}"
  NOTARY_AUTH_ARGS=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  NOTARY_AUTH_DESC="API key ${NOTARY_KEY_ID}"
else
  NOTARY_AUTH_ARGS=(--keychain-profile "$NOTARY_PROFILE")
  NOTARY_AUTH_DESC="profile: $NOTARY_PROFILE"
fi
if [[ "$CONFIG" == "release" \
      && "$SIGNING_IDENTITY" != "-" \
      && -z "${SKIP_NOTARIZE:-}" ]]; then
  ZIP_OUT="build/Junco-notarize.zip"
  echo "→ packing for notarization: $ZIP_OUT"
  rm -f "$ZIP_OUT"
  /usr/bin/ditto -c -k --keepParent "$APP_OUT" "$ZIP_OUT"

  echo "→ submitting to Apple notary service ($NOTARY_AUTH_DESC)"
  if ! xcrun notarytool submit "$ZIP_OUT" \
       "${NOTARY_AUTH_ARGS[@]}" \
       --wait; then
    echo "✗ notarization failed — run 'xcrun notarytool log <id>' with the same auth for details" >&2
    exit 1
  fi

  echo "→ stapling notarization ticket"
  if ! xcrun stapler staple "$APP_OUT"; then
    echo "✗ stapler failed for $APP_OUT" >&2
    exit 1
  fi

  rm -f "$ZIP_OUT"
  echo "✓ notarized + stapled"
fi

echo "✓ built $APP_OUT"
echo "  open it with:  open $APP_OUT"
