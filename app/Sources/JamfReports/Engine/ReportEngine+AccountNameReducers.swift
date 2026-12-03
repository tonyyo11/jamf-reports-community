import Foundation

extension ReportEngine {

    /// One kind's reducer for the account-name pass and the bytes a file must hold to be worth
    /// reading. The reducers are `saveCollectedPayload`'s with `keepAccountNames: false`, writing
    /// sorted keys so a pass repeated after a crash lands on the same bytes.
    struct AccountNameReducer: Sendable {
        let reduce: @Sendable (Data) -> Data?
        let prefilter: @Sendable (Data) -> Bool
    }

    /// The device-lookup cache folders under a data folder (and, before 2.10, the workspace's
    /// fixed `jamf-cli-data`): computers, then mobile devices.
    static let deviceCacheFolders = ["devices", "mobile-devices"]

    /// Nil for a kind the pass does not reduce.
    static func accountNameReducer(forKind kind: String) -> AccountNameReducer? {
        switch kind {
        case "computers":
            return AccountNameReducer(
                reduce: { reducingComputers($0, sortedKeys: true) },
                prefilter: containsAny(keyNames(computerAccountNameKeys) + ["purchasing"]))
        case MobileFleetService.deviceKind, MobileFleetService.legacyInventoryKind:
            return AccountNameReducer(
                reduce: { droppingLostModeText($0, sortedKeys: true, removingAccountNames: true) },
                prefilter: containsAny(
                    keyNames(mobileAccountNameKeys) + lostModeTextKeys + ["purchasing"]))
        case _ where statusReportKinds.contains(kind):
            return AccountNameReducer(
                reduce: { droppingAccountNames(
                    $0, table: statusReportAccountNameKeys, sortedKeys: true) },
                prefilter: containsAny(keyNames(statusReportAccountNameKeys)))
        case enrollmentInstancesKind:
            // An allow-list: what it removes is "everything else", so every file is read.
            return AccountNameReducer(
                reduce: { keepingEnrollmentIdentity($0, sortedKeys: true) },
                prefilter: { _ in true })
        default:
            return nil
        }
    }

    /// The Device Lookup cache: rows matched by label, so every file is read.
    static func deviceCacheReducer(mobile: Bool) -> AccountNameReducer {
        AccountNameReducer(
            reduce: { reducingDeviceDetail(
                $0, mobile: mobile, keepAccountNames: false, sortedKeys: true) },
            prefilter: { _ in true })
    }

    /// Every key a removal table names, under any parent (`*` included), never the `**`
    /// sentinel that stands for every key of an object.
    private static func keyNames(_ table: [String: Set<String>]) -> [String] {
        table.values.flatMap { $0 }.filter { $0 != "**" }
    }

    /// True when `data` holds one of `keys` as JSON writes a key, quoted.
    private static func containsAny<S: Sequence>(
        _ keys: S
    ) -> @Sendable (Data) -> Bool where S.Element == String {
        let needles = Set(keys).map { Data("\"\($0)\"".utf8) }
        return { data in needles.contains { data.range(of: $0) != nil } }
    }
}
