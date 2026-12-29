import Foundation
import RSFormat
import Testing

@testable import RKSheet

@Suite("差し込み位置") struct PositionTests {
    /// `b1`（11-1）、図 `b2`、場合分け `b3`（中に `b3a` = 11-3）、`b4`
    private func typeset(_ desk: Desk, _ eid: String = "e-1") {
        desk.adopt(eid, [
            block("b1", src: [at("11-1")]), ["bid": "b2", "k": "fig", "ref": .string(fig("f0011-1").description)],
            ["bid": "b3", "k": "cases", "items": [["bid": "b3a", "smd": "小", "src": [.string(at("11-3").description)]]]], block("b4"),
        ])
    }
    private func printed(_ bid: String, _ eid: String? = "e-1", rid: String = "r-ch01", sheet: UUID = sheetID) -> SourceRef {
        .printed(sheet: sheet, rid: rid, bid: bid, eid: eid)
    }
    private func flow(_ after: String?, _ eid: String = "e-1") -> InsertPosition { .flow(rid: "r-ch01", eid: eid, after: after) }

    @Test func 印刷のブロックと図はその直後() {
        let desk = Desk()
        typeset(desk)
        let model = desk.model
        #expect(model.insertPosition(for: [printed("b1")], in: "r-ch01") == flow("b1"))
        #expect(model.insertPosition(for: [printed("b3a")], in: "r-ch01") == flow("b3a"))
        #expect(model.insertPosition(for: [fig("f0011-1")], in: "r-ch01") == flow("b2"))
        // 本の出典で指しても、それを載せたブロックに行く
        #expect(model.insertPosition(for: [at("11-3")], in: "r-ch01") == flow("b3a"))
        // 別の章を見ていても、印刷のブロックはその章に置く
        #expect(model.insertPosition(for: [printed("b1")], in: "r-ch02") == flow("b1"))
    }

    @Test func 前の版のブロックは今の版の同じ番号を探し無ければ末尾() {
        let desk = Desk()
        typeset(desk)
        desk.adopt("e-2", [block("b1"), block("b9")])
        #expect(desk.model.insertPosition(for: [printed("b1", "e-1")], in: "r-ch01") == flow("b1", "e-2"))
        #expect(desk.model.insertPosition(for: [printed("b4", "e-1")], in: "r-ch01") == flow(nil, "e-2"))
    }

    @Test func 対象が無いか分からなければ流れの末尾で版が無ければ帯の末尾() {
        let desk = Desk()
        #expect(desk.model.insertPosition(for: [], in: "r-ch01") == .strip(rid: "r-ch01", after: nil))
        typeset(desk)
        let model = desk.model
        #expect(model.insertPosition(for: [], in: "r-ch01") == flow(nil))
        #expect(model.insertPosition(for: [.other("https://example.com")], in: "r-ch01") == flow(nil))
        #expect(model.insertPosition(for: [.object(UUID())], in: "r-ch01") == flow(nil))
        // ほかのシートのブロックは、このシートには置けない
        #expect(model.insertPosition(for: [printed("b1", sheet: UUID())], in: "r-ch01") == flow(nil))
        #expect(model.insertPosition(for: [printed("b1")], in: "r-ch02") == flow("b1"))
        #expect(model.insertPosition(for: [], in: "r-ch02") == .strip(rid: "r-ch02", after: nil))
    }

    @Test func 複数の対象は行き先の決まる最初のものに従う() {
        let desk = Desk()
        typeset(desk)
        #expect(desk.model.insertPosition(for: [.other("x"), at("77-7"), printed("b2"), printed("b1")], in: "r-ch01") == flow("b2"))
    }

    @Test func 拾いとそのカードは拾い帯の中() {
        let desk = Desk()
        let a = desk.pick("甲"), card = desk.card([.object(a)]), loose = desk.card([])
        let strip = InsertPosition.strip(rid: "r-ch01", after: a)
        #expect(desk.model.insertPosition(for: [.object(a)], in: "r-ch02") == strip)
        #expect(desk.model.insertPosition(for: [.object(card)], in: "r-ch01") == strip)
        #expect(desk.model.insertPosition(for: [.object(loose)], in: "r-ch01") == .strip(rid: "r-ch01", after: nil))
        #expect(desk.model.insertPosition(for: [at("11-1")], in: "r-ch01") == strip)
    }

    @Test func 織り込まれた拾いは織り込んだブロックの後ろ() {
        let desk = Desk()
        let a = desk.pick("甲", at("55-5"))
        typeset(desk)
        desk.set(a, ["props.state": "woven", "props.woven_into": ["eid": "e-1", "bid": "b4"]])
        #expect(desk.model.insertPosition(for: [.object(a)], in: "r-ch01") == flow("b4"))
        desk.adopt("e-2", [block("b1")])
        #expect(desk.model.insertPosition(for: [.object(a)], in: "r-ch01") == flow(nil, "e-2"))
    }

    @Test func 自由に置いた図の下に重ならずに並ぶ() throws {
        let desk = Desk()
        let image = desk.add("figure", inBand("r-ch01", .free, 40, 100), ["src": .string(fig("f0011-1").description)], size: [200, 120])
        let first = desk.card([.object(image)])
        #expect(desk.model.insertPosition(for: [.object(image)], in: "r-ch01") == .below(oid: first, rid: "r-ch01"))
        #expect(desk.state.object(first)?.anchors.first?.anchor == inBand("r-ch01", .free, 40, 228))
        // カードの高さは、組んだ後に RSObjects が書く
        desk.set(first, ["size": [539, 60]])
        let second = desk.card([fig("f0011-1")])
        #expect(desk.state.object(second)?.anchors.first?.anchor == inBand("r-ch01", .free, 40, 296))
        #expect(desk.strip().isEmpty)
        // ほかのリージョンから図を指したときは、そこへは飛ばない
        #expect(desk.model.insertPosition(for: [fig("f0011-1")], in: "r-ch02") == .strip(rid: "r-ch02", after: nil))
    }

    @Test func 印刷に付いた図へのカードはその図に付ける() {
        let desk = Desk()
        typeset(desk)
        let image = desk.add("image", onBlock("e-1", "b1"), size: [200, 120])
        let place = desk.model.placement(at: desk.model.insertPosition(for: [.object(image)], in: "r-ch01"), geometry: .init())
        #expect(place.anchor == Anchor(.object(oid: image, dx: 0, dy: 128, figure: nil)))
        #expect(place.insertion == nil)
    }

    /// カードと差し込みは同じ行為なので、1 回の undo で両方戻る（§5.6）。
    @Test func 版のあるリージョンではカードと差し込みを一緒に書き一緒に戻る() throws {
        let desk = Desk()
        desk.write([.lapStart(lap: 1, kind: "pass")])
        typeset(desk)
        let card = desk.card([printed("b1")]), group = desk.log.last!.grp!
        let insert = try #require(desk.state.inserts(in: "r-ch01").first)
        #expect(insert.ref == card)
        #expect(insert.after == "b1")
        #expect(insert.eid == "e-1")
        #expect(insert.kind == "qa")
        #expect(insert.iid.hasPrefix("i-"))
        let object = try #require(desk.state.object(card))
        #expect(object.size == [539, 0])
        #expect(object.lap == 1)
        #expect(object.anchors.first?.anchor == onBlock("e-1", "b1"))
        #expect(desk.model.contents()["r-ch01"]!.flow.objects == [card])
        #expect(desk.strip().isEmpty)
        // 続けて問えば、前のカードの後ろ
        #expect(desk.model.insertPosition(for: [.object(card)], in: "r-ch01") == flow("b1"))
        let next = desk.card([.object(card)])
        #expect(desk.state.inserts(in: "r-ch01").map(\.ref) == [card, next])
        desk.write([.undo(grp: group)])
        #expect(desk.state.inserts(in: "r-ch01").map(\.ref) == [next])
        #expect(desk.state.object(card) == nil)
    }

    @Test func 流れの末尾に入れたカードは次の版で残されなければ帯に出る() {
        let desk = Desk()
        typeset(desk)
        let card = desk.card([])
        #expect(desk.model.contents()["r-ch01"]!.flow.objects == [card])
        desk.adopt("e-2", [block("b1")])
        #expect(desk.strip() == [card])
        desk.adopt("e-3", [block("b1"), ["bid": "b2", "k": "keep", "ref": .string("obj:" + card.rsString)]])
        #expect(desk.strip().isEmpty)
        #expect(desk.model.contents()["r-ch01"]!.flow.objects == [card])
        #expect(desk.model.insertPosition(for: [.object(card)], in: "r-ch01") == flow("b2", "e-3"))
    }

    @Test func 重なり順はいちばん手前になる() {
        let desk = Desk()
        let a = desk.card([]), b = desk.card([]), z = [a, b].map { desk.state.object($0)!.z }
        #expect(z[0].utf8.lexicographicallyPrecedes(z[1].utf8))
        #expect(z.allSatisfy(FractionalIndex.isValid))
    }

    @Test func 結論は確度が足りれば選ばれた所に足りなければスレッドの所に落ちる() {
        let desk = Desk()
        typeset(desk)
        desk.card([printed("b4")], thread: "th-1")
        func position(_ confidence: Double, _ target: SourceRef? = nil) -> InsertPosition {
            desk.model.conclusionPosition(target: target, confidence: confidence, thread: "th-1", in: "r-ch02")
        }
        #expect(position(0.6, printed("b1")) == flow("b1"))
        #expect(position(0.59, printed("b1")) == flow("b4"))
        #expect(position(0.9) == flow("b4"))
        #expect(desk.model.conclusionPosition(target: nil, confidence: 1, thread: "th-9", in: "r-ch02") == .strip(rid: "r-ch02", after: nil))
    }
}
