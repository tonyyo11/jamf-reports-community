import Foundation

/// Demo management facts and token, derived from the fleet's own positions and dated from
/// `referenceDate`, so the Management health card and the Computers filter agree with the 524
/// Macs and read no workspace.
extension DemoData {
    /// The facts of the fleet Mac at `index` (its position in `fleetMacs`): a fixed rule per
    /// field, so every figure is reproducible and a few Macs land in each finding.
    static func managementFacts(index: Int) -> ManagementFacts {
        var facts = ManagementFacts(item: [:])
        let day = 86_400.0
        let expiry: Double = index % 97 == 5 ? -Double(1 + index % 40)
            : index % 41 == 7 ? Double(5 + index % 80) : Double(120 + index % 300)
        facts.mdmProfileExpiration = referenceDate.addingTimeInterval(expiry * day)
        let version = index % 37 == 0 ? "11.31.1" : index % 11 == 0 ? "11.32.2" : "11.33.1"
        facts.jamfBinaryVersion = version
        facts.binaryVersion = BinaryVersion(version)
        facts.userApprovedMDM = index % 61 != 3
        facts.mdmCapable = index % 89 != 4
        facts.supervised = index % 13 != 0
        facts.enrolledViaADE = index % 9 != 0
        facts.attestationStatus = index % 17 == 1 ? "MDA_UNSUPPORTED_DUE_TO_HARDWARE"
            : index % 23 == 0 ? "PENDING"
            : index % 53 == 2 ? "DEVICE_PROPERTIES_MISMATCH" : "SUCCESS"
        facts.recoveryLockEnabled = index % 3 == 0
        facts.activationLockEnabled = index % 5 == 0
        facts.externalBootLevel = index % 4 == 0 ? "NOT_ALLOWED" : "ALLOW_ONLY_SIGNED"
        facts.batteryHealth = index % 29 == 0 ? "SERVICE_RECOMMENDED" : "NORMAL"
        facts.batteryCapacityPercent = Double(100 - index % 40)
        return facts
    }

    /// Two Automated Device Enrollment instances, dated from `referenceDate`: one inside the
    /// default 90-day warning window and one well outside it.
    static let enrollmentTokens: EnrollmentTokenSnapshot = {
        func day(_ offset: Int) -> String {
            let date = Calendar.current.date(byAdding: .day, value: offset, to: referenceDate)
                ?? referenceDate
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
            return String(
                format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        let rows: [[String: Any]] = [
            ["id": "1", "name": "Meridian Macs", "tokenExpirationDate": day(38)],
            ["id": "2", "name": "Meridian Clinics", "tokenExpirationDate": day(210)],
        ]
        return EnrollmentTokenSnapshot(
            tokens: rows.map {
                EnrollmentToken(row: $0, warningDays: ManagementHealth.defaultWarningDays,
                                now: referenceDate)
            },
            isDetected: true, readFailed: false)
    }()

    /// The fleet Macs a prestage no longer holds (positions in `fleetMacs`, both enrolled
    /// through ADE and in the Computers list).
    static let noPrestagePositions = [1, 2]
    /// ADE-assigned devices with no Jamf Pro record: stock not yet handed out.
    static let neverEnrolledDevices = 6
    /// A Mac whose setup started 5 days before `referenceDate` and has no Jamf Pro record
    /// (finding B); its serial is in no other demo list.
    static let setupStartedSerial = "C02DMSETUP5D"
    static let setupStartedDaysAgo = 5

    /// The enrollment safety net over the demo fleet: the Macs Management health reads as not
    /// enrolled through ADE are the ones not on this server's ADE list.
    static let safetyNet: EnrollmentSafetyNet = {
        var net = EnrollmentSafetyNet(section: .judged)
        net.noPrestage = .judged
        net.noPrestageDevices = noPrestagePositions.map { index in
            let mac = fleetMacs[index]
            return EnrollmentSafetyNet.Device(
                serial: mac.serial, key: HardwareEncryption.serialKey(mac.serial),
                model: mac.model, profileStatus: "PUSHED")
        }
        net.neverEnrolled = neverEnrolledDevices
        net.setupStartedDevices = [EnrollmentSafetyNet.Device(
            serial: setupStartedSerial, key: HardwareEncryption.serialKey(setupStartedSerial),
            model: "MacBook Air (13-inch, M3, 2024)", profileStatus: "PUSHED",
            pushTime: Calendar(identifier: .gregorian)
                .date(byAdding: .day, value: -setupStartedDaysAgo, to: referenceDate))]
        net.notOnADEList = fleetMacs.indices.filter {
            managementFacts(index: $0).enrolledViaADE == false
        }.count
        net.notMacs = 0
        net.stamps = .init(devices: referenceDate, scope: referenceDate, computers: referenceDate)
        return net
    }()

    /// The Audit screen's card over the whole 524-Mac fleet.
    /// Built on each read, like `mobileAuditFindings`: `ManagementCard.build` stores `L` text,
    /// and a `let` kept the language of whichever screen first read it.
    static var managementCard: ManagementCard? { ManagementCard.build(
        health: managementHealth, tokens: enrollmentTokens, safetyNet: safetyNet) }

    /// The one `ManagementHealth` over the demo fleet: the card reads it and so do the daily
    /// summary's four management shares. The demo lists each Mac once, so the newest Trends
    /// point is the card's own number.
    /// The server version is the newest demo binary, so the comparison counts what the fleet one did.
    static var managementHealth: ManagementHealth {
        ManagementHealth(
            records: outreachRecords, rule: StaleRule(days: 30), now: referenceDate,
            checkInsAsOf: .now(referenceDate), serverVersion: BinaryVersion("11.33.0"),
            sections: macSections, diskLevels: .defaults)
    }

    /// The per-Mac section findings on the nine Macs the demo Devices screen lists (IDs 1001 to
    /// 1009, as in `fleetMacs` and `deviceSnapshot`), so a finding opens the Macs it counted:
    /// one identity certificate expiring, three Macs with more than one admin (two with an
    /// admin without FileVault access), and one boot volume past each disk level.
    static let macSections: MacSectionFacts = {
        let day: TimeInterval = 86_400
        let ids = (1001...1009).map(String.init)
        var facts = MacSectionFacts()
        let expiries: [Double] = [400, 21, 365, 720, 300, 540, 410, 380, 610]
        let admins = [1, 2, 3, 1, 1, 2, 1, 1, 1]
        let withoutFileVault = [0, 0, 1, 0, 0, 1, 0, 0, 0]
        let used: [Double] = [42, 55, 84, 61, 95, 38, 47, 70, 52]
        for (index, id) in ids.enumerated() {
            facts.certificates[id] = .init(
                identityExpiries: [referenceDate.addingTimeInterval(expiries[index] * day)],
                identityUnknown: false)
            facts.accounts[id] = .init(
                admins: admins[index], adminsWithoutFileVault: withoutFileVault[index])
            facts.bootPercentUsed[id] = used[index]
        }
        return facts
    }()
}
