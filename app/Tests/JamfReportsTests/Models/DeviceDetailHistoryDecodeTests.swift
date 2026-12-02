import Foundation
import Testing
@testable import JamfReports

/// Pins `DeviceDetail.decode` against the exact row shape jamf-cli's
/// `overviewToRows` emits for `pro device <id> --output json`
/// (lowercase `section`/`resource`/`value`, jamf-cli >= v1.23.0 / PR #276).
/// MDM Command History rows carry `commandState` + `dateCompleted` combined
/// into a single `value` string by jamf-cli itself before the JSON reaches
/// this app — the generic key-value decoder needs no dedicated fields for
/// them. This guards that passthrough against future changes to the
/// priority-key lists in `DeviceDetail.buildSections`.
struct DeviceDetailHistoryDecodeTests {

    @Test("Control and bidi characters never reach a detail value")
    func controlCharactersAreRemoved() throws {
        let json = #"[{"section": "General", "resource": "Name", "value": "Mac\u202E-1\u0007x"}]"#
        let detail = try DeviceDetail.decode(from: Data(json.utf8), lookupID: "42")
        let item = try #require(detail.sections.first?.items.first)
        #expect(item.value == "Mac-1x")
    }

    @Test("Lines join with a space and a long value says it was cut")
    func linesJoinAndTruncationIsNamed() throws {
        let long = String(repeating: "x", count: 1100)
        let json = #"[{"section": "General", "resource": "Name", "value": "a\nb"},"#
            + #"{"section": "General", "resource": "Long", "value": "\#(long)"}]"#
        let detail = try DeviceDetail.decode(from: Data(json.utf8), lookupID: "42")
        let items = try #require(detail.sections.first?.items)
        #expect(items.first { $0.label == "Name" }?.value == "a b")
        #expect(items.first { $0.label == "Long" }?.value.hasSuffix(" (truncated)") == true)
    }

    @Test("MDM command history rows surface the combined state + completion date")
    func mdmCommandHistoryRowDecodes() throws {
        let json = """
        [
          {"section": "MDM Command History (Last 10)", "resource": "ProfileList",
           "value": "ACKNOWLEDGED  2026-03-30 10:01"},
          {"section": "MDM Command History (Last 10)", "resource": "EraseDevice",
           "value": "PENDING"}
        ]
        """
        let detail = try DeviceDetail.decode(from: Data(json.utf8), lookupID: "42")

        let section = try #require(detail.sections.first { $0.title == "MDM Command History (Last 10)" })
        #expect(section.items.count == 2)

        let profileList = try #require(section.items.first { $0.label == "ProfileList" })
        #expect(profileList.value == "ACKNOWLEDGED  2026-03-30 10:01")

        let erase = try #require(section.items.first { $0.label == "EraseDevice" })
        #expect(erase.value == "PENDING")
    }

    /// 2.8.0 field pass: jamf-cli emits `Department`/`Building` rows with an
    /// empty `value`; the fallback scan then handed the `resource` label back
    /// as the value, so the panel read "Department: Department".
    @Test("An explicit but empty value reads N/A, never the row's own label")
    func emptyValueDoesNotEchoTheLabel() throws {
        let json = """
        [
          {"section": "User & Location", "resource": "Department", "value": ""},
          {"section": "User & Location", "resource": "Username", "value": "jdoe"}
        ]
        """
        let detail = try DeviceDetail.decode(from: Data(json.utf8), lookupID: "42")
        let section = try #require(detail.sections.first { $0.title == "User & Location" })
        #expect(section.items.first { $0.label == "Department" }?.value == "N/A")
        #expect(section.items.first { $0.label == "Username" }?.value == "jdoe")
    }

    @Test("Policy history rows surface the combined status + completion date")
    func policyHistoryRowDecodes() throws {
        let json = """
        [
          {"section": "Policy History (Last 10)", "resource": "Install Chrome",
           "value": "Completed  2026-03-30 12:00"},
          {"section": "Policy History (Last 10)", "resource": "Update Flash",
           "value": "Failed  2026-03-30 09:13", "status": "red"}
        ]
        """
        let detail = try DeviceDetail.decode(from: Data(json.utf8), lookupID: "42")

        let section = try #require(detail.sections.first { $0.title == "Policy History (Last 10)" })
        let install = try #require(section.items.first { $0.label == "Install Chrome" })
        #expect(install.value == "Completed  2026-03-30 12:00")

        // "status" carries jamf-cli's ColorHint (e.g. "red") and must never
        // shadow the real "value" field.
        let update = try #require(section.items.first { $0.label == "Update Flash" })
        #expect(update.value == "Failed  2026-03-30 09:13")
    }
}
