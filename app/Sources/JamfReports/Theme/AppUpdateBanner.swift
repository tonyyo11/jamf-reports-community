import AppKit
import SwiftUI

/// The app-wide strip that reports a newer stable release. It links to the release page and
/// never downloads anything; Skip this version hides it until a later release.
struct AppUpdateBanner: View {
    let model: AppUpdateModel

    var body: some View {
        if let release = model.bannerRelease {
            InlineBanner(
                icon: "arrow.down.circle",
                tone: .info,
                action: InlineBannerAction(
                    label: L("View release"), icon: "arrow.up.right.square",
                    help: L("Open the release notes on GitHub. Nothing is downloaded.")
                ) { if let page = release.page { NSWorkspace.shared.open(page) } }
            ) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(ProductName.display) \(release.version) is available")
                        .font(.callout)
                        .foregroundStyle(InlineBannerTone.info.color)
                    HStack(spacing: 6) {
                        Text(Self.detail(current: AppVersionState.displayVersion))
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.fgMuted)
                        Button("Skip this version") { model.skip(release.version) }
                            .buttonStyle(.link)
                            .font(.caption)
                            .help("Hide this notice until a later release.")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }

    static func detail(current: String) -> String {
        L("You have \(current). Read what changed, then update when it suits you.")
    }
}

#if DEBUG
#Preview("App update available") {
    // A suite of its own, so the preview never writes the app's preferences.
    let defaults = UserDefaults(suiteName: "com.jamfreports.preview.update") ?? AppSupport.defaults
    defaults.set("v99.0.0", forKey: AppUpdateCheck.latestTagKey)
    defaults.removeObject(forKey: AppUpdateCheck.skippedVersionKey)
    return AppUpdateBanner(model: AppUpdateModel(defaults: defaults, currentVersion: "3.0.0"))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
