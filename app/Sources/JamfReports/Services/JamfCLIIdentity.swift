import Foundation
import Synchronization

/// Pinned identity values used to verify the jamf-cli binary's code signature
/// before passing user-supplied OAuth credentials to it (P9-A-07 follow-up),
/// and before launching the binary on routine command paths (M-01 follow-up).
///
/// The Team ID is the 10-character developer team identifier embedded in
/// jamf-cli's signing certificate chain. It can be confirmed on a trusted
/// Mac with:
///
///     codesign -dv --verbose=4 $(which jamf-cli) 2>&1 | grep TeamIdentifier
///
/// MUST be filled in with the real Jamf Software, LLC Team ID before any
/// production release. Leaving the value `nil` here keeps the verification
/// hook advisory (logged but not enforced) so dev builds against an
/// unsigned local jamf-cli still work.
enum JamfCLIIdentity {

    /// Pinned Team ID for jamf-cli releases published by Jamf Software, LLC.
    ///
    /// Confirmed via: codesign -dv --verbose=4 $(which jamf-cli) 2>&1 | grep TeamIdentifier
    /// Signature verification is enforced as a hard gate in OnboardingFlow.registerJamfCLIProfile
    /// before OAuth credentials are written to the binary's stdin, and in
    /// `CLIBridge.run` / `runAndCapture` before each process is spawned on
    /// routine command paths.
    static let expectedTeamID: String? = "483DWKW443"

    /// Whether to enforce a successful signature check on jamf-cli before
    /// handing it OAuth credentials or invoking it for a command. Driven by
    /// `expectedTeamID` being set.
    static var enforceSignatureCheck: Bool { expectedTeamID != nil }

    // MARK: - Verified-fingerprint cache (M-01)
    //
    // Onboarding and JamfCLIInstaller verify the binary signature once,
    // but `CLIBridge.run` previously launched it on every routine command
    // (collect, audit, backup, …) without re-checking. On Homebrew installs
    // `/opt/homebrew/bin/` is user-writable; a post-onboarding swap would
    // receive credentials. The cache below lets us re-verify cheaply on
    // every spawn, short-circuiting when the binary's fingerprint (resolved
    // path, size, mtime, ctime, inode) matches a previously-verified entry.

    /// Errors surfaced by `ensureVerifiedJamfCLI`. Distinct cases let the
    /// caller emit a precise user-facing diagnostic and let post-mortem
    /// log lines disambiguate failure modes.
    enum VerifyError: Error, Equatable {
        /// Codesign verifier returned `false`. Either the binary is
        /// unsigned, the signature is invalid, or the Team ID does not
        /// match the pinned `expectedTeamID`.
        case untrusted(path: String, teamID: String)
        /// `stat()` failed — the file does not exist or is unreadable.
        case probeFailed(path: String)
    }

    /// Fingerprint stored in the verified-binary cache. Keyed on the
    /// symlink-resolved path, size, modification time, change time and inode
    /// so any rewrite (homebrew upgrade, malicious swap, even a same-content
    /// `touch`) invalidates the cached approval. A restored mtime does not
    /// hide a replaced file (the replacement is a different inode) or an
    /// in-place overwrite followed by `utimes` (ctime cannot be set from
    /// userland, and every write, `utimes` or `chmod` moves it; a `chmod`
    /// therefore costs one extra verify, nothing more).
    struct Fingerprint: Hashable {
        let path: String
        let size: Int64
        let mtimeNanos: Int64
        let ctimeNanos: Int64
        let inode: UInt64
    }

    private static let verifiedFingerprints = Mutex<Set<Fingerprint>>([])

    /// Verify the jamf-cli binary at `executable` if enforcement is
    /// active. Returns `.success` when the binary is trusted (either
    /// from cache or from a fresh verify), `.failure` otherwise. The
    /// `verify` closure is injected for testability; production code
    /// uses `CodeSignVerifier.verify(url:expectedTeamID:)`.
    ///
    /// Cache contract: a successful verify inserts the binary's
    /// `(resolved path, size, mtime, ctime, inode)` fingerprint into a
    /// process-local set. The next call with the same fingerprint
    /// short-circuits. A binary swap (different size or inode) or a
    /// homebrew upgrade (different mtime) produces a different
    /// fingerprint and forces re-verification. `executable` may be a
    /// symlink (Homebrew's `/opt/homebrew/bin/jamf-cli`); the target is
    /// what is fingerprinted and verified. Failed verifies are never cached.
    ///
    /// - Parameters:
    ///   - executable: Absolute file URL of the binary to verify.
    ///   - expectedTeamID: Override for `JamfCLIIdentity.expectedTeamID`.
    ///     `nil` disables the gate (returns `.success` immediately) —
    ///     used in unit tests and in dev builds without a pinned ID.
    ///   - verify: Closure performing the actual signature check.
    ///     Default delegates to `CodeSignVerifier`.
    static func ensureVerifiedJamfCLI(
        executable: URL,
        expectedTeamID: String? = JamfCLIIdentity.expectedTeamID,
        verify: @Sendable (URL, String) -> Bool = { url, teamID in
            CodeSignVerifier.verify(url: url, expectedTeamID: teamID)
        }
    ) -> Result<URL, VerifyError> {
        guard let teamID = expectedTeamID else {
            return .success(executable)
        }

        guard let fingerprint = makeFingerprint(
            path: executable.resolvingSymlinksInPath().path) else {
            return .failure(.probeFailed(path: executable.path))
        }
        let verified = URL(fileURLWithPath: fingerprint.path)

        if cacheContains(fingerprint) {
            return .success(verified)
        }

        // The same file before and after the check, or the check may have seen another one
        // (a link swapped in while it ran): only then is it trusted and cached.
        guard verify(verified, teamID),
              makeFingerprint(path: fingerprint.path) == fingerprint else {
            return .failure(.untrusted(path: executable.path, teamID: teamID))
        }

        cacheInsert(fingerprint)
        return .success(verified)
    }

    /// The file to launch for `executable`: for jamf-cli, its symlink-resolved path, verified
    /// now (a cached fingerprint costs one `stat`), so a link repointed after an earlier check
    /// never launches an unverified file; any other binary as given. Nil when it fails.
    static func verifiedLaunchURL(
        for executable: URL,
        expectedTeamID: String? = JamfCLIIdentity.expectedTeamID,
        verify: @Sendable (URL, String) -> Bool = { url, teamID in
            CodeSignVerifier.verify(url: url, expectedTeamID: teamID)
        }
    ) -> URL? {
        guard executable.lastPathComponent == "jamf-cli" else { return executable }
        // The path that was fingerprinted, never resolved again.
        guard case .success(let verified) = ensureVerifiedJamfCLI(
            executable: executable, expectedTeamID: expectedTeamID, verify: verify)
        else { return nil }
        return verified
    }

    /// Drop every cached fingerprint. Exposed for tests; not used in
    /// production. Calling between tests prevents one test's verifier
    /// stub from contaminating another.
    static func clearVerificationCacheForTesting() {
        verifiedFingerprints.withLock { $0.removeAll() }
    }

    // MARK: - Cache primitives

    /// `path` is already resolved; `lstat` reads that entry itself and it must be a regular
    /// file, so a link swapped in after the resolve is refused, not followed. One call supplies
    /// every field, so they describe one file.
    private static func makeFingerprint(path resolved: String) -> Fingerprint? {
        var info = stat()
        guard lstat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Fingerprint(
            path: resolved, size: Int64(info.st_size),
            mtimeNanos: nanos(info.st_mtimespec),
            ctimeNanos: nanos(info.st_ctimespec),
            inode: UInt64(info.st_ino))
    }

    private static func nanos(_ time: timespec) -> Int64 {
        Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }

    private static func cacheContains(_ fp: Fingerprint) -> Bool {
        verifiedFingerprints.withLock { $0.contains(fp) }
    }

    private static func cacheInsert(_ fp: Fingerprint) {
        verifiedFingerprints.withLock { _ = $0.insert(fp) }
    }
}
