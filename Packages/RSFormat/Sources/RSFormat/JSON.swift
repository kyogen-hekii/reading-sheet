import Foundation

/// JSON の値。
///
/// JSONSerialization を使わない理由は 2 つある。整数と小数の区別・キーの順番・未知のフィールドを
/// 保ったまま書き戻すため（§4.18）と、10 万 op の再生（P31）で NSNumber などの箱詰めを避けるため。
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)
}

/// キーの順番を保つ JSON オブジェクト。比べるときは順番を問わない。
public struct JSONObject: Sendable {
    public struct Member: Sendable {
        public var key: String
        public var value: JSONValue
    }

    public private(set) var members: [Member]

    public init() { members = [] }

    public init(_ pairs: [(String, JSONValue)]) {
        members = []
        members.reserveCapacity(pairs.count)
        for (key, value) in pairs { self[key] = value }
    }

    /// 重複が無いと分かっている並びから作る（構文解析用）。
    init(uniqueMembers: [Member]) { members = uniqueMembers }

    public var isEmpty: Bool { members.isEmpty }
    public var count: Int { members.count }
    public var keys: [String] { members.map(\.key) }

    public subscript(key: String) -> JSONValue? {
        get { members.first { $0.key == key }?.value }
        set {
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let newValue { members[index].value = newValue } else { members.remove(at: index) }
            } else if let newValue {
                members.append(Member(key: key, value: newValue))
            }
        }
    }

    /// 取り出して、元からは消す。読み終わった後に残ったものが「未知のフィールド」になる。
    public mutating func take(_ key: String) -> JSONValue? {
        guard let index = members.firstIndex(where: { $0.key == key }) else { return nil }
        return members.remove(at: index).value
    }

    /// nil でないときだけ足す。
    public mutating func put(_ key: String, _ value: JSONValue?) {
        if let value { self[key] = value }
    }

    /// もう片方のフィールドを、無いものだけ後ろに足す（未知のフィールドの書き戻し用）。
    public mutating func appendMissing(from other: JSONObject) {
        for member in other.members where self[member.key] == nil {
            members.append(member)
        }
    }
}

extension JSONObject: Equatable {
    public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool {
        guard lhs.members.count == rhs.members.count else { return false }
        return lhs.members.allSatisfy { member in rhs[member.key].map { $0 == member.value } ?? false }
    }
}

extension JSONValue: Equatable {
    /// JSON としての等しさ。`1` と `1.0` は等しく、オブジェクトのキーの順番は問わない。
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.double(a), .double(b)): return a == b
        case let (.int(a), .double(b)), let (.double(b), .int(a)): return Double(a) == b
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)): return a == b
        default: return false
        }
    }
}

// MARK: - 取り出し

extension JSONValue {
    public var isNull: Bool { if case .null = self { return true } else { return false } }
    public var boolValue: Bool? { if case .bool(let v) = self { return v } else { return nil } }
    public var stringValue: String? { if case .string(let v) = self { return v } else { return nil } }
    public var arrayValue: [JSONValue]? { if case .array(let v) = self { return v } else { return nil } }
    public var objectValue: JSONObject? { if case .object(let v) = self { return v } else { return nil } }

    /// 整数。`3.0` のように小数で書かれた整数も受ける（ほかの書き手が数を小数で出すことがあるため）。
    public var intValue: Int? {
        switch self {
        case .int(let v): return Int(exactly: v)
        case .double(let v): return Int(exactly: v)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }

    public subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// 型の名前（検証の文言用）。
    public var typeName: String {
        switch self {
        case .null: return "null"
        case .bool: return "真偽"
        case .int, .double: return "数"
        case .string: return "文字列"
        case .array: return "配列"
        case .object: return "オブジェクト"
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
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(JSONObject(elements)) }
}

extension JSONObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self.init(elements) }
}

extension JSONValue {
    public init(_ value: Int) { self = .int(Int64(value)) }
    public init(strings: [String]) { self = .array(strings.map(JSONValue.string)) }
}

// MARK: - 構文解析

public enum JSONError: Error, Equatable, Sendable {
    case unexpectedEnd(offset: Int)
    case unexpected(offset: Int, String)
    case duplicateKey(offset: Int, String)
    case tooDeep(offset: Int)
    /// NaN や無限大は JSON で表せない。
    case notFinite
}

extension JSONValue {
    public init(parsing data: Data) throws(JSONError) {
        let result: Result<JSONValue, JSONError> = data.withUnsafeBytes { raw in
            JSONValue.parse(raw.bindMemory(to: UInt8.self))
        }
        self = try result.get()
    }

    public init(parsing text: String) throws(JSONError) {
        try self.init(parsing: Data(text.utf8))
    }

    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> Result<JSONValue, JSONError> {
        var parser = JSONParser(bytes: bytes)
        do throws(JSONError) {
            return .success(try parser.parseDocument())
        } catch {
            return .failure(error)
        }
    }
}

private struct JSONParser {
    let bytes: UnsafeBufferPointer<UInt8>
    var pos = 0
    static let maxDepth = 256

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    mutating func parseDocument() throws(JSONError) -> JSONValue {
        let value = try parseValue(depth: 0)
        skipSpace()
        guard pos == bytes.count else { throw .unexpected(offset: pos, "値の後に余分な文字がある") }
        return value
    }

    @inline(__always)
    private mutating func skipSpace() {
        while pos < bytes.count {
            switch bytes[pos] {
            case 0x20, 0x0A, 0x0D, 0x09: pos += 1
            default: return
            }
        }
    }

    private mutating func parseValue(depth: Int) throws(JSONError) -> JSONValue {
        guard depth < Self.maxDepth else { throw .tooDeep(offset: pos) }
        skipSpace()
        guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
        switch bytes[pos] {
        case UInt8(ascii: "{"): return try parseObject(depth: depth)
        case UInt8(ascii: "["): return try parseArray(depth: depth)
        case UInt8(ascii: "\""): return .string(try parseString())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try parseNumber()
        default: throw .unexpected(offset: pos, "値ではない文字")
        }
    }

    private mutating func expect(_ word: StaticString) throws(JSONError) {
        for i in 0..<word.utf8CodeUnitCount {
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            guard bytes[pos] == word.utf8Start[i] else { throw .unexpected(offset: pos, "値ではない文字") }
            pos += 1
        }
    }

    private mutating func parseObject(depth: Int) throws(JSONError) -> JSONValue {
        pos += 1
        var members: [JSONObject.Member] = []
        // キーが多いオブジェクトだけ、重複の検査に集合を使う。
        var seen: Set<String>? = nil
        skipSpace()
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "}") {
            pos += 1
            return .object(JSONObject())
        }
        members.reserveCapacity(8)
        while true {
            skipSpace()
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            guard bytes[pos] == UInt8(ascii: "\"") else { throw .unexpected(offset: pos, "キーは文字列でなければならない") }
            let keyOffset = pos
            let key = try parseString()
            let duplicated: Bool
            if seen != nil {
                duplicated = !seen!.insert(key).inserted
            } else {
                duplicated = members.contains { $0.key == key }
                if members.count == 32 { seen = Set(members.map(\.key)).union([key]) }
            }
            guard !duplicated else { throw .duplicateKey(offset: keyOffset, key) }
            skipSpace()
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            guard bytes[pos] == UInt8(ascii: ":") else { throw .unexpected(offset: pos, "「:」が無い") }
            pos += 1
            members.append(.init(key: key, value: try parseValue(depth: depth + 1)))
            skipSpace()
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            let c = bytes[pos]
            pos += 1
            if c == UInt8(ascii: ",") { continue }
            if c == UInt8(ascii: "}") { return .object(JSONObject(uniqueMembers: members)) }
            throw .unexpected(offset: pos - 1, "「,」か「}」が無い")
        }
    }

    private mutating func parseArray(depth: Int) throws(JSONError) -> JSONValue {
        pos += 1
        var items: [JSONValue] = []
        skipSpace()
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "]") {
            pos += 1
            return .array(items)
        }
        while true {
            items.append(try parseValue(depth: depth + 1))
            skipSpace()
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            let c = bytes[pos]
            pos += 1
            if c == UInt8(ascii: ",") { continue }
            if c == UInt8(ascii: "]") { return .array(items) }
            throw .unexpected(offset: pos - 1, "「,」か「]」が無い")
        }
    }

    private func text(from start: Int, to end: Int) throws(JSONError) -> String {
        guard let s = String(validating: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self) else {
            throw .unexpected(offset: start, "UTF-8 として正しくない")
        }
        return s
    }

    private mutating func parseString() throws(JSONError) -> String {
        pos += 1
        let start = pos
        while pos < bytes.count {
            let c = bytes[pos]
            if c == UInt8(ascii: "\"") {
                let s = try text(from: start, to: pos)
                pos += 1
                return s
            }
            if c == UInt8(ascii: "\\") { return try parseEscapedString(from: start) }
            guard c >= 0x20 else { throw .unexpected(offset: pos, "文字列に制御文字がある") }
            pos += 1
        }
        throw .unexpectedEnd(offset: pos)
    }

    /// エスケープが見つかった文字列の残りを読む。
    private mutating func parseEscapedString(from start: Int) throws(JSONError) -> String {
        var result = try text(from: start, to: pos)
        var chunk = pos
        while pos < bytes.count {
            let c = bytes[pos]
            if c == UInt8(ascii: "\"") {
                result += try text(from: chunk, to: pos)
                pos += 1
                return result
            }
            guard c == UInt8(ascii: "\\") else {
                guard c >= 0x20 else { throw .unexpected(offset: pos, "文字列に制御文字がある") }
                pos += 1
                continue
            }
            result += try text(from: chunk, to: pos)
            pos += 1
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            let e = bytes[pos]
            pos += 1
            switch e {
            case UInt8(ascii: "\""): result.append("\"")
            case UInt8(ascii: "\\"): result.append("\\")
            case UInt8(ascii: "/"): result.append("/")
            case UInt8(ascii: "b"): result.append("\u{08}")
            case UInt8(ascii: "f"): result.append("\u{0C}")
            case UInt8(ascii: "n"): result.append("\n")
            case UInt8(ascii: "r"): result.append("\r")
            case UInt8(ascii: "t"): result.append("\t")
            case UInt8(ascii: "u"): result.unicodeScalars.append(try parseUnicodeEscape())
            default: throw .unexpected(offset: pos - 1, "知らないエスケープ")
            }
            chunk = pos
        }
        throw .unexpectedEnd(offset: pos)
    }

    private mutating func parseHex4() throws(JSONError) -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
            guard let digit = hexDigit(bytes[pos]) else { throw .unexpected(offset: pos, "16 進の数字ではない") }
            value = value << 4 | UInt32(digit)
            pos += 1
        }
        return value
    }

    private mutating func parseUnicodeEscape() throws(JSONError) -> Unicode.Scalar {
        let start = pos
        let high = try parseHex4()
        if let scalar = Unicode.Scalar(high) { return scalar }
        // サロゲートの組
        guard (0xD800..<0xDC00).contains(high) else { throw .unexpected(offset: start, "対になっていないサロゲート") }
        guard pos + 1 < bytes.count else { throw .unexpectedEnd(offset: bytes.count) }
        guard bytes[pos] == UInt8(ascii: "\\"), bytes[pos + 1] == UInt8(ascii: "u") else {
            throw .unexpected(offset: start, "対になっていないサロゲート")
        }
        pos += 2
        let low = try parseHex4()
        guard (0xDC00..<0xE000).contains(low),
            let scalar = Unicode.Scalar(0x10000 + (high - 0xD800) << 10 + (low - 0xDC00))
        else { throw .unexpected(offset: start, "対になっていないサロゲート") }
        return scalar
    }

    private mutating func parseNumber() throws(JSONError) -> JSONValue {
        let start = pos
        var isInteger = true
        if bytes[pos] == UInt8(ascii: "-") { pos += 1 }
        guard pos < bytes.count else { throw .unexpectedEnd(offset: pos) }
        let firstDigit = pos
        try skipDigits()
        if bytes[firstDigit] == UInt8(ascii: "0"), pos - firstDigit > 1 {
            throw .unexpected(offset: firstDigit, "0 で始まる数")
        }
        if pos < bytes.count, bytes[pos] == UInt8(ascii: ".") {
            isInteger = false
            pos += 1
            try skipDigits()
        }
        if pos < bytes.count, bytes[pos] | 0x20 == UInt8(ascii: "e") {
            isInteger = false
            pos += 1
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "+") || bytes[pos] == UInt8(ascii: "-") { pos += 1 }
            try skipDigits()
        }
        if isInteger, pos - firstDigit <= 18 {
            var value: Int64 = 0
            for i in firstDigit..<pos { value = value &* 10 &+ Int64(bytes[i] &- 0x30) }
            return .int(firstDigit == start ? value : -value)
        }
        let literal = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<pos]), as: UTF8.self)
        if isInteger, let value = Int64(literal) { return .int(value) }
        guard let value = Double(literal), value.isFinite else {
            throw .unexpected(offset: start, "表せない大きさの数")
        }
        return .double(value)
    }

    private mutating func skipDigits() throws(JSONError) {
        let start = pos
        while pos < bytes.count, bytes[pos] >= 0x30, bytes[pos] <= 0x39 { pos += 1 }
        guard pos > start else {
            throw pos < bytes.count ? .unexpected(offset: pos, "数字が無い") : .unexpectedEnd(offset: pos)
        }
    }
}

@inline(__always)
func hexDigit(_ c: UInt8) -> UInt8? {
    switch c {
    case 0x30...0x39: return c - 0x30
    case 0x61...0x66: return c - 0x61 + 10
    case 0x41...0x46: return c - 0x41 + 10
    default: return nil
    }
}

// MARK: - 書き出し

extension JSONValue {
    /// 1 行の JSON。改行は文字列の中でも必ずエスケープされるので、JSON Lines にそのまま使える。
    public func serialized() throws(JSONError) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(256)
        try write(to: &out)
        return Data(out)
    }

    /// 人が読み書きするファイル（flow.json など）用の、字下げ付きの JSON。
    public func prettyPrinted() throws(JSONError) -> Data {
        var out: [UInt8] = []
        try writePretty(to: &out, indent: 0)
        out.append(0x0A)
        return Data(out)
    }

    func write(to out: inout [UInt8]) throws(JSONError) {
        switch self {
        case .array(let items):
            out.append(UInt8(ascii: "["))
            var first = true
            for item in items {
                if !first { out.append(UInt8(ascii: ",")) }
                first = false
                try item.write(to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let object):
            out.append(UInt8(ascii: "{"))
            var first = true
            for member in object.members {
                if !first { out.append(UInt8(ascii: ",")) }
                first = false
                JSONValue.write(string: member.key, to: &out)
                out.append(UInt8(ascii: ":"))
                try member.value.write(to: &out)
            }
            out.append(UInt8(ascii: "}"))
        default:
            try writeScalar(to: &out)
        }
    }

    private func writeScalar(to out: inout [UInt8]) throws(JSONError) {
        switch self {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let v): out.append(contentsOf: (v ? "true" : "false").utf8)
        case .int(let v): out.append(contentsOf: String(v).utf8)
        case .double(let v):
            guard v.isFinite else { throw .notFinite }
            // Swift の description は、読み戻すと同じ値になる最短の表記である。
            out.append(contentsOf: v.description.utf8)
        case .string(let v): JSONValue.write(string: v, to: &out)
        case .array, .object: preconditionFailure("writeScalar に配列やオブジェクトは渡さない")
        }
    }

    private func writePretty(to out: inout [UInt8], indent: Int) throws(JSONError) {
        func newline(_ level: Int, _ out: inout [UInt8]) {
            out.append(0x0A)
            out.append(contentsOf: repeatElement(0x20, count: level * 2))
        }
        switch self {
        case .array(let items) where !items.isEmpty:
            // 数や文字列だけの短い配列は 1 行に収める。
            let isFlat = items.allSatisfy { item in
                switch item {
                case .array, .object: return false
                default: return true
                }
            }
            if isFlat { return try write(to: &out) }
            out.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                newline(indent + 1, &out)
                try item.writePretty(to: &out, indent: indent + 1)
            }
            newline(indent, &out)
            out.append(UInt8(ascii: "]"))
        case .object(let object) where !object.isEmpty:
            out.append(UInt8(ascii: "{"))
            for (i, member) in object.members.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                newline(indent + 1, &out)
                JSONValue.write(string: member.key, to: &out)
                out.append(contentsOf: ": ".utf8)
                try member.value.writePretty(to: &out, indent: indent + 1)
            }
            newline(indent, &out)
            out.append(UInt8(ascii: "}"))
        default:
            try write(to: &out)
        }
    }

    private static func write(string: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for c in string.utf8 {
            switch c {
            case UInt8(ascii: "\""): out.append(contentsOf: [0x5C, 0x22])
            case UInt8(ascii: "\\"): out.append(contentsOf: [0x5C, 0x5C])
            case 0x0A: out.append(contentsOf: [0x5C, UInt8(ascii: "n")])
            case 0x0D: out.append(contentsOf: [0x5C, UInt8(ascii: "r")])
            case 0x09: out.append(contentsOf: [0x5C, UInt8(ascii: "t")])
            case 0..<0x20:
                let hex = Array("0123456789abcdef".utf8)
                out.append(contentsOf: "\\u00".utf8)
                out.append(hex[Int(c >> 4)])
                out.append(hex[Int(c & 15)])
            default: out.append(c)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}
