import Foundation

/// What the per-Mac section snapshots (`ReportEngine.inventorySectionKinds`) say about each Mac,
/// keyed by Jamf Pro computer ID, the key `DeviceInventoryRecord.numericJamfID` joins on. A Mac
/// missing from a map, or a field missing from its entry, was not reported: no finding and not
/// evaluated, never zero.
struct MacSectionFacts: Sendable, Equatable {
    struct Certificates: Sendable, Equatable {
        /// Expiry of each identity certificate whose date could be read.
        let identityExpiries: [Date]
        /// An identity certificate with no readable expiry, or a certificate whose `identity`
        /// was not reported: the Mac cannot be called clear.
        let identityUnknown: Bool
    }

    struct Accounts: Sendable, Equatable {
        let admins: Int?
        let adminsWithoutFileVault: Int?
    }

    var certificates: [String: Certificates] = [:]
    var accounts: [String: Accounts] = [:]
    /// The boot volume's percent used, 0 to 100.
    var bootPercentUsed: [String: Double] = [:]
    /// Kinds whose newest snapshot is there but could not be used (oversize, a link, a stamp
    /// planted ahead, malformed). Their findings are not judged; a surface says why, since an
    /// empty map alone reads as "not collected".
    var unreadableKinds: [String] = []

    /// Nothing collected: the demo and a workspace with no section snapshot.
    static let empty = MacSectionFacts()

    /// One read of each kind's newest snapshot, at any age, as `ManagementHealth.serverVersion`
    /// reads `jamf-pro-version`, but only with a trusted date (a stamp planted far ahead dates
    /// nothing). A missing, unreadable or wrong-shaped snapshot leaves its map empty; one that
    /// is there and unusable is also named in `unreadableKinds`.
    static func load(dataDir: URL?, now: Date = Date()) -> MacSectionFacts {
        guard let dataDir else { return .empty }
        var unreadable: [String] = []
        func rows(_ kind: String, _ label: String) -> [String: [String: Any]] {
            guard let file = FileManager.newestJSONFile(
                in: dataDir.appendingPathComponent(kind, isDirectory: true))
            else {
                if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
                    unreadable.append(label)
                } else {
                    AttentionLog.noteNone([kind], in: dataDir)
                }
                return [:]
            }
            guard FileManager.snapshotDate(of: file, now: now) != nil else {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.undatedReason)
                unreadable.append(label)
                return [:]
            }
            guard let data = BoundedFile.readNewestSnapshotLogged(
                      file, kind: [kind], inside: dataDir)
            else {
                unreadable.append(label)
                return [:]
            }
            let object = try? JSONSerialization.jsonObject(with: data)
            guard let list = object as? [[String: Any]] else {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
                unreadable.append(label)
                return [:]
            }
            AttentionLog.noteReadable([kind])
            var byID: [String: [String: Any]] = [:]
            for row in list {
                guard let id = MacSectionReduction.computerID(row["id"]) else { continue }
                byID[id] = row
            }
            return byID
        }
        var facts = MacSectionFacts()
        facts.certificates = rows(ReportEngine.computerCertificatesKind, L("certificates"))
            .compactMapValues(certificates)
        facts.accounts = rows(ReportEngine.computerLocalAccountsKind, L("local accounts"))
            .compactMapValues(accounts)
        facts.bootPercentUsed = rows(ReportEngine.computerStorageKind, L("storage"))
            .compactMapValues(bootPercent)
        facts.unreadableKinds = unreadable
        return facts
    }

    private static func certificates(_ row: [String: Any]) -> Certificates? {
        guard let list = row["certificates"] as? [Any] else { return nil }
        var expiries: [Date] = [], unknown = false
        for case let cert as [String: Any] in list {
            guard let number = cert["identity"] as? NSNumber,
                  CFGetTypeID(number) == CFBooleanGetTypeID() else {
                unknown = true
                continue
            }
            guard number.boolValue else { continue }
            if let text = cert["expirationDate"] as? String,
               let date = ISO8601Time.parse(text) ?? ISO8601Time.parse(text + "Z") {
                expiries.append(date)
            } else {
                unknown = true
            }
        }
        return Certificates(identityExpiries: expiries, identityUnknown: unknown)
    }

    private static func accounts(_ row: [String: Any]) -> Accounts? {
        let admins = wholeCount(row["admins"])
        // More admins without FileVault than admins is a damaged row, not a count.
        var without = wholeCount(row["adminsWithoutFileVault"])
        if let count = without, let admins, count > admins { without = nil }
        guard admins != nil || without != nil else { return nil }
        return Accounts(admins: admins, adminsWithoutFileVault: without)
    }

    /// `bootPercentUsed` when it is 0 to 100, else derived from the free space and the
    /// partition's size.
    private static func bootPercent(_ row: [String: Any]) -> Double? {
        func number(_ key: String) -> Double? {
            guard let value = row[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite
            else { return nil }
            return value.doubleValue
        }
        if let used = number("bootPercentUsed"), (0...100).contains(used) { return used }
        guard let size = number("bootPartitionSizeMegabytes"), size > 0,
              let free = number("bootDriveAvailableSpaceMegabytes"), (0...size).contains(free)
        else { return nil }
        return (size - free) / size * 100
    }
}
