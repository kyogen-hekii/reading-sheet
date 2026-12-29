import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 実機のスパイクの結果で切り替える所を、1 か所に集めたもの（§12.2）。
public struct CanvasPlan: Sendable {
    /// S1 (a): PKStroke の `id` を sid として使えるか
    public var identity = StrokeIdentity.stableID
    /// S1 (b): 部分消去に PencilKit の消去パスを使うか
    public var erase = EraseStrategy.pencilKitPath
    /// S2: スクロールとズームの間も、キャンバスをそのまま動かすか
    public var motion = StageMotion.live
    /// S10: キャンバスの枚数
    public var limits = RegionVirtualizer.Limits.standard
    public init() {}
    public static let standard = CanvasPlan()
    /// どれも不合格だったときの代わり
    public static let fallback: CanvasPlan = {
        var p = CanvasPlan()
        p.identity = .fingerprint; p.erase = .splitOnLift; p.motion = .snapshotWhileMoving; p.limits = .reduced
        return p
    }()
}

/// ステージとシートの間を受け持つ（§3.4 の RSCanvas の表）。
///
/// シートの中身は `apply` で受け取り、手書きと操作は `onLocalChange` で op にして返す。op をログに書くのは呼ぶ側の仕事。
@MainActor public final class CanvasController {
    public let stage: SheetStageView
    public let plan: CanvasPlan

    /// 書いた・消した・動かした。1 回の呼び出しが 1 つの undo グループになる。
    public var onLocalChange: ([OpBody], [StrokeRecord]) -> Void = { _, _ in }
    /// ストロークの実体を引く
    public var record: (UUID) -> StrokeRecord? = { _ in nil }
    public var onSelection: (Selection) -> Void = { _ in }
    /// 投げ縄で囲み終えた（シートの座標）。`onSelection` より先に呼ぶ
    public var onLasso: ([Point2D]) -> Void = { _ in }
    public var onViewport: (StageViewport) -> Void = { _ in }
    /// ペンが触れた・離れた
    public var onPencil: (Bool) -> Void = { _ in }
    /// 指でタップした（リージョンと、その中の座標）
    public var onTap: (String, Point2D) -> Void = { _, _ in }
    /// 録音中の指さし。印の番号と場所、または囲んだ線
    public var onPoint: (Int, String, Point2D) -> Void = { _, _, _ in }
    public var onCircle: (String, [Point2D]) -> Void = { _, _ in }
    /// 消しゴムを離した（自動で前の道具に戻すとき）
    public var onEraserLift: () -> Void = {}

    public private(set) var scene = SheetScene()
    public private(set) var regions: [String: StageRegion] = [:]
    public private(set) var tool = ToolState()
    public private(set) var selection = Selection()
    public var renderer: PlaneRenderer { didSet { redrawPlanes() } }

    private struct Planes { var under: PlaneView; var glyph: PlaneView; var overlay: PlaneView; var marker: UIView; var pen: UIView }
    private var planes: [String: Planes] = [:]
    private var pens: [RegionCanvas] = []
    private var markers: [RegionCanvas] = []
    private var residency = RegionVirtualizer.Plan()
    private let snapshots = InkSnapshots()
    private var isMoving = false
    private var isSemantic = false
    private var markerGroups = MarkerGroups()
    private var previous: WriteAnchor.Previous?

    // 道具ごとの途中の状態
    private var path: [Point2D] = []
    private var erasing: [ObjectIdentifier: EraseSession] = [:]
    private var erasedTapes: Set<UUID> = []
    private var hold = HoldDetector()
    private var holdTimer: Task<Void, Never>?
    private var holdPoints: [Point2D] = []
    private let laser = CAShapeLayer(), trace = CAShapeLayer()
    private var pointMarks = 0
    public let selectionView = SelectionView()
    private let markView = UIView()
    private var marked: (rid: String, frame: Rect2D)?
    private let aimView = UIView(), glow = CAShapeLayer()
    private var lit: Set<UUID> = []
    /// ズームウィンドウが映している所（シートの座標）。枠を付ける
    public var aim: Rect2D? { didSet { showMark() } }

    public init(stage: SheetStageView, renderer: PlaneRenderer, plan: CanvasPlan = .standard) {
        self.stage = stage; self.renderer = renderer; self.plan = plan
        for _ in 0..<max(1, plan.limits.active) { pens.append(makeCanvas(isMarker: false)); markers.append(makeCanvas(isMarker: true)) }
        for l in [laser, trace] { l.fillColor = nil; l.lineCap = .round; l.lineJoin = .round; stage.tools.layer.addSublayer(l) }
        laser.strokeColor = CGColor(srgbRed: 1, green: 0.15, blue: 0.1, alpha: 0.85); laser.lineWidth = 5
        trace.strokeColor = CGColor(srgbRed: 0.1, green: 0.45, blue: 1, alpha: 0.9); trace.lineWidth = 1.5; trace.lineDashPattern = [5, 4]
        stage.tools.addSubview(selectionView)
        selectionView.isHidden = true
        markView.isHidden = true; markView.isUserInteractionEnabled = false
        markView.layer.borderColor = UIColor.systemBlue.cgColor; markView.layer.borderWidth = 1.5; markView.layer.cornerRadius = 4
        stage.tools.addSubview(markView)
        aimView.isHidden = true; aimView.isUserInteractionEnabled = false
        aimView.layer.borderColor = UIColor.systemBlue.cgColor; aimView.layer.borderWidth = 1
        aimView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.06)
        stage.tools.addSubview(aimView)
        glow.fillColor = nil; glow.strokeColor = UIColor.systemYellow.withAlphaComponent(0.55).cgColor; glow.lineCap = .round; glow.lineJoin = .round
        stage.tools.layer.addSublayer(glow)
        connect()
    }

    private func makeCanvas(isMarker: Bool) -> RegionCanvas {
        let c = RegionCanvas(isMarker: isMarker, identity: plan.identity)
        c.view.isHidden = true
        c.onWrite = { [weak self] canvas, strokes in self?.written(strokes, on: canvas) ?? [] }
        c.onRestore = { [weak self] canvas in if let rid = canvas.rid { self?.fill(canvas, rid) } }
        c.onTouch = { [weak self] _, isDown in self?.onPencil(isDown) }
        // 書いている間は、線の下のキャンバスが入れ替わらないようにしている。済んだら、割り当てを決め直す。
        c.onSettled = { [weak self] _ in self?.refresh() }
        let watch = PencilTracker()
        watch.isPassive = true
        watch.onBegin = { [weak self, weak c] s in if let c { self?.holdBegan(c, s) } }
        watch.onMove = { [weak self, weak c] s in if let c { self?.holdMoved(c, s) } }
        watch.onEnd = { [weak self] _ in self?.holdEnded() }
        c.view.addGestureRecognizer(watch)
        (isMarker ? stage.markerCanvases : stage.penCanvases).addSubview(c.view)
        return c
    }

    private func connect() {
        stage.onViewport = { [weak self] v in self?.moved(v) }
        stage.onMotion = { [weak self] on in self?.motion(on) }
        stage.doubleTap.onFire { [weak self] g in
            guard let self, g.state == .ended else { return }
            self.stage.zoom(to: self.stage.zoom.toggled(from: self.stage.viewport.scale), anchor: g.location(in: self.stage))
        }
        stage.tap.onFire { [weak self] g in
            guard let self, g.state == .ended else { return }
            let p = g.location(in: self.stage).core
            if self.tool.mode == .pointing { return self.point(at: p) }
            if let hit = self.scene.locate(self.stage.viewport.toSheet(p)) { self.onTap(hit.region.rid, hit.local) }
        }
        let t = stage.tracker
        t.onBegin = { [weak self] s in self?.trackBegan(s.point.core) }
        t.onMove = { [weak self] s in self?.trackMoved(s.map(\.point.core)) }
        t.onEnd = { [weak self] ok in self?.trackEnded(ok) }
        selectionView.onTransform = { [weak self] affine in self?.transformSelection(affine) }
        selectionView.onDrag = { [weak self] on in self?.lift(on) }
    }

    // MARK: 中身を受け取る

    /// 組み直した結果を反映する。Pencil が触れているキャンバスは、離れてから入れ替わる。
    public func apply(_ scene: SheetScene, _ regions: [String: StageRegion]) {
        // 見ている所が跳ばないように、画面の中央にあるリージョンの位置を保つ。
        // 書いている間は、書いているリージョンを保つ。端の近くに書くとリージョンが伸びるので、中央を保つと、1 画ごとに書いている所が動いてしまう。
        let seen = stage.viewport.visible
        let writing = previous.flatMap { p -> String? in
            guard Date().timeIntervalSince1970 - p.end < 5, let n = self.scene.regions.firstIndex(where: { $0.rid == p.rid }) else { return nil }
            return self.scene.tops[n] < seen.maxY && self.scene.tops[n] + self.scene.regions[n].height > seen.y ? p.rid : nil
        }
        let hold = writing ?? self.scene.region(atY: seen.center.y)?.rid
        let shift = hold.flatMap { rid in self.scene.top(of: rid).flatMap { old in scene.top(of: rid).map { $0 - old } } } ?? 0
        let before = self.regions
        self.scene = scene; self.regions = regions
        for (rid, r) in regions where before[rid]?.strokes != r.strokes { snapshots.invalidate(rid) }
        for rid in planes.keys where regions[rid] == nil { drop(rid) }
        stage.setContent(width: scene.width, height: scene.height, shift: shift)
        refresh()
        for c in pens + markers { if let rid = c.rid { fill(c, rid) } }
        selection.strokeIDs.formIntersection(regions.values.flatMap { $0.strokes.map(\.sid) })
        selection.objectIDs.formIntersection(regions.values.flatMap { $0.scene.objects.map(\.oid) })
        showSelection()
        showMark()
    }

    /// 絵が届いた（取り寄せ・読み込みが済んだ）。
    public func imagesArrived() { for p in planes.values { p.under.plane.imagesArrived() } }

    /// メモリの警告: キャンバスの割り当て以外の、作り直せるものを捨てる。
    public func releaseMemory() {
        snapshots.removeAll()
        for rid in planes.keys where !residency.visible.contains(rid) { drop(rid) }
    }

    private func fill(_ c: RegionCanvas, _ rid: String) {
        guard let region = regions[rid] else { return c.release() }
        let hidden = selectionView.isDragging ? selection.strokeIDs : []
        c.show(region.strokes(marker: c.isMarker).filter { !hidden.contains($0.sid) }, rid: rid, record: record)
    }

    // MARK: 割り当て（仮想化）

    /// キャンバスを割り当てるリージョンを決め直す。op は生まない（§3.4）。
    private func refresh() {
        let v = stage.viewport
        guard v.width > 0 else { return }
        let touching = Set((pens + markers).filter(\.isBusy).compactMap(\.rid))
        residency = RegionVirtualizer(limits: plan.limits).plan(scene, viewport: v.visible, current: pens.compactMap(\.rid), pinned: touching)
        setActive(residency.active)

        let wanted = Set(residency.visible).union(residency.standby).union(residency.active)
        for rid in planes.keys where !wanted.contains(rid) { drop(rid) }
        let semantic = stage.zoom.usesSemanticZoom(v.scale)
        if semantic != isSemantic { isSemantic = semantic; redrawPlanes() }
        for rid in wanted { showPlanes(rid) }
        for rid in residency.visible { showCopies(rid) }
    }

    /// キャンバスを割り当てるリージョンを切り替える。
    public func setActive(_ rids: [String]) {
        assign(&pens, rids)
        assign(&markers, tool.needsMarkerCanvas ? rids : [])
        for c in pens { c.view.isUserInteractionEnabled = !(tool.inking?.isMarker ?? false) }
        for c in pens + markers where c.rid != nil { place(c) }
    }

    private func assign(_ canvases: inout [RegionCanvas], _ rids: [String]) {
        for c in canvases where !c.isBusy { if let rid = c.rid, !rids.contains(rid) { c.release() } }
        for rid in rids.prefix(canvases.count) where !canvases.contains(where: { $0.rid == rid }) {
            guard let free = canvases.first(where: { $0.rid == nil }) else { break }
            free.view.tool = pencilTool
            free.view.isRulerActive = tool.isRulerActive
            fill(free, rid)
            free.view.isHidden = false
        }
    }

    private func place(_ c: RegionCanvas) {
        guard let rid = c.rid, let top = scene.top(of: rid) else { return }
        let v = stage.viewport
        if c.view.frame != stage.bounds { c.view.frame = stage.bounds }
        c.follow(v, top: top)
        // 重なっているキャンバスの境目は、割り当て中のリージョンの真ん中にする。割り当ての無いリージョンに書いた線は、いちばん近いキャンバスが受ける。
        let tops = residency.active.compactMap { r in scene.top(of: r).map { (r, $0) } }.sorted { $0.1 < $1.1 }
        let n = tops.firstIndex { $0.0 == rid } ?? 0
        // 端は「十分に遠い所」にする。最大の数を使うと、高さを足したときに桁が落ちて、範囲が画面の外へ行く。
        let far: CGFloat = 1e9
        let from = n == 0 ? -far : CGFloat(v.toView(Point2D(0, top - scene.gap / 2)).y)
        let to = n + 1 >= tops.count ? far : CGFloat(v.toView(Point2D(0, tops[n + 1].1 - scene.gap / 2)).y)
        c.view.catchArea = CGRect(x: -10_000, y: from, width: 100_000, height: max(0, to - from))
    }

    private func moved(_ v: StageViewport) {
        for c in pens + markers where c.rid != nil && !c.view.isHidden { place(c) }
        showSelection()
        showMark()
        refresh()
        onViewport(v)
    }

    private func motion(_ on: Bool) {
        isMoving = on
        guard plan.motion == .snapshotWhileMoving else { return }
        // S2 が不合格のときの代わり: 動かしている間は写しに切り替え、止まったら戻す。
        for c in pens + markers where c.rid != nil { c.view.isHidden = on; if !on { place(c) } }
        for rid in residency.visible { showCopies(rid) }
    }

    // MARK: 層 1・3・5 と写し

    private func showPlanes(_ rid: String) {
        guard let region = regions[rid], let top = scene.top(of: rid) else { return }
        let p = planes[rid] ?? {
            let new = Planes(under: PlaneView(), glyph: PlaneView(), overlay: PlaneView(), marker: UIView(), pen: UIView())
            stage.under.addSubview(new.under); stage.glyph.addSubview(new.glyph); stage.overlay.addSubview(new.overlay)
            stage.markerCopies.addSubview(new.marker); stage.penCopies.addSubview(new.pen)
            planes[rid] = new
            return new
        }()
        let frame = CGRect(x: 0, y: top, width: region.scene.width, height: region.scene.height)
        for view in [p.under, p.glyph, p.overlay, p.marker, p.pen] where view.frame != frame { view.frame = frame }
        p.under.plane.show(region.planes.under, renderer: renderer)
        p.glyph.plane.show(isSemantic ? SemanticZoom.reduce(region.planes.glyph, scale: stage.viewport.scale) : region.planes.glyph, renderer: renderer)
        // 赤ペン（校正）には、破線の縁取りを付ける（§3.6）。
        let akapen = region.strokes.filter { $0.tags.contains("akapen") && !$0.isHidden }.map {
            DisplayItem.stroke($0.bounds.insetBy(-3), radius: 3, width: 0.6, dash: [3, 2], .accent)
        }
        p.overlay.plane.show(region.planes.overlay + akapen, renderer: renderer)
    }

    private func redrawPlanes() {
        stage.setTone(renderer.tone)
        for rid in planes.keys { showPlanes(rid); showCopies(rid) }
        for c in pens + markers { c.view.overrideUserInterfaceStyle = renderer.tone == .dark ? .dark : .light }
    }

    private func drop(_ rid: String) {
        guard let p = planes.removeValue(forKey: rid) else { return }
        for v in [p.under, p.glyph, p.overlay, p.marker, p.pen] { v.removeFromSuperview() }
    }

    /// キャンバスの無い層を、写しで埋める。
    private func showCopies(_ rid: String) {
        guard let p = planes[rid], let region = regions[rid] else { return }
        let hidesCanvas = isMoving && plan.motion == .snapshotWhileMoving
        for (view, isMarker) in [(p.marker, true), (p.pen, false)] {
            let canvas = (isMarker ? markers : pens).first { $0.rid == rid }
            view.isHidden = canvas != nil && !hidesCanvas
            guard !view.isHidden else { continue }
            let strokes = region.strokes(marker: isMarker)
            let top = scene.top(of: rid) ?? 0, seen = stage.viewport.visible
            // 線は、題名の横のようにリージョンの外へはみ出していることがある。線のある所まで写す。
            let ink = strokes.reduce(Rect2D(0, 0, region.scene.width, region.scene.height)) { $0.union($1.bounds.insetBy(-24)) }
            let row = { (y: Double) in Int((min(max(y, ink.y), ink.maxY) / InkSnapshots.rowHeight).rounded(.down)) }
            let rows = row(seen.y - top)...max(row(seen.y - top), row(seen.maxY - top))
            for case let old as InkTile in view.subviews where !rows.contains(old.tag) { old.removeFromSuperview() }
            guard !strokes.isEmpty else { for v in view.subviews { v.removeFromSuperview() }; continue }
            // 倍率は 1.25 倍刻みに丸める。ピンチのたびに作り直さないため。
            let scale = Int((pow(1.25, (log(stage.viewport.scale * Double(stage.traitCollection.displayScale)) / log(1.25)).rounded(.up)) * 100).rounded())
            for row in rows {
                let rect = CGRect(x: ink.x, y: Double(row) * InkSnapshots.rowHeight, width: ink.width, height: InkSnapshots.rowHeight)
                let key = InkSnapshots.Key(rid: rid, isMarker: isMarker, row: row, scale: scale, isDark: renderer.tone == .dark), name = snapshots.name(key, rect: rect)
                let tile = view.subviews.compactMap { $0 as? InkTile }.first { $0.tag == row } ?? {
                    let t = InkTile(frame: rect)
                    t.tag = row; view.addSubview(t)
                    return t
                }()
                guard tile.shown != name else { continue }
                let put = { @MainActor [weak tile] (image: UIImage) in
                    tile?.image = image; tile?.frame = rect; tile?.shown = name
                }
                let image = snapshots.image(key, rect: rect, drawing: { [weak self] in
                    PKDrawing(strokes: strokes.compactMap { s in self?.record(s.sid).map { StrokeBridge.stroke($0, s) } })
                }, ready: put)
                if let image { put(image) }
            }
        }
    }

    // MARK: 道具

    private var pencilTool: PKTool { StrokeBridge.tool(tool.inking ?? tool.pen) }

    public func setTool(_ next: ToolState) {
        let changed = tool.needsMarkerCanvas != next.needsMarkerCanvas || (tool.inking?.isMarker != next.inking?.isMarker)
        if tool.mode == .pointing, next.mode != .pointing { clearPointing() }
        if next.mode != .lasso, tool.mode == .lasso { select(Selection()) }
        tool = next
        for c in pens + markers {
            c.view.tool = pencilTool
            c.view.isRulerActive = next.isRulerActive
            c.view.isDrawingEnabled = !next.isTrackedByStage && !isReadOnly
        }
        stage.tracker.isEnabled = next.isTrackedByStage && !isReadOnly
        if changed { refresh() }
    }

    /// 表示のロック（§5.9）。
    public var isReadOnly = false { didSet { setTool(tool) } }
    /// 指でも書けるようにする（Pencil の無いとき。設定）
    public var allowsFingerDrawing = false {
        didSet {
            for c in pens + markers {
                c.view.drawingPolicy = allowsFingerDrawing ? .anyInput : .pencilOnly
                for case let watch as PencilTracker in c.view.gestureRecognizers ?? [] { watch.allowsFinger = allowsFingerDrawing }
            }
            stage.tracker.allowsFinger = allowsFingerDrawing
            // 1 本指は書くのに使うので、スクロールは 2 本指にする。
            stage.scrollsWithTwoFingers = allowsFingerDrawing
        }
    }

    // MARK: 書いた線 → op（§3.6 の差分の検出、§4.8 の付き先）

    func written(_ strokes: [PKStroke], on c: RegionCanvas) -> [WrittenStroke] {
        guard let rid = c.rid, let canvasTop = scene.top(of: rid) else { return [] }
        var bodies: [OpBody] = [], records: [StrokeRecord] = [], out: [WrittenStroke] = []
        for written in strokes {
            let fit = tool.mode == .shape ? shape(of: written) : nil
            let stroke = fit?.stroke ?? written
            var w = add(stroke, from: canvasTop, tags: tool.mode == .akapen ? ["akapen"] : fit == nil ? [] : ["shape"], dash: tool.inking?.dash)
            if let fit { w.bodies.append(.inkTag(sids: [w.record.sid], add: [], remove: [], shape: PlacedShape.json(fit.fit))) }
            bodies += w.bodies; records.append(w.record); out.append(WrittenStroke(sid: w.record.sid, placed: w.placed, dash: w.record.dash, shape: fit?.stroke))
        }
        if !bodies.isEmpty {
            // 呼ばれた先で組み直しが起きるので、控えに写し終えてから知らせる。
            Task { @MainActor [weak self] in self?.onLocalChange(bodies, records) }
        }
        return out
    }

    /// ほかのキャンバス（起動直後の仮のもの。§5.4 の 3）に書かれた線を引き取る。
    /// - Parameters:
    ///   - origin: そのキャンバスの原点の、シートの座標での y
    ///   - dash: 書いたペンの線種
    public func take(_ strokes: [PKStroke], origin: Double, dash: InkDash?) {
        guard !scene.regions.isEmpty else { return }
        let made = strokes.map { add($0, from: origin, tags: [], dash: dash) }
        if !made.isEmpty { onLocalChange(made.flatMap(\.bodies), made.map(\.record)) }
    }

    private func add(_ stroke: PKStroke, from canvasTop: Double, tags: [String], dash: InkDash?) -> (bodies: [OpBody], record: StrokeRecord, placed: PlacedStroke) {
        let sid = plan.identity == .stableID ? stroke.id : UUID()
        var (record, origin) = StrokeBridge.record(stroke, sid: sid)
        record.dash = dash
        // 書き始めの点があるリージョンのものにする（境をまたいだ線も）。
        let start = Point2D(Double(record.x.first ?? 0), Double(record.y.first ?? 0))
        let first = record.xf.apply(start) + origin + Point2D(0, canvasTop)
        let home = scene.locate(first)?.region ?? scene.region(atY: first.y)
        let region = home ?? scene.regions[0]
        origin = origin + Point2D(0, canvasTop - (scene.top(of: region.rid) ?? canvasTop))
        let facts = InkFacts(record)
        let bounds = Affine2D(linear: record.xf, translation: origin).bounds(of: Rect2D(0, 0, facts.width, facts.height))
        let isMarker = record.inkType == "marker"
        if isMarker { record.renderGroupID = markerGroups.assign(bounds: bounds, color: record.color, time: facts.start) }
        let same = previous.flatMap { $0.rid == region.rid ? $0 : nil }
        let anchor = WriteAnchor.decide(.init(origin: origin, bounds: bounds, isMarker: isMarker, start: facts.start, end: facts.end), in: region, previous: same)
        previous = .init(rid: region.rid, anchor: anchor, bounds: bounds, end: facts.end)
        let placed = PlacedStroke(sid: sid, inkType: record.inkType, color: nil, anchor: anchor, placed: Placed(rid: region.rid, origin: origin, scale: 1), m: record.xf,
                                  bounds: bounds, tags: Set(tags), createdAt: HLCTime(wallMS: Int64(facts.start * 1000), counter: 0, device: ""))
        return ([.inkAdd(InkAdd(sid: sid, chunk: "", rid: region.rid, anchor: anchor, tags: tags))], record, placed)
    }

    // MARK: 図形補正（書いた後に 0.5 秒止める）

    private func holdBegan(_ c: RegionCanvas, _ s: PencilTracker.Sample) {
        hold.reset(); holdPoints = [s.point.core]
        _ = hold.update(s.point.core, time: s.time)
        holdTimer?.cancel()
        // 止まっている間は点が来ないので、時計からも見る。
        holdTimer = Task { [weak self, weak c] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, let c, !Task.isCancelled else { return }
                if self.hold.update(nil, time: ProcessInfo.processInfo.systemUptime) { self.snap(c); return }
            }
        }
    }
    private func holdMoved(_ c: RegionCanvas, _ samples: [PencilTracker.Sample]) {
        for s in samples {
            holdPoints.append(s.point.core)
            if hold.update(s.point.core, time: s.time) { snap(c); return }
        }
    }
    private func holdEnded() {
        holdTimer?.cancel(); holdTimer = nil
        holdPoints = []
    }

    /// 図形モードでは、止めなくても補正する。形に見えない線は、書いたまま残す。
    private func shape(of stroke: PKStroke) -> (fit: ShapeFit, stroke: PKStroke)? {
        guard let preset = tool.inking else { return nil }
        let points = stroke.path.interpolatedPoints(by: .distance(2)).map { $0.location.applying(stroke.transform).core }
        return ShapeRecognizer.recognize(points).map { ($0, PlacedShape.stroke($0, preset: preset)) }
    }

    private func snap(_ c: RegionCanvas) {
        holdTimer?.cancel(); holdTimer = nil
        guard let rid = c.rid, let top = scene.top(of: rid), let preset = tool.inking, tool.mode != .akapen else { return }
        // `holdPoints` はキャンバスのビューの座標（スクロールと余白の分を含む）。リージョンの座標に直す。
        let k = stage.viewport.scale
        let local = holdPoints.map { Point2D($0.x / k - RegionCanvas.margin, $0.y / k - RegionCanvas.margin) }
        guard let fit = ShapeRecognizer.recognize(local) else { return }
        c.cancelStroke()
        let shape = PlacedShape.stroke(fit, preset: preset)
        let w = add(shape, from: top, tags: ["shape"], dash: preset.dash)
        let bodies = w.bodies + [.inkTag(sids: [w.record.sid], add: [], remove: [], shape: PlacedShape.json(fit))]
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onLocalChange(bodies, [w.record])
    }

    // MARK: ステージが受ける軌跡（消しゴム・投げ縄・指さし・レーザー）

    private func trackBegan(_ p: Point2D) {
        path = [p]
        onPencil(true)
        switch tool.mode {
        case .eraser:
            erasing = [:]; erasedTapes = []
            for c in pens + markers where c.rid != nil && !c.view.isHidden { erasing[ObjectIdentifier(c)] = EraseSession(c, strategy: plan.erase, settings: tool.eraser, record: record) }
        case .lasso: select(Selection())
        default: break
        }
        trackMoved([])
    }

    private func trackMoved(_ points: [Point2D]) {
        let last = path.last
        path += points
        switch tool.mode {
        case .eraser:
            let v = stage.viewport, radius = tool.eraser.width / 2 / v.scale
            let piece = ((points.isEmpty ? [] : [last].compactMap { $0 }) + (points.isEmpty ? path : points)).map(v.toSheet)
            for c in pens + markers {
                guard let session = erasing[ObjectIdentifier(c)], let rid = c.rid, let top = scene.top(of: rid) else { continue }
                session.erase(piece.map { Point2D($0.x, $0.y - top) }, radius: radius)
            }
            if tool.eraser.erasesTape {
                for p in piece { if let hit = scene.locate(p), let o = hit.region.topObject(at: hit.local), o.kind == "tape" { erasedTapes.insert(o.oid) } }
            }
        case .lasso, .pointing: draw(trace, tool.mode == .lasso ? Lasso.polygon(path, shape: tool.lasso.shape) : path)
        case .laser: laser.removeAllAnimations(); laser.opacity = 1; draw(laser, path)
        default: break
        }
    }

    private func trackEnded(_ finished: Bool) {
        defer { path = []; draw(trace, []); onPencil(false) }
        switch tool.mode {
        case .eraser: finishErasing(finished)
        case .lasso where finished: finishLasso()
        case .pointing where finished:
            let v = stage.viewport
            guard let first = path.first else { return }
            let box = Rect2D(enclosing: path)!
            if max(box.width, box.height) < 12 { return point(at: first) }
            if let hit = scene.locate(v.toSheet(box.center)) {
                let top = scene.top(of: hit.region.rid) ?? 0
                onCircle(hit.region.rid, path.map(v.toSheet).map { Point2D($0.x, $0.y - top) })
            }
        case .laser:
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.8; fade.beginTime = CACurrentMediaTime() + 0.4; fade.fillMode = .backwards
            laser.opacity = 0; laser.add(fade, forKey: "fade")
        default: break
        }
    }

    private func draw(_ layer: CAShapeLayer, _ points: [Point2D]) {
        let p = CGMutablePath()
        if let first = points.first { p.move(to: CGPoint(first)); for q in points.dropFirst() { p.addLine(to: CGPoint(q)) } }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.path = p
        CATransaction.commit()
    }

    // MARK: 消す

    private func finishErasing(_ finished: Bool) {
        let sessions = erasing
        erasing = [:]
        var bodies: [OpBody] = [], records: [StrokeRecord] = []
        for c in pens + markers {
            guard let s = sessions[ObjectIdentifier(c)], let rid = c.rid, let top = scene.top(of: rid) else { continue }
            guard finished, !s.erased.isEmpty else { fill(c, rid); continue }
            let tags = Dictionary((regions[rid]?.strokes ?? []).map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
            bodies.append(.inkDel(sids: s.erased.sorted { $0.uuidString < $1.uuidString }))
            for piece in s.pieces {
                // 残った部分は、新しい sid の線になる。付き先は元の線と同じ所に付ける。
                let old = tags[piece.parent]
                var (record, origin) = StrokeBridge.record(piece.stroke, sid: UUID())
                record.dash = piece.dash
                // 破線のすき間だけが残った切れ端は、見えない線になるので残さない。
                if record.dash != nil, InkOutline.traces(record).isEmpty { continue }
                let facts = InkFacts(record), bounds = Affine2D(linear: record.xf, translation: origin).bounds(of: Rect2D(0, 0, facts.width, facts.height))
                guard let region = scene.region(rid) else { continue }
                let anchor = old?.anchor.flatMap { WriteAnchor.attach(origin, to: $0, in: region) }
                    ?? WriteAnchor.decide(.init(origin: origin, bounds: bounds, isMarker: c.isMarker), in: region)
                bodies.append(.inkAdd(InkAdd(sid: record.sid, chunk: "", rid: rid, anchor: anchor, tags: (old?.tags ?? []).sorted())))
                // 図の倍率が掛かった線は、その倍率を消してから保存する（アンカーが掛け直す）。
                records.append(Self.unscaled(record, anchor: anchor, region: region))
            }
            _ = top
        }
        if finished { bodies += erasedTapes.sorted { $0.uuidString < $1.uuidString }.map { .objDel(oid: $0) } }
        erasedTapes = []
        if !bodies.isEmpty { onLocalChange(bodies, records) }
        if finished, tool.eraser.returnsToPreviousTool { onEraserLift() }
    }

    private static func unscaled(_ r: StrokeRecord, anchor: Anchor, region: RegionScene) -> StrokeRecord {
        guard let placed = Placement.resolve(anchor, SheetScene(regions: [region], width: region.width)), abs(placed.scale - 1) > 1e-9, placed.scale > 0 else { return r }
        var out = r
        out.xf = r.xf.scaled(by: 1 / placed.scale).float32
        return out
    }

    /// 軌跡（シートの座標）で消す。運び方や試験から呼ぶ形（§3.4 の `erase(path, filter)`）。
    public func erase(_ path: [Point2D], settings: EraserSettings) {
        let keep = tool
        tool.mode = .eraser; tool.eraserMode = settings.mode.rawValue; tool.eraserWidth = settings.width; tool.eraserFilters = settings.filters.map(\.rawValue)
        trackBegan(path.first.map(stage.viewport.toView) ?? .zero)
        trackMoved(path.dropFirst().map(stage.viewport.toView))
        trackEnded(true)
        tool = keep
    }

    // MARK: 選ぶ・動かす

    private func outlines(_ region: StageRegion) -> [StrokeOutline] {
        region.strokes.filter { !$0.isHidden }.compactMap { s in record(s.sid).map { StrokeOutline($0, inkType: s.inkType, transform: s.transform) } }
    }

    private func finishLasso() {
        let sheet = path.map(stage.viewport.toSheet)
        guard let box = Rect2D(enclosing: sheet) else { return }
        var found = Selection()
        for region in regions.values {
            guard let top = scene.top(of: region.scene.rid), box.y <= top + region.scene.height, box.maxY >= top else { continue }
            let one = Lasso.select(sheet.map { Point2D($0.x, $0.y - top) }, strokes: outlines(region), objects: region.scene.objects, settings: tool.lasso)
            found.strokeIDs.formUnion(one.strokeIDs); found.objectIDs.formUnion(one.objectIDs)
        }
        onLasso(Lasso.polygon(sheet, shape: tool.lasso.shape))
        select(found)
    }

    public func select(_ next: Selection) {
        guard next != selection else { return }
        selection = next
        // PKCanvasView の選択（iOS 27 の `selection`）には写さない。代入すると PencilKit の選択の表示が出て、自前の枠と二重になり、
        // 入力の受け手も移ってキーボードが出る（iOS 27.3 のシミュレータで確認）。
        showSelection()
        onSelection(next)
    }

    /// 選んだものの外接矩形（シートの座標）。
    public var selectionBounds: Rect2D? {
        var box: Rect2D?
        for region in regions.values {
            guard let top = scene.top(of: region.scene.rid) else { continue }
            let all = region.strokes.filter { selection.strokeIDs.contains($0.sid) }.map(\.bounds) + region.scene.objects.filter { selection.objectIDs.contains($0.oid) }.map(\.bounds)
            for b in all { let moved = b.offsetBy(Point2D(0, top)); box = box?.union(moved) ?? moved }
        }
        return box
    }

    private func showSelection() {
        guard !selectionView.isDragging else { return }
        guard let box = selectionBounds, !selection.isEmpty else { selectionView.isHidden = true; return }
        selectionView.isHidden = false
        selectionView.show(CGRect(stage.viewport.toView(box)).insetBy(dx: -6, dy: -6))
    }

    /// 動かし始めたら、選んだものの絵を枠に載せ、元の線を隠す。離したら戻す。
    private func lift(_ on: Bool) {
        if on, let box = selectionBounds {
            let area = CGRect(box)
            let format = UIGraphicsImageRendererFormat.preferred()
            let scale = stage.viewport.scale
            selectionView.picture = UIGraphicsImageRenderer(size: CGSize(width: box.width * scale, height: box.height * scale), format: format).image { context in
                let ctx = context.cgContext
                ctx.scaleBy(x: scale, y: scale); ctx.translateBy(x: -box.x, y: -box.y)
                for region in regions.values {
                    guard let top = scene.top(of: region.scene.rid) else { continue }
                    let strokes = region.strokes.filter { selection.strokeIDs.contains($0.sid) }
                    let ink = PKDrawing(strokes: strokes.compactMap { s in record(s.sid).map { StrokeBridge.stroke($0, s) } })
                    if !strokes.isEmpty { ink.image(from: area.offsetBy(dx: 0, dy: -top), scale: scale * 2).draw(in: area) }
                    for o in region.scene.objects where selection.objectIDs.contains(o.oid) {
                        ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.18)); ctx.fill(CGRect(o.frame.offsetBy(Point2D(0, top))))
                    }
                }
            }
            for c in pens + markers { c.hide(selection.strokeIDs) }
        } else {
            selectionView.picture = nil
            for c in pens + markers { if let rid = c.rid { fill(c, rid) } }
            showSelection()
        }
    }

    /// - Parameter affine: 画面の座標での変形
    private func transformSelection(_ affine: Affine2D) {
        // 画面 → シート: 倍率は両側で打ち消し合い、平行移動だけが縮む。
        let v = stage.viewport, k = v.scale, l = affine.linear
        // p' = L·p + t（画面）。p = (s − off)·k なので、s' = L·s + (t/k + off − L·off)
        let t = affine.translation * (1 / k) + v.offset - l.apply(v.offset)
        transform(selection, Affine2D(linear: l, translation: t))
    }

    /// 移動・拡縮・回転（§3.4）。
    /// - Parameter affine: シートの座標での変形
    public func transform(_ selection: Selection, _ affine: Affine2D) {
        var bodies: [OpBody] = []
        for region in regions.values {
            let rid = region.scene.rid
            guard let top = scene.top(of: rid) else { continue }
            let strokes = region.strokes.filter { selection.strokeIDs.contains($0.sid) }.compactMap { s in
                record(s.sid).map { SelectionTransform.StrokeItem(outline: StrokeOutline($0, inkType: s.inkType, transform: s.transform), placed: s.placed, m: s.m) }
            }
            let objects = region.scene.objects.filter { selection.objectIDs.contains($0.oid) }.map { SelectionTransform.ObjectItem(object: $0, rid: rid) }
            guard let box = (strokes.map(\.outline.bounds) + objects.map(\.object.bounds)).reduce(nil, { (a: Rect2D?, b) in a?.union(b) ?? b }) else { continue }
            // シートの座標の変形を、このリージョンのローカル座標に直す。
            let up = Point2D(0, top), local = Affine2D(linear: affine.linear, translation: affine.linear.apply(up) + affine.translation - up)
            let center = local.apply(box.center) + up
            let home = scene.region(atY: center.y) ?? region.scene
            bodies += SelectionTransform.ops(strokes: strokes, objects: objects, affine: local, destination: home, offset: Point2D(0, (scene.top(of: home.rid) ?? top) - top))
        }
        if !bodies.isEmpty { onLocalChange(bodies, []) }
    }

    // MARK: 指さし（録音中）

    private func point(at p: Point2D) {
        guard let hit = scene.locate(stage.viewport.toSheet(p)) else { return }
        pointMarks += 1
        let mark = UILabel(frame: CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26))
        mark.text = "\(pointMarks)"; mark.textAlignment = .center; mark.font = .boldSystemFont(ofSize: 14); mark.textColor = .white
        mark.backgroundColor = .systemBlue; mark.layer.cornerRadius = 13; mark.clipsToBounds = true; mark.tag = Self.markTag
        stage.tools.addSubview(mark)
        onPoint(pointMarks, hit.region.rid, hit.local)
    }
    /// 指さしの囲みを、インクとして残す（設定）。
    public func keep(_ circle: [Point2D], in rid: String) {
        guard let top = scene.top(of: rid), circle.count > 2 else { return }
        let pen = tool.pen.isMarker ? PenPreset.standard[0] : tool.pen
        let w = add(PlacedShape.stroke(circle, preset: pen), from: top, tags: ["pointing"], dash: pen.dash)
        onLocalChange(w.bodies, [w.record])
    }
    private static let markTag = 7_001
    private func clearPointing() {
        pointMarks = 0
        for v in stage.tools.subviews where v.tag == Self.markTag { v.removeFromSuperview() }
    }

    /// 囲んだ印刷のブロックに、選んでいる間だけ枠を付けておく。nil で消す。
    public func mark(_ frame: Rect2D?, in rid: String) {
        marked = frame.map { (rid, $0) }
        showMark()
    }
    /// 録音の再生に合わせて、そのとき書いた線を光らせる（§5.9）。空なら消す。
    public func light(_ sids: Set<UUID>) {
        guard sids != lit else { return }
        lit = sids
        showLight()
    }
    private func showLight() {
        guard !lit.isEmpty else { glow.path = nil; return }
        let v = stage.viewport, path = CGMutablePath()
        for region in regions.values {
            guard let top = scene.top(of: region.scene.rid) else { continue }
            for s in region.strokes where lit.contains(s.sid) {
                guard let r = record(s.sid) else { continue }
                for n in r.x.indices {
                    let p = CGPoint(v.toView(s.transform.apply(Point2D(Double(r.x[n]), Double(r.y[n]))) + Point2D(0, top)))
                    if n == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
            }
        }
        glow.lineWidth = CGFloat(8 * v.scale)
        glow.path = path
    }

    private func showMark() {
        aimView.isHidden = aim == nil
        if let aim { aimView.frame = CGRect(stage.viewport.toView(aim)) }
        if !lit.isEmpty { showLight() }
        guard let (rid, frame) = marked, let top = scene.top(of: rid) else { markView.isHidden = true; return }
        markView.isHidden = false
        markView.frame = CGRect(stage.viewport.toView(frame.offsetBy(Point2D(0, top)))).insetBy(dx: -4, dy: -4)
    }

    /// 問いの対象を光らせる（§5.6 の「対象は 100ms 以内に枠で光らせる」）。
    public func flash(_ frame: Rect2D, in rid: String) {
        guard let top = scene.top(of: rid) else { return }
        let v = UIView(frame: CGRect(stage.viewport.toView(frame.offsetBy(Point2D(0, top)))).insetBy(dx: -4, dy: -4))
        v.isUserInteractionEnabled = false
        v.layer.borderColor = UIColor.systemBlue.cgColor; v.layer.borderWidth = 2; v.layer.cornerRadius = 6
        stage.tools.addSubview(v)
        UIView.animate(withDuration: 0.6, delay: 0.8, options: [], animations: { v.alpha = 0 }) { _ in v.removeFromSuperview() }
    }
}
