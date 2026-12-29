import Foundation

/// 手書きとオブジェクトの位置を決める、ただ 1 つの情報（§4.8）。
///
/// 位置を inkc や `ink.xform` には書かない。レイアウトが変わったら、アンカーから原点を計算し直すだけで済む。
public struct Anchor: Equatable, Sendable {
    /// リージョンの帯。
    public struct Band: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// 見出し帯
        public static let head = Band(rawValue: "head")
        /// 拾い帯
        public static let picks = Band(rawValue: "picks")
        /// 余白置き場
        public static let margin = Band(rawValue: "margin")
        /// 自由領域
        public static let free = Band(rawValue: "free")
    }

    /// 図の中の位置。`u`・`v` は図の枠に対する割合、`fw` は書いたときの図の幅。
    public struct FigurePosition: Hashable, Sendable {
        public var u: Double
        public var v: Double
        public var fw: Double?
        public init(u: Double, v: Double, fw: Double?) { self.u = u; self.v = v; self.fw = fw }
    }

    public enum Target: Equatable, Sendable {
        /// `band` が無ければリージョンの左上。`eid` が付くのは、版の間だけ余白置き場にあるもの。
        case region(rid: String, band: Band?, x: Double, y: Double, eid: String?)
        case block(rid: String, eid: String, bid: String, dx: Double, dy: Double, figure: FigurePosition?)
        /// `range` は版の本文の中の文字の範囲（始まりを含み、終わりを含まない）。`quote` はその文字列。
        case text(rid: String, eid: String, bid: String, range: Range<Int>, quote: String, dx: Double, dy: Double)
        case object(oid: UUID, dx: Double, dy: Double, figure: FigurePosition?)
        /// 知らない種類。保持して書き戻すが、位置は決められない。
        case unknown(kind: String)
    }

    public var target: Target
    /// 余白置き場に移したときの元の場所（`{"eid","bid","q"}`）など、配置に使わない項目。
    public var extra: JSONObject

    public init(_ target: Target, extra: JSONObject = JSONObject()) {
        self.target = target
        self.extra = extra
    }

    /// アンカーが付いている版。無ければ「版なし」（後勝ちの組を分けるキー。§4.5）。
    public var eid: String? {
        switch target {
        case .region(_, _, _, _, let eid): return eid
        case .block(_, let eid, _, _, _, _), .text(_, let eid, _, _, _, _, _): return eid
        case .object: return nil
        case .unknown: return extra["eid"]?.stringValue
        }
    }

    /// アンカー自身が持つリージョン。`object` は付いている先のリージョンになるので nil。
    public var rid: String? {
        switch target {
        case .region(let rid, _, _, _, _), .block(let rid, _, _, _, _, _), .text(let rid, _, _, _, _, _, _): return rid
        case .object: return nil
        case .unknown: return extra["rid"]?.stringValue
        }
    }
}

extension Anchor {
    public init(json value: JSONValue, at path: String = "anchor") throws(FieldError) {
        var r = try FieldReader(value, at: path)
        let kind = try r.string("k")
        switch kind {
        case "region":
            target = .region(
                rid: try r.string("rid"), band: try r.optionalString("band").map(Band.init(rawValue:)),
                x: try r.double("x"), y: try r.double("y"), eid: try r.optionalString("eid"))
        case "block":
            target = .block(
                rid: try r.string("rid"), eid: try r.string("eid"), bid: try r.string("bid"),
                dx: try r.double("dx"), dy: try r.double("dy"), figure: try Self.figure(&r))
        case "text":
            let rid = try r.string("rid"), eid = try r.string("eid"), bid = try r.string("bid")
            let bounds = try r.doubles("r", count: 2)
            guard let lower = Int(exactly: bounds[0]), let upper = Int(exactly: bounds[1]), 0 <= lower, lower <= upper else {
                throw FieldError(path: r.path("r"), message: "範囲 [始まり, 終わり] になっていない")
            }
            target = .text(
                rid: rid, eid: eid, bid: bid, range: lower..<upper, quote: try r.optionalString("q") ?? "",
                dx: try r.double("dx"), dy: try r.double("dy"))
        case "object":
            target = .object(
                oid: try r.uuid("oid"), dx: try r.double("dx"), dy: try r.double("dy"), figure: try Self.figure(&r))
        default:
            target = .unknown(kind: kind)
        }
        extra = r.rest
    }

    private static func figure(_ r: inout FieldReader) throws(FieldError) -> FigurePosition? {
        let u = try r.optionalDouble("u"), v = try r.optionalDouble("v"), fw = try r.optionalDouble("fw")
        switch (u, v) {
        case (let u?, let v?): return FigurePosition(u: u, v: v, fw: fw)
        case (nil, nil) where fw == nil: return nil
        default: throw FieldError(path: r.path("u"), message: "u と v は組で書く")
        }
    }

    public var json: JSONValue {
        var o = JSONObject()
        func put(figure: FigurePosition?) {
            guard let figure else { return }
            o["u"] = .double(figure.u)
            o["v"] = .double(figure.v)
            o.put("fw", figure.fw.map(JSONValue.double))
        }
        switch target {
        case let .region(rid, band, x, y, eid):
            o["k"] = "region"
            o["rid"] = .string(rid)
            o.put("band", (band?.rawValue).map(JSONValue.string))
            o.put("eid", eid.map(JSONValue.string))
            o["x"] = .double(x)
            o["y"] = .double(y)
        case let .block(rid, eid, bid, dx, dy, fig):
            o["k"] = "block"
            o["rid"] = .string(rid)
            o["eid"] = .string(eid)
            o["bid"] = .string(bid)
            o["dx"] = .double(dx)
            o["dy"] = .double(dy)
            put(figure: fig)
        case let .text(rid, eid, bid, range, quote, dx, dy):
            o["k"] = "text"
            o["rid"] = .string(rid)
            o["eid"] = .string(eid)
            o["bid"] = .string(bid)
            o["r"] = .array([JSONValue(range.lowerBound), JSONValue(range.upperBound)])
            o["q"] = .string(quote)
            o["dx"] = .double(dx)
            o["dy"] = .double(dy)
        case let .object(oid, dx, dy, fig):
            o["k"] = "object"
            o["oid"] = .string(oid.rsString)
            o["dx"] = .double(dx)
            o["dy"] = .double(dy)
            put(figure: fig)
        case .unknown(let kind):
            o["k"] = .string(kind)
        }
        o.appendMissing(from: extra)
        return .object(o)
    }
}
