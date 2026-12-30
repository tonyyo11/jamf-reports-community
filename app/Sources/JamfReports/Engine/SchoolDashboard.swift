import Foundation

// MARK: - SchoolDashboard

/// Swift port of the Python `SchoolDashboard` class.
/// Generates Excel sheets from cached jamf-cli school JSON snapshots.
/// Missing snapshots are silently skipped — sheets that have no data do not appear.
///
/// Sheet plan mirrors Python's `SchoolDashboard.sheet_plan()`:
///   School Overview, Device Groups, Users, User Groups, Classes, Apps, Profiles,
///   Locations, DEP Devices, iBeacons, Blueprints,
///   Device Inventory, OS Versions, Device Status, Stale Devices, Trends, then the Protect tabs.
struct SchoolDashboard: Sendable {

    let config: ReportConfig
    let dataDir: URL
    let workbook: Workbook
    /// The profile's daily summaries, for the Trends tab.
    var summaries: [DailySummary] = []
    /// The Protect tabs' writer, kept by a run that asks it afterwards what it could not read.
    var protect: CoreDashboard?
    /// The run's start: the "Generated" stamp and the age of a check-in.
    let now: Date
    /// When the report began, the latest day its ages can count to; nil takes `now`.
    var run: Date?
    /// The kinds this Mac turns off (`SharedConfigPin.collectSkip`).
    var collectSkip: Set<String> = []

    private var staleThreshold: Int { config.thresholds?.resolvedStaleDays ?? 30 }

    /// `devices.exclude_unmanaged`: the device tabs list and count the devices Jamf School does
    /// not mark unmanaged. The Users tab keeps every user (a user has no managed state), and the
    /// School overview, DEP, group and class tabs print School's own counts.
    private var fleetScope: FleetScope { FleetScope(config: config) }

    /// The tab's device rows under the scope, from the newest `school-devices` snapshot.
    private func scopedDevices() throws -> (
        members: [[String: Any]], trashed: Int, leftOut: Int?
    ) {
        let raw = try loadSchoolJSON(names: ["school-devices", "school_devices"])
        return SchoolFleetService.partitionDevices(flattenSchoolList(raw), scope: fleetScope)
    }

    /// What the scope left out of the device tabs, Macs and mobile devices apart, in English for
    /// the row under each tab's title; nil with the switch off or no device list.
    private func scopeNoteText() -> String? {
        guard fleetScope.excludesUnmanaged,
              let raw = try? loadSchoolJSON(names: ["school-devices", "school_devices"])
        else { return nil }
        return SchoolFleetService.scopeNote(rows: flattenSchoolList(raw), scope: fleetScope)?
            .englishText
    }

    // MARK: - writeAll

    /// Write all Jamf School sheets; skip missing snapshots, collect unexpected failures.
    ///
    /// Returns `(written, failures)` where:
    /// - `written`: sheets successfully generated.
    /// - `failures`: sheets that threw an unexpected error (not `SheetSkippable`).
    ///   A non-empty `failures` list means the caller should emit a partial-success log.
    ///
    /// `SchoolDashboardError.noCachedData` (and any `SheetSkippable` conformer) is treated
    /// as an expected-absent skip — tenants that haven't collected school snapshots get
    /// empty written lists, not failures. A sheet `sheets` leaves out never runs; the engine
    /// passes the settings from config.yaml (`ReportEngine.sheetSettings`).
    @discardableResult
    func writeAll(
        sheets: SheetsConfig = SheetsConfig(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> (written: [String], failures: [SheetFailure]) {
        var written: [String] = []
        var failures: [SheetFailure] = []
        for (name, fn) in sheets.applyTo(sheetPlan) {
            do {
                try fn()
                written.append(name)
            } catch let skippable as SheetSkippable {
                // Cached data absent — expected for tenants that haven't collected school snapshots.
                let msg = SheetRegistry.skipLine(sheet: name, error: skippable)
                // The run log carries it when there is one; printing it too doubled it in the CLI.
                if let onLine {
                    onLine(.init(timestamp: Date(), level: .info, text: msg))
                } else {
                    print("  " + msg)
                }
            } catch {
                let failure = SheetRegistry.failure(sheet: name, error: error)
                failures.append(failure)
                SheetRegistry.emit(failure, onLine: onLine)
            }
        }
        return (written, failures)
    }

    /// The School tab names in their default order, for screens that list them without a
    /// workbook (the Generate sheet). `sheetPlan` writes the same names.
    static let sheetNames = [
        "School Overview", "Device Groups", "Users", "User Groups", "Classes", "Apps", "Profiles",
        "Locations", "DEP Devices", "iBeacons", "Blueprints", "Device Inventory", "OS Versions",
        "Device Status", "Stale Devices", "Trends",
    ] + CoreDashboard.protectSheetNames + ["Device Health"]

    /// The School tabs in their default order, then the Jamf Pro workbook's Protect tabs, which
    /// are written while `protect.enabled` is on (2.11), under the same gate and names, then
    /// Device Health, appended last so no existing tab moves relative to another. User Groups
    /// sits after Users, so every tab from Classes on moves one place right.
    var sheetPlan: [(name: String, write: () throws -> Void)] {
        let school: [(name: String, write: () throws -> Void)] = [
            ("School Overview", writeSchoolOverview),
            ("Device Groups", writeSchoolDeviceGroups),
            ("Users", writeSchoolUsers),
            ("User Groups", writeSchoolUserGroups),
            ("Classes", writeSchoolClasses),
            ("Apps", writeSchoolApps),
            ("Profiles", writeSchoolProfiles),
            ("Locations", writeSchoolLocations),
            ("DEP Devices", writeSchoolDepDevices),
            ("iBeacons", writeSchoolIBeacons),
            ("Blueprints", writeSchoolBlueprints),
            ("Device Inventory", writeSchoolDeviceInventory),
            ("OS Versions", writeSchoolOSVersions),
            ("Device Status", writeSchoolDeviceStatus),
            ("Stale Devices", writeSchoolStaleDevices),
            ("Trends", writeSchoolTrends),
        ]
        let protect = protect ?? CoreDashboard(
            config: config, dataDir: dataDir, workbook: workbook, now: now)
        return school
            + protect.protectSheetPlan
            + [("Device Health", writeSchoolDeviceHealth)]
    }

    // MARK: - Device Health

    /// Neutral counts and the ADE devices not enrolled, from `SchoolDeviceHealth`.
    func writeSchoolDeviceHealth() throws {
        let off = collectSkip.contains(ReportEngine.schoolDeviceDetailKind)
        guard let health = SchoolDeviceHealth(
            SchoolFleetService.load(dataDir: dataDir), scanTurnedOff: off),
              // A scan, or an unread figure or scan, is written: the skip says nothing was cached.
              !health.items.isEmpty || [.unreadable, .scanned].contains(health.detail.state) else {
            throw SchoolDashboardError.noCachedData(names: [SchoolFleetService.depDevicesKind])
        }
        let ws = workbook.addSheet("Device Health")
        ws.setColumnWidth(0, 0, 48)
        ws.setColumnWidth(1, 4, 20)
        var row = ws.writeSheetHeader(
            title: "Device Health",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 5
        )
        for (col, h) in ["Figure", "Count", "Of"].enumerated() {
            ws.write(h, row: row, col: col, format: .header)
        }
        row += 1
        for item in health.items {
            ws.write(item.title, row: row, col: 0, format: .cell)
            if let figure = health.figures[item] {
                ws.write(figure.count, row: row, col: 1, format: .cell)
                ws.write(figure.of, row: row, col: 2, format: .cell)
            } else {
                ws.write("could not be read", row: row, col: 1, format: .cell)
            }
            row += 1
        }
        row = writeDeviceDetailRows(health.detail, to: ws, row: row)
        guard !health.notEnrolled.isEmpty else { return }
        row += 1
        let hdrs = ["Device name", "Serial", "Model", "Profile", "Status"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for dep in health.notEnrolled {
            for (col, value) in [dep.name, dep.serial, dep.model, dep.profile, dep.status]
                .enumerated() {
                ws.write(value, row: row, col: col, format: .cell)
            }
            row += 1
        }
    }

    /// The per-device scan's summary rows under the figures: how many devices were scanned, the
    /// enrollment type and storage breakdowns and the battery counts.
    private func writeDeviceDetailRows(
        _ detail: SchoolDeviceHealth.Detail, to ws: Worksheet, row start: Int
    ) -> Int {
        var row = start
        func figure(_ title: String, _ count: Int, of total: Int) {
            ws.write(title, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            ws.write(total, row: row, col: 2, format: .cell)
            row += 1
        }
        func note(_ title: String, _ text: String) {
            ws.write(title, row: row, col: 0, format: .cell)
            ws.write(text, row: row, col: 1, format: .cell)
            row += 1
        }
        switch detail.state {
        case .notCollected: note("Per-device details", "not collected yet")
        case .turnedOff: note("Per-device details", "turned off (jamf_cli.collect_skip)")
        case .unreadable:
            note("Per-device details", detail.deviceListUnread
                ? "not shown, the School device list could not be read" : "could not be read")
        case .scanned:
            if let scanned = detail.scanned, let at = detail.scannedAt {
                figure("Devices scanned (last scanned \(ISO8601Time.string(at)))",
                       scanned.count, of: scanned.of)
            }
            for value in detail.enrollment.shown {
                figure("Enrollment type: \(value.value)", value.count, of: detail.enrollmentReporting)
            }
            for value in detail.storage.shown {
                figure("Storage: \(value.value)", value.count, of: detail.storageReporting)
            }
            if let low = detail.lowBattery {
                figure("Battery 1 to \(SchoolDeviceHealth.lowBatteryPercent)% when scanned",
                       low.count, of: low.of)
            }
            if let zero = detail.batteryZero {
                figure("Battery reported as 0 when scanned", zero.count, of: zero.of)
            }
        }
        if let failed = detail.failedAt {
            note("Per-device scan", "last attempt failed \(ISO8601Time.string(failed))")
        }
        return row
    }

    // MARK: - School Overview

    func writeSchoolOverview() throws {
        // jamf-cli prints one {section, resource, value} row per overview line.
        let raw = try loadSchoolJSON(names: ["school-overview", "school_overview"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("School Overview")
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 24)
        var row = ws.writeSheetHeader(
            title: "School Overview",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 2
        )
        ws.write("Resource", row: row, col: 0, format: .header)
        ws.write("Value", row: row, col: 1, format: .header)
        row += 1
        for item in items {
            ws.write(stringField(item, ["resource"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["value"]), row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Device Groups

    func writeSchoolDeviceGroups() throws {
        let raw = try loadSchoolJSON(names: ["school-device-groups", "school_device_groups"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Device Groups")
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 14)
        ws.setColumnWidth(2, 2, 50)
        var row = ws.writeSheetHeader(
            title: "Device Groups",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 3
        )
        let hdrs = ["Group Name", "Device Count", "Location ID"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in sortedByCount(items, key: "members") {
            ws.write(stringField(item, ["name", "groupName", "group_name"]),
                     row: row, col: 0, format: .cell)
            ws.writeCount(countField(item, ["members"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["locationId"]), row: row, col: 2, format: .cell)
            row += 1
        }
    }

    // MARK: - Users

    func writeSchoolUsers() throws {
        let raw = try loadSchoolJSON(names: ["school-users", "school_users"])
        let items = SchoolFleetService.partitionFleet(flattenSchoolList(raw)).members
        let ws = workbook.addSheet("Users")
        ws.setColumnWidth(0, 1, 20)
        ws.setColumnWidth(2, 2, 20)
        ws.setColumnWidth(3, 3, 32)
        ws.setColumnWidth(4, 5, 24)
        var row = ws.writeSheetHeader(
            title: "Users",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 6
        )
        // jamf-cli has no user role, only an account status.
        let hdrs = ["Username", "First Name", "Last Name", "Email", "Location ID", "Status"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["username", "userName"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["firstName", "first_name"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["lastName", "last_name"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["email", "emailAddress"]), row: row, col: 3, format: .cell)
            ws.write(stringField(item, ["locationId"]), row: row, col: 4, format: .cell)
            ws.write(stringField(item, ["status"]), row: row, col: 5, format: .cell)
            row += 1
        }
    }

    // MARK: - User Groups

    /// `school groups list`, a jamf-cli 1.38.0 source. The group's free-text description is not
    /// written: an admin types it and it belongs in no report.
    func writeSchoolUserGroups() throws {
        let raw = try loadSchoolJSON(names: [SchoolFleetService.userGroupsKind])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("User Groups")
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 2, 14)
        var row = ws.writeSheetHeader(
            title: "User Groups",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 3
        )
        let hdrs = ["Group Name", "User Count", "Location ID"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in sortedByCount(items, key: "userCount") {
            ws.write(stringField(item, ["name"]), row: row, col: 0, format: .cell)
            ws.writeCount(countField(item, ["userCount"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["locationId"]), row: row, col: 2, format: .cell)
            row += 1
        }
    }

    // MARK: - Classes

    func writeSchoolClasses() throws {
        let raw = try loadSchoolJSON(names: ["school-classes", "school_classes"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Classes")
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 3, 20)
        var row = ws.writeSheetHeader(
            title: "Classes",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 4
        )
        // jamf-cli has a teacher headcount, not teacher names.
        let hdrs = ["Class Name", "Student Count", "Teacher Count", "Location ID"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name", "className"]), row: row, col: 0, format: .cell)
            ws.writeCount(countField(item, ["studentCount", "student_count", "students"]),
                          row: row, col: 1, format: .cell)
            ws.writeCount(countField(item, ["teacherCount"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["locationId"]), row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Apps

    func writeSchoolApps() throws {
        let raw = try loadSchoolJSON(names: ["school-apps", "school_apps"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Apps")
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 20)
        ws.setColumnWidth(2, 3, 20)
        var row = ws.writeSheetHeader(
            title: "Apps",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 4
        )
        // jamf-cli has no install or managed count per app.
        let hdrs = ["App Name", "Bundle ID", "Vendor", "Platform"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name", "appName"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["bundleId", "bundle_id", "bundleID"]),
                     row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["vendor"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["platform"]), row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Profiles

    func writeSchoolProfiles() throws {
        let raw = try loadSchoolJSON(names: ["school-profiles", "school_profiles"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Profiles")
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 1, 34)
        ws.setColumnWidth(2, 3, 16)
        var row = ws.writeSheetHeader(
            title: "Profiles",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 4
        )
        // jamf-cli has no category, device count or enabled flag per profile.
        let hdrs = ["Profile Name", "Identifier", "Platform", "Location ID"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name", "profileName"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["identifier"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["platform"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["locationId"]), row: row, col: 3, format: .cell)
            row += 1
        }
    }

    // MARK: - Locations

    func writeSchoolLocations() throws {
        let raw = try loadSchoolJSON(names: ["school-locations", "school_locations"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Locations")
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 2, 20)
        var row = ws.writeSheetHeader(
            title: "Locations",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 3
        )
        // jamf-cli has no device count or street address per location.
        let hdrs = ["Location Name", "Is District", "City"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name", "locationName"]), row: row, col: 0, format: .cell)
            ws.write(boolField(item, ["isDistrict"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["city"]), row: row, col: 2, format: .cell)
            row += 1
        }
    }

    // MARK: - DEP Devices

    func writeSchoolDepDevices() throws {
        let raw = try loadSchoolJSON(names: ["school-dep-devices", "school_dep_devices"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("DEP Devices")
        ws.setColumnWidth(0, 0, 18)
        ws.setColumnWidth(1, 1, 28)
        ws.setColumnWidth(2, 4, 20)
        var row = ws.writeSheetHeader(
            title: "DEP Devices",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 5
        )
        let hdrs = ["Serial", "Device Name", "Model", "Status", "Profile"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["serialNumber", "serial_number", "serial"]),
                     row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["deviceName", "device_name", "name"]),
                     row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["model"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["status"]), row: row, col: 3, format: .cell)
            ws.write(stringField(item, ["profileName", "profile_name"]),
                     row: row, col: 4, format: .cell)
            row += 1
        }
    }

    // MARK: - iBeacons

    func writeSchoolIBeacons() throws {
        let raw = try loadSchoolJSON(names: ["school-ibeacons", "school_ibeacons"])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("iBeacons")
        ws.setColumnWidth(0, 1, 28)
        ws.setColumnWidth(2, 2, 36)
        ws.setColumnWidth(3, 4, 12)
        var row = ws.writeSheetHeader(
            title: "iBeacons",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 5
        )
        let hdrs = ["Name", "UUID", "Description", "Major", "Minor"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["uuid", "UUID"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["description"]), row: row, col: 2, format: .cell)
            ws.writeCount(countField(item, ["major"]), row: row, col: 3, format: .cell)
            ws.writeCount(countField(item, ["minor"]), row: row, col: 4, format: .cell)
            row += 1
        }
    }

    // MARK: - Blueprints (Experimental: Platform API, `school-blueprints`)

    func writeSchoolBlueprints() throws {
        let raw = try loadSchoolJSON(names: [ReportEngine.schoolBlueprintsKind])
        let items = flattenSchoolList(raw)
        let ws = workbook.addSheet("Blueprints")
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 16)
        ws.setColumnWidth(2, 4, 24)
        var row = ws.writeSheetHeader(
            title: "Blueprints",
            subtitle: "Experimental. Generated: \(ISO8601Time.string(now))",
            ncols: 5
        )
        let hdrs = ["Name", "State", "Last deployed", "Created", "Updated"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            let deployment = item["deploymentState"] as? [String: Any]
            let last = deployment?["lastDeployment"] as? [String: Any]
            let state = (deployment?["state"] as? String ?? "")
                .replacingOccurrences(of: "_", with: " ")
            ws.write(stringField(item, ["name"]), row: row, col: 0, format: .cell)
            ws.write(state.prefix(1).uppercased() + state.dropFirst().lowercased(),
                     row: row, col: 1, format: .cell)
            ws.write(last.map { stringField($0, ["started"]) } ?? "",
                     row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["created"]), row: row, col: 3, format: .cell)
            ws.write(stringField(item, ["updated"]), row: row, col: 4, format: .cell)
            row += 1
        }
    }

    // MARK: - Device Inventory (from school-devices bridge snapshot)

    func writeSchoolDeviceInventory() throws {
        let items = try scopedDevices().members
        let ws = workbook.addSheet("Device Inventory")
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 3, 16)
        ws.setColumnWidth(4, 5, 22)
        ws.setColumnWidth(6, 9, 18)
        var row = ws.writeSheetHeader(
            title: "Device Inventory",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 10,
            scope: scopeNoteText()
        )
        // The scan's columns come last, so no existing column moves; blank when the device
        // was not scanned or the scan is missing or unreadable.
        let detail = SchoolFleetService.loadDeviceDetail(dataDir: dataDir)
        let hdrs = ["Device Name", "Serial", "Model", "OS Version", "Managed", "Last Checkin",
                    "Enrollment", "Storage (GB)", "Battery (%) when scanned", "Scanned"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for item in items {
            ws.write(stringField(item, ["name", "deviceName"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["serialNumber", "serial"]), row: row, col: 1, format: .cell)
            ws.write(stringField(item, ["model"]), row: row, col: 2, format: .cell)
            ws.write(stringField(item, ["os"]), row: row, col: 3, format: .cell)
            ws.write(boolField(item, ["isManaged"]), row: row, col: 4, format: .cell)
            ws.write(stringField(item, ["lastCheckin", "last_checkin", "lastContactTime"]),
                     row: row, col: 5, format: .cell)
            let scanned = detail?.row(forUDID: stringField(item, ["udid"]))
            ws.write(scanned?.enrollType ?? "", row: row, col: 6, format: .cell)
            if let gb = scanned?.capacityGB { ws.write(gb, row: row, col: 7, format: .cell) }
            if let battery = scanned?.battery { ws.write(battery, row: row, col: 8, format: .cell) }
            if let at = scanned?.scannedAt {
                ws.write(ISO8601Time.string(at), row: row, col: 9, format: .cell)
            }
            row += 1
        }
    }

    // MARK: - OS Versions (from school-devices)

    func writeSchoolOSVersions() throws {
        let items = try scopedDevices().members
        var counts: [String: Int] = [:]
        for item in items {
            let os = stringField(item, ["os"])
            counts[majorVersion(from: os), default: 0] += 1
        }
        let ws = workbook.addSheet("OS Versions")
        ws.setColumnWidth(0, 0, 20)
        ws.setColumnWidth(1, 1, 14)
        var row = ws.writeSheetHeader(
            title: "OS Versions",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 2,
            scope: scopeNoteText()
        )
        ws.write("OS Version", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1
        // Numeric, so "macOS 26" sorts above "macOS 9".
        let byVersion = counts.sorted {
            $0.key.compare($1.key, options: .numeric) == .orderedDescending
        }
        for (ver, count) in byVersion {
            ws.write(ver, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Device Status (from school-devices)

    func writeSchoolDeviceStatus() throws {
        let (items, trashed, leftOut) = try scopedDevices()
        var managed = 0
        var unmanaged = 0
        var supervised = 0
        for item in items {
            if let b = SchoolFleetService.managedFlag(item) { b ? (managed += 1) : (unmanaged += 1) }
            if let b = item["isSupervised"] as? Bool, b { supervised += 1 }
        }
        let ws = workbook.addSheet("Device Status")
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 14)
        var row = ws.writeSheetHeader(
            title: "Device Status",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: 2,
            scope: scopeNoteText()
        )
        ws.write("Status", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1
        // Under the scope every counted device is managed or unknown, so an "Unmanaged" row would
        // print a measured 0; the row says what was left out, or "Unknown" when no row says.
        let unmanagedRow: (String, Any) = fleetScope.excludesUnmanaged
            ? ("Unmanaged Left Out", leftOut ?? "Unknown") : ("Unmanaged", unmanaged)
        let pairs: [(String, Any)] = [
            ("Total Devices", items.count),
            ("Managed", managed),
            unmanagedRow,
            ("Supervised", supervised),
            ("In Trash (not counted above)", trashed),
        ]
        for (label, count) in pairs {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    // MARK: - Stale Devices (from school-devices)

    /// The day School ages are counted to: the date of the `school-devices` file.
    private var deviceJudging: JudgingDate {
        let latest = run ?? now
        let file = CoreDashboard.newestSnapshot(
            names: ["school-devices", "school_devices"], dataDir: dataDir)
        return .file(
            file.flatMap { FileManager.snapshotDate(of: $0, now: latest) }, run: latest)
    }

    func writeSchoolStaleDevices() throws {
        let items = try scopedDevices().members
        // The Devices screen's rule: stale is MORE than the threshold, and a check-in that does
        // not read is unknown, so the device is left out.
        let judging = deviceJudging
        let stale = items.compactMap { item -> (item: [String: Any], days: Int)? in
            let device = SchoolFleetService.device(from: item, index: 0)
            guard device.isStale(atDays: staleThreshold, now: judging.day),
                  let days = device.daysSinceCheckin(now: judging.day) else { return nil }
            return (item, days)
        }
        let ws = workbook.addSheet("Stale Devices")
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 18)
        ws.setColumnWidth(2, 2, 24)
        ws.setColumnWidth(3, 3, 18)
        var row = ws.writeSheetHeader(
            title: "Stale Devices (>\(staleThreshold) days)",
            subtitle: "\(CoreDashboard.agesCounted(judging)) "
                + "| Generated: \(ISO8601Time.string(now))",
            ncols: 4,
            scope: scopeNoteText()
        )
        let hdrs = ["Device Name", "Serial", "Last Checkin", "Days Since Checkin"]
        for (col, h) in hdrs.enumerated() { ws.write(h, row: row, col: col, format: .header) }
        row += 1
        for (item, days) in stale {
            let checkin = stringField(item, ["lastCheckin", "last_checkin", "lastContactTime"])
            ws.write(stringField(item, ["name", "deviceName"]), row: row, col: 0, format: .cell)
            ws.write(stringField(item, ["serialNumber", "serial"]), row: row, col: 1, format: .cell)
            ws.write(checkin, row: row, col: 2, format: .cell)
            ws.write(days, row: row, col: 3, format: .red)
            row += 1
        }
    }

    // MARK: - Trends (from the daily summaries)

    /// One row per daily summary, newest first. Macs and mobile devices are never counted
    /// together, and a figure the day did not record for that type is a blank cell, never 0.
    /// Numbers are numbers, so Excel and Power BI chart the columns as they are.
    func writeSchoolTrends() throws {
        guard !summaries.isEmpty else {
            throw SchoolDashboardError.noCachedData(names: ["summaries"])
        }
        let ws = workbook.addSheet("Trends")
        ws.setColumnWidth(0, 0, 14)
        ws.setColumnWidth(1, 10, 18)
        var row = ws.writeSheetHeader(
            title: "Trends",
            subtitle: "Generated: \(ISO8601Time.string(now))",
            ncols: Self.trendColumns.count)
        for (col, title) in Self.trendColumns.enumerated() {
            ws.write(title, row: row, col: col, format: .header)
        }
        ws.freezePane(row: row + 1, col: 1)
        row += 1
        for summary in summaries.sorted(by: { $0.date > $1.date }) {
            for (col, value) in Self.trendCells(summary).enumerated() {
                switch value {
                case .count(let n): ws.write(n, row: row, col: col, format: .int)
                case .share(let fraction): ws.write(fraction, row: row, col: col, format: .pct)
                case .text(let text): ws.write(text, row: row, col: col, format: .cell)
                case nil: ws.writeBlank(row: row, col: col, format: .cell)
                }
            }
            row += 1
        }
    }

    static let trendColumns = [
        "Date", "Macs", "Stale Macs", "Macs on current macOS %",
        "Mobile devices", "Managed mobile devices", "Stale mobile devices",
        "Supervised mobile devices", "Mobile devices reporting supervision",
        "Supervised mobile devices %", "Mobile devices on current OS %",
    ]

    enum TrendCell: Equatable { case count(Int), share(Double), text(String) }

    /// A summary's Trends row in `trendColumns` order; nil is a blank cell. A share is a
    /// fraction (0.75) under the percent format. A day with no Macs leaves the Mac columns blank;
    /// a day the scope left every Mac out has Macs, and its kept count of zero is measured.
    static func trendCells(_ s: DailySummary) -> [TrendCell?] {
        let hasMacs = EnvironmentComposition.hasMacs(s)
        let mobile = s.mobile
        return [
            .text(s.date),
            hasMacs ? .count(s.totalDevices) : nil,
            hasMacs ? s.staleCount.map(TrendCell.count) : nil,
            hasMacs ? s.osCurrentPct.map { .share($0 / 100) } : nil,
            s.mobileDeviceCount.map(TrendCell.count),
            mobile.map { .count($0.managed) },
            mobile?.stale.map(TrendCell.count),
            mobile?.supervised.map { .count($0.met) },
            mobile?.supervised.map { .count($0.of) },
            mobile?.supervised?.pct.map { .share($0 / 100) },
            mobile?.osCurrent?.pct.map { .share($0 / 100) },
        ]
    }

    // MARK: - Private helpers

    private func loadSchoolJSON(names: [String]) throws -> Any {
        // The shared picker, so a kind folder that is a link or a plain file is refused by name.
        guard let newest = CoreDashboard.newestSnapshot(names: names, dataDir: dataDir) else {
            throw SchoolDashboardError.noCachedData(names: names)
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
            newest, kind: names, inside: dataDir)
        else {
            throw SchoolDashboardError.noCachedData(names: names)
        }
        // `null` is how jamf-cli saves an empty list. An answer that is no list of records (an
        // error object, a number, a string) is reported, as the Overview reader reports it
        // (`SchoolFleetService.listRows`), not drawn as an empty tab.
        func unread() {
            guard let kind = names.first else { return }
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        } catch {
            unread()
            throw error
        }
        guard ReportEngine.recordRows(of: object) != nil else {
            unread()
            throw SchoolListUnreadable(names: names)
        }
        AttentionLog.noteReadable(names)
        return object
    }

    /// The rows of an answer `loadSchoolJSON` has already checked is a list.
    private func flattenSchoolList(_ raw: Any) -> [[String: Any]] {
        ReportEngine.recordRows(of: raw) ?? []
    }

    private func stringField(_ item: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            if let s = item[key] as? String, !s.isEmpty { return s }
            if let v = item[key] { return "\(v)" }
        }
        return ""
    }

    /// The first of `keys` that holds a count, by the rule the Device Health screen reads: a JSON
    /// number, whole and not negative, never a boolean. Nil is a dash on the tab, not 0.
    private func countField(_ item: [String: Any], _ keys: [String]) -> Int? {
        keys.lazy.compactMap { wholeCount(item[$0]) }.first
    }

    /// Largest count first; a row with no count sorts last, under the dash it shows.
    private func sortedByCount(_ items: [[String: Any]], key: String) -> [[String: Any]] {
        items.sorted { (countField($0, [key]) ?? -1) > (countField($1, [key]) ?? -1) }
    }

    private func boolField(_ item: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            if let b = item[key] as? Bool { return b ? "Yes" : "No" }
        }
        return ""
    }

    /// The platform and major version in jamf-cli's `os`, which reads "Prefix Version": "macOS
    /// 14.3" is "macOS 14". The platform stays because from 26 on every Apple platform shares
    /// its major version, and "26" alone merged Macs with iPads. A bare "17.4" is "17".
    private func majorVersion(from os: String) -> String {
        guard let start = os.firstIndex(where: { $0.isNumber }) else { return "Unknown" }
        let numeric = os[start...].prefix(while: { $0.isNumber || $0 == "." })
        guard let major = numeric.split(separator: ".").first else { return "Unknown" }
        let platform = os[..<start].trimmingCharacters(in: .whitespaces)
        return platform.isEmpty ? String(major) : "\(platform) \(major)"
    }
}

// MARK: - Errors

/// A saved School list that is neither a list of records nor `null`. A failure of that tab, not
/// an absent source: the file is there and says nothing the tab can draw.
struct SchoolListUnreadable: Error, LocalizedError {
    let names: [String]

    var errorDescription: String? {
        "The saved School snapshot for \(names.joined(separator: ", ")) is not a list of records"
    }
}

enum SchoolDashboardError: Error, LocalizedError, SheetSkippable {
    case noCachedData(names: [String])

    var errorDescription: String? { skipReason }

    var skipReason: String {
        switch self {
        case .noCachedData(let names):
            if let refusal = BoundedFile.refusalSentence(forAnyOf: names) {
                return "\(refusal); left out"
            }
            return "No cached school snapshot found for: \(names.joined(separator: ", "))"
        }
    }
}
