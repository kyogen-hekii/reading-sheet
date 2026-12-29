import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 選んだものの写し（コピー・カット・複製・ページの複製。§5.9）。位置は、写した範囲の左上からの相対。
public struct Clipping: Equatable, Sendable {
    public struct Ink: Equatable, Sendable {
        /// 色・種類・変形を、今の見た目で焼き込んだもの
        public var record: StrokeRecord
        public var origin: Point2D
        public var bounds: Rect2D
        public var tags: [String]
    }
    public struct Object: Equatable, Sendable {
        public var kind: String
        public var frame: Rect2D
        public var size: [Double]
        public var props: JSONObject
    }
    public var width: Double
    public var height: Double
    public var ink: [Ink]
    /// 重なりの下から順
    public var objects: [Object]
    /// 中身が使うアセット（sha256）。別のシートに貼るときは、これも写す
    public var assets: Set<String> { Set(objects.compactMap { $0.props["asset"]?.stringValue }) }

    /// 選択から作る。複数のリージョンにまたがっていてもよい。
    public init?(_ selection: Selection, in sheet: ComposedSheet, state: SheetState, record: (UUID) -> StrokeRecord?) {
        var ink: [Ink] = [], objects: [Object] = [], box: Rect2D?
        for region in sheet.scene.regions {
            guard let composed = sheet.regions[region.rid], let top = sheet.scene.top(of: region.rid) else { continue }
            let down = Point2D(0, top)
            for s in composed.strokes where selection.strokeIDs.contains(s.sid) {
                guard var r = record(s.sid) else { continue }
                let t = s.transform
                r.xf = t.linear; r.inkType = s.inkType
                if let c = s.color { r.color = c.map(Float.init) }
                let bounds = s.bounds.offsetBy(down)
                ink.append(Ink(record: r, origin: t.translation + down, bounds: bounds, tags: s.tags.sorted()))
                box = box.map { $0.union(bounds) } ?? bounds
            }
            for o in region.objects where selection.objectIDs.contains(o.oid) {
                guard let object = state.object(o.oid) else { continue }
                let frame = o.frame.offsetBy(down)
                objects.append(Object(kind: o.kind, frame: frame, size: object.size, props: object.props))
                box = box.map { $0.union(o.bounds.offsetBy(down)) } ?? o.bounds.offsetBy(down)
            }
        }
        guard let box else { return nil }
        let back = Point2D(-box.x, -box.y)
        self.ink = ink.map { var i = $0; i.origin = i.origin + back; i.bounds = i.bounds.offsetBy(back); return i }
        self.objects = objects.map { var o = $0; o.frame = o.frame.offsetBy(back); return o }
        width = box.width; height = box.height
    }

    public struct Pasted: Sendable {
        public var bodies: [OpBody] = []
        public var records: [StrokeRecord] = []
        public var selection = Selection()
    }

    /// - Parameter corner: 写した範囲の左上を置く所（リージョンの座標）
    public func paste(at corner: Point2D, in region: RegionScene, now: Date = Date()) -> Pasted {
        var out = Pasted(), z = ObjectFactory.topZ(region.objects)
        for o in objects {
            let oid = UUID(), frame = o.frame.offsetBy(corner)
            let anchor = SelectionTransform.objectAnchor(.init(oid: oid, kind: o.kind, frame: frame), in: region)
            out.bodies.append(.objAdd(ObjectAdd(oid: oid, kind: o.kind, rid: region.rid, anchor: anchor, size: o.size, z: z, props: o.props)))
            out.selection.objectIDs.insert(oid)
            z = FractionalIndex.between(z, nil) ?? z
        }
        // ひとまとまりに貼ったものは、同じ所に付ける。
        var shared: Anchor?
        for i in ink {
            var record = i.record
            record.sid = UUID(); record.createdAt = now.timeIntervalSince1970; record.renderGroupID = nil
            let origin = i.origin + corner, bounds = i.bounds.offsetBy(corner)
            let anchor = shared.flatMap { WriteAnchor.attach(origin, to: $0, in: region) }
                ?? WriteAnchor.decide(.init(origin: origin, bounds: bounds, isMarker: record.inkType == "marker"), in: region)
            shared = shared ?? anchor
            // 倍率の付くアンカー（図の上）では、見た目が変わらないように割り戻す。
            if let scale = Placement.resolve(anchor, SheetScene(regions: [region], width: region.width))?.scale, scale > 0, scale != 1 {
                let k = 1 / scale
                record.xf = Linear2D(record.xf.a * k, record.xf.b * k, record.xf.c * k, record.xf.d * k)
            }
            out.records.append(record)
            out.bodies.append(.inkAdd(InkAdd(sid: record.sid, chunk: "", rid: region.rid, anchor: anchor, tags: i.tags)))
            out.selection.strokeIDs.insert(record.sid)
        }
        return out
    }
}
