#!/bin/zsh
# Orchestrate a complete signed, notarized, packaged macOS app release.
# Produces: a signed, notarized .app and a distribution .dmg.
#
# Usage:
#   RELEASE_VERSION=2.1.0 \
#   DEVELOPER_ID_APP="Developer ID Application: Tony Young (XXXXXXXXXX)" \
#   NOTARY_KEYCHAIN_PROFILE="apple-id-profile" \
#   ./scripts/release.sh
#
# The three variables above are required. RELEASE_CHANNEL=beta builds a signed, notarized
# beta instead (no RELEASE=1, so the artifacts are named X.Y.Z-beta<build>); it defaults to
# release. Exits 1 on missing vars, an unknown channel or step failure.

set -euo pipefail

cd "$(cd -- "$(dirname -- "$0")/.." && pwd -P)"

# Artifact naming, shared with build-app.sh, build-pkg.sh and package-dmg.sh
# (scripts/test-versioning.zsh covers it in CI).
# shellcheck source-path=SCRIPTDIR source=lib/versioning.zsh
source "${PWD}/scripts/lib/versioning.zsh"

# Require all release variables upfront
: "${RELEASE_VERSION:?RELEASE_VERSION env var not set (e.g. 2.1.0)}"
: "${DEVELOPER_ID_APP:?DEVELOPER_ID_APP env var not set (e.g. Developer ID Application: Tony Young (XXXXXXXXXX))}"
: "${NOTARY_KEYCHAIN_PROFILE:?NOTARY_KEYCHAIN_PROFILE env var not set (notarytool keychain profile name)}"

# "release" (default) or "beta"; anything else stops here.
RELEASE_FLAG="$(jr_release_flag "${RELEASE_CHANNEL:-release}")" || exit 1

export DEVELOPER_ID_APP NOTARY_KEYCHAIN_PROFILE RELEASE_VERSION
# package-dmg.sh reads the profile under its own name; without this bridge the DMG
# notarizes only when the profile happens to be called JamfReports-Notary.
export NOTARY_PROFILE="${NOTARY_KEYCHAIN_PROFILE}"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Junco Release Pipeline"
echo "Version: ${RELEASE_VERSION} ($(jr_release_channel "${RELEASE_FLAG}"))"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo

# Step 1: Build release bundle.
# RELEASE=1 (the release channel) or RELEASE=0 (beta) stamps the channel into Info.plist,
# and package-dmg.sh names the DMG from it; MARKETING_VERSION pins
# the .app's semver to the declared RELEASE_VERSION so the two never drift.
# SKIP_NOTARIZE=1 defers notarization to the dedicated step 3 (notarize-release.sh)
# so the .app is not notarized+stapled here and then immediately re-signed in
# step 2, which would otherwise invalidate the staple.
echo "→ Building release bundle..."
# Build with the identity step 2 signs with, so the tick agent's SpawnConstraint names its team.
# shellcheck source-path=SCRIPTDIR source=lib/spawn-constraint.zsh
source "$(cd -- "$(dirname -- "$0")" && pwd -P)/lib/spawn-constraint.zsh"
BUILD_TEAM_ID="$(jr_identity_team_id "${DEVELOPER_ID_APP}")"
if [[ -z "$BUILD_TEAM_ID" ]]; then
  echo "✗ could not read the team ID from ${DEVELOPER_ID_APP}" >&2
  exit 1
fi
if ! RELEASE="${RELEASE_FLAG}" MARKETING_VERSION="${RELEASE_VERSION}" SKIP_NOTARIZE=1 \
    TEAM_ID="${BUILD_TEAM_ID}" SIGNING_IDENTITY="${DEVELOPER_ID_APP}" ./build-app.sh release; then
  echo "✗ build-app.sh release failed" >&2
  exit 1
fi
echo "✓ Release bundle built"
echo

# Step 2: Sign with Developer ID
echo "→ Signing app bundle..."
if ! ./scripts/sign-release.sh "${DEVELOPER_ID_APP}"; then
  echo "✗ sign-release.sh failed" >&2
  exit 1
fi
echo "✓ App signed"
echo

# Step 3: Notarize and staple
echo "→ Notarizing and stapling..."
if ! ./scripts/notarize-release.sh "${NOTARY_KEYCHAIN_PROFILE}"; then
  echo "✗ notarize-release.sh failed" >&2
  exit 1
fi
echo "✓ App notarized and stapled"
echo

# Step 4: Package DMG
echo "→ Packaging DMG..."
if ! ./scripts/package-dmg.sh "${RELEASE_VERSION}"; then
  echo "✗ package-dmg.sh failed" >&2
  exit 1
fi
echo "✓ DMG packaged"
echo

# Summary
APP_PATH="$(pwd)/build/Junco.app"
# package-dmg.sh named the DMG from the channel step 1 stamped.
DMG_PATH="$(jr_artifact_path "$(pwd)/build" "${RELEASE_VERSION}" "$(jr_build_number)" \
  "$(jr_release_channel "${RELEASE_FLAG}")" dmg)"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Release Complete"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo
echo "Signed & notarized app:"
echo "  ${APP_PATH}"
echo
echo "Distribution DMG:"
echo "  ${DMG_PATH}"
echo
echo "Next: upload the .dmg to a GitHub Release."
echo "Keep this build's dSYM from app/build/dSYMs/ beside it. Never upload it."
echo
