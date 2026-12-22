import Foundation

/// One converter per source into `FleetDevice`. Each wraps the seam that already decides a
/// reading and maps a missing value to `notReported`, never to false or 0. Verdicts (stale age,
/// risk, management findings, reasons) are left to `FleetDeviceStore`.
enum FleetDeviceConverters {

    // MARK: - Jamf Pro computers

    /// `patchCollected` is false when no patch-failure snapshot was read, so a Mac's patch
    /// failures are not collected rather than none. `readings` are the controls' readings when
    /// the caller has already read them; nil reads them here.
    static func device(
        mac record: DeviceInventoryRecord, collected: Date, policy: SecurityControlPolicy,
        patchCollected: Bool, readings: [SecurityControl: Bool?]? = nil
    ) -> FleetDevice {
        let controls = readings ?? policy.readings(of: record)
        var device = FleetDevice(
            key: key(mac: record), source: .jamfProComputer, platform: .macOS,
            name: text(record.name), serial: text(record.serial),
            model: text(record.marketingModel) ?? text(record.model),
            osVersion: OSVersionName.isMeasured(record.osVersion) ? record.osVersion : nil,
            user: text(record.user), assetTag: text(record.assetTag),
            enrollmentMethod: record.management?.appleEnrollmentType.flatMap(text),
            lastContact: record.checkInDate.map { LastContact(date: $0, kind: .checkIn) }
                ?? record.inventoryDate.map { LastContact(date: $0, kind: .inventory) },
            sourceID: record.jamfID ?? record.id, collected: collected)
        device.groups = DeviceGroups(
            department: text(record.department), building: text(record.building),
            site: text(record.site))
        device.readings = [
            .managed: FleetDevice.onOff(BinaryMissing.managed(record.managedState)),
            .supervised: FleetDevice.onOff(record.management?.supervised),
            .fileVault: FleetDevice.onOff(controls[.fileVault] ?? nil),
            .sip: FleetDevice.onOff(controls[.sip] ?? nil),
            .firewall: FleetDevice.onOff(controls[.firewall] ?? nil),
            .gatekeeper: FleetDevice.onOff(controls[.gatekeeper] ?? nil),
            .bootstrapToken: FleetDevice.onOff(
                SecurityControlPolicy.reading(record.bootstrapToken)),
            .patchFailures: patchCollected
                ? .value("\(record.patchFailureCount)") : .notCollected(.neverCollected),
        ]
        return device
    }

    /// The device key of a Mac record: its UDID, else its server ID.
    static func key(mac record: DeviceInventoryRecord) -> String {
        if let udid = text(record.udid) { return "udid:\(udid.lowercased())" }
        return FleetDevice.fallbackKey(.jamfProComputer, record.jamfID ?? record.id)
    }

    // MARK: - Jamf Pro mobile devices

    /// The device and the `MobileFinding`s it shows, judged with the snapshot's own context.
    /// `listRow` is the list row with the item's id, which names the model an inventory row
    /// leaves null: the card judges the device with it, so the list does too. `stale` is left
    /// out: the store judges it with the rules (`FleetDevice.isStale`).
    static func device(
        mobile item: MobileDeviceInventoryItem, listRow: MobileDeviceListRow?, collected: Date,
        context: MobileFinding.Context, sites: [String: String]
    ) -> (device: FleetDevice, findings: Set<MobileFinding>) {
        let reading = MobileSummary.device(item, listRow: listRow)
        let general = item.general
        let serial = MobileFleetService.firstNonBlank(
            general?.serialNumber, item.hardware?.serialNumber)
        let name = MobileFleetService.firstNonBlank(general?.displayName)
        var device = FleetDevice(
            key: text(general?.udid).map { "udid:\($0.lowercased())" }
                ?? FleetDevice.fallbackKey(.jamfProMobile, item.mobileDeviceId ?? serial ?? ""),
            source: .jamfProMobile, platform: DevicePlatform(word: reading.platform),
            name: name, serial: serial, model: text(item.hardware?.model),
            osVersion: reading.os?.version,
            user: text(item.userAndLocation?.username), assetTag: nil,
            enrollmentMethod: text(general?.deviceOwnershipType),
            lastContact: reading.lastSeen.map { LastContact(date: $0, kind: .inventory) },
            sourceID: item.mobileDeviceId ?? "", collected: collected)
        device.groups = DeviceGroups(
            department: text(item.userAndLocation?.department),
            building: text(item.userAndLocation?.building),
            site: LocationNames.siteName(id: general?.siteId, sites: sites))
        device.readings = [
            .managed: FleetDevice.onOff(reading.managed),
            .supervised: FleetDevice.onOff(reading.supervised),
            .passcode: FleetDevice.onOff(reading.passcodeCompliant),
            .dataProtection: FleetDevice.onOff(reading.dataProtected),
            .activationLock: FleetDevice.onOff(reading.activationLock),
            .jailbreak: FleetDevice.onOff(reading.jailbroken),
            .sharedIPad: FleetDevice.onOff(general?.sharedIpad),
        ]
        let findings = Set(MobileFinding.allCases.filter { finding in
            finding != .stale
                && finding.isAffected(reading, serial: serial, name: name, context: context) == true
        })
        return (device, findings)
    }

    /// The light list row: identity only, every reading not reported.
    static func device(mobileRow row: MobileDeviceListRow, collected: Date) -> FleetDevice {
        let form = MobileFleetService.formFactor(of: row)
        let platform = SummaryDeviceMaps.mobilePlatform(deviceType: row.deviceType, form: form)
        return FleetDevice(
            key: FleetDevice.fallbackKey(.jamfProMobile, row.id ?? row.serialNumber ?? ""),
            source: .jamfProMobile,
            platform: DevicePlatform(word: platform), name: text(row.name),
            serial: text(row.serialNumber), model: text(row.hardware?.model ?? row.model),
            user: text(row.username),
            readings: Dictionary(uniqueKeysWithValues: [
                DeviceFact.managed, .supervised, .passcode, .dataProtection, .activationLock,
                .jailbreak, .sharedIPad,
            ].map { ($0, Reading<String>.notReported) }),
            sourceID: row.id ?? "", collected: collected)
    }

    // MARK: - Jamf School

    /// `detail` is nil when the per-device scan was never collected; `detailFailedAt` dates a
    /// scan that failed. `location` is the device's ADE location name, if any.
    static func device(
        school: SchoolFleetService.Device, collected: Date, detail: SchoolDeviceDetail?,
        detailFailedAt: Date?, location: String?
    ) -> FleetDevice {
        var device = FleetDevice(
            key: text(school.serial).map { "serial:\($0.lowercased())" }
                ?? FleetDevice.fallbackKey(.jamfSchool, school.id),
            source: .jamfSchool, platform: DevicePlatform(word: school.platform),
            name: text(school.name), serial: text(school.serial), model: text(school.model),
            osVersion: text(String(school.os.drop { !$0.isNumber })),
            lastContact: school.lastCheckin.map { LastContact(date: $0, kind: .checkIn) },
            sourceID: school.id, collected: collected)
        device.groups.location = location
        let row = text(school.udid).flatMap { detail?.row(forUDID: $0) }
        func scanned(_ value: String?) -> Reading<String> {
            guard detail != nil else {
                return detailFailedAt.map { .notCollected(.collectFailed($0)) }
                    ?? .notCollected(.neverCollected)
            }
            return value.map(Reading.value) ?? .notReported
        }
        device.readings = [
            .managed: FleetDevice.onOff(school.isManaged),
            .supervised: FleetDevice.onOff(school.isSupervised),
            .enrolType: scanned(row?.enrollType),
            .battery: scanned(row?.battery.map { "\($0)" }),
            .capacity: scanned(row?.capacityGB.map { "\($0)" }),
        ]
        return device
    }

    /// The ADE location name of each serial (`DEPDevice.locationId` matched to `locations`).
    static func depLocations(
        _ dep: [SchoolFleetService.DEPDevice], locations: [String: String]
    ) -> [String: String] {
        dep.reduce(into: [:]) { acc, row in
            guard let id = row.locationId, let name = locations[id], !row.serial.isEmpty else {
                return
            }
            acc[row.serial] = name
        }
    }

    // MARK: - Jamf Protect

    /// Sets the Protect facts of the devices a Protect computer matches. `devices` is in the
    /// order of the list the correlation was built from; `health` follows the Protect rows.
    /// With no Protect data (`correlation` nil) the Macs' Protect readings are not collected,
    /// for `missing`; a Mac no Protect computer matches has them not reported.
    static func attachProtect(
        _ devices: inout [FleetDevice], correlation: ProtectProCorrelation?,
        health: ProtectAgentHealth?, missing: NotCollectedReason = .neverCollected
    ) {
        let facts: [DeviceFact] = [.protectConnection, .protectSignatures, .protectAgent]
        for index in devices.indices where devices[index].platform == .macOS {
            for fact in facts {
                devices[index].readings[fact] = correlation == nil
                    ? .notCollected(missing) : .notReported
            }
        }
        for pair in correlation?.pairs ?? [] where devices.indices.contains(pair.recordIndex) {
            let row = pair.protect
            let state = health.flatMap {
                $0.macs.indices.contains(pair.protectIndex) ? $0.macs[pair.protectIndex] : nil
            }
            let signatures = row.signaturesVersion
                .flatMap { $0.isFinite && abs($0) < 1e15 ? String(Int($0)) : nil }
            devices[pair.recordIndex].protect = ProtectFacts(
                connection: text(row.connectionStatus), plan: text(row.planName),
                signatures: signatures, agentVersion: text(row.version),
                disconnected: state?.disconnected == .yes,
                signaturesBehind: state?.signaturesBehind == .yes,
                agentBehindInstaller: state?.agentBehind == .yes)
            devices[pair.recordIndex].readings[.protectConnection] =
                text(row.connectionStatus).map(Reading.value) ?? .notReported
            devices[pair.recordIndex].readings[.protectSignatures] =
                signatures.map(Reading.value) ?? .notReported
            devices[pair.recordIndex].readings[.protectAgent] =
                text(row.version).map(Reading.value) ?? .notReported
        }
    }

    // MARK: - Security layers

    /// The two matches a device's layer state reads. `protect` is the caller's own, passed
    /// through: `FleetDeviceStore.attachProtectFacts` is the one place that builds it and
    /// guards it. `securityCloud` is built here, over the Jamf Pro inventory only, and is nil
    /// when the layer is withheld, the workspace is Jamf School or has no inventory, the risk
    /// list was not read, or the mobile list could not be read (a match over the Macs alone
    /// would read the iPhones and iPads as unmatched).
    static func layerCorrelations(
        protect: ProtectProCorrelation?, securityRead: SecurityRiskRead?,
        macRecords: [DeviceInventoryRecord], mobileUDIDs: [String?], school: Bool,
        withheld: [SecurityLayer: Int], mobileUnreadable: Bool
    ) -> LayerCorrelations {
        guard !school, withheld[.securityCloud] == nil, !mobileUnreadable,
              case .rows(let rows)? = securityRead,
              !macRecords.isEmpty || !mobileUDIDs.isEmpty
        else { return LayerCorrelations(protect: protect, securityCloud: nil) }
        // One record per mobile device, a blank UDID included, so a position is a device.
        let mobile = mobileUDIDs.map { SecurityCloudCorrelation.udidRecord($0, source: "mobile") }
        let inventory = macRecords + mobile
        return LayerCorrelations(
            protect: protect,
            securityCloud: SecurityCloudCorrelation.build(rows: rows, inventory: inventory))
    }

    /// Sets each device's state for the layers the workspace has. A correlation's record
    /// position maps to `devices[position - recordOffset]`, so one call covers the devices
    /// from `recordOffset` on (Macs at 0, Jamf Pro mobile devices after the Macs).
    /// `securityCloudJoinGap` says the devices of this call hold no value Security Cloud joins on.
    static func attachLayers(
        _ devices: inout [FleetDevice], correlations: LayerCorrelations, inputs: LayerInputs,
        recordOffset: Int, securityCloudJoinGap: JoinGap? = nil
    ) {
        if inputs.present.contains(.protect) {
            let match = correlations.protect.map(LayerMatch.init)
            for index in devices.indices where devices[index].platform == .macOS {
                devices[index].layers[.protect] = layerState(
                    at: index + recordOffset, blocked: inputs.unavailable[.protect], match: match)
            }
        }
        if inputs.present.contains(.securityCloud) {
            attachSecurityCloud(
                &devices, match: correlations.securityCloud.map(LayerMatch.init), inputs: inputs,
                recordOffset: recordOffset, joinGap: securityCloudJoinGap)
        }
    }

    /// Security Cloud runs on Macs and Jamf Pro mobile devices; a device of another platform
    /// has no entry. A matched device also takes its row's facts.
    private static func attachSecurityCloud(
        _ devices: inout [FleetDevice], match: LayerMatch?, inputs: LayerInputs,
        recordOffset: Int, joinGap: JoinGap?
    ) {
        let blocked = joinGap.map(NotCollectedReason.noJoinKey)
            ?? inputs.unavailable[.securityCloud]
        for index in devices.indices
        where devices[index].platform == .macOS || devices[index].source == .jamfProMobile {
            let record = index + recordOffset
            let state = layerState(at: record, blocked: blocked, match: match)
            devices[index].layers[.securityCloud] = state
            if state == .record, let row = match?.paired[record],
               inputs.securityRows.indices.contains(row) {
                devices[index].securityCloud = securityCloudFacts(inputs.securityRows[row])
            }
        }
    }

    /// Not collected, then no identifier, then record, then ambiguous, then no record.
    private static func layerState(
        at record: Int, blocked: NotCollectedReason?, match: LayerMatch?
    ) -> LayerState {
        if let blocked { return .notCollected(blocked) }
        guard let match else { return .notCollected(.neverCollected) }
        if match.noIdentifier.contains(record) { return .noIdentifier }
        if match.paired[record] != nil { return .record }
        return match.ambiguous.contains(record) ? .ambiguous : .noRecord
    }

    private static func securityCloudFacts(_ row: SecurityRiskRow) -> SecurityCloudFacts {
        SecurityCloudFacts(
            riskCategory: text(row.riskCategory), status: text(row.status),
            connectorState: text(row.connectorState), deploymentState: text(row.deploymentState),
            osType: text(row.osType), lastDnsTraffic: row.lastDnsTraffic)
    }

    /// A correlation's answer per record position: the row that names it, if any.
    private struct LayerMatch {
        var paired: [Int: Int]
        var ambiguous: Set<Int>
        var noIdentifier: Set<Int>

        init(_ correlation: ProtectProCorrelation) {
            paired = Dictionary(
                correlation.pairs.map { ($0.recordIndex, $0.protectIndex) },
                uniquingKeysWith: { first, _ in first })
            ambiguous = correlation.ambiguousRecords
            noIdentifier = correlation.noIdentifierRecords
        }

        init(_ correlation: SecurityCloudCorrelation) {
            paired = Dictionary(
                correlation.pairs.map { ($0.recordIndex, $0.rowIndex) },
                uniquingKeysWith: { first, _ in first })
            ambiguous = correlation.ambiguousRecords
            noIdentifier = correlation.noIdentifierRecords
        }
    }

    // MARK: -

    private static func text(_ value: String?) -> String? {
        MobileFleetService.firstNonBlank(value)
    }
}

/// The two matches `FleetDeviceConverters.attachLayers` reads.
struct LayerCorrelations: Sendable {
    var protect: ProtectProCorrelation?
    var securityCloud: SecurityCloudCorrelation?
}

/// What `FleetDeviceConverters.attachLayers` needs besides the matches, settled by the caller
/// from the workspace's products and the state of each layer's list.
struct LayerInputs: Sendable {
    /// The layers whose product is in the workspace; any other has no entry on any device.
    var present: Set<SecurityLayer> = []
    /// Why a present layer has no usable list: absent, unreadable or withheld.
    var unavailable: [SecurityLayer: NotCollectedReason] = [:]
    /// The risk rows a Security Cloud pair's `rowIndex` points into.
    var securityRows: [SecurityRiskRow] = []
}
