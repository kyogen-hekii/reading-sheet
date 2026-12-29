import Foundation
import RSFormat

/// ストロークの、置くのと当たり判定に要る部分だけ（点列は持たない）。
public struct InkFacts: Equatable, Sendable {
    public var inkType: String
    /// 書いたときのローカル変形 `xf`
    public var xf: Linear2D
    /// 点列（ローカル座標）の大きさ
    public var width: Double
    public var height: Double
    /// 書き始めと書き終わり（UNIX 秒）
    public var start: Double
    public var end: Double

    public init(inkType: String, xf: Linear2D, width: Double, height: Double, start: Double, end: Double) {
        self.inkType = inkType; self.xf = xf; self.width = width; self.height = height; self.start = start; self.end = end
    }
    public init(_ r: StrokeRecord) {
        self.init(inkType: r.inkType, xf: r.xf, width: Double(r.x.max() ?? 0), height: Double(r.y.max() ?? 0), start: r.createdAt,
                  end: r.createdAt + Double(r.time.last ?? 0))
    }
}

/// 置き場所の決まったストローク。
public struct PlacedStroke: Equatable, Sendable {
    public var sid: UUID
    public var inkType: String
    /// `ink.style` の色。無ければ inkc の色
    public var color: [Double]?
    /// 有効なアンカー。余白置き場に出しているもの（付き先が解けない）は nil
    public var anchor: Anchor?
    public var placed: Placed
    public var m: Linear2D
    /// リージョンのローカル座標での外接矩形
    public var bounds: Rect2D
    public var tags: Set<String>
    public var createdAt: HLCTime
    public var isMarker: Bool { inkType == "marker" }
    /// 反映の済んだ赤ペンは、消さずに隠す（§7.8）
    public var isHidden: Bool { tags.contains("akapen-done") }
    /// PKStroke の `transform`
    public var transform: Affine2D { placed.transform(m) }

    public init(sid: UUID, inkType: String, color: [Double]?, anchor: Anchor?, placed: Placed, m: Linear2D, bounds: Rect2D, tags: Set<String>, createdAt: HLCTime) {
        self.sid = sid; self.inkType = inkType; self.color = color; self.anchor = anchor; self.placed = placed; self.m = m; self.bounds = bounds
        self.tags = tags; self.createdAt = createdAt
    }
}

/// ステージ（RSCanvas）に渡す、リージョン 1 つの中身。RSCanvas は組版のことを知らず、これだけを描く。
public struct StageRegion: Equatable, Sendable {
    public var scene: RegionScene
    public var planes: PlaneList
    /// 書いた順
    public var strokes: [PlacedStroke]
    public init(scene: RegionScene, planes: PlaneList, strokes: [PlacedStroke]) { self.scene = scene; self.planes = planes; self.strokes = strokes }
    public func strokes(marker: Bool) -> [PlacedStroke] { strokes.filter { $0.isMarker == marker && !$0.isHidden } }
}

/// シートの座標と画面の座標の変換。
public struct StageViewport: Equatable, Sendable {
    /// シートの座標での、画面の左上
    public var offset: Point2D
    public var scale: Double
    public var width: Double
    public var height: Double
    public init(offset: Point2D = .zero, scale: Double = 1, width: Double = 0, height: Double = 0) {
        self.offset = offset; self.scale = scale; self.width = width; self.height = height
    }
    /// 見えている範囲（シートの座標）
    public var visible: Rect2D { Rect2D(offset.x, offset.y, width / max(scale, 1e-9), height / max(scale, 1e-9)) }
    public func toSheet(_ p: Point2D) -> Point2D { Point2D(p.x / scale + offset.x, p.y / scale + offset.y) }
    public func toView(_ p: Point2D) -> Point2D { Point2D((p.x - offset.x) * scale, (p.y - offset.y) * scale) }
    public func toView(_ r: Rect2D) -> Rect2D { let p = toView(r.origin); return Rect2D(p.x, p.y, r.width * scale, r.height * scale) }
}
