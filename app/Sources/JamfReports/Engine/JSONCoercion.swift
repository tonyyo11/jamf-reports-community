import Foundation

extension JSONSerialization {
    /// `data(withJSONObject:)`, which ends the process on a number JSON cannot hold: it raises an
    /// Objective-C exception that `try` does not catch, and a file read with `jsonObject(with:)`
    /// can bring one in. Here such a number is written as `null`, not reported, and what is no
    /// JSON at all throws. The only way the app writes JSON from a dictionary
    /// (`JSONWriteScanTests`).
    static func checkedData(
        withJSONObject object: Any, options: WritingOptions = []
    ) throws -> Data {
        guard !isValidJSONObject(object) else {
            return try data(withJSONObject: object, options: options)
        }
        let finite = nullingNumbersJSONCannotHold(object)
        guard isValidJSONObject(finite) else { throw CocoaError(.coderInvalidValue) }
        AppLogger.cli.warning("A number that JSON cannot hold was written as null")
        return try data(withJSONObject: finite, options: options)
    }

    private static func nullingNumbersJSONCannotHold(_ value: Any) -> Any {
        switch value {
        case let fields as [String: Any]: fields.mapValues(nullingNumbersJSONCannotHold)
        case let elements as [Any]: elements.map(nullingNumbersJSONCannotHold)
        case let number as NSNumber where !number.doubleValue.isFinite: NSNull()
        default: value
        }
    }
}

/// A finite number as a whole Int; nil for NaN, infinity and anything outside Int's range,
/// which a peer-written snapshot can carry and `Int(_:)` would trap on.
func wholeInt(_ value: Double) -> Int? {
    value.isFinite ? Int(exactly: value.rounded()) : nil
}

/// A JSON number or numeric string as an Int; nil for anything else. The one reader for the
/// report engine's `[String: Any]` snapshots.
func asInt(_ value: Any?) -> Int? {
    switch value {
    case let n as Int: return n
    case let d as Double: return Int(exactly: d.rounded())
    case let s as String: return Int(s)
    case let n as NSNumber: return n.intValue
    default: return nil
    }
}

/// `asInt` for a count the caller adds up: 0...`maxSummaryNumber`, else nil, not reported. A file
/// can hold two numbers whose sum does not fit, and Swift ends the process there.
func asCountToAdd(_ value: Any?) -> Int? {
    asInt(value).flatMap { (0...SummaryJSONParser.maxSummaryNumber).contains($0) ? $0 : nil }
}

/// A count from a snapshot: a JSON number (never a boolean) that is whole and not negative.
/// Anything else is nil, so a peer-written -3, 2.7 or 1e30 is unreadable, not a count.
func wholeCount(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
        return nil
    }
    let double = number.doubleValue
    guard double == double.rounded(), let whole = wholeInt(double), whole >= 0 else { return nil }
    return whole
}
