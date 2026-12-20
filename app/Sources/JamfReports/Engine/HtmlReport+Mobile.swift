import Foundation

// MARK: - HtmlReport+Mobile
//
// The "Mobile devices" section (#275): counts by form factor, management and supervision,
// passcode, Activation Lock and jailbreak status, and OS versions, read through `MobileFleetService` so the
// numbers follow the same rules as Fleet, the Devices list and the workbook's mobile
// sheets. No per-device table: an HTML report is forwarded, and the workbook has the rows.

extension HtmlReport {

    /// "42 devices · 30 iPad · 12 iPhone", the group's headline. With every device left out by
    /// the scope it says so instead of going blank: a kept count of zero is measured.
    func mobileHeadline(_ mobile: MobileFleetService.Snapshot, leftOut: Int? = nil) -> [String] {
        guard mobile.totalDevices > 0 else {
            return leftOut.flatMap { $0 > 0 ? [Self.allMobileLeftOut($0)] : nil } ?? []
        }
        let f = HtmlSectionFormatters.self
        var parts = [f.plural(mobile.totalDevices, "device")]
        if mobile.iPadCount > 0 { parts.append("\(mobile.iPadCount) iPad") }
        if mobile.iPhoneCount > 0 { parts.append("\(mobile.iPhoneCount) iPhone") }
        if mobile.appleTVCount > 0 { parts.append("\(mobile.appleTVCount) Apple TV") }
        if mobile.visionProCount > 0 { parts.append("\(mobile.visionProCount) Vision Pro") }
        if mobile.otherCount > 0 { parts.append("\(mobile.otherCount) other") }
        return parts
    }

    /// `leftOut` is the unmanaged devices the scope removed from `mobile`; with the switch on the
    /// Managed card would read "N of N", so it gives way to the count left out.
    func buildMobileFleet(
        _ mobile: MobileFleetService.Snapshot?, leftOut: Int? = nil
    ) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        guard let mobile, mobile.totalDevices > 0 else {
            if let leftOut, leftOut > 0 { return .omitted(Self.allMobileLeftOut(leftOut)) }
            return .omitted(mobileAbsenceReason(mobile))
        }
        let total = mobile.totalDevices
        var cards: [HtmlSectionFormatters.SectionCard] = []
        for (name, count) in [("iPad", mobile.iPadCount), ("iPhone", mobile.iPhoneCount),
                              ("Apple TV", mobile.appleTVCount),
                              ("Vision Pro", mobile.visionProCount),
                              ("Other", mobile.otherCount)] where count > 0 {
            cards.append(.init(name: name, value: "\(count)"))
        }
        let detailed = !mobile.richDevices.isEmpty
        if detailed {
            if let leftOut {
                cards.append(.init(name: "Unmanaged left out", value: "\(leftOut)"))
            } else {
                cards.append(.init(
                    name: "Managed", value: "\(mobile.managedCount)", sublabel: "of \(total)"))
            }
            cards.append(.init(
                name: "Supervised", value: "\(mobile.supervisedCount)", sublabel: "of \(total)"))
        }
        let devices = mobile.richDevices
        cards.append(postureCard(
            "Passcode compliant", count: mobile.passcodeCompliantCount,
            reporting: devices.compactMap(MobileFleetService.passcodeCompliant(of:)).count))
        cards.append(postureCard(
            "Activation Lock on", count: mobile.activationLockEnabledCount,
            reporting: devices.compactMap(MobileFleetService.activationLockEnabled(of:)).count))
        cards.append(postureCard(
            "Jailbreak detected", count: mobile.jailbreakDetectedCount,
            reporting: devices.compactMap(MobileFleetService.jailbreakStatus(of:)).count))

        var body = f.renderCardGrid(cards: cards)
        let versions = platformVersions(mobile)
        if !versions.isEmpty {
            body += "\n<p class=\"block-note\">OS versions by platform.</p>\n"
                + f.renderBars(versions, expanded: expandAll, colored: .version)
        }
        if !detailed {
            body += "\n<p class=\"block-note\">" + f.escapeHTML(
                "Only the device list was collected, so management, supervision, passcode, "
                + "jailbreak status and OS versions are not known.") + "</p>"
        }
        return .shown(f.block(id: "mobile-fleet", title: "Mobile devices (\(total))", body: body))
    }

    /// Device counts per platform and OS version ("tvOS 26.5"), so an Apple TV and an iPhone on
    /// the same version are two bars. The platform is the summary's (`SummaryDeviceMaps`); a
    /// device it cannot place keeps the bare version.
    private func platformVersions(
        _ mobile: MobileFleetService.Snapshot
    ) -> [(label: String, count: Int)] {
        let listRows = mobile.lightDevicesByID
        let labels = mobile.richDevices.compactMap { device -> String? in
            guard let raw = device.general?.osVersion, OSVersionName.isMeasured(raw) else {
                return nil
            }
            let form = MobileFleetService.formFactor(
                of: device, listRow: device.mobileDeviceId.flatMap { listRows[$0] })
            let platform = SummaryDeviceMaps.mobilePlatform(
                deviceType: device.deviceType, form: form)
            let version = OSVersionName.normalized(raw)
            return platform.isEmpty ? version : "\(platform) \(version)"
        }
        return Dictionary(grouping: labels) { $0 }
            .map { (osVersion: $0.key, count: $0.value.count) }
            .sorted(by: MobileFleetService.osDistributionOrder)
            .map { (label: $0.osVersion, count: $0.count) }
    }

    /// A posture count; "Unknown" when no device carries the field, never 0.
    private func postureCard(
        _ name: String, count: Int?, reporting: Int
    ) -> HtmlSectionFormatters.SectionCard {
        guard let count else {
            return .init(name: name, value: "Unknown", sublabel: "no device reports it")
        }
        return .init(name: name, value: "\(count)", sublabel: "of \(reporting) reporting")
    }

    /// Why the report has no mobile section: nothing collected (with the recorded cause of the
    /// last failed attempt, if there is one) or a snapshot that lists no device.
    /// Why the section is empty when the scope left every mobile device out (Decision 6).
    private static func allMobileLeftOut(_ count: Int) -> String {
        count == 1 ? "the 1 mobile device is unmanaged and left out"
            : "all \(count) mobile devices are unmanaged and left out"
    }

    private func mobileAbsenceReason(_ mobile: MobileFleetService.Snapshot?) -> String {
        if mobile?.inventoryUnreadable == true { return "the mobile device list could not be read" }
        let collected = mobile?.sourceDates[MobileFleetService.deviceKind] != nil
            || !(mobile?.richDevices.isEmpty ?? true)
        if collected { return "the mobile device snapshot lists no devices" }
        let state = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        if let cause = state.cause(for: MobileFleetService.deviceKind) {
            return "No mobile device data collected: the last attempt failed (\(cause.label))"
        }
        return "No mobile device data collected"
    }
}
