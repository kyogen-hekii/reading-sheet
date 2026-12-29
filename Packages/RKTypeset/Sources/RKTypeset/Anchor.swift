import Foundation

// アンカー（DESIGN.md §4.8）。正本の型は RSFormat に置かれる。合流したら、この型をそちらに置き換える（NOTES）。

public enum Band: String, Codable, Sendable { case head, picks, margin, free }

public struct FigPoint: Equatable, Sendable {
    /// 図の枠に対する比率と、書いたときの図の幅（無ければ倍率は 1）。
    public var u: Double, v: Double, fw: Double?
    public init(u: Double, v: Double, fw: Double?) { self.u = u; self.v = v; self.fw = fw }
}

/// 余白置き場に移したものの「元の場所」。
public struct AnchorSource: Codable, Equatable, Sendable {
    public var eid: String, bid: String, q: String?
    public init(eid: String, bid: String, q: String? = nil) { self.eid = eid; self.bid = bid; self.q = q }
}

public enum Anchor: Equatable, Sendable {
    case region(rid: String, band: Band?, x: Double, y: Double, eid: String?, from: AnchorSource?)
    case block(rid: String, eid: String, bid: String, dx: Double, dy: Double, fig: FigPoint?)
    case text(rid: String, eid: String, bid: String, r: Range<Int>, q: String, dx: Double, dy: Double)
    case object(oid: String, dx: Double, dy: Double, fig: FigPoint?)

    /// 付いている版。無ければ「版を持たないアンカー」。
    public var eid: String? {
        switch self {
        case .region(_, _, _, _, let e, _): e
        case .block(_, let e, _, _, _, _), .text(_, let e, _, _, _, _, _): e
        case .object: nil
        }
    }
}

extension Anchor: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        func fig() throws -> FigPoint? {
            guard let u: Double = try r.opt("u"), let v: Double = try r.opt("v") else { return nil }
            return FigPoint(u: u, v: v, fw: try r.opt("fw"))
        }
        switch try r.str("k") {
        case "region": self = .region(rid: try r.str("rid"), band: try r.opt("band"), x: try r.req("x"), y: try r.req("y"), eid: try r.opt("eid"), from: try r.opt("from"))
        case "block": self = .block(rid: try r.str("rid"), eid: try r.str("eid"), bid: try r.str("bid"), dx: try r.req("dx"), dy: try r.req("dy"), fig: try fig())
        case "text":
            let p: [Int] = try r.req("r")
            guard p.count == 2, p[0] >= 0, p[0] <= p[1] else { throw Issue("anchor.r", "text アンカーの r は [始まり, 終わり]") }
            self = .text(rid: try r.str("rid"), eid: try r.str("eid"), bid: try r.str("bid"), r: p[0]..<p[1], q: try r.str("q"), dx: try r.req("dx"), dy: try r.req("dy"))
        case "object": self = .object(oid: try r.str("oid"), dx: try r.req("dx"), dy: try r.req("dy"), fig: try fig())
        case let k: throw Issue("anchor.k", "知らないアンカーの種類「\(k)」")
        }
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        func fig(_ f: FigPoint?) throws { if let f { try w.req("u", f.u); try w.req("v", f.v); try w.opt("fw", f.fw) } }
        switch self {
        case .region(let rid, let band, let x, let y, let eid, let from):
            try w.req("k", "region"); try w.req("rid", rid); try w.opt("band", band); try w.req("x", x); try w.req("y", y); try w.opt("eid", eid); try w.opt("from", from)
        case .block(let rid, let eid, let bid, let dx, let dy, let f):
            try w.req("k", "block"); try w.req("rid", rid); try w.req("eid", eid); try w.req("bid", bid); try w.req("dx", dx); try w.req("dy", dy); try fig(f)
        case .text(let rid, let eid, let bid, let r, let q, let dx, let dy):
            try w.req("k", "text"); try w.req("rid", rid); try w.req("eid", eid); try w.req("bid", bid); try w.req("r", [r.lowerBound, r.upperBound])
            try w.req("q", q); try w.req("dx", dx); try w.req("dy", dy)
        case .object(let oid, let dx, let dy, let f):
            try w.req("k", "object"); try w.req("oid", oid); try w.req("dx", dx); try w.req("dy", dy); try fig(f)
        }
    }
}

public extension RegionLayout {
    /// この版に付いたアンカーの原点 `O` と図の倍率 `s`（§4.8 の配置の式）。ほかの版・帯・オブジェクトのアンカーは nil。
    func origin(of a: Anchor) -> (o: Point, scale: Double)? {
        switch a {
        case .block(_, let e, let bid, let dx, let dy, let fig):
            guard e == eid, let b = block(bid) else { return nil }
            if let f = fig {
                guard let r = b.figure else { return nil }
                return (Point(r.x + f.u * r.w, r.y + f.v * r.h), f.fw.flatMap { $0 > 0 ? r.w / $0 : nil } ?? 1)
            }
            return (Point(b.frame.x + dx, b.frame.y + dy), 1)
        case .text(_, let e, let bid, let r, _, let dx, let dy):
            guard e == eid, let g = textRect(bid, at: r.lowerBound) else { return nil }
            return (Point(g.x + dx, g.y + dy), 1)
        case .region, .object: return nil
        }
    }
}
