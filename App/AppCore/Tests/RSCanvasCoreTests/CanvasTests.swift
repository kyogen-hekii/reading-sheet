import Foundation
import RSFormat
import Testing

@testable import RSCanvasCore

private func face(_ n: Int, id: UUID = UUID()) -> StrokeFace { StrokeFace(id: id, createdAt: 1000 + Double(n), seed: UInt32(n), pointCount: 10 + n) }

@Suite struct 差分の検出 {
    @Test(arguments: StrokeIdentity.allCases) func 書き足しと消去(_ identity: StrokeIdentity) {
        var ledger = StrokeLedger(identity: identity)
        let faces = (0..<4).map { face($0) }, entries = faces.map { StrokeLedger.Entry(sid: UUID(), face: $0) }
        ledger.reset(entries)
        #expect(ledger.diff(faces, isErasing: false).isEmpty)
        #expect(ledger.diff(faces + [face(9)], isErasing: false) == .init(added: [4]))
        // 消す操作の最中だけ、減ったものを消去とみなす
        let rest = [faces[0], faces[2], faces[3]]
        #expect(ledger.diff(rest, isErasing: true) == .init(removed: [entries[1].sid]))
        #expect(ledger.diff(rest, isErasing: false) == .init(needsRestore: true))
        // 並べ替えは変化ではない
        #expect(ledger.diff(faces.reversed(), isErasing: false).isEmpty)
    }
    @Test func 空のキャンバスに差し替わっても_消去にはならない() {
        var ledger = StrokeLedger()
        ledger.reset((0..<100).map { .init(sid: UUID(), face: face($0)) })
        let delta = ledger.diff([], isErasing: false)
        #expect(delta.removed.isEmpty && delta.needsRestore)
    }
    @Test func 指紋は_同じ線が複製されていても数で合わせる() {
        var ledger = StrokeLedger(identity: .fingerprint)
        let f = face(1), sids = [UUID(), UUID()]
        ledger.reset(sids.map { .init(sid: $0, face: f) })
        // ID は PencilKit が振り直していてもよい
        let again = StrokeFace(id: UUID(), createdAt: f.createdAt + 1e-7, seed: f.seed, pointCount: f.pointCount)
        #expect(ledger.diff([again, again], isErasing: true).isEmpty)
        #expect(ledger.diff([again], isErasing: true).removed == [sids[1]])
        #expect(ledger.diff([again, again, again], isErasing: false).added == [2])
    }
}

@Suite struct 仮想化 {
    private let scene = SheetScene(regions: (0..<12).map { sampleRegion("r\($0)") })  // 高さ 700 ＋ 間 24

    @Test func 中央に近い2つに割り当て_前後を待機にする() {
        let v = RegionVirtualizer()
        let plan = v.plan(scene, viewport: Rect2D(0, 724 * 3 + 600, 372, 566))
        #expect(plan.visible == ["r3", "r4"] && Set(plan.active) == ["r3", "r4"] && plan.active.first == "r4")
        #expect(plan.standby == ["r2", "r5"])
        // 一覧の倍率では、見えていても 2 つまで。漏れたものは待機
        let wide = v.plan(scene, viewport: Rect2D(0, 0, 1500, 2800))
        #expect(wide.visible.count == 4 && wide.active.count == 2 && wide.standby.isSuperset(of: Set(wide.visible).subtracting(wide.active)))
    }
    @Test func 触れているリージョンは離さない() {
        let plan = RegionVirtualizer().plan(scene, viewport: Rect2D(0, 724 * 8, 372, 566), current: ["r1", "r2"], pinned: ["r1"])
        #expect(plan.active.first == "r1" && plan.active.count == 2 && plan.active[1] == "r8")
    }
    @Test func 境目で行き来しない() {
        var v = RegionVirtualizer(limits: .reduced)
        v.hysteresis = 40
        // r3 と r4 の境の少し下
        let viewport = Rect2D(0, 724 * 4 + 10 - 283, 372, 566)
        #expect(v.plan(scene, viewport: viewport, current: ["r3"]).active == ["r3"])
        #expect(v.plan(scene, viewport: viewport, current: ["r4"]).active == ["r4"])
        #expect(v.plan(scene, viewport: viewport).standby == ["r3"])
    }
    @Test func 空のシート() { #expect(RegionVirtualizer().plan(SheetScene(), viewport: Rect2D(0, 0, 300, 500)) == .init()) }
}

@Suite struct ズーム {
    private let portrait = ZoomModel(viewWidth: 744, viewHeight: 1133), landscape = ZoomModel(viewWidth: 1133, viewHeight: 744)

    @Test func 停止点は設計の表の値になる() {
        #expect(abs(portrait.scale(.overview) - 1.25) < 0.01 && portrait.scale(.read) == 2 && portrait.scale(.write) == 2.6)
        #expect(abs(landscape.scale(.overview) - 1.9) < 0.01 && abs(landscape.scale(.read) - 1.9) < 0.01 && landscape.scale(.write) == 2.6)
        #expect(ZoomModel(viewWidth: 744, viewHeight: 1133, writeScale: 9).scale(.write) == 3.2)
    }
    @Test func 停止点の8パーセント以内で吸着する() {
        #expect(portrait.settled(2.1) == 2 && portrait.settled(1.86) == 2)
        #expect(portrait.settled(2.3) == 2.3 && portrait.settled(0.1) == 0.4)
    }
    @Test func ダブルタップは読むと全体を行き来する() {
        #expect(portrait.toggled(from: 1.25) == .read && portrait.toggled(from: 2) == .overview && portrait.toggled(from: 2.6) == .overview)
        #expect(landscape.toggled(from: 1.9) == .write)
    }
    @Test func 意味ズームになるのは全体のときだけ() {
        #expect(portrait.usesSemanticZoom(1.25) && !portrait.usesSemanticZoom(2) && !landscape.usesSemanticZoom(1.9))
    }
    @Test func 倍率を変えても_指の下の点は動かない() {
        let anchor = Point2D(300, 500), offset = Point2D(200, 4000)
        let moved = portrait.offset(offset, anchor: anchor, from: 2, to: 2.6, contentHeight: 9000)
        let before = (offset + anchor) * 0.5, after = (moved + anchor) * (1 / 2.6)
        #expect(before.distance(to: after) < 1e-9)
    }
    @Test func ミニマップの位置と戻り() {
        let scene = SheetScene(regions: (0..<4).map { sampleRegion("r\($0)") })
        let map = MinimapModel(scene: scene, viewport: Rect2D(0, 0, 300, 600), height: 1000)
        #expect(map.region(at: 0) == "r0" && map.region(at: 999) == "r3")
        #expect(abs(map.sheetY(at: 500) - scene.height / 2) < 1e-9 && map.sheetY(at: 5000) == scene.height)
    }
}

@Suite struct 消しゴム {
    private func outline(_ points: [Point2D], _ ink: String = "pen") -> StrokeOutline { .init(sid: UUID(), inkType: ink, points: points, halfWidth: 1) }
    private let horizontal = (0...10).map { Point2D(Double($0) * 10, 0) }

    @Test func 触れた線だけを_フィルタに従って選ぶ() {
        let a = outline(horizontal), b = outline(horizontal.map { $0 + Point2D(0, 50) }), m = outline(horizontal, "marker")
        let path = [Point2D(50, -20), Point2D(50, 20)]
        #expect(Eraser.touched([a, b, m], path: path, radius: 4, settings: .init()) == [a.sid, m.sid])
        #expect(Eraser.touched([a, b, m], path: path, radius: 4, settings: .init(filters: [.marker])) == [m.sid])
        #expect(Eraser.touched([a, b, m], path: [Point2D(50, 45.5)], radius: 4, settings: .init()) == [b.sid])
        // 速く動かして点が飛んでも、間の線分で当たる
        #expect(Eraser.touched([a], path: [Point2D(45, -300), Point2D(45, 300)], radius: 1, settings: .init()) == [a.sid])
    }
    @Test func 真ん中を消すと2本に分かれる() {
        let rest = Eraser.remaining(horizontal, path: [Point2D(50, 0)], radius: 10)
        #expect(rest.count == 2)
        #expect(rest[0].lowerBound == 0 && abs(rest[0].upperBound - 4) < 0.3 && abs(rest[1].lowerBound - 6) < 0.3 && rest[1].upperBound == 10)
    }
    @Test func 触れなければ全部残り_覆えば何も残らない() {
        #expect(Eraser.remaining(horizontal, path: [Point2D(50, 80)], radius: 10) == [0...10])
        #expect(Eraser.remaining(horizontal, path: [Point2D(-20, 0), Point2D(120, 0)], radius: 10) == [])
        #expect(Eraser.remaining([Point2D(1, 1)], path: [Point2D(0, 0)], radius: 3) == [])
        #expect(Eraser.remaining([Point2D(9, 9)], path: [Point2D(0, 0)], radius: 3) == [0...0])
    }
    @Test func ジグザグで消す() {
        let zigzag = (0..<16).map { (n: Int) -> Point2D in Point2D([0, 30, 60, 30][n % 4], Double(n)) }
        #expect(Eraser.isScribble(zigzag))
        #expect(!Eraser.isScribble(horizontal))
    }
}

@Suite struct 投げ縄と変形 {
    private let square = [Point2D(0, 0), Point2D(100, 0), Point2D(100, 100), Point2D(0, 100)]

    @Test func 七割入っていれば選ぶ() {
        func line(_ from: Double) -> StrokeOutline { .init(sid: UUID(), inkType: "pen", points: (0..<10).map { Point2D(from + Double($0) * 10, 50) }, halfWidth: 1) }
        let inside = line(35), outside = line(45)  // 100 までに 7 点と 6 点
        let half = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(50, 20, 100, 40)), whole = RegionScene.Object(oid: UUID(), kind: "qa", frame: Rect2D(10, 10, 50, 50))
        let all = Lasso.select(square, strokes: [inside, outside], objects: [half, whole], settings: .init())
        #expect(all == Selection(strokeIDs: [inside.sid], objectIDs: [whole.oid]))
        #expect(Lasso.select(square, strokes: [inside], objects: [whole], settings: .init(target: .objects)).strokeIDs.isEmpty)
        #expect(Lasso.select([Point2D(0, 0), Point2D(100, 100)], strokes: [inside], objects: [], settings: .init(shape: .rectangle)).strokeIDs == [inside.sid])
    }

    /// op を当てた後の見た目が、変形を掛けたものと一致すること。
    @Test(arguments: [
        Affine2D.translation(Point2D(37, -12)), .about(Point2D(250, 150), .scale(1.5)), .about(Point2D(200, 200), .rotation(0.4), offset: Point2D(0, 180)),
    ]) func 変形の後の点の位置(_ affine: Affine2D) throws {
        let region = sampleRegion(), scene = SheetScene(regions: [region])
        // 図に付いていて、書いたときより図が 2 倍になっている線
        let local = [Point2D(0, 0), Point2D(8, 2), Point2D(12, 10)], m = Linear2D(1.2, 0.1, 0, 0.9)
        let anchor = Anchor(.block(rid: region.rid, eid: "e1", bid: "b2", dx: 0, dy: 0, figure: .init(u: 0.3, v: 0.4, fw: 50)))
        let placed = try #require(Placement.resolve(anchor, scene))
        #expect(placed.scale == 2)
        let before = placed.transform(m)
        let outline = StrokeOutline(sid: UUID(), inkType: "pen", points: local.map(before.apply), halfWidth: 1)
        let ops = SelectionTransform.ops(strokes: [.init(outline: outline, placed: placed, m: m)], objects: [], affine: affine, destination: region)

        var newM = m, newAnchor = anchor
        for op in ops {
            if case .inkXform(let items) = op { newM = items[0].m }
            if case .inkAnchor(let items) = op { newAnchor = items[0].anchor }
        }
        // 平行移動だけなら、ローカル変形には触らない
        if affine.linear == .identity { #expect(!ops.contains { if case .inkXform = $0 { true } else { false } }) }
        let after = try #require(Placement.resolve(newAnchor, scene)).transform(newM)
        for p in local { #expect(after.apply(p).distance(to: affine.apply(before.apply(p))) < 1e-9) }
    }

    @Test func オブジェクトと手書きは一緒に動く() throws {
        let image = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(100, 400, 100, 50))
        let region = sampleRegion(objects: [image]), scene = SheetScene(regions: [region])
        let anchor = Anchor(.object(oid: image.oid, dx: 10, dy: 10, figure: .init(u: 0.1, v: 0.2, fw: 100)))
        let placed = try #require(Placement.resolve(anchor, scene))
        let outline = StrokeOutline(sid: UUID(), inkType: "pen", points: [placed.origin, placed.origin + Point2D(20, 20)], halfWidth: 1)
        let affine = Affine2D.about(image.frame.center, .scale(2), offset: Point2D(0, 60))
        let ops = SelectionTransform.ops(strokes: [.init(outline: outline, placed: placed, m: .identity)], objects: [.init(object: image, rid: region.rid)], affine: affine, destination: region)
        guard case .objSet(_, let set) = ops[0], case .inkAnchor(let items) = ops[2] else { Issue.record("\(ops)"); return }
        #expect(set["size"]?.arrayValue?.compactMap(\.doubleValue) == [200, 100] && set["props.rot"] == nil)
        // 手書きは画像に付いたまま
        guard case .object(image.oid, _, _, let f?) = items[0].anchor.target else { Issue.record(); return }
        #expect(abs(f.u - 0.1) < 1e-9 && abs(f.v - 0.2) < 1e-9 && f.fw == 200)
        let moved = try Anchor(json: #require(set["anchor"]))
        #expect(Placement.resolve(moved, scene)?.origin == Point2D(50, 435))
    }

    @Test func 別のリージョンへ動かす() throws {
        let from = sampleRegion("a"), to = sampleRegion("b", eid: nil), scene = SheetScene(regions: [from, to])
        let placed = Placed(rid: "a", origin: Point2D(50, 600), scale: 1)
        let outline = StrokeOutline(sid: UUID(), inkType: "pen", points: [Point2D(50, 600), Point2D(60, 610)], halfWidth: 1)
        let ops = SelectionTransform.ops(strokes: [.init(outline: outline, placed: placed, m: .identity)], objects: [], affine: .translation(Point2D(0, 500)), destination: to, offset: Point2D(0, 724))
        guard case .inkAnchor(let items) = ops[0] else { Issue.record(); return }
        let after = try #require(Placement.resolve(items[0].anchor, scene))
        #expect(after.rid == "b" && after.origin == Point2D(50, 376))
    }
}

@Suite struct ズームウィンドウ {
    private func window(_ p: Point2D = Point2D(100, 200)) -> ZoomWindow { ZoomWindow(at: p, pane: (744, 330), scale: 4.65, paper: 600) }

    @Test func 書き始める所が_帯の左の上寄りに来る() {
        let w = window()
        #expect(w.target.contains(Point2D(100, 200)) && w.target.width == 160 && w.target.x == 84 && w.target.y < 200)
        // 紙の外は映さない
        #expect(window(Point2D(0, 0)).target.origin == Point2D(0, 0) && window(Point2D(590, 10)).target.maxX == 600)
    }
    @Test func 右の端に近づいたら進み_紙の端では止まる() {
        var w = window()
        let stays = w.wrote(Rect2D(100, 200, 40, 10))
        #expect(!stays && w.target.x == 84)
        let moves = w.wrote(Rect2D(200, 200, 20, 10))
        #expect(moves && abs(w.target.x - 172) < 0.01)
        for n in 0..<20 { w.wrote(Rect2D(200 + Double(n) * 40, 200, 30, 10)) }
        #expect(w.target.maxX == 600)
        let more = w.wrote(Rect2D(560, 200, 40, 10))
        #expect(!more)
    }
    @Test func 改行すると_行の頭に戻って下がる() {
        var w = window(), y = w.target.y
        w.wrote(Rect2D(200, 200, 20, 10)); w.newline()
        #expect(w.target.x == 84 && w.target.y > y)
        y = w.target.y
        w.step(right: true)
        #expect(w.target.x == 164 && w.target.y == y)
        w.step(right: false); w.step(right: false)
        #expect(w.target.x == 4)
    }
}
