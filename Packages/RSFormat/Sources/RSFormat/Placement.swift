import Foundation

/// 今のレイアウトの枠。座標はすべてリージョンのローカル座標（pt）。
///
/// 現在の版のレイアウト（`RKTypeset.layout` の結果）と、リージョンの帯・オブジェクトの置き場所から作る。
/// 無いものには nil を返す。
public protocol FrameSource {
    /// 帯の左上。`band` が nil ならリージョンの左上（PDF 文書のページはこれ）。
    func bandOrigin(rid: String, band: Anchor.Band?) -> Point2D?
    /// ブロック（複合ブロックの要素を含む）の枠。
    func blockFrame(rid: String, eid: String, bid: String) -> Rect2D?
    /// ブロックの中の図の枠。
    func figureFrame(rid: String, eid: String, bid: String) -> Rect2D?
    /// 範囲の先頭グリフの矩形の左上。
    func glyphOrigin(rid: String, eid: String, bid: String, range: Range<Int>, quote: String) -> Point2D?
    /// オブジェクトの枠と、それがあるリージョン。
    func objectFrame(oid: UUID) -> (rid: String, frame: Rect2D)?
}

/// 配置の結果。点のリージョン内の座標は `O + s・M・p`（§4.8）。
public struct Placed: Equatable, Sendable {
    public var rid: String
    /// `O`: ストローク（オブジェクト）の原点
    public var origin: Point2D
    /// `s`: 図の倍率。図に付いたものだけ「今の図の幅 ÷ 書いたときの幅」、ほかは 1
    public var scale: Double

    public init(rid: String, origin: Point2D, scale: Double) {
        self.rid = rid; self.origin = origin; self.scale = scale
    }

    /// ローカル変形 `M`（最新の `ink.xform`、無ければ inkc の `xf`）と合わせた変形。PKStroke の `transform` に入れる。
    public func transform(_ m: Linear2D) -> Affine2D { Affine2D(linear: m.scaled(by: scale), translation: origin) }
}

/// アンカーから位置を決める（§4.8）。notectl も同じ規則を実装する。
public enum Placement {
    /// 解けなければ nil（付き先のブロックやオブジェクトが無い、知らない種類、など）。
    public static func resolve(_ anchor: Anchor, _ frames: some FrameSource) -> Placed? {
        switch anchor.target {
        case let .region(rid, band, x, y, _):
            return frames.bandOrigin(rid: rid, band: band).map { Placed(rid: rid, origin: $0 + Point2D(x, y), scale: 1) }

        case let .block(rid, eid, bid, _, _, figure?):
            return frames.figureFrame(rid: rid, eid: eid, bid: bid).map { place(figure, in: $0, rid) }
        case let .block(rid, eid, bid, dx, dy, nil):
            return frames.blockFrame(rid: rid, eid: eid, bid: bid)
                .map { Placed(rid: rid, origin: $0.origin + Point2D(dx, dy), scale: 1) }

        case let .text(rid, eid, bid, range, quote, dx, dy):
            return frames.glyphOrigin(rid: rid, eid: eid, bid: bid, range: range, quote: quote)
                .map { Placed(rid: rid, origin: $0 + Point2D(dx, dy), scale: 1) }

        case let .object(oid, dx, dy, figure):
            guard let (rid, frame) = frames.objectFrame(oid: oid) else { return nil }
            if let figure { return place(figure, in: frame, rid) }
            return Placed(rid: rid, origin: frame.origin + Point2D(dx, dy), scale: 1)

        case .unknown:
            return nil
        }
    }

    private static func place(_ f: Anchor.FigurePosition, in frame: Rect2D, _ rid: String) -> Placed {
        let scale = f.fw.flatMap { $0 > 0 ? frame.width / $0 : nil } ?? 1
        return Placed(rid: rid, origin: Point2D(frame.x + f.u * frame.width, frame.y + f.v * frame.height), scale: scale)
    }
}
