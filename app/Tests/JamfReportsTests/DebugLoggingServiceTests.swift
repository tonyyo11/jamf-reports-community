import XCTest
@testable import JamfReports

final class DebugLoggingServiceTests: XCTestCase {
    // MARK: - Managed logging profile

    private func managedDefaults(
        _ subsystems: [String: Any], forced: Bool = true
    ) throws -> UserDefaults {
        let suite = "jr-managedlog-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(
            ForcedDefaults(suiteName: suite, forced: forced ? ["Subsystems"] : []))
        defaults.set(subsystems, forKey: "Subsystems")
        return defaults
    }

    func test_managed_readsTheBundledProfileShape() throws {
        let defaults = try managedDefaults([DebugLoggingService.subsystem: [
            "DEFAULT-OPTIONS": ["Enable-Level": "Debug", "Persist": "Debug"]]])
        XCTAssertEqual(DebugLoggingService.managed(defaults: defaults),
                       ManagedDebugLogging(persistVerbose: true, revealPrivate: nil))
    }

    func test_managed_readsTheLevelDictionaryAndPrivateData() throws {
        let defaults = try managedDefaults([DebugLoggingService.subsystem: [
            "DEFAULT-OPTIONS": ["Level": ["Enable": "Default", "Persist": "Default"],
                                "Enable-Private-Data": false]]])
        XCTAssertEqual(DebugLoggingService.managed(defaults: defaults),
                       ManagedDebugLogging(persistVerbose: false, revealPrivate: false))
    }

    func test_managed_isNilWithoutAProfileForThisSubsystem() throws {
        let options = ["DEFAULT-OPTIONS": ["Persist": "Debug"]]
        let unforced = try managedDefaults(
            [DebugLoggingService.subsystem: options], forced: false)
        XCTAssertNil(DebugLoggingService.managed(defaults: unforced))
        let other = try managedDefaults(["com.example.other": options])
        XCTAssertNil(DebugLoggingService.managed(defaults: other))
        XCTAssertNil(DebugLoggingService.managed(defaults: nil))
    }

    func test_managedLoggingText_namesEachSwitchOrNoProfile() {
        XCTAssertTrue(SettingsView.managedLoggingText(
            ManagedDebugLogging(persistVerbose: true, revealPrivate: nil))
            .hasSuffix("verbose logs on, private data not set."))
        let revealed = SettingsView.managedLoggingText(
            ManagedDebugLogging(persistVerbose: nil, revealPrivate: true))
        XCTAssertTrue(revealed.hasSuffix("Private values (server names, paths, account names) "
            + "are written to this Mac's unified log."), revealed)
        XCTAssertFalse(SettingsView.managedLoggingText(
            ManagedDebugLogging(persistVerbose: nil, revealPrivate: false))
            .contains("Private values"))
        XCTAssertEqual(SettingsView.managedLoggingText(nil),
                       "No configuration profile sets logging for \(ProductName.display).")
    }

    func test_oneMacCommands() {
        XCTAssertEqual(DebugLoggingService.enableCommand,
            "sudo log config --subsystem com.github.tonyyo11.jamf-reports-community "
            + "--mode \"level:debug,persist:debug\"")
        XCTAssertEqual(DebugLoggingService.resetCommand,
            "sudo log config --subsystem com.github.tonyyo11.jamf-reports-community --reset")
    }
}
