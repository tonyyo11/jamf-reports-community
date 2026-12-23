import Foundation

extension ReportEngine {
    /// Judges the login once per collect and keeps the verdict in `state/site-scope.json`.
    /// An API-client, Platform, School or Security Cloud login is `notApplicable` whatever was
    /// saved. Any other login is judged only when this run saved `computers` and `overview` was
    /// saved this run or is stamped today (overview is the 12 h tier, computers the 48 h one);
    /// mobile devices count only when saved this run. A run that cannot judge, a nil auth
    /// method and an `unknown` verdict leave the earlier file and attention item, and so does a
    /// list it needs that did not read (named in one `[warn]`).
    static func recordSiteScope(
        workspacePaths: WorkspacePaths.Type, profile: String, auth: JamfCLIAuthMethod?,
        dataDir: URL, savedKinds: Set<String>, now: Date = Date(),
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        var scope = SiteScope.evaluate(
            auth: auth, overview: nil, computers: nil, mobileDevices: nil)
        var computersCompared: Bool?
        if auth == nil { return }
        if scope == .unknown {
            guard savedKinds.contains("computers"),
                  let overviewURL = newestKindSnapshot("overview", in: dataDir),
                  savedKinds.contains("overview") || CloudStorage.snapshotTimestamp(of: overviewURL)
                    .map({ Calendar.current.isDate($0, inSameDayAs: now) }) == true
            else { return }
            let lists = readSiteLists(
                overviewURL: overviewURL, dataDir: dataDir, savedKinds: savedKinds)
            guard lists.unread.isEmpty else {
                onLine(.init(timestamp: now, level: .warn, text: "[warn] site scope not judged, "
                    + "could not read: \(lists.unread.joined(separator: ", "))"))
                return
            }
            scope = SiteScope.evaluate(
                auth: auth, overview: lists.overview, computers: lists.computers,
                mobileDevices: lists.mobile)
            if scope == .unknown { return }
            computersCompared = SiteScope.comparesComputers(
                overview: lists.overview, computers: lists.computers)
        }
        var saved = false
        if let stateDir = workspacePaths.confinedFolderOrWarn(
            ["state"], under: dataDir, onLine: onLine) {
            do {
                try SiteScopeRecord(
                    scope: scope, collectedAt: now, profile: profile,
                    computersCompared: computersCompared
                ).save(stateDir: stateDir)
                saved = true
            } catch {
                onLine(.init(timestamp: now, level: .warn,
                    text: "[warn] site scope not saved: \(error.englishDescription)"))
            }
        }
        if let summary = scope.summary {
            onLine(.init(timestamp: now, level: .warn, text: warnLine(summary)))
            AttentionLog.raise(.siteLimitedLogin, "This login sees \(summary) in Jamf Pro")
        } else if saved {
            AttentionLog.clear(.siteLimitedLogin)
        }
    }

    /// The lists the check compares. A list this run needs that does not read (cut off, `null`
    /// where the kind is never printed empty, refused, or its kind saved with no file) is named
    /// in `unread`, never taken as an empty or an absent list: judging the other side alone
    /// would replace the earlier verdict and clear its attention item.
    private struct SiteLists {
        var overview: [Any]?
        var computers: [Any]?
        var mobile: [MobileDeviceInventoryItem]?
        var unread: [String] = []
    }

    private static func readSiteLists(
        overviewURL: URL, dataDir: URL, savedKinds: Set<String>
    ) -> SiteLists {
        // A `null` computers file is a damaged one, not a site that sees no Macs
        // (`emptyIsNeverNullKinds`); a `null` mobile list is an empty one.
        func rows(_ url: URL?, strictNull: Bool = false) -> [Any]? {
            url.flatMap { BoundedFile.readLogged($0, inside: dataDir) }.flatMap {
                (try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed))
                    .flatMap { strictNull && $0 is NSNull ? nil : ReportEngine.listRows(of: $0) }
            }
        }
        var lists = SiteLists(
            overview: rows(overviewURL),
            computers: rows(newestKindSnapshot("computers", in: dataDir), strictNull: true))
        let mobileSaved = savedKinds.contains(MobileFleetService.deviceKind)
        if mobileSaved {
            lists.mobile = newestKindSnapshot(MobileFleetService.deviceKind, in: dataDir)
                .flatMap { BoundedFile.readLogged($0, inside: dataDir) }
                .flatMap {
                    try? JSONDecoder().decode(
                        [MobileDeviceInventoryItem].self, from: $0.nullAsEmptyList)
                }
        }
        let unread = [
            ("overview", lists.overview == nil),
            ("computers list", lists.computers == nil),
            ("mobile devices list", mobileSaved && lists.mobile == nil),
        ]
        lists.unread = unread.filter(\.1).map(\.0)
        return lists
    }

    private static func newestKindSnapshot(_ kind: String, in dataDir: URL) -> URL? {
        FileManager.newestSnapshotFile(in: dataDir.appendingPathComponent(kind, isDirectory: true))
    }

    static func warnLine(_ summary: String) -> String {
        "[warn] this login sees \(summary) in Jamf Pro (a site-limited user account); "
            + "reports cover only what it sees"
    }
}
