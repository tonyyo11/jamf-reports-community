import Foundation

/// The scope one day's figures were counted under, written to the daily summary only while
/// `devices.exclude_unmanaged` is on. A summary with no marker counted the whole fleet; the
/// marker is never back-filled. Only the keys and `securityWholeFleet` are a basis: a day-to-day
/// change of a left-out count is the fleet moving, never a change of definition. `macsBase` and
/// `macsLeftOut` also set the day's weight in a rollup.
struct RecordedFleetScope: Codable, Sendable, Equatable {
    /// `key` and the population keys when the figures leave unmanaged devices out.
    static let unmanagedOut = "unmanaged-out"

    /// Set when this run could scope at least one population from `computers` or
    /// `device-compliance`; nil when it could scope none, which is its own basis.
    var key: String?
    /// The Mac population's key; nil where the Macs could not be scoped.
    var macsKey: String?
    /// The mobile population's key; nil where the mobile devices could not be scoped.
    var mobileKey: String?
    /// Which total the Mac count was made from (Decision 4); never a basis.
    /// `DailySummary.rollupWeight` reads its `:managed-only` suffix
    /// (`DailySummary.managedOnlyBaseSuffix`, which the writer appends) to weigh a whole-fleet
    /// figure.
    var macsBase: String?
    /// True when the `security` shares are whole fleet on this day because the rows could not be
    /// recounted, so a security figure compares with an unmarked day.
    var securityWholeFleet: Bool
    /// What the day left out, for the caption. nil is "could not be read", never 0.
    var macsLeftOut: Int?
    /// Every Mac the fleet held when the day was counted: the kept Macs plus every Mac left out,
    /// the overview's own managed plus unmanaged when the day's aggregate was managed-only, where
    /// `macsLeftOut` holds only the rows the login could read. nil on a day written before the
    /// field, and wherever the run did not know it (the Macs not scoped, School); never 0.
    var macsWholeFleet: Int?
    var mobileLeftOut: Int?
    var macsUnknown: Int?
    /// Of `macsLeftOut`, the Macs with no Jamf binary; nil when none or not counted.
    var macsLeftOutNoBinary: Int?
    /// Mobile devices kept with no readable managed state, as `macsUnknown` for the Macs.
    var mobileUnknown: Int?
    /// The `computers` or `device-compliance` source the Mac count could not read (nil: both
    /// read), so the caption says the left-out count is not complete.
    var unreadableSources: [String]?

    init(
        key: String? = RecordedFleetScope.unmanagedOut, macsKey: String? = nil,
        mobileKey: String? = nil, macsBase: String? = nil, securityWholeFleet: Bool = false,
        macsLeftOut: Int? = nil, mobileLeftOut: Int? = nil, macsUnknown: Int? = nil,
        mobileUnknown: Int? = nil, unreadableSources: [String]? = nil,
        macsLeftOutNoBinary: Int? = nil, macsWholeFleet: Int? = nil
    ) {
        self.macsLeftOutNoBinary = macsLeftOutNoBinary
        self.macsWholeFleet = macsWholeFleet
        self.key = key
        self.macsKey = macsKey
        self.mobileKey = mobileKey
        self.macsBase = macsBase
        self.securityWholeFleet = securityWholeFleet
        self.macsLeftOut = macsLeftOut
        self.mobileLeftOut = mobileLeftOut
        self.macsUnknown = macsUnknown
        self.mobileUnknown = mobileUnknown
        self.unreadableSources = unreadableSources
    }

    private enum CodingKeys: String, CodingKey {
        case key, macsKey, mobileKey, macsBase, securityWholeFleet, macsLeftOut, mobileLeftOut,
             macsUnknown, mobileUnknown, unreadableSources, macsLeftOutNoBinary, macsWholeFleet
    }

    /// Never throws: a marker that does not read costs its day the comparison (every key reads
    /// nil, which is its own basis), never the day. Dropping it would label a scoped day whole
    /// fleet. Keys are peer-written text: compared, never shown, and bounded.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            let value = (try? container?.decodeIfPresent(String.self, forKey: key)) ?? nil
            return value.flatMap { $0.isEmpty || $0.count > 64 ? nil : $0 }
        }
        func count(_ key: CodingKeys) -> Int? {
            let value = (try? container?.decodeIfPresent(Int.self, forKey: key)) ?? nil
            return value.flatMap { $0 >= 0 ? $0 : nil }
        }
        key = text(.key)
        macsKey = text(.macsKey)
        mobileKey = text(.mobileKey)
        macsBase = text(.macsBase)
        securityWholeFleet =
            ((try? container?.decodeIfPresent(Bool.self, forKey: .securityWholeFleet)) ?? nil)
            ?? false
        macsLeftOut = count(.macsLeftOut)
        mobileLeftOut = count(.mobileLeftOut)
        macsUnknown = count(.macsUnknown)
        macsLeftOutNoBinary = count(.macsLeftOutNoBinary)
        // The one count that can pass the range check as a sum (kept plus left out): past
        // `maxSummaryNumber` it costs this optional field, never the day it sits in.
        macsWholeFleet = count(.macsWholeFleet).flatMap {
            $0 <= SummaryJSONParser.maxSummaryNumber ? $0 : nil
        }
        mobileUnknown = count(.mobileUnknown)
        // Only the two names the writer makes, once each: the list is shown, so it is bounded.
        let named = ((try? container?.decodeIfPresent([String].self, forKey: .unreadableSources))
            ?? nil) ?? []
        let known = UnmanagedKeys.Source.allCases.map(\.rawValue).filter(named.contains)
        unreadableSources = known.isEmpty ? nil : known
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(key, forKey: .key)
        try container.encodeIfPresent(macsKey, forKey: .macsKey)
        try container.encodeIfPresent(mobileKey, forKey: .mobileKey)
        try container.encodeIfPresent(macsBase, forKey: .macsBase)
        try container.encode(securityWholeFleet, forKey: .securityWholeFleet)
        try container.encodeIfPresent(macsLeftOut, forKey: .macsLeftOut)
        try container.encodeIfPresent(mobileLeftOut, forKey: .mobileLeftOut)
        try container.encodeIfPresent(macsUnknown, forKey: .macsUnknown)
        try container.encodeIfPresent(macsLeftOutNoBinary, forKey: .macsLeftOutNoBinary)
        try container.encodeIfPresent(macsWholeFleet, forKey: .macsWholeFleet)
        try container.encodeIfPresent(mobileUnknown, forKey: .mobileUnknown)
        try container.encodeIfPresent(unreadableSources, forKey: .unreadableSources)
    }

    /// Whether the marker confirms that unmanaged devices were left out: it names the key the
    /// writer makes (`unmanagedOut`), its own or a population's (a peer-written `key` that does
    /// not read drops to nil while the population keys survive). Any other text is no more than
    /// a key that did not read. One with none is an unknown scope (a run that could not read the
    /// setting, or scope no population): never evidence of exclusion, so wording that says devices
    /// were left out, or that the setting changed since, needs this. A comparison does not: such
    /// a day is a basis of its own.
    var confirmsExclusion: Bool {
        [key, macsKey, mobileKey].contains(Self.unmanagedOut)
    }

    /// Every count, for the summary's range check.
    var counts: [Int] {
        [macsLeftOut, mobileLeftOut, macsUnknown, mobileUnknown, macsLeftOutNoBinary,
         macsWholeFleet].compactMap { $0 }
    }
}

/// Which population a figure counts, and so which part of a day's scope is its basis.
/// Exhaustive switches over `TrendSeries.Metric` and `AlertMetric` return one, so a new figure
/// cannot compare across a flip of the setting by default.
enum ScopeReach: Sendable {
    /// Counted over Macs (`macsKey`): the Mac total, stale, OS currency, matched shares.
    case macs
    /// Counted over mobile devices (`mobileKey`).
    case mobile
    /// A `security` share: scoped unless the day recorded `securityWholeFleet`.
    case security
    /// Counted over Macs and mobile devices both (a Security Cloud share matches the rows of
    /// each): a flip of either population is a boundary. A day with no mobile devices has only
    /// the Mac population, so it reads as `macs`.
    case macsAndMobile
    /// Whole fleet either way (an aggregate, an agent, mSCP, a product's own count, and the
    /// compliance figure: the real one counts `ea-results` rows and the proxy counts every
    /// `security` device row, so neither is recounted over the kept Macs).
    case none
}

extension DailySummary {
    /// What `scopeBasis` returns for a population the day could not scope.
    static let uncountedScope = "uncounted"

    /// This day's scope for a figure of `reach`: "" for whole fleet (a day with no marker, or a
    /// figure the marker does not touch), the population's key when it was left out, and
    /// `uncountedScope` when the marker says the population could not be counted. Compared
    /// beside, never joined into, the metric's own basis (a stale rule's key is parsed).
    func scopeBasis(_ reach: ScopeReach) -> String {
        guard let scope = fleetScope else { return "" }
        let macs = scope.macsKey ?? Self.uncountedScope
        switch reach {
        case .none: return ""
        case .macs: return macs
        case .mobile: return scope.mobileKey ?? Self.uncountedScope
        case .security: return scope.securityWholeFleet ? "" : macs
        case .macsAndMobile:
            // The key's existence, not `scopesMobile`: a key that is not the writer's must read
            // as a different basis ("macs+x"), so the compare is withheld; `scopesMobile` would
            // read it as no mobile population and match a day that left the mobile devices out.
            guard mobileDeviceCount != nil || scope.mobileKey != nil else { return macs }
            let mobile = scope.mobileKey ?? Self.uncountedScope
            return macs == mobile ? macs : macs + "+" + mobile
        }
    }

    /// The left-out count of each population of `reach` this day scoped (nil: left out, not
    /// counted). Empty for a whole-fleet figure. The populations are read one by one because a
    /// two-population basis is a joined string, never the plain key.
    func leftOutCounts(_ reach: ScopeReach) -> [Int?] {
        guard let scope = fleetScope else { return [] }
        let macs = scope.scopesMacs ? [scope.macsLeftOut] : []
        let mobile = scope.scopesMobile ? [scope.mobileLeftOut] : []
        switch reach {
        case .none: return []
        case .macs: return macs
        case .security: return scope.securityWholeFleet ? [] : macs
        case .mobile: return mobile
        case .macsAndMobile: return macs + mobile
        }
    }

    /// Whether two days count `reach` over the same devices. A missing day has nothing to
    /// compare, so it does not differ (as `staleComparable`).
    static func scopeComparable(
        _ reach: ScopeReach, _ first: DailySummary?, _ second: DailySummary?
    ) -> Bool {
        guard let first, let second else { return true }
        return first.scopeBasis(reach) == second.scopeBasis(reach)
    }

    /// Whether either day could not be counted at all for `reach` (`uncountedScope`): a
    /// difference between them is then unknown, not devices counted differently.
    static func scopeUncounted(
        _ reach: ScopeReach, _ first: DailySummary?, _ second: DailySummary?
    ) -> Bool {
        [first, second].contains { $0?.scopeBasis(reach) == uncountedScope }
    }

    /// Which populations this day and `other` counted over different devices.
    func scopeDiffers(from other: DailySummary) -> (macs: Bool, mobile: Bool, security: Bool) {
        (scopeBasis(.macs) != other.scopeBasis(.macs),
         scopeBasis(.mobile) != other.scopeBasis(.mobile),
         scopeBasis(.security) != other.scopeBasis(.security))
    }


    /// The day read the Macs and left every one out (Decision 6): it has a Mac key, no kept Mac
    /// and a left-out count above 0. Read from the day's own marker, so no field is stored for it.
    var macsMeasuredEmpty: Bool {
        fleetScope?.scopesMacs == true && totalDevices == 0 && (fleetScope?.macsLeftOut ?? 0) > 0
    }

    /// The day read the mobile devices and left every one out: a mobile key, a kept count of 0
    /// and a left-out count above 0. The figures are nil, as a population with no kept row has
    /// none, which `filling` must not read as "not measured".
    var mobileMeasuredEmpty: Bool {
        fleetScope?.scopesMobile == true && mobileDeviceCount == 0
            && (fleetScope?.mobileLeftOut ?? 0) > 0
    }

    /// The populations `filling` takes nothing of from `other`: the two days counted them over
    /// different devices (`scopeDiffers`), or this day measured the population as empty, so its
    /// missing figures are the measurement and not a gap.
    func withholds(from other: DailySummary) -> (macs: Bool, mobile: Bool, security: Bool) {
        let differs = scopeDiffers(from: other)
        return (differs.macs || macsMeasuredEmpty, differs.mobile || mobileMeasuredEmpty,
                differs.security || macsMeasuredEmpty)
    }
}

extension TrendSeries.Metric {
    /// The population this figure counts. No default: a new figure must say.
    var scopeReach: ScopeReach {
        switch self {
        case .stability, .activeDevices, .stale, .managedDevices, .osCurrent, .protectMatched:
            .macs
        case .securityCloudMatched: .macsAndMobile
        case .fileVault, .sip, .firewall, .gatekeeper, .securityScore: .security
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken, .mobilePlatform:
            .mobile
        case .compliance, .edrAgent, .agent, .patch, .mscpBandTrend, .protectComputers,
             .protectOpenAlerts, .protectSignaturesBehind, .protectAgentBehind,
             .protectDisconnected,
             .securityCloudDevices, .securityCloudHighRisk, .securityCloudMediumRisk,
             .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending, .adeSyncFailing,
             .appInstallersAtLevel, .patchPoliciesAtLevel:
            .none
        // Management Health counts managed Macs only, so the scope removes nothing it keeps.
        case .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested: .none
        }
    }
}

extension AlertMetric {
    /// The population this figure counts, as `TrendSeries.Metric.scopeReach`. No default.
    var scopeReach: ScopeReach {
        switch self {
        case .osCurrentPct, .staleCount, .totalDevices, .protectMatchedPct:
            .macs
        case .securityCloudMatchedPct: .macsAndMobile
        case .fileVaultPct, .sipPct, .firewallPct, .gatekeeperPct, .secureBootPct,
             .bootstrapPct, .xprotectPct, .cvePct, .securityScore:
            .security
        case .mobileOSCurrentPct, .mobilePasscodePct, .mobileSupervisedPct,
             .mobileDataProtectionPct, .mobileStaleCount, .mobileJailbrokenCount:
            .mobile
        case .compliancePct, .patchPct, .mscpScorePct, .actionItemsP0, .protectComputerCount,
             .protectOpenAlertCount, .protectHighAlertCount, .protectSignaturesBehindCount,
             .protectAgentBehindCount, .protectDisconnectedCount, .securityCloudDeviceCount,
             .securityCloudHighRiskCount, .serverCredentialDaysLeft, .jamfProNotificationCount,
             .lapsPendingCount, .adeSyncFailingCount, .appInstallersAtLevelCount,
             .patchPoliciesAtLevelCount, .mdmProfileNotExpiredPct, .userApprovedMdmPct,
             .automatedEnrollmentPct, .attestedPct:
            .none
        }
    }
}

extension FleetScope {
    /// The caption beside a chart marker where a figure's scope changed between two measured
    /// days (`from` and `to` are `DailySummary.scopeBasis` values).
    static func changeReason(from: String, to: String) -> String {
        // A basis is "" (whole fleet) or population keys joined with "+". A key the writer
        // never makes is one that did not read: that day's scope is unknown, as an uncounted
        // one is, and no sentence says what the setting did across it.
        func isKnown(_ basis: String) -> Bool {
            basis.isEmpty
                || basis.split(separator: "+").contains { $0 == RecordedFleetScope.unmanagedOut }
        }
        // A figure over two populations names the one it could not count after a "+".
        if from.contains(DailySummary.uncountedScope) || to.contains(DailySummary.uncountedScope)
            || !isKnown(from) || !isKnown(to) {
            return L("Unmanaged devices could not be counted on one of these days, so it is not compared with the day beside it.")
        }
        if to.isEmpty {
            return L("Unmanaged devices count again from this day. Before, they were left out, and those days could not be counted again.")
        }
        return L("Unmanaged devices are left out from this day. Before, every device counted, and those days could not be counted again.")
    }
}

extension RecordedFleetScope {
    /// Whether two days left out as many devices: the same count left out, the same count with
    /// no flag and the same sources unreadable, for the mobile devices too when `mobile`. It
    /// compares counts, not which devices (the marker lists none): a swap of equally many
    /// left-out devices passes, so keeping an earlier share is allowed, not proven right. Two
    /// days with no marker count the same (both whole fleet); one without does not.
    ///
    /// `ignoringMacs` leaves the Mac comparison out, for a share the day keeps because this run
    /// could not read `computers` (`computersUnreadable`): no Mac is placed, so the earlier
    /// share is the day's only one. The mobile counts, when `mobile`, are still compared. The
    /// share then stands beside this run's marker although it was counted under the morning's;
    /// that is accepted, since dropping it is what the run could not replace.
    static func sameDevicesLeftOut(
        _ one: RecordedFleetScope?, _ other: RecordedFleetScope?, mobile: Bool,
        ignoringMacs: Bool = false
    ) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return (ignoringMacs || one.macsLeftOut == other.macsLeftOut
            && (one.macsUnknown ?? 0) == (other.macsUnknown ?? 0)
            && Set(one.unreadableSources ?? []) == Set(other.unreadableSources ?? []))
            && (!mobile || one.mobileLeftOut == other.mobileLeftOut
                && (one.mobileUnknown ?? 0) == (other.mobileUnknown ?? 0))
    }

    /// Whether the mobile list `devices` leaves out, under `scope`, the mobile devices this
    /// marker says the day left out (the same counts as `describes` compares for the Macs).
    func describesMobile(_ devices: [MobileDeviceInventoryItem], under scope: FleetScope) -> Bool {
        guard scopesMobile, let mobileLeftOut else { return false }
        let split = scope.partition(devices, managed: MobileSummary.managedFlag(of:))
        return mobileLeftOut == split.leftOut && (mobileUnknown ?? 0) == split.unknown
    }

    /// The day could not read `computers`, so finalize left the matches out for it.
    var computersUnreadable: Bool {
        unreadableSources?.contains(UnmanagedKeys.Source.computers.rawValue) == true
    }

    /// Whether `keys` leave out the Macs this marker says the day left out: the same count left
    /// out, the same count with no flag, the same sources unreadable. Keys a later run derives
    /// from the newest files stand for the day only when they reproduce this; a newer file, a
    /// source the day treated as absent (turned off or past `max_cache_age_hours`) or another
    /// spelling of a kind gives keys that do not. It compares counts, not which Macs: a swap of
    /// equally many left-out Macs passes. A marker of a day that did not scope the Macs
    /// describes no keys. An unknown count the marker omits is 0 (a day written before the
    /// field).
    func describes(_ keys: UnmanagedKeys) -> Bool {
        guard scopesMacs, let macsLeftOut else { return false }
        return macsLeftOut == keys.unmanagedCount && (macsUnknown ?? 0) == keys.unknownCount
            && Set(unreadableSources ?? []) == Set(keys.unreadable.map(\.rawValue))
    }
}
