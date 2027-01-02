import Foundation
import RKBible
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 組み終えたリージョン。
public struct ComposedRegion: Equatable, Sendable {
    public var scene: RegionScene
    public var planes: PlaneList
    /// 触れる所。後のものほど上
    public var hotspots: [Spot]
    /// 書いた順
    public var strokes: [PlacedStroke]
    /// 実体（inkc）がまだ届いていないストローク。描かずに待つ（§4.16）
    public var waiting: Set<UUID>
    /// ほかの版から導いたアンカー。自動のグループの op として書き足す（§4.16 の合流の 5）
    public var derived: [OpBody]
    public var title: String
    public var issues: [String]

    /// RSCanvas に渡す形
    public var stage: StageRegion { StageRegion(scene: scene, planes: planes, strokes: strokes) }

    public struct Spot: Equatable, Sendable {
        public var oid: UUID
        public var spot: Hotspot
    }
}

public struct ComposedSheet: Equatable, Sendable {
    public var scene = SheetScene()
    public var regions: [String: ComposedRegion] = [:]
    public init() {}
    public func region(_ rid: String) -> ComposedRegion? { regions[rid] }
    public var derived: [OpBody] { scene.regions.flatMap { regions[$0.rid]?.derived ?? [] } }
}

/// レイアウトの材料のうち、状態（`SheetState`）の外にあるもの。
public struct ComposerResources: Sendable {
    /// 版の中身
    public var docs: [String: PrintDoc] = [:]
    public var ink: [UUID: InkFacts] = [:]
    /// アセットの元の大きさ
    public var assetSizes: [String: Size] = [:]
    /// `kocr://…/fig/…`（実体固定の `#sha256=` 付きを含む）→ アセットの sha256
    public var figures: [String: String] = [:]
    public init() {}
}

/// 状態からリージョンを組む（§4.11）。副作用が無いので、裏のスレッドで動かせる。
public struct SheetComposer: Sendable {
    public var styles: Styles
    public var metrics: any TextMetrics
    public var width: Double
    public var showsControls: Bool
    /// カードの脚に、答えの費用を出すか（設定）
    public var showsCost = true

    public init(styles: Styles = .provisional, metrics: any TextMetrics = FixedMetrics(), width: Double = 595, showsControls: Bool = true) {
        self.styles = styles; self.metrics = metrics; self.width = width; self.showsControls = showsControls
    }

    private var column: Double { width - styles.page.marginLeft - styles.page.marginRight }
    var art: ObjectArt { ObjectArt(text: PrintTextLayouter(styles: styles, metrics: metrics), showsControls: showsControls, showsCost: showsCost) }

    /// - Parameters:
    ///   - only: 組み直すリージョン。nil なら全部。ほかは `previous` のものを使う
    ///   - editions: 現在の版の代わりに使う版（清書のプレビュー）
    public func compose(_ state: SheetState, _ resources: ComposerResources, only: Set<String>? = nil, previous: ComposedSheet = ComposedSheet()) -> ComposedSheet {
        // どのリージョンに何があるか。オブジェクトに付いたものは、付いている先のリージョンに入る。
        var objects: [String: [SheetObject]] = [:], strokes: [String: [Stroke]] = [:]
        for object in state.objects { if let e = state.effectiveAnchor(ofObject: object.oid) { objects[e.rid, default: []].append(object) } }
        for stroke in state.strokes { if let e = state.effectiveAnchor(ofStroke: stroke.sid) { strokes[e.rid, default: []].append(stroke) } }

        var sheet = ComposedSheet(), scenes: [RegionScene] = []
        for region in state.regions where !region.isHidden {
            if let only, !only.contains(region.rid), let old = previous.regions[region.rid] {
                sheet.regions[region.rid] = old
            } else {
                sheet.regions[region.rid] = compose(region, state, resources, objects[region.rid] ?? [], strokes[region.rid] ?? [])
            }
            scenes.append(sheet.regions[region.rid]!.scene)
        }
        sheet.scene = SheetScene(regions: scenes, width: width, gap: styles.region.gap)
        return sheet
    }

    /// 型の骨格を、`〈…〉` のまま組んだもの（§7.3 の候補カード、§7.6 の詳細）。図は同じ大きさの空枠にする。
    public func preview(_ skeleton: Skeleton) -> ComposedRegion {
        var sizes: [String: Size] = [:]
        let blocks = skeleton.blocks.enumerated().map { i, item in
            var b = item.block
            if b.meta.bid.isEmpty { b.meta.bid = "b\(i + 1)" }
            b.walk(sid: "s1") { for fig in $0.figs { sizes[fig] = Size(200, 130) } }
            return b
        }
        let layout = layoutDoc(PrintDoc(eid: "preview", rid: "preview", chapterID: nil, sections: [Section(sid: "s1", blocks: blocks)]), sizes)
        let frame = assembleRegion(RegionInput(rid: "preview", print: layout), styles: styles, width: width, metrics: metrics)
        let offset = Point2D(frame.print.x, frame.print.y)
        // 下の余白置き場と自由領域は、型の見た目ではないので落とす。
        let scene = RegionScene(rid: "preview", eid: nil, width: frame.width, height: frame.print.y + frame.print.h + 12, bands: [:], blocks: self.blocks(layout, at: offset))
        return ComposedRegion(scene: scene, planes: PrintArt(styles: styles).draw(layout, asset: { _ in nil }).offsetBy(offset), hotspots: [], strokes: [], waiting: [],
                              derived: [], title: "", issues: layout.issues.map(\.message))
    }

    // MARK: リージョン 1 つ

    private func compose(_ region: Region, _ state: SheetState, _ resources: ComposerResources, _ objects: [SheetObject], _ strokes: [Stroke]) -> ComposedRegion {
        var issues: [String] = []
        let doc = region.currentEdition.flatMap { resources.docs[$0] }
        if let eid = region.currentEdition, doc == nil { issues.append("版 \(eid) がまだ届いていない") }

        // 1. 流れに入るものの大きさを測る
        var pieces: [UUID: ObjectArt.Piece] = [:], sizes: [String: Size] = [:]
        for (sha, size) in resources.assetSizes { sizes["asset:" + sha] = size }
        for (uri, sha) in resources.figures { sizes[uri] = resources.assetSizes[sha] }
        for o in objects {
            let piece = art.draw(o, width: column)
            pieces[o.oid] = piece
            sizes["obj:" + o.oid.rsString] = o.asset.flatMap { resources.assetSizes[$0] }.map { cropped($0, o.crop) } ?? Size(piece.width, piece.height)
        }

        // 2. 印刷の流れ
        let inserts = state.inserts(in: region.rid).enumerated().compactMap { $1.typeset(order: $0) }
        let layout = doc.map { layoutDoc($0, sizes, inserts: inserts, overrides: state.overrides(of: $0.eid)) }
        issues += layout?.issues.filter { $0.severity == .error }.map(\.message) ?? []
        var flowing: [UUID: Rect] = [:], figures: Set<UUID> = []
        for f in layout?.inserts ?? [] { if let oid = objectID(f.ref) { flowing[oid] = f.frame } }
        for b in layout?.blocks ?? [] {
            guard let oid = objectID(b.figureRef) else { continue }
            if b.kind == "keep" { flowing[oid] = b.frame } else if let f = b.figure { flowing[oid] = f; figures.insert(oid) }
        }

        // 3. 拾い帯: 版に使われていない拾いと、行き場の無い問答・結論
        let strip = self.strip(objects.filter { flowing[$0.oid] == nil }, sizes, unused: Set(doc?.unused ?? []))

        // 4. 帯を積む。余白置き場と自由領域の大きさは中身で決まるので、置いてみてから、足りなければ積み直す
        let laps = Set(objects.compactMap(\.lap) + strokes.compactMap(\.lap)).count
        let commentary = objects.last { Commentary.isOne($0) }
        let head = region.title.map { Head(num: number(region), style: .boxed, text: Smd.escape($0)) }
        var input = RegionInput(rid: region.rid, head: head, laps: laps, hasAudio: commentary != nil, print: layout, picks: strip.map(\.item))
        var frame = assembleRegion(input, styles: styles, width: width, metrics: metrics)
        var placedAll = place(region.rid, state, resources, objects, strokes, layout, frame, flowing, pieces, strip)
        for _ in 0..<2 {
            let bottom = placedAll.freeBottom - frame.free.y, margin = placedAll.marginBottom - frame.margin.y
            guard bottom > input.freeExtent + 0.5 || margin > input.marginExtent + 0.5 else { break }
            input.freeExtent = max(input.freeExtent, bottom); input.marginExtent = max(input.marginExtent, margin)
            frame = assembleRegion(input, styles: styles, width: width, metrics: metrics)
            placedAll = place(region.rid, state, resources, objects, strokes, layout, frame, flowing, pieces, strip)
        }

        // 5. 描く一覧
        let print = PrintArt(styles: styles), offset = Point2D(frame.print.x, frame.print.y)
        let assetOf = { (ref: String) -> String? in
            if let oid = objectID(ref) { return objects.first { $0.oid == oid }?.asset ?? state.object(oid)?.asset }
            return resources.figures[ref]
        }
        var planes = layout.map { print.draw($0, asset: assetOf).offsetBy(offset) } ?? PlaneList()
        planes.glyph += print.spans(lines: frame.headLines, marks: frame.headMarks, emphasis: .heading)
        planes = planes + badges(frame, laps: Set(objects.compactMap(\.lap) + strokes.compactMap(\.lap)).sorted(), commentary: commentary.map { Commentary.isStale($0, now: region.currentEdition) })
        var spots: [ComposedRegion.Spot] = []
        if let commentary, let badge = frame.badges.last { spots.append(.init(oid: commentary.oid, spot: Hotspot(frame: Rect2D(badge), action: .play))) }
        for object in placedAll.scene.objects {
            guard let piece = placedAll.pieces[object.oid], !figures.contains(object.oid) else { continue }
            let moved = piece.offsetBy(object.frame.origin)
            planes = planes + moved.planes
            spots += moved.hotspots.map { .init(oid: object.oid, spot: $0) }
        }
        return ComposedRegion(scene: placedAll.scene, planes: planes, hotspots: spots, strokes: placedAll.strokes, waiting: placedAll.waiting,
                              derived: placedAll.derived, title: region.title ?? "", issues: issues)
    }

    func layoutDoc(_ doc: PrintDoc, _ sizes: [String: Size], inserts: [RKTypeset.Insert] = [], overrides: [String: JSONObject] = [:]) -> RegionLayout {
        RKTypeset.layout(doc, styles: styles, width: width, inserts: inserts,
                         overrides: overrides.sorted { $0.key < $1.key }.map { RKTypeset.Override(bid: $0.key, $0.value) },
                         resources: LayoutResources(sizes: sizes, metrics: metrics))
    }

    private func cropped(_ s: Size, _ crop: Rect2D?) -> Size { crop.map { Size(s.w * $0.width, s.h * $0.height) } ?? s }

    /// 章の番号（`ch03` → 3）。章でなければ付けない。
    private func number(_ region: Region) -> String? {
        guard region.kind == "chapter", let digits = region.chapterID?.filter(\.isNumber), let n = Int(digits) else { return nil }
        return String(n)
    }

    struct StripItem { var item: PickItem; var object: SheetObject }

    private func strip(_ objects: [SheetObject], _ sizes: [String: Size], unused: Set<String>) -> [StripItem] {
        func isInStrip(_ o: SheetObject) -> Bool {
            guard case .region(_, .picks?, _, _, _)? = o.anchors.first?.anchor.target else { return false }
            return true
        }
        func visible(_ o: SheetObject) -> Bool {
            switch o.objectKind {
            case .pick: return o.text("state") != "woven" || unused.contains("pick:" + o.oid.rsString)
            case .qa: return o.text("vis") != "woven" && o.text("vis") != "hidden" && isInStrip(o)
            case .concl: return o.text("state") != "woven" && isInStrip(o)
            default: return false
            }
        }
        let shown = objects.filter(visible)
        /// カードの対象の拾い（あれば、その直後に置く）
        func target(_ o: SheetObject) -> UUID? {
            let refs = (o.prop("targets")?.arrayValue ?? []).compactMap { $0["ref"]?.stringValue } + [o.text("target")]
            return refs.lazy.compactMap { ref in ref.range(of: "/o/", options: .backwards).flatMap { UUID(rsString: String(ref[$0.upperBound...])) } }.first
        }
        func make(_ o: SheetObject) -> StripItem {
            let oid = o.oid.rsString, size = sizes["obj:" + oid]
            guard o.objectKind == .pick else { return StripItem(item: PickItem(oid, .card, size: size), object: o) }
            let kind = PickItem.Kind(rawValue: o.text("pk")) ?? .passage
            let figure = kind == .figure ? o.prop("fig")?.stringValue ?? o.text("src") : nil
            let stamped = o.prop("fsha")?.stringValue
            let exactSize = stamped.flatMap { sizes["asset:" + $0] } ?? figure.flatMap { sizes[$0] }
            return StripItem(item: PickItem(oid, kind == .card ? .passage : kind, text: o.text("text"), size: exactSize), object: o)
        }
        let picks = shown.filter { $0.objectKind == .pick }, cards = shown.filter { $0.objectKind != .pick }
        let ids = Set(picks.map(\.oid))
        var out: [StripItem] = []
        for p in picks { out.append(make(p)); out += cards.filter { target($0) == p.oid }.map(make) }
        return out + cards.filter { target($0).map { !ids.contains($0) } ?? true }.map(make)
    }

    // MARK: 置く

    struct PlacedAll {
        var scene: RegionScene
        var pieces: [UUID: ObjectArt.Piece]
        var strokes: [PlacedStroke] = []
        var waiting: Set<UUID> = []
        var derived: [OpBody] = []
        var freeBottom = 0.0
        var marginBottom = 0.0
    }

    func place(
        _ rid: String, _ state: SheetState, _ resources: ComposerResources, _ objects: [SheetObject], _ strokes: [Stroke], _ layout: RegionLayout?,
        _ frame: RegionFrame, _ flowing: [UUID: Rect], _ pieces: [UUID: ObjectArt.Piece], _ strip: [StripItem]
    ) -> PlacedAll {
        let eid = layout?.eid
        var scene = RegionScene(
            rid: rid, eid: eid, width: frame.width, height: frame.height,
            bands: [.head: Rect2D(frame.head), .picks: Rect2D(frame.picks), .margin: Rect2D(frame.margin), .free: Rect2D(frame.free)],
            blocks: layout.map { blocks($0, at: Point2D(frame.print.x, frame.print.y)) } ?? [])
        var out = PlacedAll(scene: scene, pieces: pieces)
        var found: [UUID: Rect2D] = [:]

        // 流れの中のもの
        for (oid, r) in flowing { found[oid] = Rect2D(r).offsetBy(Point2D(frame.print.x, frame.print.y)) }
        for (item, f) in zip(strip, frame.pickFrames) {
            found[item.object.oid] = Rect2D(f.frame)
            if item.object.objectKind == .pick { out.pieces[item.object.oid] = pickPiece(item, f, resources) }
        }

        // ほかの版に付いているものを、今の版に移す（§7.7）
        var moved: [RKTypeset.AnchoredItem.ID: RSFormat.Anchor] = [:]
        reanchor(state, resources, objects.filter { found[$0.oid] == nil }, strokes, to: layout, &moved, &out.derived)

        // 自由に置いたもの。オブジェクトに付いたオブジェクトは、付き先が決まってから
        var marginY = frame.margin.y
        func park(_ height: Double) -> Point2D { defer { marginY += height + 6 }; return Point2D(frame.margin.x + styles.page.marginLeft, marginY) }
        var rest = objects.filter { o in found[o.oid] == nil && !isHidden(o) }
        func sync() {
            scene.objects = objects.compactMap { o in found[o.oid].map { .init(oid: o.oid, kind: o.kind, frame: $0, rotation: o.rotation, z: o.z) } }
        }
        func resolve(_ anchor: RSFormat.Anchor) -> Placed? { Placement.resolve(anchor, SheetScene(regions: [scene], width: width)) }
        sync()
        while !rest.isEmpty {
            var next: [SheetObject] = []
            for o in rest {
                let piece = pieces[o.oid]
                let anchor: RSFormat.Anchor? = switch state.effectiveAnchor(ofObject: o.oid, isResolvable: { a in
                    // まだ置いていないオブジェクトに付いたものは、後の周で決まるので、解けるものとして扱う。
                    if case .object(let target, _, _, _) = a.target { return found[target] != nil || rest.contains { $0.oid == target } }
                    return resolve(a) != nil
                }) {
                case .use(let a, _): a
                case .reanchor(let a, _, let to): moved[.object(o.oid.rsString)] ?? (to == nil ? nil : a)
                case .margin, nil: nil
                }
                if let anchor, case .object(let target, _, _, _) = anchor.target, found[target] == nil { next.append(o); continue }
                let origin = anchor.flatMap(resolve)?.origin ?? park(piece?.height ?? 0)
                found[o.oid] = Rect2D(origin.x, origin.y, piece?.width ?? 0, piece?.height ?? 0)
            }
            sync()
            if next.count == rest.count {
                // 互いに付き合っているもの（起きないはずだが、同期で起きうる）は、余白置き場に出す。
                for o in next { let p = park(pieces[o.oid]?.height ?? 0); found[o.oid] = Rect2D(p.x, p.y, pieces[o.oid]?.width ?? 0, pieces[o.oid]?.height ?? 0) }
                sync(); break
            }
            rest = next
        }
        scene.objects.sort { $0.z != $1.z ? $0.z.utf8.lexicographicallyPrecedes($1.z.utf8) : $0.oid.uuidString < $1.oid.uuidString }

        // 手書き
        let frames = SheetScene(regions: [scene], width: width)
        for s in strokes {
            guard let facts = resources.ink[s.sid] else { out.waiting.insert(s.sid); continue }
            let m = s.transform ?? facts.xf
            let anchor: RSFormat.Anchor? = switch state.effectiveAnchor(ofStroke: s.sid, isResolvable: { Placement.resolve($0, frames) != nil }) {
            case .use(let a, _): a
            case .reanchor(let a, _, let to): moved[.stroke(s.sid.rsString)] ?? (to == nil ? nil : a)
            case .margin, nil: nil
            }
            let local = Affine2D(linear: m, translation: .zero).bounds(of: Rect2D(0, 0, facts.width, facts.height))
            let resolved = anchor.flatMap { Placement.resolve($0, frames) }
            let placed = resolved ?? Placed(rid: rid, origin: park(local.height) - local.origin, scale: 1)
            out.strokes.append(PlacedStroke(
                sid: s.sid, inkType: s.inkType ?? facts.inkType, color: s.color, anchor: resolved == nil ? nil : anchor, placed: placed, m: m,
                bounds: placed.transform(m).bounds(of: Rect2D(0, 0, facts.width, facts.height)), tags: s.tags, createdAt: s.createdAt))
        }

        // 帯の要る高さ。余白置き場に置いたものは余白の帯、ほかは自由領域の下の端を決める。
        let margin = Set(objects.filter { isInMargin($0.anchors, eid) }.map(\.oid))
        for o in scene.objects {
            if margin.contains(o.oid) { out.marginBottom = max(out.marginBottom, o.bounds.maxY) } else { out.freeBottom = max(out.freeBottom, o.bounds.maxY) }
        }
        for (s, p) in zip(strokes.filter { resources.ink[$0.sid] != nil }, out.strokes) {
            if p.anchor == nil || isInMargin(s.anchors, eid) || isMargin(p.anchor) { out.marginBottom = max(out.marginBottom, p.bounds.maxY) } else { out.freeBottom = max(out.freeBottom, p.bounds.maxY) }
        }
        if marginY > frame.margin.y { out.marginBottom = max(out.marginBottom, marginY) }
        out.scene = scene
        return out
    }

    private func isMargin(_ a: RSFormat.Anchor?) -> Bool { if case .region(_, .margin?, _, _, _)? = a?.target { true } else { false } }
    private func isInMargin(_ versions: [AnchorVersion], _ eid: String?) -> Bool { isMargin(versions.first { $0.eid == eid }?.anchor) }

    private func isHidden(_ o: SheetObject) -> Bool {
        switch o.objectKind {
        case .pick: true  // 拾い帯に出ていない拾いは、版に使われたもの
        case .qa: o.text("vis") == "woven" || o.text("vis") == "hidden"
        case .concl: o.text("state") == "woven"
        case .audio: Commentary.isOne(o)  // 見出し帯の印で出す
        default: false
        }
    }

    private func blocks(_ layout: RegionLayout, at offset: Point2D) -> [RegionScene.Block] {
        layout.blocks.map { b in
            RegionScene.Block(
                bid: b.bid, kind: b.kind, parent: b.parent, frame: Rect2D(b.frame).offsetBy(offset), figure: b.figure.map { Rect2D($0).offsetBy(offset) }, text: b.text,
                lines: b.lines.map { l in
                    let cells = l.runs.flatMap { r -> [RegionScene.Cell] in
                        guard r.end > r.start else { return [] }
                        guard !r.starts.isEmpty else { return [.init(index: r.start, end: r.end, x: r.x + offset.x, width: r.width)] }
                        return r.starts.indices.map { n in
                            let isLast = n + 1 == r.starts.count, right = isLast ? r.width : r.offsets[n + 1]
                            return .init(index: r.starts[n], end: isLast ? r.end : r.starts[n + 1], x: r.x + r.offsets[n] + offset.x, width: right - r.offsets[n])
                        }
                    }
                    return RegionScene.Line(frame: Rect2D(l.frame).offsetBy(offset), cells: cells)
                })
        }
    }

    /// 拾い帯の 1 枚。文字は帯の組み立てで決まった場所に置く。
    private func pickPiece(_ item: StripItem, _ f: PickFrame, _ resources: ComposerResources) -> ObjectArt.Piece {
        let box = Rect2D(0, 0, f.frame.w, f.frame.h), back = Point2D(-f.frame.x, -f.frame.y)
        var planes = PlaneList()
        if item.item.kind == .figure {
            let uri = item.object.prop("fig")?.stringValue ?? item.object.text("src")
            let textTop = f.lines.first.map { $0.frame.y - f.frame.y - styles.figure.captionGap } ?? box.height
            let picture = Rect2D(0, 0, box.width, textTop)
            let sha = item.object.prop("fsha")?.stringValue ?? resources.figures[uri]
            planes.under.append(sha.map { .image(asset: $0, picture, crop: nil, rotation: 0) } ?? .fill(picture, radius: 2, .placeholder))
        } else {
            planes.under.append(.fill(box, radius: 4, .pickFill))
        }
        planes.glyph = PrintArt(styles: styles).spans(lines: f.lines, marks: [], emphasis: item.item.kind == .term ? .keyword : .body).map { $0.offsetBy(back) }
        if let b = f.badge, let lap = item.object.lap { planes.glyph.append(mark(LapMark.text(lap), in: Rect2D(b).offsetBy(back))) }
        return ObjectArt.Piece(width: box.width, height: box.height, planes: planes)
    }

    private func mark(_ text: String, in box: Rect2D, _ paint: Paint = .secondary) -> DisplayItem {
        let size = box.height * 0.85
        return .glyphs(GlyphSpan(text: text, origin: Point2D(box.x + (box.width - size) / 2, box.maxY - box.height * 0.2), width: size, size: size, paint: paint))
    }

    /// - Parameter commentary: 音声解説があれば、前の版のものか。前の版のものは、枠を点線にする
    private func badges(_ frame: RegionFrame, laps: [Int], commentary isStale: Bool?) -> PlaneList {
        var glyph = zip(frame.badges, laps).map { mark(LapMark.text($1), in: Rect2D($0)) }
        if let isStale, let box = frame.badges.last.map({ Rect2D($0) }) {
            glyph += [mark("♪", in: box, isStale ? .secondary : .link), .stroke(box, radius: 3, width: 0.75, dash: isStale ? [2, 2] : [], isStale ? .secondary : .link)]
        }
        return PlaneList(glyph: glyph)
    }

    // MARK: 付け替え

    /// 有効なアンカーがほかの版に付いているものを、版ごとにまとめて `RKTypeset.reanchor` に渡す。
    private func reanchor(
        _ state: SheetState, _ resources: ComposerResources, _ objects: [SheetObject], _ strokes: [Stroke], to new: RegionLayout?,
        _ moved: inout [RKTypeset.AnchoredItem.ID: RSFormat.Anchor], _ derived: inout [OpBody]
    ) {
        guard let new, let newDoc = resources.docs[new.eid] else { return }
        var byEdition: [String: [RKTypeset.AnchoredItem]] = [:]
        func collect(_ e: EffectiveAnchor?, _ make: (RKTypeset.Anchor) -> RKTypeset.AnchoredItem?) {
            guard case .reanchor(let from, _, _?)? = e, let eid = from.eid, let a = from.typeset, let item = make(a) else { return }
            byEdition[eid, default: []].append(item)
        }
        for s in strokes {
            guard let ink = resources.ink[s.sid] else { continue }
            let b = Affine2D(linear: s.transform ?? ink.xf, translation: .zero).bounds(of: Rect2D(0, 0, ink.width, ink.height))
            collect(state.effectiveAnchor(ofStroke: s.sid)) { .init(.stroke(s.sid.rsString), $0, start: ink.start, end: ink.end, bounds: Rect(b.x, b.y, b.width, b.height)) }
        }
        for o in objects {
            collect(state.effectiveAnchor(ofObject: o.oid)) { .init(.object(o.oid.rsString), $0, bounds: Rect(0, 0, o.size.first ?? 0, o.size.last ?? 0)) }
        }
        for (eid, items) in byEdition.sorted(by: { $0.key < $1.key }) {
            guard let oldDoc = resources.docs[eid] else { continue }  // 前の版がまだ届いていない。届いたら、もう一度組む
            let old = layoutDoc(oldDoc, resources.sizes(objects: objects))
            let result = RKTypeset.reanchor(items, oldLayout: old, newLayout: new, lineage: Lineage(old: oldDoc, new: newDoc))
            for op in result.ops {
                switch op {
                case .inkAnchor(let list):
                    let anchors = list.compactMap { i -> StrokeAnchor? in
                        guard let sid = UUID(rsString: i.sid), let a = try? RSFormat.Anchor(i.anchor) else { return nil }
                        moved[.stroke(i.sid)] = a
                        return StrokeAnchor(sid: sid, anchor: a)
                    }
                    if !anchors.isEmpty { derived.append(.inkAnchor(items: anchors)) }
                case .objSet(let oid, let anchor):
                    guard let id = UUID(rsString: oid), let a = try? RSFormat.Anchor(anchor) else { continue }
                    moved[.object(oid)] = a
                    derived.append(.objSet(oid: id, set: ["anchor": a.json]))
                }
            }
        }
    }
}

extension ComposerResources {
    /// 前の版を組み直すときの寸法。付け替えはブロックからの相対の位置だけを使うので、カードの高さは要らない。
    func sizes(objects: [SheetObject]) -> [String: Size] {
        var out: [String: Size] = [:]
        for (uri, sha) in figures { out[uri] = assetSizes[sha] }
        for o in objects { out["obj:" + o.oid.rsString] = o.asset.flatMap { assetSizes[$0] } }
        return out
    }
}
