import Foundation

/// The Computers detail panel's "Management" section: every field the Mac reported, and what
/// to do about a gap. A field Jamf did not report is left out, never shown as No or 0. Also the
/// one place a Jamf status, type or severity is worded for a screen; workbook, HTML and CSV keep
/// Jamf's raw value.
enum ManagementDetail {
    /// A Jamf status string for the screen only: `ALLOW_BOOTING_FROM_EXTERNAL_MEDIA` reads
    /// "Allow booting from external media", `DISABLED` "Disabled". Only upper-case letters and
    /// underscores, four letters or more, are rewritten, so a serial, a version or an acronym
    /// such as MDM is kept as given. Workbook, HTML and CSV keep the raw value.
    static func displayValue(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.filter(\.isLetter).count >= 4,
              text.allSatisfy({ ($0.isUppercase && $0.isASCII) || $0 == "_" })
        else { return text }
        let words = text.lowercased().replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// An MDM command name for the screen: `DeviceInformation` reads "Device information",
    /// `DECLARATIVEMANAGEMENT` "Declarative management". Apple's all-caps names run their words
    /// together, so they are looked up; one not listed is shown as given. Workbook and CSV keep
    /// the raw name.
    static func commandValue(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = knownCommandWords[text] { return known }
        guard text.contains(where: \.isLowercase), text.first?.isUppercase == true,
              text.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return displayValue(text) }
        var words: [String] = []
        for ch in text {
            if ch.isUppercase || words.isEmpty { words.append(String(ch).lowercased()) }
            else { words[words.count - 1].append(ch) }
        }
        let joined = words.joined(separator: " ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    private static let knownCommandWords: [String: String] = [
        "DECLARATIVEMANAGEMENT": "Declarative management",
        "DEVICEINFORMATION": "Device information",
        "DEVICELOCK": "Device lock",
        "ERASEDEVICE": "Erase device",
        "RESTARTDEVICE": "Restart device",
        "SHUTDOWNDEVICE": "Shut down device",
        "INSTALLPROFILE": "Install profile",
        "REMOVEPROFILE": "Remove profile",
        "PROFILELIST": "Profile list",
        "INSTALLAPPLICATION": "Install application",
        "INSTALLENTERPRISEAPPLICATION": "Install enterprise application",
        "INSTALLEDAPPLICATIONLIST": "Installed application list",
        "CERTIFICATELIST": "Certificate list",
        "SECURITYINFO": "Security info",
        "PROVISIONINGPROFILELIST": "Provisioning profile list",
        "ENABLELOSTMODE": "Enable lost mode",
        "SCHEDULEOSUPDATE": "Schedule OS update",
        "SCHEDULEOSUPDATESCAN": "Schedule OS update scan",
        "AVAILABLEOSUPDATES": "Available OS updates",
        "OSUPDATESTATUS": "OS update status",
        "ACCOUNTCONFIGURATION": "Account configuration",
        "SETAUTOADMINPASSWORD": "Set auto admin password",
        "SETFIRMWAREPASSWORD": "Set firmware password",
        "VERIFYFIRMWAREPASSWORD": "Verify firmware password",
    ]


    /// jamf-cli's "1 computer(s) scoped directly" for the screen: "N word(s)" takes the singular
    /// for 1 and the plural otherwise. Workbook, HTML and CSV keep the raw sentence.
    static func detailText(_ raw: String) -> String {
        // jamf-cli words the no_category finding with the British spelling; the app is American.
        if raw == "Uncategorised" { return L("Uncategorized") }
        return raw.replacing(/(\d+) (\w+)\(s\)/) { m in
            "\(m.1) \(m.2)\(m.1 == "1" ? "" : "s")"
        }
    }

    /// A Jamf Protect alert `eventType` for the screen: it arrives in lower case (`close`,
    /// `signal`), shown capitalized with underscores as spaces. A mixed-case value is kept
    /// as given, and the raw value stays the grouping key.
    static func eventTypeValue(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.allSatisfy({ $0.isLowercase || $0 == "_" }) else {
            return displayValue(text)
        }
        let words = text.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Jamf's `appleEnrollmentType` (macOS 27 or later, Jamf Pro 11.32) in Jamf Pro's words. The
    /// API sends it in lower case (`none`, `supervised`, `device`, `user`, `unknown`), which
    /// `displayValue` leaves as given.
    static func enrollmentTypeValue(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none": L("None")
        case "supervised": L("Supervised")
        case "device": L("Device")
        case "user": L("User")
        case "unknown": L("Unknown")
        default: displayValue(raw)
        }
    }

    /// A severity in the app's words: `pro audit` (`CRITICAL`, `WARNING`, `INFO`), `policy-status`
    /// (`warning`, `info`), Jamf Protect alerts (`High`, `Medium`, `Low`, `Informational`) and
    /// the app's own `OK`. Another value goes through `displayValue`.
    /// The severities an Audit finding carries (jamf-cli's audit, contact gap, command health,
    /// mobile), as their pills show them; the columns and row gutters that hold them are sized
    /// from these.
    static var findingSeverityLabels: [String] {
        ["critical", "warning", "info", "ok"].map(severityValue)
    }

    static func severityValue(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "critical": L("Critical")
        case "high": L("High")
        case "medium": L("Medium")
        case "warning": L("Warning")
        case "low": L("Low")
        case "info": L("Info")
        case "informational": L("Informational")
        case "ok": L("OK")
        default: displayValue(raw)
        }
    }

    /// Jamf Protect's `lastDisconnectionReason`, AWS IoT's disconnect codes; the two seen on a
    /// test tenant are worded, any other goes through `displayValue`.
    static func disconnectReasonValue(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "MQTT_KEEP_ALIVE_TIMEOUT": L("Keep-alive timed out")
        case "CONNECTION_LOST": L("Connection lost")
        default: displayValue(raw)
        }
    }

    /// `policy-status`'s config finding `check` (jamf-cli's `pro_report_policy.go`).
    static func policyCheckValue(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "disabled_scoped": L("Disabled but scoped")
        case "no_scope": L("No scope")
        case "no_payload": L("No payload")
        case "no_trigger": L("No trigger")
        case "no_category": L("No category")
        default: raw
        }
    }

    /// jamf-cli's `device_type` in its reports (`normalizeDeviceType`: Computer, Mobile,
    /// Apple TV, plus Mixed and Unknown in `profile-status`).
    static func deviceTypeValue(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "Computer": L("Computer")
        case "Mobile": L("Mobile")
        case "Apple TV": L("Apple TV")
        case "Mixed": L("Mixed")
        case "Unknown": L("Unknown")
        default: displayValue(raw)
        }
    }

    /// `displayValue` for a field of any kind (a jamf-cli Detail row, which can hold a name):
    /// only a known status token is rewritten, so a user, site, department or building written
    /// in capitals ("JSMITH", "FINANCE", "FIELD_OPS") stays as given.
    static func statusValue(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard statusWords.contains(text) else { return text }
        return displayValue(text)
    }

    private static let statusWords: Set<String> = [
        "ENABLED", "DISABLED", "PENDING", "ACTIVE", "INACTIVE", "UNKNOWN", "NONE", "COMPLETE",
        "COMPLETED", "FAILED", "ERROR", "ENCRYPTED", "UNENCRYPTED", "ESCROWED", "SUPPORTED",
        "UNSUPPORTED", "ALLOWED", "DENIED", "TRUE", "FALSE",
        "NOT_COLLECTED", "NOT_ESCROWED", "NOT_ENCRYPTED", "NOT_ALLOWED", "NOT_DEPLOYED",
        "OUT_OF_DATE", "FULL_SECURITY", "REDUCED_SECURITY", "PERMISSIVE_SECURITY",
        "MEDIUM_SECURITY", "NO_SECURITY", "RESTART_NEEDED", "ALLOW_ONLY_SIGNED",
        "APP_STORE_AND_IDENTIFIED_DEVELOPERS", "ALLOW_BOOTING_FROM_EXTERNAL_MEDIA",
        "MDA_UNSUPPORTED_DUE_TO_HARDWARE", "SERVICE_RECOMMENDED",
        // The "not collected" family `SecurityControlPolicy.reading` treats as no reading.
        "NOT_SUPPORTED", "NOT_APPLICABLE", "NOT_AVAILABLE", "SOME_PARTITIONS", "NO_PARTITIONS",
        "ENCRYPTING_PAUSED", "DECRYPTING", "DECRYPTED", "MISSING", "DISCONNECTED", "UNCONNECTED",
        "INSTALLED", "RUNNING", "CONNECTED",
    ]

    static func rows(
        _ facts: ManagementFacts, now: Date, calendar: Calendar = .current
    ) -> [(String, String)] {
        var rows: [(String, String)] = []
        func add(_ label: String, _ value: String?) {
            if let value { rows.append((label, value)) }
        }
        func yesNo(_ value: Bool?) -> String? { value.map { $0 ? L("Yes") : L("No") } }
        func date(_ value: Date?) -> String? {
            value?.formatted(date: .abbreviated, time: .omitted)
        }
        add(L("MDM profile"), facts.mdmProfileExpiration.map {
            "\(date($0) ?? "") · \(expiryWording($0, now: now, calendar: calendar))"
        })
        add(L("Jamf binary"), facts.jamfBinaryVersion)
        add(L("MDM approved"), yesNo(facts.userApprovedMDM))
        add(L("MDM capable"), yesNo(facts.mdmCapable))
        add(L("Supervised"), yesNo(facts.supervised))
        add(L("Enrolled via ADE"), yesNo(facts.enrolledViaADE))
        add(L("Enrollment type"), facts.appleEnrollmentType.map(enrollmentTypeValue))
        add(L("Awaiting setup"), yesNo(facts.awaitingConfiguration))
        add(L("Attestation"), facts.attestationStatus.map(displayValue))
        add(L("Last attested"), date(facts.lastSuccessfulAttestation))
        add(L("Recovery Lock"), yesNo(facts.recoveryLockEnabled))
        add(L("Activation Lock"), yesNo(facts.activationLockEnabled))
        add(L("External boot"), facts.externalBootLevel.map(displayValue))
        add(L("Auto-login off"), yesNo(facts.autoLoginDisabled))
        add(L("Remote Desktop"), yesNo(facts.remoteDesktopEnabled))
        add(L("Lockdown Mode"), yesNo(facts.lockdownModeEnabled))
        add(L("Battery health"), facts.batteryHealth.map(displayValue))
        add(L("Battery capacity"), facts.batteryCapacityPercent
            .flatMap { wholeInt($0) == nil ? nil : PercentFormat.whole.text($0) })
        add(L("Last iCloud backup"), date(facts.lastCloudBackupDate))
        return rows
    }

    /// One line per gap this Mac is in, plus the renewal note for a profile about to expire.
    static func remediation(
        _ facts: ManagementFacts, warningDays: Int, now: Date
    ) -> [String] {
        var lines: [String] = []
        if let expiry = facts.mdmProfileExpiration {
            if expiry < now {
                lines.append(L("The MDM profile has expired. Re-enroll the Mac."))
            } else if expiry <= now.addingTimeInterval(Double(warningDays) * 86_400) {
                lines.append(L("The MDM profile renews when the Mac checks in."))
            }
        }
        if facts.userApprovedMDM == false {
            lines.append(L("MDM is not user-approved. Approve the MDM profile in System Settings › Privacy & Security › Profiles."))
        }
        if facts.mdmCapable == false {
            lines.append(L("The Mac is not MDM capable. Re-enroll the Mac."))
        }
        return lines
    }

    private static func expiryWording(_ expiry: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiry)
        ).day ?? 0
        return ManagementCard.tokenWording(days: days)
    }
}
