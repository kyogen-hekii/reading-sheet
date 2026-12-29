import Foundation
import RSFormat
import Testing

/// 決まった枠を返すレイアウト。
private struct Frames: FrameSource {
    var bands: [String: Point2D] = ["": Point2D(0, 0), "free": Point2D(28, 500), "margin": Point2D(28, 400)]
    var blocks: [String: Rect2D] = [:]
    var figures: [String: Rect2D] = [:]
    var glyphs: [String: Point2D] = [:]
    var objects: [UUID: Rect2D] = [:]
    func bandOrigin(rid: String, band: Anchor.Band?) -> Point2D? { bands[band?.rawValue ?? ""] }
    func blockFrame(rid: String, eid: String, bid: String) -> Rect2D? { blocks[eid + "/" + bid] }
    func figureFrame(rid: String, eid: String, bid: String) -> Rect2D? { figures[eid + "/" + bid] }
    func glyphOrigin(rid: String, eid: String, bid: String, range: Range<Int>, quote: String) -> Point2D? { glyphs["\(eid)/\(bid)/\(range.lowerBound)"] }
    func objectFrame(oid: UUID) -> (rid: String, frame: Rect2D)? { objects[oid].map { (region, $0) } }
}

@Suite struct PlacementTests {
    @Test func 付き先の種類ごとの原点() {
        let oid = UUID()
        let frames = Frames(
            blocks: ["e-1/b1": Rect2D(28, 100, 539, 40)], figures: ["e-1/b4": Rect2D(300, 200, 143, 100)],
            glyphs: ["e-1/b2/34": Point2D(60, 120)], objects: [oid: Rect2D(40, 640, 200, 100)])
        func origin(_ t: Anchor.Target) -> Placed? { Placement.resolve(Anchor(t), frames) }

        #expect(origin(.region(rid: region, band: .free, x: 120, y: 40.5, eid: nil)) == Placed(rid: region, origin: Point2D(148, 540.5), scale: 1))
        #expect(origin(.region(rid: region, band: nil, x: 5, y: 6, eid: nil))?.origin == Point2D(5, 6))
        #expect(origin(.block(rid: region, eid: "e-1", bid: "b1", dx: -18, dy: 4, figure: nil))?.origin == Point2D(10, 104))
        #expect(origin(.text(rid: region, eid: "e-1", bid: "b2", range: 34..<39, quote: "飽和蒸気圧", dx: 0, dy: 11))?.origin == Point2D(60, 131))
        #expect(origin(.object(oid: oid, dx: 8, dy: -6, figure: nil))?.origin == Point2D(48, 634))
        // 図は、割合の位置と「今の幅 ÷ 書いたときの幅」の倍率。dx・dy は使わない。
        let figure = Anchor.FigurePosition(u: 0.5, v: 0.25, fw: 286)
        #expect(origin(.block(rid: region, eid: "e-1", bid: "b4", dx: 120, dy: 64, figure: figure)) == Placed(rid: region, origin: Point2D(371.5, 225), scale: 0.5))
        #expect(origin(.object(oid: oid, dx: 0, dy: 0, figure: .init(u: 0, v: 1, fw: nil))) == Placed(rid: region, origin: Point2D(40, 740), scale: 1))
        // 無いもの
        #expect(origin(.block(rid: region, eid: "e-9", bid: "b1", dx: 0, dy: 0, figure: nil)) == nil)
        #expect(origin(.object(oid: UUID(), dx: 0, dy: 0, figure: nil)) == nil)
        #expect(origin(.unknown(kind: "page")) == nil)
    }

    /// 配置の式 `O + s・M・p`
    @Test func 点の位置は原点と倍率とローカル変形で決まる() {
        let placed = Placed(rid: region, origin: Point2D(100, 200), scale: 2)
        let quarterTurn = Linear2D(0, 1, -1, 0)
        #expect(placed.transform(quarterTurn).apply(Point2D(10, 0)) == Point2D(100, 220))
    }

    /// REVISION-NOTES の筋書き 1: 余白を開いて、ブロックが 48pt 下がる
    @Test func ブロックが下がれば手書きもopなしで下がる() {
        var frames = Frames(blocks: ["e-1/b1": Rect2D(28, 100, 539, 40)])
        let anchor = blockAnchor("e-1", dx: 10, dy: 5)
        let before = Placement.resolve(anchor, frames)!
        frames.blocks["e-1/b1"]!.y += 48
        #expect(Placement.resolve(anchor, frames)!.origin == before.origin + Point2D(0, 48))
    }
}

@Suite struct EffectiveAnchorTests {
    let w = Writer(), sid = UUID()

    /// 筋書き 2: オフラインの 2 台が、それぞれ E1 と E2 を採用
    @Test func 並行した採用でも移動量は足し合わされない() {
        let clock = FakeClock()
        let a = Writer("ipad-1", clock: clock), b = Writer("ipad-2", clock: clock)
        let base = a.op(inkAdd(sid, blockAnchor("e-0")))
        let start = a.op(.edAdopt(rid: region, eid: "e-0", prev: nil))
        let ga = a.group(), gb = b.group()
        let first = [a.op(.edAdopt(rid: region, eid: "e-1", prev: "e-0"), ga), a.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-1", dx: 10))]), ga)]
        let second = [b.op(.edAdopt(rid: region, eid: "e-2", prev: "e-0"), gb), b.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-2", dx: 20))]), gb)]
        // 片方だけが知っているストローク
        let lonely = UUID()
        let extra = a.op(inkAdd(lonely, blockAnchor("e-1", dx: 7)))

        let state = Replay.apply(SheetState(), second + [extra] + first + [start, base])
        #expect(state.currentEdition(of: region) == "e-2")
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(blockAnchor("e-2", dx: 20), rid: region))
        #expect(state.effectiveAnchor(ofStroke: lonely) == .reanchor(from: blockAnchor("e-1", dx: 7), rid: region, to: "e-2"))
    }

    /// 筋書き 3: 移動 g1 → 採用 g2 の後に、g1 だけを undo
    @Test func 途中の移動だけをundoしても採用後の位置は変わらない() {
        let g1 = w.group(), g2 = w.group()
        var state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)), w.op(inkAdd(sid, blockAnchor("e-1"))),
            w.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-1", dx: 30))]), g1),
            w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1"), g2), w.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-2", dx: 30))]), g2),
        ])
        state.merge(w.op(.undo(grp: g1)))
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(blockAnchor("e-2", dx: 30), rid: region))
        // さらに採用を undo すると、書いたときの位置に正確に戻る
        state.merge(w.op(.undo(grp: g2)))
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(blockAnchor("e-1"), rid: region))
    }

    @Test func 前の版への復元で元の位置に戻る() {
        let margin = Anchor(.region(rid: region, band: .margin, x: 0, y: 0, eid: "e-2"), extra: ["from": ["eid": "e-1", "bid": "b1"]])
        let state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)), w.op(inkAdd(sid, blockAnchor("e-1", dx: 3))),
            w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1")), w.op(.inkAnchor(items: [.init(sid: sid, anchor: margin)])),
        ])
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(margin, rid: region))
        let restored = Replay.apply(state, [w.op(.edAdopt(rid: region, eid: "e-1", prev: "e-2"))])
        #expect(restored.effectiveAnchor(ofStroke: sid) == .use(blockAnchor("e-1", dx: 3), rid: region))
    }

    @Test func 版を持たない新しいアンカーは現在の版のものより優先される() {
        var state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)), w.op(inkAdd(sid, blockAnchor("e-1"))),
            w.op(.inkAnchor(items: [.init(sid: sid, anchor: freeAnchor(9, 9))])),
        ])
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(freeAnchor(9, 9), rid: region))
        // 自由領域にあるものは、版が変わっても付け替えが要らない
        state.merge(w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1")))
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(freeAnchor(9, 9), rid: region))
    }

    @Test func 別のリージョンへ動かしたら前のリージョンに引き戻されない() {
        var state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)), w.op(.edAdopt(rid: "r-ch04", eid: "e-9", prev: nil)),
            w.op(inkAdd(sid, blockAnchor("e-1"))),
            w.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-9", rid: "r-ch04"))])),
        ])
        #expect(state.effectiveAnchor(ofStroke: sid)?.rid == "r-ch04")
        state.merge(w.op(.edAdopt(rid: "r-ch04", eid: "e-10", prev: "e-9")))
        #expect(state.effectiveAnchor(ofStroke: sid) == .reanchor(from: blockAnchor("e-9", rid: "r-ch04"), rid: "r-ch04", to: "e-10"))
    }

    @Test func 初版の採用をundoした後に書いたものは版なしへ付け替える() {
        let adopt = w.group()
        let state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-1", prev: nil), adopt), w.op(inkAdd(sid, blockAnchor("e-1"))), w.op(.undo(grp: adopt)),
        ])
        #expect(state.effectiveAnchor(ofStroke: sid) == .reanchor(from: blockAnchor("e-1"), rid: region, to: nil))
    }

    @Test func 付いていたオブジェクトが消えたら次に新しいアンカー無ければ余白置き場() {
        let oid = UUID(), other = UUID(), pasted = w.group()
        let onObject = Anchor(.object(oid: oid, dx: 1, dy: 1, figure: nil))
        var state = Replay.apply(SheetState(), [
            w.op(addObject(oid, freeAnchor(rid: "r-ch04")), pasted), w.op(inkAdd(sid, freeAnchor(5))),
            w.op(.inkAnchor(items: [.init(sid: sid, anchor: onObject)])), w.op(inkAdd(other, onObject)),
        ])
        // リージョンは、付いているオブジェクトのもの
        #expect(state.effectiveAnchor(ofStroke: sid) == .use(onObject, rid: "r-ch04"))
        state.merge(w.op(.undo(grp: pasted)))
        // 版なしのアンカーは 1 つの後勝ちなので、前の自由領域のアンカーは残っていない
        #expect(state.effectiveAnchor(ofStroke: sid) == .margin(rid: region))
        #expect(state.effectiveAnchor(ofStroke: other) == .margin(rid: region))
    }

    @Test func 今のレイアウトで解けなければ次を試す() {
        let state = Replay.apply(SheetState(), [
            w.op(inkAdd(sid, freeAnchor(5))), w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)),
            w.op(.inkAnchor(items: [.init(sid: sid, anchor: blockAnchor("e-1", "無い"))])),
        ])
        let effective = state.effectiveAnchor(ofStroke: sid) { Placement.resolve($0, Frames()) != nil }
        #expect(effective == .use(freeAnchor(5), rid: region))
    }

    @Test func オブジェクトが輪になっていても止まる() {
        let a = UUID(), b = UUID()
        let state = Replay.apply(SheetState(), [
            w.op(addObject(a, Anchor(.object(oid: b, dx: 0, dy: 0, figure: nil)))), w.op(addObject(b, Anchor(.object(oid: a, dx: 0, dy: 0, figure: nil)))),
            w.op(inkAdd(sid, Anchor(.object(oid: a, dx: 0, dy: 0, figure: nil)))),
        ])
        #expect(state.effectiveAnchor(ofObject: a)?.rid == region)
        #expect(state.effectiveAnchor(ofStroke: sid)?.rid == region)
    }
}
