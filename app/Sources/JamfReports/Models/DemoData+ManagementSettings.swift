import Foundation

extension DemoData {
    /// SSO changed 12 days before the reference date, check-in unchanged, re-enrollment not
    /// permitted for the demo login, log retention, which has no change history, and three
    /// restricted-software records.
    static let managementSettings: ManagementSettings = {
        let day: TimeInterval = 86_400
        func values(
            _ group: ManagementSettings.Group, _ raw: [String: Any]
        ) -> ManagementSettings.Values {
            ManagementSettings.decode(raw, group: group)
                ?? .init(rows: [], lastChanged: nil, historyRead: false)
        }
        let sso = values(.sso, [
            "ssoEnabled": true, "configurationType": "OIDC", "ssoBypassAllowed": true,
            "ssoForEnrollmentEnabled": true, "ssoForMacOsSelfServiceEnabled": true,
            "enrollmentSsoForAccountDrivenEnrollmentEnabled": false,
            "groupEnrollmentAccessEnabled": false, "historyRead": true,
            "lastChanged": ISO8601Time.string(referenceDate.addingTimeInterval(-12 * day)),
        ])
        let checkIn = values(.checkIn, [
            "checkInFrequency": 15, "createStartupScript": true, "startupLog": true,
            "startupPolicies": true, "startupSsh": false, "createHooks": false,
            "hookLog": false, "hookPolicies": false, "enableLocalConfigurationProfiles": false,
            "historyRead": true,
            "lastChanged": ISO8601Time.string(referenceDate.addingTimeInterval(-140 * day)),
        ])
        let logs = values(.logRetention, [
            "hourOfDay": 2,
            "retentionPolicies": [
                ["displayName": "Policy logs", "retentionPeriod": 3,
                 "retentionPeriodUnit": "MONTH"],
                ["displayName": "Computer usage logs", "retentionPeriod": 1,
                 "retentionPeriodUnit": "YEAR"],
            ],
        ])
        let restricted = values(.restrictedSoftware, ["total": 3])
        let asOf = referenceDate
        return ManagementSettings(groups: [
            .init(group: .sso, fact: .value(.settings(sso), stale: nil), asOf: asOf),
            .init(group: .checkIn, fact: .value(.settings(checkIn), stale: nil), asOf: asOf),
            .init(group: .reEnrollment, fact: .notPermitted(["Read Re-enrollment"])),
            .init(group: .logRetention, fact: .value(.settings(logs), stale: nil), asOf: asOf),
            .init(group: .restrictedSoftware, fact: .value(.settings(restricted), stale: nil),
                  asOf: asOf),
        ])
    }()
}
