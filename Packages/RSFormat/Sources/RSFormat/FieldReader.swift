import Foundation

/// 読めなかった理由。どのフィールドが、どう違うか。
public struct FieldError: Error, Equatable, Sendable, CustomStringConvertible {
    public var path: String
    public var message: String
    public init(path: String, message: String) { self.path = path; self.message = message }
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

/// JSON オブジェクトから決まったフィールドを順に取り出す。取り出さなかったものは `rest` に残り、
/// 「未知のフィールド」として書き戻される（§4.18）。
public struct FieldReader: Sendable {
    public private(set) var rest: JSONObject
    private let base: String

    public init(_ object: JSONObject, at base: String = "") {
        rest = object
        self.base = base
    }

    public init(_ value: JSONValue, at base: String = "") throws(FieldError) {
        guard let object = value.objectValue else {
            throw FieldError(path: base, message: "オブジェクトでなければならない（\(value.typeName)）")
        }
        self.init(object, at: base)
    }

    public func path(_ key: String) -> String { base.isEmpty ? key : base + "." + key }

    /// 無いか null なら nil。
    public mutating func optional(_ key: String) -> JSONValue? {
        guard let value = rest.take(key), !value.isNull else { return nil }
        return value
    }

    public mutating func required(_ key: String) throws(FieldError) -> JSONValue {
        guard let value = rest.take(key) else { throw FieldError(path: path(key), message: "必須の項目が無い") }
        return value
    }

    /// 残りをすべて取り出す（中身の解釈をほかのモジュールに任せる op 用）。
    public mutating func takeRest() -> JSONObject {
        defer { rest = JSONObject() }
        return rest
    }

    private func mismatch(_ key: String, _ expected: String, _ value: JSONValue) -> FieldError {
        FieldError(path: path(key), message: "\(expected)でなければならない（\(value.typeName)）")
    }

    // 文字列
    public mutating func string(_ key: String) throws(FieldError) -> String {
        let value = try required(key)
        guard let s = value.stringValue, !s.isEmpty else { throw mismatch(key, "空でない文字列", value) }
        return s
    }
    public mutating func optionalString(_ key: String) throws(FieldError) -> String? {
        guard let value = optional(key) else { return nil }
        guard let s = value.stringValue else { throw mismatch(key, "文字列", value) }
        return s
    }
    public mutating func strings(_ key: String) throws(FieldError) -> [String] {
        guard let value = optional(key) else { return [] }
        guard let items = value.arrayValue else { throw mismatch(key, "文字列の配列", value) }
        var out: [String] = []
        for item in items {
            guard let s = item.stringValue else { throw mismatch(key, "文字列の配列", value) }
            out.append(s)
        }
        return out
    }

    // 数と真偽
    public mutating func double(_ key: String) throws(FieldError) -> Double {
        let value = try required(key)
        guard let d = value.doubleValue else { throw mismatch(key, "数", value) }
        return d
    }
    public mutating func optionalDouble(_ key: String) throws(FieldError) -> Double? {
        guard let value = optional(key) else { return nil }
        guard let d = value.doubleValue else { throw mismatch(key, "数", value) }
        return d
    }
    public mutating func int(_ key: String) throws(FieldError) -> Int {
        let value = try required(key)
        guard let i = value.intValue else { throw mismatch(key, "整数", value) }
        return i
    }
    public mutating func optionalInt(_ key: String) throws(FieldError) -> Int? {
        guard let value = optional(key) else { return nil }
        guard let i = value.intValue else { throw mismatch(key, "整数", value) }
        return i
    }
    public mutating func optionalBool(_ key: String) throws(FieldError) -> Bool? {
        guard let value = optional(key) else { return nil }
        guard let b = value.boolValue else { throw mismatch(key, "真偽", value) }
        return b
    }
    public mutating func doubles(_ key: String, count: Int) throws(FieldError) -> [Double] {
        let value = try required(key)
        guard let out = Self.doubles(value, count: count) else { throw mismatch(key, "\(count) 個の数の配列", value) }
        return out
    }
    public mutating func optionalDoubles(_ key: String, count: Int) throws(FieldError) -> [Double]? {
        guard let value = optional(key) else { return nil }
        guard let out = Self.doubles(value, count: count) else { throw mismatch(key, "\(count) 個の数の配列", value) }
        return out
    }
    private static func doubles(_ value: JSONValue, count: Int) -> [Double]? {
        guard let items = value.arrayValue, items.count == count else { return nil }
        let out = items.compactMap(\.doubleValue)
        return out.count == count ? out : nil
    }

    // UUID
    public mutating func uuid(_ key: String) throws(FieldError) -> UUID {
        let value = try required(key)
        guard let id = value.stringValue.flatMap(UUID.init(rsString:)) else { throw mismatch(key, "UUID", value) }
        return id
    }
    public mutating func optionalUUID(_ key: String) throws(FieldError) -> UUID? {
        guard let value = optional(key) else { return nil }
        guard let id = value.stringValue.flatMap(UUID.init(rsString:)) else { throw mismatch(key, "UUID", value) }
        return id
    }
    public mutating func uuids(_ key: String) throws(FieldError) -> [UUID] {
        var out: [UUID] = []
        for s in try strings(key) {
            guard let id = UUID(rsString: s) else { throw FieldError(path: path(key), message: "UUID ではない: \(s)") }
            out.append(id)
        }
        return out
    }

    // 入れ子
    public mutating func object(_ key: String) throws(FieldError) -> JSONObject {
        let value = try required(key)
        guard let o = value.objectValue else { throw mismatch(key, "オブジェクト", value) }
        return o
    }
    public mutating func optionalObject(_ key: String) throws(FieldError) -> JSONObject? {
        guard let value = optional(key) else { return nil }
        guard let o = value.objectValue else { throw mismatch(key, "オブジェクト", value) }
        return o
    }
    public mutating func array(_ key: String) throws(FieldError) -> [JSONValue] {
        let value = try required(key)
        guard let a = value.arrayValue else { throw mismatch(key, "配列", value) }
        return a
    }
}
