import Foundation

/// CBOR（RFC 8949）のデータ項目。
///
/// 浮動小数点はビット列のまま持つ。未知の属性を読んで書き戻したときに、NaN や幅まで元どおりにするため。
public indirect enum CBORValue: Equatable, Sendable {
    public struct Pair: Equatable, Sendable {
        public var key: CBORValue
        public var value: CBORValue
        public init(_ key: CBORValue, _ value: CBORValue) { self.key = key; self.value = value }
    }

    case unsigned(UInt64)
    /// 値は `-1 - n`
    case negative(UInt64)
    case bytes(Data)
    case text(String)
    case array([CBORValue])
    case map([Pair])
    case tagged(UInt64, CBORValue)
    case bool(Bool)
    case null
    case undefined
    case simple(UInt8)
    case float16(UInt16)
    case float32(UInt32)
    case float64(UInt64)

    public static func float(_ value: Float) -> CBORValue { .float32(value.bitPattern) }
    public static func double(_ value: Double) -> CBORValue { .float64(value.bitPattern) }

    public var doubleValue: Double? {
        switch self {
        case .float16(let bits): return Double(Half.toFloat(bits))
        case .float32(let bits): return Double(Float(bitPattern: bits))
        case .float64(let bits): return Double(bitPattern: bits)
        case .unsigned(let v): return Double(v)
        case .negative(let v): return -1 - Double(v)
        default: return nil
        }
    }
    public var textValue: String? { if case .text(let s) = self { return s } else { return nil } }
    public var bytesValue: Data? { if case .bytes(let d) = self { return d } else { return nil } }
    public var unsignedValue: UInt64? { if case .unsigned(let v) = self { return v } else { return nil } }
    public var arrayValue: [CBORValue]? { if case .array(let v) = self { return v } else { return nil } }
    public var mapValue: [Pair]? { if case .map(let v) = self { return v } else { return nil } }
}

public enum CBORError: Error, Equatable, Sendable {
    /// 途中で終わっている。末尾の書きかけの要素はこれになる。
    case truncated
    case malformed(offset: Int, String)
}

struct CBOREncoder {
    var out: [UInt8] = []

    mutating func head(_ major: UInt8, _ value: UInt64) {
        let m = major << 5
        switch value {
        case 0..<24: out.append(m | UInt8(value))
        case 24...0xFF: out.append(m | 24); out.append(UInt8(value))
        case 0x100...0xFFFF: out.append(m | 25); bigEndian(UInt16(value))
        case 0x1_0000...0xFFFF_FFFF: out.append(m | 26); bigEndian(UInt32(value))
        default: out.append(m | 27); bigEndian(value)
        }
    }

    mutating func bigEndian<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) }
    }

    mutating func text(_ s: String) {
        head(3, UInt64(s.utf8.count))
        out.append(contentsOf: s.utf8)
    }

    mutating func bytes(_ b: some Collection<UInt8>) {
        head(2, UInt64(b.count))
        out.append(contentsOf: b)
    }

    mutating func float(_ v: Float) { out.append(0xFA); bigEndian(v.bitPattern) }
    mutating func double(_ v: Double) { out.append(0xFB); bigEndian(v.bitPattern) }

    mutating func value(_ v: CBORValue) {
        switch v {
        case .unsigned(let n): head(0, n)
        case .negative(let n): head(1, n)
        case .bytes(let d): bytes(d)
        case .text(let s): text(s)
        case .array(let items):
            head(4, UInt64(items.count))
            for item in items { value(item) }
        case .map(let pairs):
            head(5, UInt64(pairs.count))
            for pair in pairs { value(pair.key); value(pair.value) }
        case .tagged(let tag, let inner):
            head(6, tag)
            value(inner)
        case .bool(let b): out.append(b ? 0xF5 : 0xF4)
        case .null: out.append(0xF6)
        case .undefined: out.append(0xF7)
        case .simple(let n):
            if n < 24 { out.append(0xE0 | n) } else { out.append(0xF8); out.append(n) }
        case .float16(let bits): out.append(0xF9); bigEndian(bits)
        case .float32(let bits): out.append(0xFA); bigEndian(bits)
        case .float64(let bits): out.append(0xFB); bigEndian(bits)
        }
    }
}

extension CBORValue {
    public func encoded() -> Data {
        var e = CBOREncoder()
        e.value(self)
        return Data(e.out)
    }

    /// 項目 1 つだけのデータを読む。
    public init(decoding data: Data) throws(CBORError) {
        let (value, end) = try CBORValue.decode(data, at: 0)
        guard end == data.count else { throw .malformed(offset: end, "値の後に余分なバイトがある") }
        self = value
    }

    /// `offset`（data の先頭から数えた位置）から項目を 1 つ読み、次の位置と一緒に返す。
    static func decode(_ data: Data, at offset: Int) throws(CBORError) -> (CBORValue, end: Int) {
        let result: Result<(CBORValue, Int), CBORError> = data.withUnsafeBytes { raw in
            var d = CBORDecoder(bytes: raw, pos: offset)
            do throws(CBORError) { return .success((try d.item(depth: 0), d.pos)) } catch { return .failure(error) }
        }
        let (value, end) = try result.get()
        return (value, end: end)
    }
}

struct CBORDecoder {
    let bytes: UnsafeRawBufferPointer
    var pos: Int
    static let maxDepth = 64

    private mutating func byte() throws(CBORError) -> UInt8 {
        guard pos < bytes.count else { throw .truncated }
        defer { pos += 1 }
        return bytes[pos]
    }

    private mutating func bigEndian<T: FixedWidthInteger>(_: T.Type) throws(CBORError) -> T {
        let size = MemoryLayout<T>.size
        guard bytes.count - pos >= size else { throw .truncated }
        defer { pos += size }
        return T(bigEndian: bytes.loadUnaligned(fromByteOffset: pos, as: T.self))
    }

    /// 長さや値。不定長なら nil。
    private mutating func argument(_ info: UInt8) throws(CBORError) -> UInt64? {
        switch info {
        case 0..<24: return UInt64(info)
        case 24: return UInt64(try byte())
        case 25: return UInt64(try bigEndian(UInt16.self))
        case 26: return UInt64(try bigEndian(UInt32.self))
        case 27: return try bigEndian(UInt64.self)
        case 31: return nil
        default: throw .malformed(offset: pos - 1, "予約された長さの表記")
        }
    }

    private mutating func slice(_ count: UInt64) throws(CBORError) -> UnsafeRawBufferPointer {
        guard count <= UInt64(bytes.count - pos) else { throw .truncated }
        defer { pos += Int(count) }
        return UnsafeRawBufferPointer(rebasing: bytes[pos..<(pos + Int(count))])
    }

    private var atBreak: Bool { pos < bytes.count && bytes[pos] == 0xFF }

    /// 不定長の文字列（同じ種類の定長のかたまりの並び）。
    private mutating func chunks(major: UInt8) throws(CBORError) -> Data {
        var out = Data()
        while true {
            let head = try byte()
            if head == 0xFF { return out }
            guard head >> 5 == major, let n = try argument(head & 31) else {
                throw .malformed(offset: pos - 1, "不定長の文字列の中身が正しくない")
            }
            out.append(contentsOf: try slice(n))
        }
    }

    mutating func item(depth: Int) throws(CBORError) -> CBORValue {
        guard depth < Self.maxDepth else { throw .malformed(offset: pos, "入れ子が深すぎる") }
        let start = pos
        let head = try byte()
        let major = head >> 5
        let info = head & 31
        if major == 7 { return try simple(info, start) }
        let n = try argument(info)
        switch major {
        case 0, 1:
            guard let n else { throw .malformed(offset: start, "整数に不定長は無い") }
            return major == 0 ? .unsigned(n) : .negative(n)
        case 2:
            if let n { return .bytes(Data(try slice(n))) }
            return .bytes(try chunks(major: 2))
        case 3:
            let raw: Data
            if let n { raw = Data(try slice(n)) } else { raw = try chunks(major: 3) }
            guard let s = String(validating: raw, as: UTF8.self) else { throw .malformed(offset: start, "UTF-8 として正しくない") }
            return .text(s)
        case 4:
            var items: [CBORValue] = []
            if let n {
                // 1 項目は少なくとも 1 バイトなので、残りより多い個数は途中で切れている。
                guard n <= UInt64(bytes.count - pos) else { throw .truncated }
                items.reserveCapacity(Int(n))
                for _ in 0..<n { items.append(try item(depth: depth + 1)) }
            } else {
                while !atBreak { items.append(try item(depth: depth + 1)) }
                pos += 1
            }
            return .array(items)
        case 5:
            var pairs: [CBORValue.Pair] = []
            if let n {
                guard n <= UInt64(bytes.count - pos) else { throw .truncated }
                pairs.reserveCapacity(Int(n))
                for _ in 0..<n {
                    let key = try item(depth: depth + 1)
                    pairs.append(.init(key, try item(depth: depth + 1)))
                }
            } else {
                while !atBreak {
                    let key = try item(depth: depth + 1)
                    pairs.append(.init(key, try item(depth: depth + 1)))
                }
                pos += 1
            }
            return .map(pairs)
        default:
            guard let n else { throw .malformed(offset: start, "タグに不定長は無い") }
            return .tagged(n, try item(depth: depth + 1))
        }
    }

    private mutating func simple(_ info: UInt8, _ start: Int) throws(CBORError) -> CBORValue {
        switch info {
        case 20: return .bool(false)
        case 21: return .bool(true)
        case 22: return .null
        case 23: return .undefined
        case 0..<20: return .simple(info)
        case 24:
            let n = try byte()
            guard n >= 32 else { throw .malformed(offset: start, "単純値の表記が正しくない") }
            return .simple(n)
        case 25: return .float16(try bigEndian(UInt16.self))
        case 26: return .float32(try bigEndian(UInt32.self))
        case 27: return .float64(try bigEndian(UInt64.self))
        case 31: throw .malformed(offset: start, "対応する始まりの無い終わりの印")
        default: throw .malformed(offset: start, "予約された単純値")
        }
    }
}

/// 半精度（IEEE 754 binary16）との変換。Swift の Float16 は Intel の Mac で使えないので、自前で持つ。
public enum Half {
    public static func toFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exponent = UInt32(bits >> 10 & 0x1F)
        let fraction = UInt32(bits & 0x3FF)
        switch exponent {
        case 0:
            // 非正規化数は 2^-24 の整数倍
            let magnitude = Float(fraction) * 0x1p-24
            return Float(bitPattern: magnitude.bitPattern | sign)
        case 0x1F:
            return Float(bitPattern: sign | 0x7F80_0000 | fraction << 13)
        default:
            return Float(bitPattern: sign | (exponent + 112) << 23 | fraction << 13)
        }
    }

    /// いちばん近い値に丸める（ちょうど中間なら偶数へ）。範囲を超えたら無限大になる。
    public static func fromFloat(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16(bits >> 16 & 0x8000)
        let magnitude = bits & 0x7FFF_FFFF
        if magnitude >= 0x7F80_0000 {
            guard magnitude > 0x7F80_0000 else { return sign | 0x7C00 }
            return sign | 0x7E00 | UInt16(magnitude >> 13 & 0x1FF)
        }
        if magnitude >= 0x477F_F000 { return sign | 0x7C00 }
        if magnitude < 0x3880_0000 {
            // 非正規化数: 2^-24 を単位に、偶数丸めの整数にする
            let scaled = Float(bitPattern: magnitude) * 0x1p24
            return sign | UInt16(scaled.rounded(.toNearestOrEven))
        }
        let rebased = magnitude - 0x3800_0000
        let rest = rebased & 0x1FFF
        var half = UInt16(rebased >> 13)
        if rest > 0x1000 || (rest == 0x1000 && half & 1 == 1) { half += 1 }
        return sign | half
    }
}
