import SwiftUI
import XCTest
@testable import JamfReports

/// The shared controls as VoiceOver meets them (WCAG 2.2 AA): names, roles and states.
@MainActor
final class SharedControlsAccessibilityTests: XCTestCase {

    private func nodes(
        of view: some View, showing expected: String
    ) async throws -> [AccessibilityTree.Node] {
        try await AccessibilityTree.nodes(of: view) {
            $0.contains { $0.texts.contains { $0.contains(expected) } }
        }
    }

    func testASwitchIsSpokenAsASwitch() async throws {
        let found = try await nodes(
            of: PNPToggle(isOn: .constant(true), label: "Trend lines"), showing: "Trend lines")
        let node = try XCTUnwrap(found.first { $0.label == "Trend lines" }, "\(found)")
        XCTAssertTrue(
            node.role == "AXCheckBox" || node.subrole == "AXSwitch", "\(found)")
    }

    func testATileSpeaksItsFooterAndAMissingValue() async throws {
        let tile = StatTile(
            label: "Devices", value: TableCellText.dash,
            footer: AnyView(Text("bar")), footerLabel: "Devices by platform: Macs 3")
        let wanted = "Devices: Not available, Devices by platform: Macs 3"
        let found = try await nodes(of: tile, showing: wanted)
        XCTAssertTrue(found.contains { $0.label == wanted }, "\(found)")
    }

    func testEachCopyButtonOfAnEmptyStateNamesItsCommand() async throws {
        let view = EmptyStateView(
            title: "Nothing yet", message: "Collect first.",
            commands: ["jamf-reports collect --profile a", "jamf-reports collect --profile b"])
        let found = try await nodes(of: view, showing: "Nothing yet")
        let buttons = found.filter { $0.label == "Copy the command" }
        XCTAssertEqual(
            buttons.map(\.value),
            ["jamf-reports collect --profile a", "jamf-reports collect --profile b"], "\(found)")
        // The title is its own element, so the heading rotor can reach it.
        XCTAssertTrue(found.contains { $0.texts == ["Nothing yet"] }, "\(found)")
    }

    func testAFieldIsNamedByItsVisibleLabel() async throws {
        let field = PNPTextField(
            value: .constant(""), label: "Jamf Pro URL", placeholder: "https://example.test")
        let found = try await nodes(of: field, showing: "Jamf Pro URL")
        XCTAssertTrue(found.contains { $0.label == "Jamf Pro URL" }, "\(found)")
    }

    func testASecretFieldIsNamedByItsLabelAndSaysItHoldsASecret() async throws {
        let field = SecureSecretField(
            label: "API Key", placeholder: "School API key", holdsSecret: true,
            onFinalize: { _ in })
        let found = try await nodes(of: field, showing: "API Key")
        let node = try XCTUnwrap(found.first { $0.label == "API Key" }, "\(found)")
        XCTAssertEqual(node.placeholder, "Secret entered", "\(found)")
    }

    /// Sets each value in turn and tells the coordinator, as typing into the field does.
    private func typed(
        _ values: [String], into field: NSSecureTextField,
        of coordinator: SecureSecretField.Coordinator
    ) {
        for value in values {
            field.stringValue = value
            coordinator.controlTextDidChange(
                Notification(name: NSControl.textDidChangeNotification, object: field))
        }
    }

    func testAStoredSecretStillCountsAfterAReplacementIsTypedAndDeleted() {
        var reported: [Bool] = []
        let coordinator = SecureSecretField.Coordinator(
            onFinalize: { _ in }, onTextChange: { reported.append($0) })
        let field = NSSecureTextField()
        typed(["first"], into: field, of: coordinator)
        coordinator.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))
        XCTAssertEqual(field.stringValue, "")

        typed(["x", ""], into: field, of: coordinator)

        XCTAssertEqual(reported.last, true, "\(reported)")
    }

    func testAWipedSecretIsForgottenAndARebuiltFieldRemembersOne() {
        var reported: [Bool] = []
        let coordinator = SecureSecretField.Coordinator(
            onFinalize: { _ in }, onTextChange: { reported.append($0) })
        let field = NSSecureTextField()
        typed(["first"], into: field, of: coordinator)
        coordinator.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))

        coordinator.sync(holdsSecret: false, field: field)
        typed(["x", ""], into: field, of: coordinator)
        XCTAssertEqual(reported.last, false, "wiped: \(reported)")

        coordinator.sync(holdsSecret: true, field: field)
        typed(["y", ""], into: field, of: coordinator)
        XCTAssertEqual(reported.last, true, "held: \(reported)")
    }

    /// The caller says a secret is held while one is being typed; deleting it leaves none.
    func testTextStillInTheFieldIsNotTakenForASecretHandedOver() {
        var reported: [Bool] = []
        let coordinator = SecureSecretField.Coordinator(
            onFinalize: { _ in }, onTextChange: { reported.append($0) })
        let field = NSSecureTextField()
        typed(["x"], into: field, of: coordinator)

        coordinator.sync(holdsSecret: true, field: field)
        typed([""], into: field, of: coordinator)

        XCTAssertEqual(reported.last, false, "\(reported)")
    }

    /// Typed while the save was still running: the wipe that ends it leaves no secret behind.
    func testAWipeWhileAReplacementIsTypedIsNotUndoneByDeletingIt() {
        var reported: [Bool] = []
        let coordinator = SecureSecretField.Coordinator(
            onFinalize: { _ in }, onTextChange: { reported.append($0) })
        let field = NSSecureTextField()
        typed(["first"], into: field, of: coordinator)
        coordinator.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))
        typed(["x"], into: field, of: coordinator)

        coordinator.sync(holdsSecret: false, field: field)
        typed([""], into: field, of: coordinator)

        XCTAssertEqual(reported.last, false, "\(reported)")
    }

    /// A password manager sets the value with no keystroke.
    func testASecretFilledWithoutAKeystrokeIsReportedAsHeld() {
        var reported: [Bool] = []
        let coordinator = SecureSecretField.Coordinator(
            onFinalize: { _ in }, onTextChange: { reported.append($0) })
        let field = NSSecureTextField()
        field.stringValue = "filled"

        coordinator.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))

        XCTAssertEqual(reported, [true])
    }

    func testAStaleChipSaysSoAndOpensItsDetail() async throws {
        let row = FreshnessChipRow(
            sourceDates: ["computers": Date(timeIntervalSinceNow: -40 * 86_400)])
        let found = try await nodes(of: row, showing: "computers")
        let chip = try XCTUnwrap(found.first { $0.label.hasPrefix("computers,") }, "\(found)")
        XCTAssertTrue(chip.label.contains("Old data"), chip.label)
        XCTAssertEqual(chip.role, "AXButton", "\(found)")
    }

    func testTheProvenanceBadgeOpensItsDetail() async throws {
        let badge = ProvenanceBadge(asOf: nil)
        let found = try await nodes(of: badge, showing: badge.label)
        XCTAssertTrue(
            found.contains { $0.label == badge.label && $0.role == "AXButton" }, "\(found)")
    }

    func testTheJamfCLIChipIsAButton() async throws {
        let chip = CLIStatusChip().environment(WorkspaceStore(demoMode: true))
        let found = try await nodes(of: chip, showing: "jamf-cli")
        XCTAssertTrue(
            found.contains { $0.label.contains("jamf-cli") && $0.role == "AXButton" }, "\(found)")
    }

    func testASectionTagIsNotAHeading() async throws {
        let header = SectionHeader(title: "Devices", trailingTag: "newest first")
        let found = try await nodes(of: header, showing: "newest first")
        let headings = found.filter { $0.role == "AXHeading" }.flatMap(\.texts)
        XCTAssertTrue(headings.contains("Devices"), "\(found)")
        XCTAssertFalse(headings.contains { $0.localizedCaseInsensitiveContains("newest") },
                       "\(found)")
    }
}
