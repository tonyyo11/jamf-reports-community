import Foundation

extension ReportEngine {

    /// The day's summary for a Jamf School workspace, from its `school-devices` rows
    /// (`SchoolFleetService`; devices in School's trash are already left out). Macs and mobile
    /// devices are never counted together: Macs fill the Mac fields (`totalDevices`,
    /// `staleCount`, `osCurrentPct`), every other platform but "Unknown" is `mobileDeviceCount`
    /// and `mobile`, each nil when there is none of that type. Staleness is a check-in more than
    /// `staleDays` ago. `osCurrentPct` is the Pro definition (`osCurrentPercent`) against
    /// `sofaRows`' macOS feed and `mobile.osCurrent` against each device's own mobile feed; no feed
    /// leaves them out. School rows carry no other Mac security figure. Nil when there are no
    /// devices.
    ///
    /// Under `scope` the figures count the devices Jamf School does not mark unmanaged, and the
    /// summary carries the marker of what was left out (`RecordedFleetScope`). A fleet whose
    /// devices are all unmanaged is a measured day, not a missing one. Backfilled history
    /// (`backfillSchoolSummaries`) passes no scope: those days counted the whole fleet and say
    /// so by carrying no marker.
    static func schoolSummary(
        from snapshot: SchoolFleetService.Snapshot, date: String, staleDays: Int, now: Date,
        sofaRows: [SOFAFeedService.OSFamilyRow] = [], scope: FleetScope = .whole,
        collectionSources: [String: String]?, collectedByHost: String?
    ) -> DailySummary? {
        func isMobile(_ device: SchoolFleetService.Device) -> Bool {
            !["macOS", "Unknown"].contains(device.platform)
        }
        let wholeMobile = snapshot.devices.filter(isMobile).count
        guard snapshot.devices.filter({ $0.platform == "macOS" }).count + wholeMobile > 0
        else { return nil }
        let scoped = snapshot.scoped(by: scope)
        let devices = scoped.snapshot.devices
        let macDevices = devices.filter { $0.platform == "macOS" }
        let macs = macDevices.count
        let staleMacs = macDevices.filter { $0.isStale(atDays: staleDays, now: now) }.count
        // Macs with no check-in date are neither stale nor fresh: none dated is no figure, not 0.
        let anyMacDated = macDevices.contains { $0.lastCheckin != nil }
        let mobileDevices = devices.filter(isMobile)
        let macVersions = macDevices.map { String($0.os.drop { !$0.isNumber }) }
        let osCurrent = osCurrentPercent(
            macOSRows: sofaRows.filter { $0.platform == SOFAFeedService.platformLabels["macos"] },
            osCounts: Dictionary(macVersions.map { ($0, 1) }, uniquingKeysWith: +),
            totalDevices: macs)
        let maps = SummaryDeviceMaps.schoolFields(devices, now: now)
        return DailySummary(
            date: date, totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: anyMacDated ? staleMacs : nil,
            osCurrentPct: osCurrent.map { ($0 * 10).rounded() / 10 },
            crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", collectionSources: collectionSources,
            // Mobile devices that were all left out are a measured zero, not an absent count.
            mobileDeviceCount: wholeMobile == 0 ? nil : mobileDevices.count,
            collectedByHost: collectedByHost,
            mobile: MobileSummary.build(
                mobileDevices.map { MobileSummary.device($0) },
                latestByFeed: SOFAFeedService.mobileLatestByMajor(sofaRows),
                staleDays: staleDays, now: now),
            osMajorCounts: maps.osMajor, lastSeenBuckets: maps.lastSeen,
            staleRule: RecordedStaleRule(StaleRule(days: staleDays)),
            staleAges: StaleAgeCounts(lastSeen: macDevices.compactMap(\.lastCheckin), now: now),
            osVersionCounts: maps.osVersion,
            // An unreadable config.yaml counted every device without knowing the setting: the
            // day says the devices could not be counted, a basis of its own, never whole fleet.
            fleetScope: scope.excludesUnmanaged ? scoped.recorded
                : scope.unreadable ? RecordedFleetScope(key: nil) : nil)
    }

    /// Writes `summary_<day>.json` for a School collect that landed `school-devices`, replacing
    /// a same-day file (its numbers are older). A run that did not land the devices source
    /// writes nothing and leaves the file as it is, so cached rows are never dated today.
    @discardableResult
    static func writeSchoolSummary(
        dataDir: URL, summariesDir: URL, landedKinds: Set<String>, staleDays: Int,
        scope: FleetScope = .whole, day: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) -> SummaryEmitOutcome {
        guard landedKinds.contains(SchoolFleetService.devicesKind) else {
            return .nothingToSummarize
        }
        let date = SummaryJSONParser.dateFormatter.string(from: day)
        guard let summary = schoolSummary(
            from: SchoolFleetService.load(dataDir: dataDir), date: date, staleDays: staleDays,
            now: day, sofaRows: SOFAFeedService.load(dataDir: dataDir).rows, scope: scope,
            collectionSources: [SchoolFleetService.devicesKind: "live"],
            collectedByHost: collectingHostLabel(dataDir: dataDir))
        else {
            let msg = "[warn] Jamf School returned 0 devices — summary not written"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
            AttentionLog.raise(.schoolZeroDevices, fixed: LK("Jamf School returned 0 devices"))
            return .nothingToSummarize
        }
        AttentionLog.clear(.schoolZeroDevices)
        do {
            try FileManager.default.createDirectory(
                at: summariesDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            let msg = "\(summaryNotWrittenMarker) the summaries directory could not be created"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
            return .directoryUnavailable
        }
        let file = summariesDir.appendingPathComponent("summary_\(date).json")
        return writeSummaryFile(summary, to: file, onLine: onLine) ? .wrote : .writeFailed
    }
}

extension SchoolFleetService.ScopedSnapshot {
    /// The day's marker for a scoped School run. A population nothing could scope (empty, or no
    /// device reports a managed state) has a nil key, which is its own basis; the totals were
    /// made from the `school-devices` rows alone.
    var recorded: RecordedFleetScope {
        let unmanagedOut = RecordedFleetScope.unmanagedOut
        let macsKey = macs.keyed ? unmanagedOut : nil
        let mobileKey = mobile.keyed ? unmanagedOut : nil
        return RecordedFleetScope(
            key: macsKey != nil || mobileKey != nil ? unmanagedOut : nil,
            macsKey: macsKey, mobileKey: mobileKey,
            macsBase: macs.keyed ? SchoolFleetService.devicesKind : nil,
            macsLeftOut: macs.leftOut, mobileLeftOut: mobile.leftOut,
            macsUnknown: macs.keyed ? macs.unknown : nil,
            mobileUnknown: mobile.keyed ? mobile.unknown : nil)
    }
}
