import Foundation

/// Shared thread-safe ISO-8601 timestamp helper avoiding repeated formatter allocations.
public enum ISO8601Clock {
    private static let lock = NSLock()
    private static let formatter = ISO8601DateFormatter()

    public static func string(from date: Date = Date()) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}

/// A JSON object map whose values are strictly typed, `Equatable`, and `Sendable` JSON values.
public typealias JSONObject = [String: JSONValue]

public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    /// Exact upper bound for Double -> Int conversion on 64-bit platforms (`2^63` cannot convert to `Int`).
    private static let intUpperBoundExclusive: Double = 9_223_372_036_854_775_808.0
    /// Largest integer magnitude represented exactly in IEEE-754 binary64 (`2^53`).
    private static let maxExactDoubleInt: Double = 9_007_199_254_740_992.0

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var int: Int? {
        if case .number(let value) = self,
           value.isFinite,
           value.rounded() == value,
           value >= Double(Int.min),
           value < Self.intUpperBoundExclusive {
            return Int(value)
        }
        return nil
    }

    public var double: Double? {
        if case .number(let value) = self, value.isFinite { return value }
        return nil
    }

    public var object: JSONObject? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public subscript(_ key: String) -> JSONValue? {
        object?[key]
    }

    public static func parse(_ text: String) -> JSONValue? {
        var parser = JSONParser(text)
        guard let value = parser.parseValue(depth: 0) else { return nil }
        parser.skipWhitespace()
        return parser.finished ? value : nil
    }

    public static func parse(data: Data) -> JSONValue? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text)
    }

    public static func parseObject(data: Data) -> JSONObject? {
        parse(data: data)?.object
    }

    /// Compact sorted-key JSON with `--` escaped for safe embedding inside HTML/Markdown comments.
    public func compactJSON() -> String {
        Self.encode(self, escapeCommentDashes: true, nonFiniteAsNull: false)
    }

    /// Canonical sorted-key RFC 8259 JSON string suitable for HTTP wire payloads and SQLite storage.
    public func canonicalJSON() -> String {
        Self.encode(self, escapeCommentDashes: false, nonFiniteAsNull: true)
    }

    /// Canonical sorted-key UTF-8 JSON bytes.
    public func canonicalJSONData() -> Data {
        Data(canonicalJSON().utf8)
    }

    private static func encode(_ value: JSONValue, escapeCommentDashes: Bool, nonFiniteAsNull: Bool) -> String {
        switch value {
        case .null:
            return "null"
        case .bool(let flag):
            return flag ? "true" : "false"
        case .number(let number):
            return encodeNumber(number, nonFiniteAsNull: nonFiniteAsNull)
        case .string(let string):
            return "\"" + escape(string, escapeCommentDashes: escapeCommentDashes) + "\""
        case .array(let array):
            return "[" + array.map { encode($0, escapeCommentDashes: escapeCommentDashes, nonFiniteAsNull: nonFiniteAsNull) }.joined(separator: ",") + "]"
        case .object(let object):
            let pairs = object.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }.map { key in
                "\"" + escape(key, escapeCommentDashes: escapeCommentDashes) + "\":" + encode(object[key] ?? .null, escapeCommentDashes: escapeCommentDashes, nonFiniteAsNull: nonFiniteAsNull)
            }
            return "{" + pairs.joined(separator: ",") + "}"
        }
    }

    private static func encodeNumber(_ number: Double, nonFiniteAsNull: Bool) -> String {
        guard number.isFinite else { return nonFiniteAsNull ? "null" : "0" }
        if number.rounded() == number, abs(number) <= maxExactDoubleInt {
            return String(Int(number))
        }
        var text = String(format: "%.12g", locale: posixLocale, number).lowercased()
        if text.contains(",") { text = text.replacingOccurrences(of: ",", with: ".") }
        return text
    }

    /// Escapes JSON control characters, and optionally `--` so a value cannot close an HTML comment early.
    private static func escape(_ string: String, escapeCommentDashes: Bool) -> String {
        var out = ""
        out.reserveCapacity(string.utf8.count)
        var previousDash = false
        for scalar in string.unicodeScalars {
            if escapeCommentDashes && previousDash && scalar == "-" {
                out.removeLast()
                out += "\\u002d\\u002d"
                previousDash = false
                continue
            }
            previousDash = scalar == "-"
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{c}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, latest in latest }))
    }
}

public extension Dictionary where Key == String, Value == JSONValue {
    func string(_ key: String) -> String? {
        self[key]?.string
    }

    func int(_ key: String) -> Int? {
        if let number = self[key]?.int { return number }
        if let raw = self[key]?.string { return Int(raw) }
        return nil
    }

    func double(_ key: String) -> Double? {
        self[key]?.double
    }

    func bool(_ key: String) -> Bool? {
        self[key]?.bool
    }

    func object(_ key: String) -> JSONObject? {
        self[key]?.object
    }

    func array(_ key: String) -> [JSONValue]? {
        self[key]?.array
    }

    func canonicalJSONData() -> Data {
        JSONValue.object(self).canonicalJSONData()
    }
}

/// Locale-independent JSON parser. Foundation's JSONSerialization turns numbers
/// and booleans into NSNumber, and on Linux those are easy to mix up.
private struct JSONParser {
    private static let maxDepth = 128

    private let text: String
    private var index: String.Index

    init(_ text: String) {
        self.text = text
        self.index = text.startIndex
    }

    var finished: Bool { index == text.endIndex }

    mutating func parseValue(depth: Int) -> JSONValue? {
        guard depth <= Self.maxDepth else { return nil }
        skipWhitespace()
        guard index < text.endIndex else { return nil }
        switch text[index] {
        case "{": return parseObject(depth: depth + 1)
        case "[": return parseArray(depth: depth + 1)
        case "\"": return parseString().map(JSONValue.string)
        case "t": return consume("true") ? .bool(true) : nil
        case "f": return consume("false") ? .bool(false) : nil
        case "n": return consume("null") ? .null : nil
        default: return parseNumber()
        }
    }

    mutating func skipWhitespace() {
        while index < text.endIndex, text[index].isWhitespace { index = text.index(after: index) }
    }

    private mutating func parseObject(depth: Int) -> JSONValue? {
        guard consume("{") else { return nil }
        var object: [String: JSONValue] = [:]
        skipWhitespace()
        if consume("}") { return .object(object) }
        while index < text.endIndex {
            skipWhitespace()
            guard let key = parseString() else { return nil }
            skipWhitespace()
            guard consume(":") else { return nil }
            guard let value = parseValue(depth: depth) else { return nil }
            object[key] = value
            skipWhitespace()
            if consume("}") { return .object(object) }
            guard consume(",") else { return nil }
        }
        return nil
    }

    private mutating func parseArray(depth: Int) -> JSONValue? {
        guard consume("[") else { return nil }
        var array: [JSONValue] = []
        skipWhitespace()
        if consume("]") { return .array(array) }
        while index < text.endIndex {
            guard let value = parseValue(depth: depth) else { return nil }
            array.append(value)
            skipWhitespace()
            if consume("]") { return .array(array) }
            guard consume(",") else { return nil }
        }
        return nil
    }

    private mutating func parseString() -> String? {
        guard consume("\"") else { return nil }
        var output = ""
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if character == "\"" { return output }
            if character == "\\" {
                guard index < text.endIndex else { return nil }
                let escaped = text[index]
                index = text.index(after: index)
                switch escaped {
                case "\"": output.append("\"")
                case "\\": output.append("\\")
                case "/": output.append("/")
                case "b": output.append("\u{8}")
                case "f": output.append("\u{c}")
                case "n": output.append("\n")
                case "r": output.append("\r")
                case "t": output.append("\t")
                case "u":
                    guard let scalar = parseUnicodeEscape() else { return nil }
                    output.unicodeScalars.append(scalar)
                default: return nil
                }
            } else {
                output.append(character)
            }
        }
        return nil
    }

    private mutating func parseHexUnit() -> UInt32? {
        guard let end = text.index(index, offsetBy: 4, limitedBy: text.endIndex) else { return nil }
        let hex = text[index..<end]
        index = end
        return UInt32(hex, radix: 16)
    }

    /// Decodes `\uXXXX` and UTF-16 surrogate pairs (`\uD800..\uDBFF` + `\uDC00..\uDFFF`).
    private mutating func parseUnicodeEscape() -> Unicode.Scalar? {
        guard let unit = parseHexUnit() else { return nil }
        if (0xD800...0xDBFF).contains(unit) {
            guard consume("\\u"), let low = parseHexUnit(), (0xDC00...0xDFFF).contains(low) else {
                return nil
            }
            let combined = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
            return Unicode.Scalar(combined)
        }
        if (0xDC00...0xDFFF).contains(unit) { return nil }
        return Unicode.Scalar(unit)
    }

    private mutating func parseNumber() -> JSONValue? {
        let begin = index
        if consume("-"), index == text.endIndex { return nil }
        while index < text.endIndex, text[index].isNumber { index = text.index(after: index) }
        if index < text.endIndex, text[index] == "." {
            index = text.index(after: index)
            while index < text.endIndex, text[index].isNumber { index = text.index(after: index) }
        }
        if index < text.endIndex, text[index] == "e" || text[index] == "E" {
            index = text.index(after: index)
            if index < text.endIndex, text[index] == "+" || text[index] == "-" { index = text.index(after: index) }
            while index < text.endIndex, text[index].isNumber { index = text.index(after: index) }
        }
        guard begin < index, let number = Double(String(text[begin..<index])) else { return nil }
        return .number(number)
    }

    private mutating func consume(_ token: String) -> Bool {
        guard text[index...].hasPrefix(token) else { return false }
        index = text.index(index, offsetBy: token.count)
        return true
    }
}

public enum ReaderComment {
    public static func parse(line: String) -> JSONValue? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->") else { return nil }
        var inner = trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
        guard inner.hasPrefix("reader") else { return nil }
        inner = inner.dropFirst("reader".count).trimmingCharacters(in: .whitespaces)
        return JSONValue.parse(String(inner))
    }

    public static func render(_ value: JSONValue) -> String {
        "<!-- reader \(value.compactJSON()) -->"
    }
}
