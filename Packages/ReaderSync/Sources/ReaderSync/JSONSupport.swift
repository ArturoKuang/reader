import Foundation
import ReaderCore

enum JSONSupport {
    private static let maxExactDoubleInt: Double = 9_007_199_254_740_992 // 2^53

    static func data(_ object: JSONObject) -> Data {
        object.canonicalJSONData()
    }

    static func jsonObject(from data: Data) throws -> JSONObject {
        guard let object = JSONValue.parseObject(data: data) else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "expected a JSON object")
        }
        return object
    }

    static func extras(from object: JSONObject) -> JSONObject {
        object.object("extras") ?? [:]
    }

    // Legacy Foundation bridge helpers retained for compatibility with untyped Foundation interop.
    static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: sanitize(object), options: [.sortedKeys])
    }

    static func object(from data: Data) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: data)
        guard let object = value as? [String: Any] else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "expected a JSON object")
        }
        return object
    }

    static func int(_ object: [String: Any], _ key: String) -> Int? {
        guard let raw = object[key], !(raw is NSNull) else { return nil }
        if isCFBoolean(raw) { return nil }
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    static func double(_ object: [String: Any], _ key: String) -> Double? {
        guard let raw = object[key], !(raw is NSNull) else { return nil }
        if isCFBoolean(raw) { return nil }
        if let value = raw as? Double { return value.isFinite ? value : nil }
        if let value = raw as? Int { return Double(value) }
        if let value = raw as? NSNumber {
            let d = value.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }

    static func bool(_ object: [String: Any], _ key: String) -> Bool? {
        guard let raw = object[key], !(raw is NSNull) else { return nil }
        if let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
            return value.boolValue
        }
        if let value = raw as? Bool { return value }
        return nil
    }

    private static func isCFBoolean(_ value: Any) -> Bool {
        if value is Bool { return true }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        return false
    }

    private static func sanitize(_ value: Any) -> Any {
        if isCFBoolean(value) {
            return (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
        }
        switch value {
        case let object as [String: Any]:
            return object.mapValues(sanitize)
        case let items as [Any]:
            return items.map(sanitize)
        case let number as Double:
            guard number.isFinite else { return NSNull() }
            if number.rounded() == number && number >= -maxExactDoubleInt && number <= maxExactDoubleInt {
                return Int(number)
            }
            return number
        case let number as Float:
            guard number.isFinite else { return NSNull() }
            return Double(number)
        default:
            return value
        }
    }
}
