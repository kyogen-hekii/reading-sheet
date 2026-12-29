import Foundation
import RSFormat

/// 選択（§3.4）。マーカーとペンの両方のキャンバスとオブジェクトにまたがる。
public struct Selection: Equatable, Sendable {
    public var strokeIDs: Set<UUID>
    public var objectIDs: Set<UUID>
    public init(strokeIDs: Set<UUID> = [], objectIDs: Set<UUID> = []) { self.strokeIDs = strokeIDs; self.objectIDs = objectIDs }
    public var isEmpty: Bool { strokeIDs.isEmpty && objectIDs.isEmpty }
    public var count: Int { strokeIDs.count + objectIDs.count }
}

public struct LassoSettings: Equatable, Sendable {
    public enum Shape: String, Sendable { case freeform, rectangle }
    public enum Target: String, Sendable { case ink, objects, both }
    public var shape: Shape
    public var target: Target
    /// これ以上入っていれば選ぶ（§5.9）
    public var threshold: Double
    public init(shape: Shape = .freeform, target: Target = .both, threshold: Double = 0.7) {
        self.shape = shape; self.target = target; self.threshold = threshold
    }
}

public enum Lasso {
    /// 点が多角形の中か（偶奇規則。閉じていなくても、始点と終点を結ぶ）。
    public static func contains(_ polygon: [Point2D], _ p: Point2D) -> Bool {
        guard polygon.count > 2 else { return false }
        var inside = false, j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// 囲みを作る。矩形のときは、軌跡の外接矩形。
    public static func polygon(_ path: [Point2D], shape: LassoSettings.Shape) -> [Point2D] {
        shape == .freeform ? path : Rect2D(enclosing: path)?.corners ?? []
    }

    public static func select(_ path: [Point2D], strokes: [StrokeOutline], objects: [RegionScene.Object], settings: LassoSettings) -> Selection {
        let polygon = polygon(path, shape: settings.shape)
        guard let area = Rect2D(enclosing: polygon) else { return Selection() }
        var result = Selection()
        if settings.target != .objects {
            for s in strokes where s.bounds.intersects(area) && !s.points.isEmpty {
                let inside = s.points.count { contains(polygon, $0) }
                if Double(inside) >= settings.threshold * Double(s.points.count) { result.strokeIDs.insert(s.sid) }
            }
        }
        if settings.target != .ink {
            for o in objects where o.bounds.intersects(area) {
                // 枠の中を 5×5 に刻んだ点で、入っている割合を見る。
                let turn = Affine2D.about(o.frame.center, .rotation(o.rotation * .pi / 180))
                let inside = (0..<25).count { n in
                    let u = (Double(n % 5) + 0.5) / 5, v = (Double(n / 5) + 0.5) / 5
                    return contains(polygon, turn.apply(Point2D(o.frame.x + u * o.frame.width, o.frame.y + v * o.frame.height)))
                }
                if Double(inside) >= settings.threshold * 25 { result.objectIDs.insert(o.oid) }
            }
        }
        return result
    }
}

/// 選んだものの移動・拡縮・回転を op にする（§3.4 の `transform`、§4.8 の「操作と op」）。
///
/// 平行移動は `ink.anchor`、拡縮と回転は `ink.xform`（絶対値）と `ink.anchor`。どちらも絶対値で書く。
public enum SelectionTransform {
    /// 動かすストローク 1 本。座標は、元のリージョンのローカル座標。
    public struct StrokeItem: Sendable {
        public var outline: StrokeOutline
        /// 今の置き場所（原点 `O` と図の倍率 `s`）
        public var placed: Placed
        /// 今のローカル変形 `M`
        public var m: Linear2D
        public init(outline: StrokeOutline, placed: Placed, m: Linear2D) { self.outline = outline; self.placed = placed; self.m = m }
    }
    public struct ObjectItem: Sendable {
        public var object: RegionScene.Object
        public var rid: String
        public init(object: RegionScene.Object, rid: String) { self.object = object; self.rid = rid }
    }

    /// - Parameters:
    ///   - affine: 元のリージョンのローカル座標での変形
    ///   - destination: 動かした先のリージョンと、元のリージョンから見たその左上（リージョンをまたがなければ 0）
    public static func ops(
        strokes: [StrokeItem], objects: [ObjectItem], affine: Affine2D, destination: RegionScene, offset: Point2D = .zero
    ) -> [OpBody] {
        let move = Affine2D(linear: affine.linear, translation: affine.translation - offset)
        let isTranslation = affine.linear.isClose(to: .identity)
        let moving = Set(objects.map(\.object.oid))
        var ops: [OpBody] = []

        // オブジェクト。先に動かした後の枠を決めて、一緒に動く手書きがその枠に付けるようにする。
        var scene = destination
        for item in objects {
            var moved = item.object
            let center = move.apply(item.object.frame.center)
            let k = move.linear.meanScale
            let size = (width: item.object.frame.width * k, height: item.object.frame.height * k)
            moved.frame = Rect2D(center.x - size.width / 2, center.y - size.height / 2, size.width, size.height)
            let turned = atan2(move.linear.b, move.linear.a) * 180 / .pi
            moved.rotation = normalized(item.object.rotation + turned)
            scene.objects.removeAll { $0.oid == moved.oid }
            scene.objects.append(moved)

            var set = JSONObject()
            // オブジェクトは、上に乗せた先のブロックではなく、いる場所に置く（図の上に貼った画像が図に縮められないように）。
            set["anchor"] = objectAnchor(moved, in: destination, excluding: moving).json
            if !isTranslation {
                set["size"] = .array([.double(moved.frame.width), .double(moved.frame.height)])
                if abs(turned) > 1e-6 { set["props.rot"] = .double(moved.rotation) }
            }
            ops.append(.objSet(oid: moved.oid, set: set))
        }

        // ストローク。1 回の操作で動かしたものは 1 つのまとまりなので、先頭の付き先に全部を付ける。
        var transforms: [StrokeTransform] = [], anchors: [StrokeAnchor] = [], group: Anchor?
        let ordered = strokes.sorted { ($0.outline.bounds.y, $0.outline.bounds.x) < ($1.outline.bounds.y, $1.outline.bounds.x) }
        for item in ordered {
            let origin = move.apply(item.placed.origin)
            let shape = WriteAnchor.Item(origin: origin, bounds: move.bounds(of: item.outline.bounds), isMarker: item.outline.isMarker)
            var anchor = group.flatMap { WriteAnchor.attach(origin, to: $0, in: scene) }
                ?? WriteAnchor.decide(shape, in: scene)
            group = group ?? anchor
            // 見た目を変えない: s'・M' = A・(s・M)。平行移動で済むときは、図の倍率を `fw` に移して M を触らない。
            if isTranslation, let kept = keepingScale(anchor, item.placed.scale, in: scene) {
                anchor = kept
            } else {
                transforms.append(StrokeTransform(sid: item.outline.sid, m: item.m.scaled(by: item.placed.scale).then(move.linear)))
            }
            anchors.append(StrokeAnchor(sid: item.outline.sid, anchor: anchor))
        }
        if !transforms.isEmpty { ops.append(.inkXform(items: transforms)) }
        if !anchors.isEmpty { ops.append(.inkAnchor(items: anchors)) }
        return ops
    }

    static func normalized(_ degrees: Double) -> Double {
        let r = degrees.truncatingRemainder(dividingBy: 360)
        return r > 180 ? r - 360 : r <= -180 ? r + 360 : r
    }

    /// 動かした先のオブジェクトの付き先: 印刷のブロックか、帯。
    public static func objectAnchor(_ object: RegionScene.Object, in region: RegionScene, excluding: Set<UUID> = []) -> Anchor {
        var plain = region
        plain.objects = []
        for n in plain.blocks.indices { plain.blocks[n].figure = nil; plain.blocks[n].lines = [] }
        return WriteAnchor.decide(.init(origin: object.frame.origin, bounds: object.frame), in: plain)
    }

    /// 図の倍率が `scale` のままになるアンカー。図に付かないなら、倍率が 1 のときだけそのまま使える。
    private static func keepingScale(_ anchor: Anchor, _ scale: Double, in region: RegionScene) -> Anchor? {
        var anchor = anchor
        switch anchor.target {
        case .block(let rid, let eid, let bid, let dx, let dy, var figure?):
            figure.fw = figure.fw.map { $0 / scale }
            anchor.target = .block(rid: rid, eid: eid, bid: bid, dx: dx, dy: dy, figure: figure)
        case .object(let oid, let dx, let dy, var figure?):
            figure.fw = figure.fw.map { $0 / scale }
            anchor.target = .object(oid: oid, dx: dx, dy: dy, figure: figure)
        default:
            guard abs(scale - 1) < 1e-9 else { return nil }
        }
        return anchor
    }
}
