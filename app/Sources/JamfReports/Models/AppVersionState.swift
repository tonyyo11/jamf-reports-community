import Foundation

/// Resolves the running app's user-facing version string.
@MainActor
struct AppVersionState {
    /// Compile-time fallback semver, used when there is no app bundle (tests,
    /// `swift run`). MUST equal `MARKETING_VERSION` in `build-app.sh` — a test
    /// (`AppVersionDriftTests`) enforces this so a half-finished version bump
    /// fails CI instead of shipping a stale fallback.
    nonisolated static let fallbackVersion = "3.0.0"

    // Version string: pull from the bundle when available, fall back to the
    // compile-time constant so tests (which have no app bundle) still behave.
    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? fallbackVersion
    }

    /// True for a build stamped `JRReleaseChannel` = `beta` (`build-app.sh` without `RELEASE=1`).
    /// A beta carries the same `CFBundleShortVersionString` as the release it leads up to, so
    /// this and `buildNumber` are what tell the two apart. A bundle with no channel (tests,
    /// `swift run`) is not a beta.
    nonisolated static var isBeta: Bool {
        Bundle.main.object(forInfoDictionaryKey: "JRReleaseChannel") as? String == "beta"
    }

    /// The name the About menu item carries; `Jamf Reports` where there is no app bundle.
    nonisolated static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Jamf Reports"
    }

    /// `CFBundleVersion`, the commit count the build was made at; nil with no app bundle.
    nonisolated static var buildNumber: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// `3.0.0` for a release and `3.0.0 beta (812)` for a beta, as the sidebar footer, About,
    /// the update banner and the diagnostic bundle show it.
    nonisolated static var displayVersion: String {
        displayVersion(version: currentVersion, isBeta: isBeta, build: buildNumber)
    }

    /// `displayVersion`, or `dev` where there is no app bundle, so a `swift run` build says so.
    nonisolated static var screenVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") == nil
            ? "dev" : displayVersion
    }

    nonisolated static func displayVersion(
        version: String, isBeta: Bool, build: String?
    ) -> String {
        guard isBeta else { return version }
        guard let build, !build.isEmpty else { return "\(version) beta" }
        return "\(version) beta (\(build))"
    }
}
