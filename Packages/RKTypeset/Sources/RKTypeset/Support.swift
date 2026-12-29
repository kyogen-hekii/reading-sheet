import Foundation

/// 検証で見つかった問題。`error` が 1 つでもあれば採用しない（§6.8）。
/// メッセージは再試行の user ターンにそのまま載せるので日本語で書く。
public struct Issue: Codable, Equatable, Sendable, Error {
    public enum Severity: String, Codable, Sendable { case error, warning }
    public var severity: Severity
    public var code: String
    public var bid: String?
    public var message: String
    public init(_ severity: Severity, _ code: String, bid: String? = nil, _ message: String) {
        self.severity = severity; self.code = code; self.bid = bid; self.message = message
    }
    public init(_ code: String, bid: String? = nil, _ message: String) { self.init(.error, code, bid: bid, message) }
}

public extension Array where Element == Issue {
    var hasErrors: Bool { contains { $0.severity == .error } }
}

/// 読み書きする JSON の決まり。キーは辞書順なので、同じ値からはいつも同じバイト列になる。
public enum RSJSON {
    public static func encode<T: Encodable>(_ v: T, pretty: Bool = false) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(v)
    }
    public static func decode<T: Decodable>(_ t: T.Type, _ d: Data) throws -> T { try JSONDecoder().decode(t, from: d) }
}

/// 形を決めずに扱う JSON（スタイルの重ね合わせに使う）。
public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

// MARK: - Codable の下回り（省略時の既定値を持つキーが多いので、手書きの読み書きを短くする）

struct Key: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringLiteral v: String) { stringValue = v }
    init?(stringValue v: String) { stringValue = v }
    init?(intValue: Int) { nil }
}

struct Reader {
    let c: KeyedDecodingContainer<Key>
    init(_ d: Decoder) throws { c = try d.container(keyedBy: Key.self) }
    func str(_ k: Key) throws -> String { try c.decode(String.self, forKey: k) }
    func strOrEmpty(_ k: Key) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? "" }
    func opt<T: Decodable>(_ k: Key, _ t: T.Type = T.self) throws -> T? { try c.decodeIfPresent(t, forKey: k) }
    func req<T: Decodable>(_ k: Key, _ t: T.Type = T.self) throws -> T { try c.decode(t, forKey: k) }
    func flag(_ k: Key) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? false }
    func list<T: Decodable>(_ k: Key) throws -> [T] { try c.decodeIfPresent([T].self, forKey: k) ?? [] }
}

/// 既定値と同じ項目は書かない（`req` 以外）。
struct Writer {
    var c: KeyedEncodingContainer<Key>
    init(_ e: Encoder) { c = e.container(keyedBy: Key.self) }
    mutating func req<T: Encodable>(_ k: Key, _ v: T) throws { try c.encode(v, forKey: k) }
    mutating func text(_ k: Key, _ v: String) throws { if !v.isEmpty { try c.encode(v, forKey: k) } }
    mutating func opt<T: Encodable>(_ k: Key, _ v: T?) throws { try c.encodeIfPresent(v, forKey: k) }
    mutating func flag(_ k: Key, _ v: Bool) throws { if v { try c.encode(v, forKey: k) } }
    mutating func list<T: Encodable>(_ k: Key, _ v: [T]) throws { if !v.isEmpty { try c.encode(v, forKey: k) } }
}
