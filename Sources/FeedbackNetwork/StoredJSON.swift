import CoreFoundation
import Foundation

/// Reads the JSON objects the SDK keeps on disk, field by field, as strictly as `JSONDecoder` read
/// them when they were `Codable`: a required field must be there and of its type, an optional one
/// may be missing or `null` but is never of another type, a `Bool` is never a number and an `Int`
/// is never a `Bool` or a fraction. Any miss sets `failed`, and the caller drops the whole object.
package struct StoredJSONReader {
    private let object: [String: Any]
    package private(set) var failed = false

    /// Nil when `data` isn't a JSON object.
    package init?(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        self.object = object
    }

    package init(object: [String: Any]) {
        self.object = object
    }

    /// The value at `key`, nil when it is missing or `null`.
    private func value(_ key: String) -> Any? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        return value
    }

    private mutating func fail() {
        failed = true
    }

    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func int(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return value as? Int
    }

    private static func double(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return number.doubleValue
    }

    @inline(never)
    package mutating func string(_ key: String) -> String {
        guard let string = optionalString(key) else { fail(); return "" }
        return string
    }

    @inline(never)
    package mutating func optionalString(_ key: String) -> String? {
        guard let value = value(key) else { return nil }
        guard let string = value as? String else { fail(); return nil }
        return string
    }

    @inline(never)
    package mutating func int(_ key: String) -> Int {
        guard let int = optionalInt(key) else { fail(); return 0 }
        return int
    }

    @inline(never)
    package mutating func optionalInt(_ key: String) -> Int? {
        guard let value = value(key) else { return nil }
        guard let int = StoredJSONReader.int(value) else { fail(); return nil }
        return int
    }

    @inline(never)
    package mutating func optionalIntArray(_ key: String) -> [Int]? {
        guard let value = value(key) else { return nil }
        guard let array = value as? [Any] else { fail(); return nil }
        var ints: [Int] = []
        ints.reserveCapacity(array.count)
        for element in array {
            guard let int = StoredJSONReader.int(element) else { fail(); return nil }
            ints.append(int)
        }
        return ints
    }

    @inline(never)
    package mutating func optionalDouble(_ key: String) -> Double? {
        guard let value = value(key) else { return nil }
        guard let double = StoredJSONReader.double(value) else { fail(); return nil }
        return double
    }

    @inline(never)
    package mutating func double(_ key: String) -> Double {
        guard let double = optionalDouble(key) else { fail(); return 0 }
        return double
    }

    @inline(never)
    package mutating func optionalBool(_ key: String) -> Bool? {
        guard let value = value(key) else { return nil }
        guard let number = value as? NSNumber, StoredJSONReader.isBool(number) else { fail(); return nil }
        return number.boolValue
    }

    /// `Data` as `JSONEncoder` writes it by default: a Base64 string.
    @inline(never)
    package mutating func data(_ key: String) -> Data {
        guard let string = optionalString(key), let data = Data(base64Encoded: string) else { fail(); return Data() }
        return data
    }

    /// A nested object, read by `read` with the same strictness.
    package mutating func object<Value>(_ key: String, _ read: (inout StoredJSONReader) -> Value) -> Value? {
        guard let nested = value(key) as? [String: Any] else { fail(); return nil }
        var reader = StoredJSONReader(object: nested)
        let value = read(&reader)
        if reader.failed { fail() }
        return value
    }

    /// A `Date` as `JSONEncoder`'s default writes it: seconds since the reference date (2001-01-01).
    @inline(never)
    package mutating func referenceDate(_ key: String) -> Date {
        Date(timeIntervalSinceReferenceDate: double(key))
    }

    /// A `Date` as `JSONEncoder` writes it with `.millisecondsSince1970`.
    @inline(never)
    package mutating func millisecondsDate(_ key: String) -> Date {
        StoredJSONReader.millisecondsDate(double(key))
    }

    @inline(never)
    package mutating func optionalMillisecondsDate(_ key: String) -> Date? {
        optionalDouble(key).map(StoredJSONReader.millisecondsDate)
    }

    private static func millisecondsDate(_ milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1000.0)
    }
}

/// Writes the objects `StoredJSONReader` reads, in the format `JSONEncoder` wrote them in: nil
/// fields left out, `Data` as Base64, dates as numbers. Throws (never traps) on a number JSON
/// can't hold.
package enum StoredJSONWriter {
    package struct Unwritable: Error {}

    package static func data(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else { throw Unwritable() }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// A date as `JSONEncoder`'s default writes it: seconds since the reference date.
    package static func referenceDate(_ date: Date) throws -> Double {
        try finite(date.timeIntervalSinceReferenceDate)
    }

    /// A date as `JSONEncoder` writes it with `.millisecondsSince1970`.
    package static func millisecondsDate(_ date: Date) throws -> Double {
        try finite(1000.0 * date.timeIntervalSince1970)
    }

    private static func finite(_ value: Double) throws -> Double {
        guard value.isFinite else { throw Unwritable() }
        return value
    }
}
