import Foundation
import RKTypeset
import RSCanvasCore
import RSObjectsCore
import RSFormat
import Testing

@testable import RSAppCore

private typealias Anchor = RSFormat.Anchor

/// op を順に足していける、試験用のシート。
private struct Desk {
    var state = SheetState()
    var resources = ComposerResources()
    var author = OpAuthor(clock: HLC(device: device))
    let composer = SheetComposer()

    init() { put([.regionAdd(RegionAdd(rid: "r-ch01", kind: "chapter", chapterID: "ch01", title: "蒸気圧", order: "a1"))]) }
    mutating func put(_ bodies: [OpBody], lap: Int? = 1) {
        let grp = author.beginGroup()
        state.merge(bodies.map { author.op($0, grp: grp, lap: lap) })
    }
    var sheet: ComposedSheet { composer.compose(state, resources) }
    var region: ComposedRegion { sheet.region("r-ch01")! }

    /// 今の見え方の、この点に書く。
    @discardableResult mutating func write(at p: Point2D, _ points: [(Float, Float)] = [(0, 0), (20, 4), (40, 0)], time: Double = 1_800_000_000) -> UUID {
        let r = record(at: time, points: points), scene = region.scene
        let box = Rect2D(p.x, p.y, Double(points.map(\.0).max()!), Double(points.map(\.1).max()!))
        let anchor = WriteAnchor.decide(.init(origin: p, bounds: box, start: time, end: time + 0.1), in: scene, previous: nil, excluding: [])
        resources.ink[r.sid] = InkFacts(r)
        put([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: anchor))])
        return r.sid
    }
    mutating func adopt(_ doc: PrintDoc) throws -> EditionAdoption {
        let plan = try EditionAdoption.plan(rid: "r-ch01", doc: doc, state: state, resources: resources, composer: composer)
        resources.docs[doc.eid] = doc
        put(plan.bodies)
        return plan
    }
    func object(_ kind: ObjectKind) -> SheetObject? { state.objects.first { $0.objectKind == kind } }
}

private func doc(_ eid: String, _ blocks: [Block], unused: [String] = []) -> PrintDoc {
    PrintDoc(eid: eid, rid: "r-ch01", chapterID: "ch01", sections: [Section(sid: "s1", head: Head(num: "1", style: .boxed, text: "蒸気圧"), blocks: blocks)], unused: unused)
}
private func p(_ bid: String, _ smd: String, src: [String] = [], lineage: [String] = []) -> Block { Block(Meta(bid, src: src, lineage: lineage), .p(smd: smd)) }

private let first = doc("e1", [
    p("b1", "液体が蒸発できる圧力には[[box:限界]]がある。"),
    p("b2", "この限界の圧力を[[box:飽和蒸気圧]]と言う。温度だけで決まる。"),
    p("b3", "沸騰は、蒸気圧が外圧と等しくなったときに起こる。"),
])

@Suite struct シートの組み立て {
    @Test func 版が無くても_拾いと問答と手書きが出る() throws {
        var d = Desk()
        d.put(ObjectFactory.pick(PickDraft(kind: .term, source: "kocr://b/b/1-1", text: "飽和蒸気圧", rid: "r-ch01"), order: 0))
        d.put(ObjectFactory.pick(PickDraft(kind: .passage, source: "kocr://b/b/1-2", text: "温度が上がると、液体の表面から飛び出す分子が増える。", rid: "r-ch01"), order: 1))
        d.write(at: Point2D(40, 300))
        let r = d.region
        #expect(r.scene.objects.count == 2 && r.strokes.count == 1 && r.issues.isEmpty)
        let picks = try #require(r.scene.bands[.picks]), free = try #require(r.scene.bands[.free])
        for o in r.scene.objects { #expect(picks.contains(o.frame.center)) }
        #expect(free.contains(r.strokes[0].bounds.center))
        #expect(r.scene.height >= r.strokes[0].bounds.maxY)
        #expect(!r.planes.glyph.isEmpty)
    }

    @Test func 図の拾いは拾った版の画像を使う() {
        var d = Desk(), uri = "kocr://b0042/fig/f0041-1"
        let oldSHA = String(repeating: "a", count: 64), newSHA = String(repeating: "b", count: 64)
        d.put([.assetAdd(AssetAdd(sha256: oldSHA, ext: "png", bytes: 1, src: uri)), .assetAdd(AssetAdd(sha256: newSHA, ext: "png", bytes: 1, src: uri))])
        d.put(ObjectFactory.pick(PickDraft(kind: .figure, source: uri, text: "古い説明", figure: uri, figureSHA256: oldSHA, rid: "r-ch01"), order: 0))
        d.put(ObjectFactory.pick(PickDraft(kind: .figure, source: uri, text: "新しい説明", figure: uri, figureSHA256: newSHA, rid: "r-ch01"), order: 1))
        d.resources.figures[uri] = newSHA
        d.resources.assetSizes[oldSHA] = Size(100, 50); d.resources.assetSizes[newSHA] = Size(200, 100)
        let images = d.region.planes.under.compactMap { item -> String? in if case .image(let asset, _, _, _) = item { asset } else { nil } }
        #expect(images.count == 2 && Set(images) == [oldSHA, newSHA])
    }

    @Test func 版の図は実体固定の参照で選ぶ() throws {
        var d = Desk(), uri = "kocr://b0042/fig/f0041-1"
        let oldSHA = String(repeating: "a", count: 64), newSHA = String(repeating: "b", count: 64), pinned = FigureRef.pin(uri, sha256: oldSHA)
        d.resources.figures[uri] = newSHA
        d.resources.figures[pinned] = oldSHA
        d.resources.assetSizes[oldSHA] = Size(100, 50); d.resources.assetSizes[newSHA] = Size(200, 100)
        _ = try d.adopt(doc("e-pin", [Block(Meta("b1"), .fig(Fig(ref: pinned, size: .M)))]))
        let images = d.region.planes.under.compactMap { item -> String? in if case .image(let asset, _, _, _) = item { asset } else { nil } }
        #expect(images == [oldSHA], "同じ出典の新しい画像があっても、この版は作ったときの画像を使う")
    }

    @Test func 同じ画像を別の図が使っても拾いには残る() {
        var d = Desk(), oldURI = "kocr://b0042/fig/old", newURI = "kocr://b0042/fig/new"
        let sha = String(repeating: "c", count: 64)
        d.put([.assetAdd(AssetAdd(sha256: sha, ext: "png", bytes: 1, src: oldURI))])
        d.put(ObjectFactory.pick(PickDraft(kind: .figure, source: oldURI, text: "消えた図", figure: oldURI, figureSHA256: sha, rid: "r-ch01"), order: 0))
        d.put([.assetAdd(AssetAdd(sha256: sha, ext: "png", bytes: 1, src: newURI))])
        d.resources.figures[newURI] = sha
        d.resources.assetSizes[sha] = Size(100, 50)
        let images = d.region.planes.under.compactMap { item -> String? in if case .image(let asset, _, _, _) = item { asset } else { nil } }
        #expect(images == [sha])
    }

    @Test func 実体が届いていない線は待つ() {
        var d = Desk(), sid = d.write(at: Point2D(40, 200))
        d.resources.ink[sid] = nil
        #expect(d.region.strokes.isEmpty && d.region.waiting == [sid])
        sid = UUID()
        #expect(!d.region.waiting.contains(sid))
    }

    @Test func 印刷の囲みは重要語として残り_ブロックの枠が当たり判定に使える() throws {
        var d = Desk(); _ = try d.adopt(first)
        let r = d.region
        #expect(r.scene.blocks.map(\.bid) == ["b1", "b2", "b3"])
        let words = r.planes.glyph.compactMap { if case .glyphs(let g) = $0, g.emphasis == .keyword { g.text } else { nil } }.joined()
        #expect(words == "限界飽和蒸気圧")
        let b2 = try #require(r.scene.block("b2"))
        #expect(r.scene.hitTest(b2.frame.center)?.bid == "b2")
        // 読むより小さく縮めても、見出しと重要語は残る
        #expect(SemanticZoom.reduce(r.planes.glyph, scale: 1.25).contains { if case .glyphs(let g) = $0 { g.text.contains("限界") } else { false } })
    }

    @Test func 余白を開くと下が下がり_手書きもついてくる() throws {
        var d = Desk(); _ = try d.adopt(first)
        let b3 = try #require(d.region.scene.block("b3")).frame
        let sid = d.write(at: Point2D(b3.x + 60, b3.y + 2))
        let before = try #require(d.region.strokes.first { $0.sid == sid }).bounds
        d.put([try #require(ObjectFactory.openSpace(after: "b1", in: d.region.scene, height: 48))])
        let after = try #require(d.region.strokes.first { $0.sid == sid }).bounds, moved = try #require(d.region.scene.block("b3")).frame
        #expect(abs((after.y - before.y) - (moved.y - b3.y)) < 0.01)
        #expect(moved.y - b3.y >= 47)
    }

    @Test func 自由領域に書くと紙が伸びる() {
        var d = Desk()
        let height = d.region.scene.height
        d.write(at: Point2D(40, height - 20), [(0, 0), (10, 300)])
        #expect(d.region.scene.height >= height + 250)
        #expect(d.sheet.scene.height >= d.region.scene.height)
    }

    @Test func 変わっていないリージョンは組み直さない() {
        var d = Desk()
        d.put([.regionAdd(RegionAdd(rid: "r-ch02", kind: "chapter", chapterID: "ch02", title: "沸点", order: "a2"))])
        let all = d.sheet
        d.put([.regionSet(rid: "r-ch02", path: "title", value: "沸騰")])
        let next = d.composer.compose(d.state, d.resources, only: ["r-ch01"], previous: all)
        #expect(next.region("r-ch02") == all.region("r-ch02"))
        #expect(d.composer.compose(d.state, d.resources, only: ["r-ch02"], previous: all).region("r-ch02")?.title == "沸騰")
    }
}

@Suite struct 版の採用 {
    @Test func 手書きは同じ語についていき_1回のundoで戻る() throws {
        var d = Desk(); _ = try d.adopt(first)
        let b3 = try #require(d.region.scene.block("b3")).frame
        let sid = d.write(at: Point2D(b3.x + 60, b3.y + 2))
        let before = try #require(d.region.strokes.first).bounds
        // b1 と b2 の間に段落が増え、b3 は別の bid になって系譜で続く
        let second = doc("e2", [first.sections[0].blocks[0], p("n1", "蒸発と凝縮がつりあった状態を気液平衡と言う。"), first.sections[0].blocks[1],
                                p("n3", "沸騰は、蒸気圧が外圧と等しくなったときに起こる。", lineage: ["b3"])])
        let plan = try d.adopt(second)
        #expect(plan.moved == 1 && plan.orphans.isEmpty)
        let n3 = try #require(d.region.scene.block("n3")).frame, after = try #require(d.region.strokes.first).bounds
        #expect(abs((after.y - before.y) - (n3.y - b3.y)) < 0.5 && after.y > before.y)
        #expect(d.region.derived.isEmpty)
        #expect(d.region.scene == plan.preview.scene)

        let grp = d.author.session, stack = d.state
        #expect(stack.currentEdition(of: "r-ch01") == "e2")
        let last = ScopedID(device: device, session: grp, kind: .userGroup, number: 4).string
        d.state.merge([d.author.op(.undo(grp: last))])
        #expect(d.state.currentEdition(of: "r-ch01") == "e1")
        #expect(d.region.strokes.first?.bounds == before && d.region.strokes.first?.sid == sid)
    }

    @Test func 行き先が無ければ余白置き場に出し_消さない() throws {
        var d = Desk(); _ = try d.adopt(first)
        let b3 = try #require(d.region.scene.block("b3")).frame
        let sid = d.write(at: Point2D(b3.x + 60, b3.y + 2))
        let plan = try d.adopt(doc("e2", [first.sections[0].blocks[0]]))
        #expect(plan.orphans == [sid])
        let r = d.region, margin = try #require(r.scene.bands[.margin])
        #expect(margin.contains(try #require(r.strokes.first).bounds.center))
        #expect(d.state.strokeIDs == [sid])
        // 前の版に戻すと、元の場所に正確に戻る
        let back = try d.adopt(first)
        #expect(back.moved == 0)
        #expect(abs(try #require(d.region.strokes.first).bounds.y - (b3.y + 2)) < 0.01)
    }

    @Test func 残されなかったカードは対象の行き先の直後に差し込み_使われた拾いは帯から消える() throws {
        var d = Desk()
        d.put(ObjectFactory.pick(PickDraft(kind: .term, source: "kocr://b/b/1-1", text: "飽和蒸気圧", rid: "r-ch01"), order: 0))
        d.put(ObjectFactory.pick(PickDraft(kind: .term, source: "kocr://b/b/1-9", text: "潜熱", rid: "r-ch01"), order: 1))
        let used = try #require(d.state.objects.first { $0.text("text") == "飽和蒸気圧" }).oid
        var e1 = first
        e1.sections[0].blocks[1].meta.lineage = ["pick:" + used.rsString]
        _ = try d.adopt(e1)
        #expect(d.region.scene.objects.count == 1)

        let card = UUID()
        d.put([
            .objAdd(ObjectAdd(oid: card, kind: "qa", rid: "r-ch01", anchor: Anchor(.region(rid: "r-ch01", band: .picks, x: 0, y: 0, eid: nil)), size: [539, 0], z: "a5",
                              props: ["q": ["text": "これなんだっけ"], "a": ["state": "done", "smd": "[[box:飽和蒸気圧]]のこと。"], "vis": "shown"])),
            .edInsert(EditionInsert(rid: "r-ch01", eid: "e1", iid: "i1", after: "b2", kind: "qa", ref: card, height: nil)),
        ])
        func order() throws -> [Double] {
            let s = d.region.scene
            return [try #require(s.block("b2")).frame.y, try #require(s.object(card)).frame.y, try #require(s.block("b3")).frame.y]
        }
        #expect(try order() == order().sorted())
        let e2 = doc("e2", [p("b0", "はじめに。")] + e1.sections[0].blocks)
        _ = try d.adopt(e2)
        #expect(try order() == order().sorted())
        #expect(d.region.hotspots.contains { $0.oid == card })

        // 織り込まれたら隠れるが、オブジェクトは残る
        let e3 = doc("e3", [p("b1", "限界がある。", lineage: ["qa:" + card.rsString])])
        _ = try d.adopt(e3)
        #expect(d.region.scene.object(card) == nil && d.state.object(card)?.text("vis") == "woven")
    }

    @Test func 前の版が届いていなければ採用しない() throws {
        var d = Desk(); _ = try d.adopt(first)
        d.resources.docs = [:]
        #expect(throws: EditionAdoption.Failure.missingEdition("e1")) { try d.adopt(doc("e2", [p("b1", "x")])) }
    }
    @Test func 清書の材料では図の実体固定を出典へ戻す() throws {
        let uri = "kocr://b0042/fig/f0041-1", pinned = FigureRef.pin(uri, sha256: String(repeating: "a", count: 64))
        let doc = PrintDoc(eid: "e1", rid: "r-ch01", chapterID: "ch01", sections: [Section(sid: "s1", blocks: [Block(Meta("b1"), .fig(Fig(ref: pinned, size: .M)))])])
        let clean = try doc.unpinningFigures()
        #expect(clean.nodes.flatMap(\.figs) == [uri])
        #expect(doc.nodes.flatMap(\.figs) == [pinned], "保存する版は実体に固定したまま")
    }

}
