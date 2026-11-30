// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Any JSON value. Integers and doubles stay apart so u64 fields survive exactly.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { object[key] } else { nil }
    }

    public var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var array: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }
}

public typealias JSONObject = [String: JSONValue]

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode(JSONObject.self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// Converts a Foundation `JSONSerialization` value into `JSONValue` without throwing per-type `DecodingError`s.
    static func fromFoundation(_ raw: Any) -> JSONValue {
        switch raw {
        case is NSNull:
            return .null
        case let string as String:
            return .string(string)
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return .bool(num.boolValue) }
            if CFNumberIsFloatType(num as CFNumber) { return .double(num.doubleValue) }
            return .int(num.int64Value)
        case let array as [Any]:
            return .array(array.map(fromFoundation))
        case let dict as [String: Any]:
            return .object(dict.mapValues(fromFoundation))
        default:
            return .null
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// `value` as a JSON object, via the same encoder the app would use.
func jsonObject(_ value: some Encodable) throws -> JSONObject {
    let data = try JSONEncoder().encode(value)
    let raw = try JSONSerialization.jsonObject(with: data, options: [])
    guard case .object(let obj) = JSONValue.fromFoundation(raw) else {
        return try JSONDecoder().decode(JSONObject.self, from: data)
    }
    return obj
}
