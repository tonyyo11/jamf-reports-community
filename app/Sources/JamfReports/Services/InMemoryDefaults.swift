import Foundation

/// The preferences of a test process, held in memory. A suite backed by a file is read and
/// written through the preferences daemon, and on CI a value a test had just removed or set
/// came back stale (`ApplyAutomationPolicyImportTests`, `WorkspaceFreshnessEvaluationTests`).
/// Nothing here is stored anywhere else, so a read returns the last write.
///
/// Every typed form the app and its tests use is overridden, so none depends on how Foundation
/// routes it. `super` is bound to a suite named by a temporary path, so a method this class does
/// not override reads that, never the test tool's shared domain. `register(defaults:)` and the
/// persistent-domain calls are not used on `AppSupport.defaults`; each stops the test, so none
/// passes as a silent no-op. A value is kept as given: the real store rejects one that is not a
/// property list and keeps a URL as archived bytes, so a test cannot show that a write would be
/// refused here.
class InMemoryDefaults: UserDefaults, @unchecked Sendable {  // not final: a test forces keys
    private let lock = NSLock()
    private var values: [String: Any] = [:]  // guarded by `lock`

    override init?(suiteName suitename: String?) { super.init(suiteName: suitename) }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    override func object(forKey key: String) -> Any? { locked { values[key] } }
    override func set(_ value: Any?, forKey key: String) { locked { values[key] = value } }
    override func removeObject(forKey key: String) { locked { values[key] = nil } }
    override func dictionaryRepresentation() -> [String: Any] { locked { values } }

    override func register(defaults registrationDictionary: [String: Any]) {
        preconditionFailure("InMemoryDefaults does not support register(defaults:)")
    }

    override func persistentDomain(forName domainName: String) -> [String: Any]? {
        preconditionFailure("InMemoryDefaults does not support persistentDomain(forName:)")
    }

    override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        preconditionFailure("InMemoryDefaults does not support setPersistentDomain(_:forName:)")
    }

    override func removePersistentDomain(forName domainName: String) {
        preconditionFailure("InMemoryDefaults does not support removePersistentDomain(forName:)")
    }

    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Float, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Double, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ url: URL?, forKey key: String) { set(url as Any?, forKey: key) }

    // A string is not coerced to a number or a Bool, as a stored one is: no key is kept as one
    // type and read as another. An absent key reads false or 0, as `UserDefaults` answers; code
    // that must tell absent from false asks `object(forKey:)`.
    override func bool(forKey key: String) -> Bool { number(key)?.boolValue ?? false }
    override func integer(forKey key: String) -> Int { number(key)?.intValue ?? 0 }
    override func float(forKey key: String) -> Float { number(key)?.floatValue ?? 0 }
    override func double(forKey key: String) -> Double { number(key)?.doubleValue ?? 0 }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func url(forKey key: String) -> URL? { object(forKey: key) as? URL }
    override func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    override func stringArray(forKey key: String) -> [String]? {
        object(forKey: key) as? [String]
    }
    override func dictionary(forKey key: String) -> [String: Any]? {
        object(forKey: key) as? [String: Any]
    }

    private func number(_ key: String) -> NSNumber? { object(forKey: key) as? NSNumber }
}
