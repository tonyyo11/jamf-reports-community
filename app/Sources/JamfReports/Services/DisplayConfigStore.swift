import Foundation

/// Best-effort read of `display.percent_decimals` for the screens. Never throws: a missing
/// workspace, absent file or config that does not decode reads as one decimal.
enum DisplayConfigLoader {
    static func percentFormat(profile: String) -> PercentFormat {
        readPercentFormat(profile: profile) ?? .standard
    }

    /// The format config.yaml holds, one decimal where there is no workspace or no file, and nil
    /// where the file is there but does not load: that is no format at all, which a caller that
    /// replaces a format it already has keeps the old one for.
    static func readPercentFormat(profile: String) -> PercentFormat? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return .standard }
        let url = workspace.appendingPathComponent("config.yaml")
        guard ConfigLoader.isPresent(url) else { return .standard }
        return ConfigLoader.loadBestEffort(
            from: url, defaultsEffect: "percentages show one decimal")?.percentFormat
    }
}

/// Scoped write-back for `display.percent_decimals`, used by the Customize screen, like
/// `HTMLReportConfigWriter`: one key on the `display:` block as the file holds it now.
enum DisplayConfigWriter {
    /// Leaving one decimal where the file never set the key changes nothing.
    static func apply(percentDecimals: Int, to root: inout YAMLCodec.YAMLMapping) {
        var display = root.value(for: "display")?.mapping ?? .init(entries: [])
        let value = percentDecimals == 0 ? 0 : 1
        if value == 1, display.value(for: "percent_decimals") == nil { return }
        display.set("percent_decimals", value: .scalar(.int(value)))
        root.set("display", value: .mapping(display))
    }

    @discardableResult
    static func save(
        percentDecimals: Int, profile: String, ifBlockUnchangedFrom base: ConfigBlockBase? = nil
    ) throws -> (stamp: ConfigFileStamp, report: ConfigSaveReport, block: YAMLCodec.YAMLValue?) {
        guard ProfileService.isValid(profile) else {
            throw HTMLReportConfigWriter.WriteError.invalidProfile(profile)
        }
        return try ConfigService.saveBlock(
            key: "display", profile: profile, verifyText: ConfigService.requireLoads,
            ifBlockUnchangedFrom: base
        ) {
            apply(percentDecimals: percentDecimals, to: &$0)
        }
    }
}
