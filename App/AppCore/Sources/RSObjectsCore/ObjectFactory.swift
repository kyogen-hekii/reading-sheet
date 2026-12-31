import Foundation
import RSCanvasCore
import RSFormat

/// 取り込んだ画像・音声のファイル。
public struct AssetInfo: Equatable, Sendable {
    public var sha256: String
    public var ext: String
    public var bytes: Int
    public var mime: String?
    /// 本の図なら `kocr://…/fig/…`
    public var source: String?
    /// 元の画像の大きさ（px）
    public var pixelWidth: Double
    public var pixelHeight: Double
    public init(sha256: String, ext: String, bytes: Int, mime: String? = nil, source: String? = nil, pixelWidth: Double = 0, pixelHeight: Double = 0) {
        self.sha256 = sha256; self.ext = ext; self.bytes = bytes; self.mime = mime; self.source = source
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
    }
    public var op: OpBody { .assetAdd(AssetAdd(sha256: sha256, ext: ext, bytes: bytes, mime: mime, src: source)) }
}

/// 拾い（§5.5）。
public struct PickDraft: Equatable, Sendable {
    public enum Kind: String, Sendable { case term, passage, figure }
    public var kind: Kind
    /// 出典の URI
    public var source: String
    public var text: String
    /// 図の URI
    public var figure: String?
    /// 拾ったときの版の図のハッシュ
    public var figureSHA256: String?
    public var rid: String
    public init(kind: Kind, source: String, text: String, figure: String? = nil, figureSHA256: String? = nil, rid: String) {
        self.kind = kind; self.source = source; self.text = text; self.figure = figure; self.figureSHA256 = figureSHA256; self.rid = rid
    }
}

/// オブジェクトを作る・直す op の組み立て（§4.7・§5.7・§5.9）。
public enum ObjectFactory {
    /// いちばん上の重なり順。
    public static func topZ(_ objects: [RegionScene.Object]) -> String {
        FractionalIndex.between(objects.map(\.z).filter(FractionalIndex.isValid).max { utf8Less($0, $1) }, nil) ?? "a0"
    }
    public static func bottomZ(_ objects: [RegionScene.Object]) -> String {
        FractionalIndex.between(nil, objects.map(\.z).filter(FractionalIndex.isValid).min { utf8Less($0, $1) }) ?? "a0"
    }
    static func utf8Less(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    /// 置く場所を、いちばん自然なアンカーに直す。
    static func add(_ kind: ObjectKind, _ frame: Rect2D, in region: RegionScene, props: JSONObject, oid: UUID = UUID()) -> ObjectAdd {
        let object = RegionScene.Object(oid: oid, kind: kind.rawValue, frame: frame)
        return ObjectAdd(oid: oid, kind: kind.rawValue, rid: region.rid, anchor: SelectionTransform.objectAnchor(object, in: region),
                         size: [frame.width, frame.height], z: topZ(region.objects), props: props)
    }

    /// 画像の置く大きさ: 1px = 0.5pt を基準に、段の幅の 6 割と高さ 360pt に収める。
    public static func pictureSize(_ asset: AssetInfo, column: Double) -> (Double, Double) {
        let w = max(1, asset.pixelWidth) / 2, h = max(1, asset.pixelHeight) / 2
        let k = min(1, column * 0.6 / w, 360 / h)
        return (w * k, h * k)
    }

    /// 貼る。`point` が画像の中心に来る（端からはみ出さない）。
    public static func image(_ asset: AssetInfo, at point: Point2D, in region: RegionScene, origin: String, oid: UUID = UUID()) -> [OpBody] {
        let (w, h) = pictureSize(asset, column: region.width - 56)
        let frame = inside(Rect2D(point.x - w / 2, point.y - h / 2, w, h), region)
        let isFigure = asset.source != nil
        var props: JSONObject = ["asset": .string(asset.sha256)]
        if let source = asset.source { props["src"] = .string(source) } else { props["origin"] = ["kind": .string(origin)] }
        return [asset.op, .objAdd(add(isFigure ? .figure : .image, frame, in: region, props: props, oid: oid))]
    }

    /// 図トレイの「置く」（§5.1.2）: 今触っている点の近くの、ほかのオブジェクトと重ならない所。
    public static func freeSpot(width: Double, height: Double, near point: Point2D, in region: RegionScene) -> Rect2D {
        let taken = region.objects.map(\.bounds) + region.blocks.compactMap(\.figure) + region.blocks.flatMap { $0.lines.map(\.frame) }
        let start = inside(Rect2D(point.x - width / 2, point.y - height / 2, width, height), region)
        var best = start, bestScore = Double.infinity
        for dy in stride(from: -240.0, through: 480, by: 24) {
            for x in [start.x, 28, region.width - 28 - width] {
                let f = inside(Rect2D(x, start.y + dy, width, height), region)
                let overlaps = taken.count { $0.insetBy(1).intersects(f) }
                let score = Double(overlaps) * 1_000 + f.center.distance(to: point)
                if score < bestScore { best = f; bestScore = score }
            }
        }
        return best
    }

    static func inside(_ f: Rect2D, _ region: RegionScene) -> Rect2D {
        // 横は紙の中に収める。縦は、自由領域が伸びるので下には制限しない。
        Rect2D(max(4, min(f.x, region.width - 4 - f.width)), max(0, f.y), f.width, f.height)
    }

    public static func text(_ smd: String, at point: Point2D, in region: RegionScene, style: TextStyle = .body, width: Double = 240, oid: UUID = UUID()) -> [OpBody] {
        let w = min(width, max(60, region.width - 28 - point.x))
        return [.objAdd(add(.text, inside(Rect2D(point.x, point.y, w, 24), region), in: region, props: ["smd": .string(smd), "style": .string(style.rawValue), "w": .double(w)], oid: oid))]
    }
    public static func tape(_ frame: Rect2D, in region: RegionScene) -> [OpBody] {
        [.objAdd(add(.tape, frame, in: region, props: ["w": .double(frame.width), "h": .double(frame.height), "color": [0.98, 0.8, 0.45, 1], "revealed": false]))]
    }
    public static func link(to: String, label: String, at point: Point2D, in region: RegionScene) -> [OpBody] {
        [.objAdd(add(.link, inside(Rect2D(point.x, point.y, 160, 14), region), in: region, props: ["to": .string(to), "label": .string(label)]))]
    }
    public static func figslot(hint: String, at point: Point2D, in region: RegionScene) -> [OpBody] {
        [.objAdd(add(.figslot, inside(Rect2D(point.x - 110, point.y - 70, 220, 140), region), in: region, props: ["w": 220, "h": 140, "hint": .string(hint)]))]
    }
    /// - Parameter startedAt: 録り始めた時刻（UNIX 秒）。そのとき書いた線を、再生に合わせて強調するのに使う
    public static func recording(_ asset: AssetInfo, seconds: Double, startedAt: Double? = nil, at point: Point2D, in region: RegionScene) -> [OpBody] {
        var props: JSONObject = ["asset": .string(asset.sha256), "ak": "recording", "dur": .double(seconds)]
        props.put("t0", startedAt.map(JSONValue.double))
        return [asset.op, .objAdd(add(.audio, inside(Rect2D(point.x, point.y, 90, 18), region), in: region, props: props))]
    }

    /// マインドマップ（§5.11）。シートの見出しに 1 つだけ置き、作り直しは同じものを書き換える。
    /// - Parameter gen: 作った交換ログの `xid` と時刻
    public static func mindmap(_ map: Mindmap, gen: JSONObject, replacing old: SheetObject?, width: Double = 539, oid: UUID = UUID()) -> OpBody {
        if let old {
            var set = map.changes
            set["props.gen"] = .object(gen)
            return .objSet(oid: old.oid, set: set)
        }
        var props = map.props
        props["gen"] = .object(gen)
        return .objAdd(ObjectAdd(oid: oid, kind: "mindmap", rid: RSID.headerRegion, anchor: Anchor(.region(rid: RSID.headerRegion, band: .free, x: 28, y: 8, eid: nil)), size: [width, 0], z: "a0", props: props))
    }

    /// 音声解説（§5.11）。見出し帯の印（♪）から聞く。
    /// - Parameters:
    ///   - cues: ブロックごとの始まり（秒）
    ///   - old: 同じリージョンの前の解説。置き換える
    public static func commentary(_ asset: AssetInfo, seconds: Double, cues: [(time: Double, bid: String)], script: String, rid: String, eid: String, replacing old: [UUID], oid: UUID = UUID()) -> [OpBody] {
        let props: JSONObject = [
            "asset": .string(asset.sha256), "ak": "commentary", "dur": .double(seconds), "transcript_smd": .string(script), "eid": .string(eid),
            "cues": .array(cues.map { ["t": .double($0.time), "bid": .string($0.bid)] }),
        ]
        return old.map { .objDel(oid: $0) } + [asset.op, .objAdd(ObjectAdd(oid: oid, kind: "audio", rid: rid, anchor: Anchor(.region(rid: rid, band: .head, x: 0, y: 0, eid: nil)), size: [90, 18], z: "a0", props: props))]
    }

    /// 図形の塗り（§5.9）: インクの下に、同じ形の塗りを置く。
    public static func fill(_ shape: ShapeFit, color: [Double], in region: RegionScene) -> [OpBody] {
        let path = shape.path()
        guard let box = Rect2D(enclosing: path), shape.kind != .line, shape.kind != .arrow else { return [] }
        let d = path.enumerated().map { ($0 == 0 ? "M" : "L") + String(format: "%.2f %.2f", $1.x - box.x, $1.y - box.y) }.joined() + "Z"
        return [.objAdd(add(.fill, box, in: region, props: ["path": .string(d), "color": .array(color.map(JSONValue.double))]))]
    }

    /// 拾い（§5.5）。拾い帯に入り、位置は帯の並びで決まる。
    public static func pick(_ draft: PickDraft, order: Int, oid: UUID = UUID()) -> [OpBody] {
        var props: JSONObject = ["pk": .string(draft.kind.rawValue), "src": .string(draft.source), "text": .string(draft.text), "state": "new"]
        if let figure = draft.figure { props["fig"] = .string(figure) }
        if let sha = draft.figureSHA256 { props["fsha"] = .string(sha) }
        return [.objAdd(ObjectAdd(oid: oid, kind: "pick", rid: draft.rid, anchor: Anchor(.region(rid: draft.rid, band: .picks, x: 0, y: Double(order), eid: nil)),
                                  size: [0, 0], z: "a0", props: props))]
    }

    /// 余白を開く（§5.1.4 の 2）。版が無いリージョンでは、開く場所が無いので nil。
    public static func openSpace(after bid: String?, in region: RegionScene, height: Double = 48) -> OpBody? {
        guard let eid = region.eid else { return nil }
        return .edInsert(EditionInsert(rid: region.rid, eid: eid, iid: "i-" + RSID.random(8), after: bid, kind: "space", ref: nil, height: height))
    }

    /// 複製: 少しずらして置く。
    public static func duplicate(_ object: SheetObject, frame: Rect2D, in region: RegionScene, offset: Point2D = Point2D(14, 14)) -> OpBody {
        let oid = UUID(), moved = RegionScene.Object(oid: oid, kind: object.kind, frame: frame.offsetBy(offset))
        return .objAdd(ObjectAdd(oid: oid, kind: object.kind, rid: region.rid, anchor: SelectionTransform.objectAnchor(moved, in: region),
                                 size: object.size, z: topZ(region.objects), props: object.props))
    }

    /// 切り抜き。見えている部分の大きさは変えず、枠を切り抜いた範囲に合わせる。
    public static func crop(_ object: SheetObject, frame: Rect2D, to part: Rect2D, in region: RegionScene) -> OpBody? {
        let u = Rect2D(max(0, part.x), max(0, part.y), min(1, part.maxX) - max(0, part.x), min(1, part.maxY) - max(0, part.y))
        guard u.width > 0.02, u.height > 0.02 else { return nil }
        let old = object.crop ?? Rect2D(0, 0, 1, 1)
        let new = Rect2D(old.x + u.x * old.width, old.y + u.y * old.height, u.width * old.width, u.height * old.height)
        let box = Rect2D(frame.x + u.x * frame.width, frame.y + u.y * frame.height, u.width * frame.width, u.height * frame.height)
        let moved = RegionScene.Object(oid: object.oid, kind: object.kind, frame: box)
        return .objSet(oid: object.oid, set: [
            "props.crop": .array([new.x, new.y, new.width, new.height].map(JSONValue.double)),
            "size": .array([.double(box.width), .double(box.height)]),
            "anchor": SelectionTransform.objectAnchor(moved, in: region).json,
        ])
    }

    /// スクリーンショットを、本の図か引用に置き換える（§5.7 の 3）。
    public static func replace(_ object: SheetObject, with figure: AssetInfo) -> [OpBody] {
        guard let source = figure.source else { return [] }
        let w = object.size.first ?? 200, h = figure.pixelWidth > 0 ? w * figure.pixelHeight / figure.pixelWidth : w
        return [figure.op, .objSet(oid: object.oid, set: [
            "props.asset": .string(figure.sha256), "props.crop": .null, "props.origin.resolved": .string(source), "size": .array([.double(w), .double(h)]),
        ])]
    }
}

/// 問いのカード（§5.6）。
public enum AskCard {
    /// 何について聞いているか。
    public enum Target: Equatable, Sendable {
        case block(rid: String, bid: String, uri: String)
        case figure(rid: String, bid: String?, uri: String)
        case pick(rid: String, oid: UUID)
        case object(rid: String, oid: UUID)
        case region(rid: String)

        public var rid: String {
            switch self {
            case .block(let r, _, _), .figure(let r, _, _), .pick(let r, _), .object(let r, _), .region(let r): r
            }
        }
        /// `targets[].ref` に書く名前。リージョン全体なら nil
        public func ref(sheetID: String) -> String? { json(sheetID: sheetID)?["ref"]?.stringValue }
        func json(sheetID: String) -> JSONValue? {
            switch self {
            case .block(_, _, let uri): ["kind": "block", "ref": .string(uri)]
            case .figure(_, _, let uri): ["kind": "figure", "ref": .string(uri)]
            case .pick(_, let oid): ["kind": "pick", "ref": .string("rs://sheet/\(sheetID)/o/\(oid.rsString)")]
            case .object(_, let oid): ["kind": "object", "ref": .string("rs://sheet/\(sheetID)/o/\(oid.rsString)")]
            case .region: nil
            }
        }
    }

    /// カードを置く（§5.6 の「差し込み位置」）。
    public static func begin(
        question: String, engine: String, confidence: Double?, targets: [Target], thread: String, sheetID: String, in region: RegionScene,
        state: AskState = .streaming, xid: String? = nil, oid: UUID = UUID()
    ) -> [OpBody] {
        var stt: JSONObject = ["engine": .string(engine)]
        if let confidence { stt["conf"] = .double(confidence) }
        var answer: JSONObject = ["state": .string(state == .confirm ? "queued" : state.rawValue)]
        if let xid { answer["xid"] = .string(xid) }
        let props: JSONObject = [
            "q": ["text": .string(question), "stt": .object(stt)], "a": .object(answer), "targets": .array(targets.compactMap { $0.json(sheetID: sheetID) }),
            "vis": "shown", "locked": false, "thread": .string(thread),
        ]
        let column = max(60, region.width - 56)
        func add(_ anchor: Anchor) -> OpBody { .objAdd(ObjectAdd(oid: oid, kind: "qa", rid: region.rid, anchor: anchor, size: [column, 0], z: ObjectFactory.topZ(region.objects), props: props)) }
        func flow(after bid: String?) -> [OpBody]? {
            guard let eid = region.eid else { return nil }
            // 要素に向けた問いも、置くのはいちばん外のブロックの後ろ。
            var top = bid
            while let b = top, let parent = region.block(b)?.parent { top = parent }
            let anchor: Anchor
            if let b = top ?? region.blocks.last(where: { $0.parent == nil })?.bid, let block = region.block(b) {
                anchor = Anchor(.block(rid: region.rid, eid: eid, bid: b, dx: 0, dy: block.frame.height, figure: nil))
            } else {
                anchor = strip
            }
            return [add(anchor), .edInsert(EditionInsert(rid: region.rid, eid: eid, iid: "i-" + RSID.random(8), after: top ?? region.blocks.last { $0.parent == nil }?.bid, kind: "qa", ref: oid, height: nil))]
        }
        // 版の無いリージョンでは、拾い帯に入れる（§4.11）。
        var strip: Anchor { Anchor(.region(rid: region.rid, band: .picks, x: 0, y: 0, eid: nil)) }

        switch targets.first {
        case .block(_, let bid, _)?: return flow(after: bid) ?? [add(strip)]
        case .figure(_, let bid?, _)?: return flow(after: bid) ?? [add(strip)]
        case .pick?: return [add(strip)]
        case .object(_, let oid)?:
            guard let frame = region.object(oid)?.frame else { return [add(strip)] }
            let card = RegionScene.Object(oid: oid, kind: "qa", frame: Rect2D(28, frame.maxY + 6, column, 40))
            return [add(SelectionTransform.objectAnchor(card, in: region))]
        case .figure(_, nil, _)?, .region?, nil: return flow(after: nil) ?? [add(strip)]
        }
    }

    public static func finish(_ oid: UUID, smd: String, cites: [String], model: String, xid: String, costUSD: Double?) -> OpBody {
        var set: JSONObject = ["props.a.state": "done", "props.a.smd": .string(smd), "props.a.model": .string(model), "props.a.xid": .string(xid), "props.cites": JSONValue(strings: cites)]
        if let costUSD { set["props.a.cost_usd"] = .double(costUSD) }
        return .objSet(oid: oid, set: set)
    }
    public static func set(_ oid: UUID, state: AskState) -> OpBody {
        .objSet(oid: oid, set: ["props.a.state": .string(state == .confirm ? "queued" : state.rawValue)])
    }
}
