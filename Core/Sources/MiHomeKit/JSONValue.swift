import Foundation

/// 任意 JSON 值。设备属性的类型由设备决定，因此需要保留 bool / 整数 / 小数的区别。
public enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), int(Int64), double(Double), string(String)
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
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

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { o[key] } else { nil }
    }
    public var boolValue: Bool? {
        switch self {
        case .bool(let v): v
        case .int(let v) where v == 0 || v == 1: v == 1
        default: nil
        }
    }
    public var intValue: Int64? {
        switch self {
        case .int(let v): v
        case .string(let v): Int64(v)
        default: nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .int(let v): Double(v)
        case .double(let v): v
        case .string(let v): Double(v)
        default: nil
        }
    }
    /// 布尔按 0/1 处理，供规则与历史记录使用。
    public var numericValue: Double? {
        if case .bool(let b) = self { return b ? 1 : 0 }
        return doubleValue
    }
    /// 数值按大小比较，忽略整数与小数的表示差异。
    public func matches(_ other: JSONValue) -> Bool {
        if self == other { return true }
        if let a = boolValue, let b = other.boolValue { return a == b }
        if let a = doubleValue, let b = other.doubleValue { return abs(a - b) < 0.001 }
        return false
    }
    /// 接口里的 ID 有时是数字、有时是字符串，统一成字符串。
    public var stringValue: String? {
        switch self {
        case .string(let v): v
        case .int(let v): String(v)
        default: nil
        }
    }
    public var arrayValue: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    public var objectValue: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
}

extension JSONValue: CustomStringConvertible {
    public var description: String {
        switch self {
        case .null: "null"
        case .bool(let v): String(v)
        case .int(let v): String(v)
        case .double(let v): String(v)
        case .string(let v): v
        case .array, .object:
            (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int64) { self = .int(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral e: JSONValue...) { self = .array(e) }
    public init(dictionaryLiteral e: (String, JSONValue)...) { self = .object(Dictionary(e) { $1 }) }
}

extension JSONValue {
    /// 内容相同即视为相等：数值只比较大小，整数 2 与小数 2.0 相等。用于核对写入云端后读回的数据。
    public func isEquivalent(to other: JSONValue) -> Bool {
        switch (self, other) {
        case (.int, .int), (.int, .double), (.double, .int), (.double, .double):
            return doubleValue == other.doubleValue
        case (.array(let a), .array(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.isEquivalent(to: $1) }
        case (.object(let a), .object(let b)):
            return a.count == b.count && a.allSatisfy { k, v in b[k].map(v.isEquivalent) ?? false }
        default:
            return self == other
        }
    }
}
