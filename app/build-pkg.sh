#!/bin/zsh
# Build a distributable Junco-<version>.pkg (distribution-style) from an
# already-built .app bundle. Produces a signed, notarized, stapled .pkg
# suitable for upload to a Jamf Pro package repo, distribution via Self
# Service, or hosting on GitHub Releases.
#
# The .app is installed to /Applications/Junco.app on the target. Its preinstall
# (scripts/pkg-scripts, tested by scripts/test-preinstall.zsh) renames an installed
# 2.x JamfReports.app to Junco.app first, so an upgrade leaves one app.
#
# Usage:
#   ./build-pkg.sh [debug|release]         (default: debug)
#
# Only `release` verifies the app's signature and notarizes the package, and
# only `release` may name it like a release (Junco-2.8.0.pkg). `debug`
# always names it as a beta, even when the app carries the release channel.
#
# Environment:
#   INSTALLER_IDENTITY   productsign identity (default: auto-pick Developer ID
#                        Installer for team TEAM_ID)
#   TEAM_ID              Apple Developer team ID to match in keychain (required)
#   SKIP_NOTARIZE        set to any value to skip notarization (default for debug)
#   NOTARY_PROFILE       xcrun notarytool keychain profile name
#                        (default: JamfReports-Notary)
#
# The .app must already exist at build/Junco.app and must already be
# signed with a Developer ID Application certificate. Run build-app.sh first.

set -euo pipefail

cd "$(dirname "$0")"

# Version validation and artifact naming, shared with build-app.sh and
# scripts/package-dmg.sh (scripts/test-versioning.zsh covers them in CI).
# shellcheck source-path=SCRIPTDIR source=scripts/lib/versioning.zsh
source "${PWD}/scripts/lib/versioning.zsh"
# shellcheck source-path=SCRIPTDIR source=scripts/lib/bundle-layout.zsh
source "${PWD}/scripts/lib/bundle-layout.zsh"

CONFIG="${1:-debug}"
APP_PATH="build/Junco.app"
PKG_STAGING="build/pkg-staging"
COMPONENT_PKG="build/Junco-component.pkg"
COMPONENT_PLIST="build/Junco-component.plist"
DISTRIBUTION_XML="build/Distribution.xml"
PKG_UNSIGNED="build/Junco-unsigned.pkg"
PKG_SCRIPTS="build/pkg-scripts"

# Bundle identifier — must match the .app's CFBundleIdentifier so MDM
# inventory aligns. ".pkg" suffix distinguishes the installer package
# identifier from the app identifier in receipts.
PKG_BUNDLE_ID="com.tonyyo.jamfreports.pkg"

if [[ ! -d "$APP_PATH" ]]; then
  echo "✗ $APP_PATH not found. Run ./build-app.sh release first." >&2
  exit 1
fi

# For release builds, the .app must already be signed.
if [[ "$CONFIG" == "release" ]]; then
  if ! codesign --verify --deep --strict "$APP_PATH" 2>/dev/null; then
    echo "✗ $APP_PATH is not properly signed — run ./build-app.sh release first" >&2
    exit 1
  fi
fi

# Read marketing version, build number, and release channel from the .app's
# Info.plist. JRReleaseChannel ("release"/"beta") decides naming; a missing
# key (older .app) defaults to beta.
PLIST="$APP_PATH/Contents/Info.plist"
APP_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST") || {
  echo "✗ could not read CFBundleShortVersionString from $PLIST" >&2
  exit 1
}
APP_BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST") || {
  echo "✗ could not read CFBundleVersion from $PLIST" >&2
  exit 1
}
APP_CHANNEL=$(/usr/libexec/PlistBuddy -c "Print :JRReleaseChannel" "$PLIST" 2>/dev/null || echo "beta")

# Only a release-configuration package is signature-checked and notarized, so
# only that one may be named like a release (the default configuration is debug).
PKG_CHANNEL="$(jr_package_channel "$CONFIG" "$APP_CHANNEL")"
if [[ "$CONFIG" != "release" && "$APP_CHANNEL" == "release" ]]; then
  echo "⚠ '$CONFIG' packaging of a release-channel app: naming the package as a beta" >&2
  echo "  (not signature-checked or notarized). Run ./build-pkg.sh release for a release." >&2
fi

if ! jr_is_valid_marketing_version "$APP_VERSION"; then
  echo "✗ unexpected CFBundleShortVersionString: '$APP_VERSION' (want N.N or N.N.N)" >&2
  exit 1
fi
if ! jr_is_valid_build_number "$APP_BUILD"; then
  echo "✗ unexpected CFBundleVersion: '$APP_BUILD' (must be a monotonic integer)" >&2
  exit 1
fi

# Any channel but exactly "release" (a missing key included) gets the -betaN
# suffix: Junco-2.8.0-beta812.pkg, or Junco-2.8.0.pkg on release.
PKG_OUT="$(jr_artifact_path build "$APP_VERSION" "$APP_BUILD" "$PKG_CHANNEL" pkg)"
# productbuild's `--version` flag is a string — pkg receipts store it as-is.
PKG_VERSION="$(jr_artifact_version "$APP_VERSION" "$APP_BUILD" "$PKG_CHANNEL")"

TEAM_ID="${TEAM_ID:?set TEAM_ID to your Apple Developer Team ID}"
# It is written into a script that runs as root, so only the shape Apple issues is accepted.
if [[ ! "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "✗ TEAM_ID must be ten capital letters and digits, got: '$TEAM_ID'" >&2
  exit 1
fi

echo "→ staging .app for pkgbuild"
rm -rf "$PKG_STAGING"
mkdir -p "$PKG_STAGING"
cp -R "$APP_PATH" "$PKG_STAGING/Junco.app"
jr_verify_layout "$PKG_STAGING/Junco.app" || exit 1

# Strip extended attributes that productbuild may otherwise complain about
# (com.apple.quarantine from the original .app download, com.apple.provenance).
xattr -cr "$PKG_STAGING"
jr_verify_seal "$PKG_STAGING/Junco.app" || exit 1
# Refuses a debug app, or one built without stripping, in either configuration.
jr_verify_no_build_paths "$PKG_STAGING/Junco.app" "${PWD%/*}" || exit 1

# Pin the bundle as non-relocatable so an install always lands in /Applications,
# whatever the build host's pkgbuild default is (it was relocatable before macOS 27).
cat > "$COMPONENT_PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
    <dict>
        <key>RootRelativeBundlePath</key>
        <string>Junco.app</string>
        <key>BundleIsRelocatable</key>
        <false/>
        <key>BundleIsVersionChecked</key>
        <true/>
        <key>BundleOverwriteAction</key>
        <string>upgrade</string>
        <key>BundleHasStrictIdentifier</key>
        <true/>
    </dict>
</array>
</plist>
PLIST

echo "→ staging the preinstall"
rm -rf "$PKG_SCRIPTS"
cp -R scripts/pkg-scripts "$PKG_SCRIPTS"
sed "s/@TEAM_ID@/${TEAM_ID}/" scripts/pkg-scripts/preinstall > "$PKG_SCRIPTS/preinstall"
chmod 755 "$PKG_SCRIPTS/preinstall"
if ! grep -q "\"${TEAM_ID}\"" "$PKG_SCRIPTS/preinstall"; then
  echo "✗ the team identifier was not written into the preinstall" >&2
  exit 1
fi

echo "→ building component pkg"
rm -f "$COMPONENT_PKG"
pkgbuild \
  --root "$PKG_STAGING" \
  --component-plist "$COMPONENT_PLIST" \
  --identifier "$PKG_BUNDLE_ID" \
  --version "$PKG_VERSION" \
  --install-location "/Applications" \
  --ownership recommended \
  --scripts "$PKG_SCRIPTS" \
  "$COMPONENT_PKG"

# An empty <relocate/> means no bundle may be moved by the installer.
RELOCATE_CHECK="$(mktemp -d)/expanded"
pkgutil --expand "$COMPONENT_PKG" "$RELOCATE_CHECK"
if ! grep -q '<relocate/>' "$RELOCATE_CHECK/PackageInfo"; then
  echo "✗ component pkg would relocate the bundle (BundleIsRelocatable not applied)" >&2
  exit 1
fi
PKG_HAS="$RELOCATE_CHECK/Scripts"
if [[ ! -x "$PKG_HAS/preinstall" || ! -f "$PKG_HAS/rename-lib.zsh" ]]; then
  echo "✗ component pkg does not carry the preinstall and its library" >&2
  exit 1
fi
rm -rf "$(dirname "$RELOCATE_CHECK")"

echo "→ writing Distribution.xml"
# `hostArchitectures="arm64"` refuses Intel Macs at install time: build-app.sh
# builds for the host architecture, so the shipped .app is Apple silicon only.
# ponytail: literal arm64; derive it from `lipo -archs` if the build ever goes universal.
# `allowed-os-versions` enforces macOS 15+ at install time,
# matching the .app's LSMinimumSystemVersion. `customize="never"` hides the
# component picker since there's only one component.
cat > "$DISTRIBUTION_XML" <<DIST
<?xml version="1.0" encoding="utf-8" standalone="no"?>
<installer-gui-script minSpecVersion="2">
    <title>Junco</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
    <allowed-os-versions>
        <os-version min="15.0"/>
    </allowed-os-versions>
    <volume-check>
        <allowed-os-versions>
            <os-version min="15.0"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="${PKG_BUNDLE_ID}"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="${PKG_BUNDLE_ID}" visible="false">
        <pkg-ref id="${PKG_BUNDLE_ID}"/>
    </choice>
    <pkg-ref id="${PKG_BUNDLE_ID}" version="${PKG_VERSION}" onConclusion="none">Junco-component.pkg</pkg-ref>
</installer-gui-script>
DIST

echo "→ building distribution pkg"
rm -f "$PKG_UNSIGNED"
productbuild \
  --distribution "$DISTRIBUTION_XML" \
  --package-path "build" \
  "$PKG_UNSIGNED"

# Resolve Developer ID Installer identity.
# Match by team ID inside the cert name — stable across cert renewals.
# Set TEAM_ID in the environment; e.g.: export TEAM_ID=XXXXXXXXXX
if [[ -z "${INSTALLER_IDENTITY:-}" ]]; then
  INSTALLER_IDENTITY=$(security find-identity -v 2>/dev/null \
    | awk -v team="(${TEAM_ID})" '
        /Developer ID Installer/ && index($0, team) { print $2; exit }
      ')
  if [[ -z "$INSTALLER_IDENTITY" ]]; then
    echo "✗ no Developer ID Installer identity for team $TEAM_ID found." >&2
    echo "  Request one at developer.apple.com → Certificates → Developer ID Installer," >&2
    echo "  install it into your keychain, then re-run." >&2
    echo "  Override with INSTALLER_IDENTITY=<hash-or-name> or TEAM_ID=<team>." >&2
    exit 1
  fi
fi

echo "→ signing pkg: $INSTALLER_IDENTITY"
rm -f "$PKG_OUT"
productsign --sign "$INSTALLER_IDENTITY" --timestamp "$PKG_UNSIGNED" "$PKG_OUT"

# Verify the signature took. productsign exits 0 on success, but verifying
# closes the silent-failure gap.
if ! pkgutil --check-signature "$PKG_OUT" >/dev/null 2>&1; then
  echo "✗ pkg signature verification failed for $PKG_OUT" >&2
  exit 1
fi

rm -f "$PKG_UNSIGNED" "$COMPONENT_PKG" "$COMPONENT_PLIST" "$DISTRIBUTION_XML"
rm -rf "$PKG_STAGING" "$PKG_SCRIPTS"

# Notarize when: release mode, real identity, SKIP_NOTARIZE not set.
# Auth: NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER (API key) or keychain profile.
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
if [[ "$CONFIG" == "release" && -z "${SKIP_NOTARIZE:-}" ]]; then
  echo "→ submitting pkg to Apple notary service ($NOTARY_AUTH_DESC)"
  if ! xcrun notarytool submit "$PKG_OUT" \
       "${NOTARY_AUTH_ARGS[@]}" \
       --wait; then
    echo "✗ notarization failed" >&2
    exit 1
  fi
  echo "→ stapling notarization ticket"
  xcrun stapler staple "$PKG_OUT"
  echo "✓ notarized + stapled"
fi

echo "✓ $PKG_OUT"
echo "  size: $(du -sh "$PKG_OUT" | awk '{print $1}')"
