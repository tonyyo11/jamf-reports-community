# Junco Release Pipeline

Scripts for producing signed, notarized, and packaged macOS app releases.

## Prerequisites

Before running a release, ensure your machine has:

1. **Developer ID certificate** in Keychain
   - Use `security find-identity -p codesigning` to list available identities
   - The certificate common name must match the `DEVELOPER_ID_APP` env var

2. **Apple notarization credentials**
   - Store credentials once: `xcrun notarytool store-credentials`
   - Creates a keychain profile (used as `NOTARY_KEYCHAIN_PROFILE`)
   - Requires an Apple ID with Developer Program membership

## Quick Start

```bash
cd app

RELEASE_VERSION=X.Y.Z \
DEVELOPER_ID_APP="Developer ID Application: Your Name (XXXXXXXXXX)" \
NOTARY_KEYCHAIN_PROFILE="apple-id-profile" \
./scripts/release.sh
```

Exit code 0 = success. Exit code 1 = failure (see stderr for details).

## Betas

A beta is built, signed and notarized by the same pipeline with `RELEASE_CHANNEL=beta`. It
leaves out `RELEASE=1`, so the app is stamped `JRReleaseChannel` = `beta` and the artifacts are
named `Junco-X.Y.Z-beta<build>.dmg` (and `.pkg`), where `<build>` is the git commit
count. The app's own version stays `X.Y.Z`; the sidebar footer, About and diagnostic bundle
add `beta` and the build number. `RELEASE_CHANNEL` takes `release` (the default) or `beta`;
anything else stops the script before it builds.

```bash
cd app

RELEASE_CHANNEL=beta \
RELEASE_VERSION=X.Y.Z \
DEVELOPER_ID_APP="Developer ID Application: Your Name (XXXXXXXXXX)" \
NOTARY_KEYCHAIN_PROFILE="apple-id-profile" \
./scripts/release.sh
```

1. Tag `vX.Y.Z-betaN` (`N` counts up from 1: `v3.0.0-beta1`, `v3.0.0-beta2`) and push the
   tag. `release.yml` creates a draft GitHub Release and marks a tag with a `-` suffix as a
   pre-release.
2. Attach the `.dmg` (and the `.pkg`, if built), write the notes, publish the draft as a
   pre-release.
3. Tell testers where betas are published (the Releases page). The update check reads
   `releases/latest`, which never lists a pre-release, so beta1 to beta2 is not announced in
   the app. A beta-channel app is offered the stable `X.Y.Z` when it ships.
4. For the final release, run the pipeline without `RELEASE_CHANNEL` and tag `vX.Y.Z`.

`test-versioning.zsh` covers the channel switch and the artifact names it produces;
`AppUpdateCheckTests` covers the update rule.

## Outputs

After a successful release:

```
app/build/
├── Junco.app           # Signed, notarized app bundle
├── dSYMs/              # One per release build, Junco-X.Y.Z-<build>-<UUID>.dSYM
└── Junco-X.Y.Z.dmg     # Distribution DMG (signed, notarized, stapled)
```

Copy the build's dSYM beside its `.dmg` and `.pkg`: it is the only way to get line numbers from
a crash report of that build. Never attach it to a release, since it holds paths from the Mac
that built it. Builds do not remove older ones; delete them yourself when those builds are gone.

The installer package is a separate step, run from `app/` after the app is built and
signed (see `build-pkg.sh` below). It writes `app/build/Junco-X.Y.Z.pkg`.

Upload the `.dmg` (and the `.pkg`, if you built one) to GitHub Releases. The app has no built-in auto-updater —
the "Check for Updates…" menu item opens the GitHub Releases page so users can
download the latest build.

## Script Details

### `release.sh`

Top-level orchestrator. Runs steps in order: build → sign → notarize → package.

**Environment variables:**
- `RELEASE_CHANNEL` — optional, `release` (default) or `beta`; see Betas above
- `RELEASE_VERSION` — Version string (e.g., `X.Y.Z`) (required)
- `DEVELOPER_ID_APP` — Developer ID identity name (e.g., `Developer ID Application: Your Name (XXXXXXXXXX)`) (required)
- `NOTARY_KEYCHAIN_PROFILE` — Keychain profile name for notarization credentials (required)

**Exit codes:**
- 0 = Success
- 1 = Build, signing, notarization, or packaging failed

**Idempotent:** Each step is safe to re-run. Earlier steps are re-executed if needed.

### `sign-release.sh`

Signs the app bundle with a Developer ID certificate. Uses Hardened Runtime and embedded entitlements.

**Arguments:** `$1` = Developer ID identity (same as `DEVELOPER_ID_APP`)

**Process:**
1. Verify identity exists in Keychain
2. Sign all frameworks (deepest-first)
3. Sign all dylibs in Frameworks/
4. Sign main executable with entitlements
5. Verify final signature

**Exit codes:**
- 0 = Signature verified
- 1 = Identity not found, signing failed, or verification failed

**Idempotent:** Re-running overwrites previous signatures and re-verifies.

### `notarize-release.sh`

Submits the app to Apple's notarization service and staples the ticket.

**Arguments:** `$1` = Keychain profile name (from `xcrun notarytool store-credentials`)

**Process:**
1. Verify signature before submission
2. Create temporary ZIP
3. Submit to `xcrun notarytool` (with `--wait`)
4. Parse result for success/rejection
5. Staple ticket to app
6. Verify final signature

**Exit codes:**
- 0 = Notarization successful and ticket stapled
- 1 = Pre-flight signature check failed, submission failed, or rejection

**Idempotent:** Creates temporary files in a cleanup trap; safe to re-run.

### `package-dmg.sh`

Packages the notarized app into a distributable DMG.

**Arguments:** `$1` = Version string (optional). The DMG is named from the built app's
`Info.plist`; a version given here is only checked against the app's
`CFBundleShortVersionString`.

**Process:**
1. Remove a staging directory left from an earlier run
2. Create staging directory
3. Copy app to staging
4. Create Applications symlink
5. Build UDZO-compressed DMG with `hdiutil`
6. Unless `SKIP_NOTARIZE` is set: sign the DMG, submit it to `xcrun notarytool`, staple
   and validate it (needs `DEVELOPER_ID_APP` and notary credentials)

**Exit codes:**
- 0 = DMG created successfully
- 1 = App not found, the app's build number is not an integer, the version argument does not
  match the app's version, or DMG creation failed

**Idempotent:** Safe to re-run. A DMG from an earlier run stays until the app checks pass;
`hdiutil create -ov` then replaces it.

### `build-pkg.sh` (in `app/`, not `app/scripts/`)

Builds the installer package from an already-built, signed `build/Junco.app`.
It is not part of `release.sh`.

**Arguments:** `$1` = `debug` (default) or `release`. Only `release` verifies the app
signature, notarizes and staples the package, and names it as a release
(`Junco-X.Y.Z.pkg`); a `debug` package is named as a beta and is not notarized. Both refuse an
app that carries a path from the Mac that built it, so both need the app from
`build-app.sh release`. `package-dmg.sh` refuses it too.

**Environment variables:** `TEAM_ID` (required, picks the Developer ID Installer
identity), `INSTALLER_IDENTITY` (optional override), `NOTARY_PROFILE` (default
`JamfReports-Notary`), `SKIP_NOTARIZE`.

The package installs `Junco.app` to `/Applications`. Its one script, `preinstall`
(`scripts/pkg-scripts/`, tested by `scripts/test-preinstall.zsh`), renames an installed
2.x `JamfReports.app` to `Junco.app` first, after checking it is intact and signed by
`TEAM_ID`, leaves a link at the old name so that scheduled runs go on, and re-points
`/usr/local/bin/jamf-reports` when it names the old copy. Beside that link it adds
`/usr/local/bin/junco`, only where nothing has the name and `/usr/local` and `/usr/local/bin` are
owned by root, with no write permission for group or others. Where `Junco.app` is already there,
it deletes the checked old copy instead, once the old name has its link. It leaves the copy where
a process has it open, where any process runs a program of that name, or where `lsof` or `ps`
cannot say. It deletes nothing else
and never fails the install; its outcome is in `junco-rename:` lines in the installer log.

## What CI does

`.github/workflows/release.yml` runs on a `v*` tag and creates the GitHub Release as a
draft, with a source zip and `SHA256SUMS` attached and no generated notes. It does not
build, sign or notarize the app; the steps above run on the maintainer's Mac, which then
adds the written notes and the signed `.pkg` and `.dmg` and publishes the draft.

The `SHA256SUMS` that CI attaches has only the zip's line. Add the installers' lines before
publishing, from the folder that holds the signed files (a beta's names carry
`-beta<build>`). `files` names only the installers this run uploads: the command replaces their
lines and keeps every other, so it can be run again after a rebuild, and it uploads nothing if
a step before the upload fails.

`release.sh` builds a `.dmg` and no `.pkg`. With no new `.pkg`, take it out of `files`; the line
of a `.pkg` already on the release then stays. If that `.pkg` is from an earlier build than the
new `.dmg`, build it again or delete it from the release.

```bash
files=(Junco-X.Y.Z.dmg Junco-X.Y.Z.pkg) &&
gh release download vX.Y.Z --pattern SHA256SUMS --clobber &&
{ grep -v -F -f <(printf '%s\n' "${files[@]}") SHA256SUMS && shasum -a 256 "${files[@]}"; } > SUMS.new &&
mv SUMS.new SHA256SUMS &&
gh release upload vX.Y.Z "${files[@]}" SHA256SUMS --clobber
```

## Troubleshooting

### Identity not found in Keychain

```
✗ Identity not found in keychain: Developer ID Application: Your Name (XXXXXXXXXX)
```

**Fix:**
1. List available identities: `security find-identity -p codesigning`
2. Update `DEVELOPER_ID_APP` to match exactly
3. Ensure Developer ID certificate is not expired: `security find-identity -p codesigning | grep Developer`

### Notarization rejected

Common reasons:
- **Code signature invalid** — Run sign-release.sh separately and verify first
- **Entitlements invalid** — Check `app/JamfReports.entitlements` syntax
- **Malicious code detected** — Submit a request to Apple to review (Apple Support)
- **Rate limited** — Wait a few minutes and retry

**Debug:**
```bash
# View full notarization status
xcrun notarytool info <submission-id> --keychain-profile <profile>

# View rejection reason
xcrun notarytool log <submission-id> --keychain-profile <profile> jamfreports.json
```

### DMG creation failed

Ensure app bundle exists and is readable:
```bash
ls -la app/build/Junco.app
```

## Development Notes

All scripts are:
- POSIX-compliant zsh (`#!/bin/zsh`, `set -euo pipefail`)
- Self-contained, except for one shared library: `lib/versioning.zsh` holds the
  release-channel, build-number and artifact-naming rules, and the release build's dSYM and
  build-path checks, that `build-app.sh`, `build-pkg.sh` and `package-dmg.sh` all source. `test-versioning.zsh` tests it
  (`zsh scripts/test-versioning.zsh`), and CI runs that test on every push.
- `check-test-only-symbols.zsh` fails when a type or func in `Sources` is referenced
  only from `Tests` (deliberate seams go in `test-only-symbols.allow`, each with a
  reason); `test-check-test-only-symbols.zsh` tests it. CI and `.githooks/pre-push` run the check.
- Idempotent where possible (safe to re-run)
- Fail-fast with clear error messages

Never run signing or notarization directly — use the orchestrator script `release.sh`, with
`RELEASE_CHANNEL=beta` for a beta.
