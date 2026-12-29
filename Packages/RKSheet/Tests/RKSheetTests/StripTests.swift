import Foundation
import RSFormat
import Testing

@testable import RKSheet

@Suite("リージョンの中身と拾い帯") struct StripTests {
    @Test func 拾いは作った順に種類と周回を付けて並ぶ() {
        let desk = Desk()
        desk.write([.lapStart(lap: 1, kind: "pass")])
        let a = desk.pick("蒸気圧"), b = desk.pick("文", at("11-2"), kind: "passage")
        desk.write([.lapStart(lap: 2, kind: "deepen")])
        let c = desk.pick("図", fig("f0011-1"), kind: "figure")
        let other = desk.pick(rid: "r-ch02")
        let items = desk.model.contents()["r-ch01"]!
        #expect(items.strip.map(\.oid) == [a, b, c])
        #expect(items.strip.map(\.kind) == [.term, .passage, .figure])
        #expect(items.strip.map(\.lap) == [1, 1, 2])
        #expect(items.laps == [1, 2])
        #expect(desk.strip("r-ch02") == [other])
    }

    @Test func カードは対象の拾いの直後に作った順で並び対象が無ければ末尾() {
        let desk = Desk()
        let a = desk.pick("甲", at("11-1")), b = desk.pick("乙", at("11-2"))
        let free = desk.card([])
        let first = desk.card([.object(a)]), second = desk.card([.object(a)])
        // 本の出典で指しても、同じ所を拾っていればその直後
        let bySource = desk.card([at("11-2")])
        #expect(desk.strip() == [a, first, second, b, bySource, free])
        // 後から増えた拾いは、対象の無いカードの前に入る
        let c = desk.pick("丙", at("11-3"))
        #expect(desk.strip() == [a, first, second, b, bySource, c, free])
    }

    @Test func undoとredoで並びも戻る() {
        let desk = Desk()
        let a = desk.pick("甲"), b = desk.pick("乙", at("11-2"))
        let card = desk.card([.object(a)]), group = desk.log.last!.grp!
        #expect(desk.strip() == [a, card, b])
        desk.write([.undo(grp: group)])
        #expect(desk.strip() == [a, b])
        desk.write([.redo(grp: group)])
        #expect(desk.strip() == [a, card, b])
        // 対象の拾いを消しても、カードは残って末尾に出る
        desk.write([.objDel(oid: a)])
        #expect(desk.strip() == [b, card])
    }

    @Test func 確度の低い結論はスレッドのカードに続く() {
        let desk = Desk()
        let a = desk.pick("甲"), b = desk.pick("乙", at("11-2"))
        let card = desk.card([.object(a)], thread: "th-1")
        let low = desk.card([at("99-9")], kind: "concl", thread: "th-1", ["conf": 0.3])
        #expect(desk.strip() == [a, card, low, b])
    }

    @Test func 帯の外へ動かした拾いは自由領域に出る() {
        let desk = Desk()
        let a = desk.pick(), b = desk.pick("乙", at("11-2"))
        desk.set(a, ["anchor": inBand("r-ch01", .free, 10, 20).json])
        #expect(desk.strip() == [b])
        #expect(desk.model.contents()["r-ch01"]!.free.objects == [a])
    }

    @Test func 織り込まれた拾いは消え使われなかったと版が言えば残る() {
        let desk = Desk()
        let a = desk.pick(), b = desk.pick("乙", at("11-2"))
        desk.adopt("e-1", unused: [b], [block("b1", lineage: [.object(a)])])
        for oid in [a, b] { desk.set(oid, ["props.state": "woven"]) }
        #expect(desk.strip() == [b])
        // 清書した後に拾ったものは、まだ織り込まれていない
        let c = desk.pick("丙")
        #expect(desk.strip() == [b, c])
    }

    @Test func 手書きとオブジェクトを付き先の帯に仕分ける() {
        let desk = Desk()
        desk.adopt("e-1", [block("b1"), block("b2")])
        let onText = desk.ink(onBlock("e-1", "b1")), margin = desk.ink(inBand("r-ch01", .margin)), free = desk.ink(inBand("r-ch01", .free))
        let old = desk.ink(onBlock("e-0", "b1"))
        let image = desk.add("image", onBlock("e-1", "b2")), note = desk.add("text", inBand("r-ch01", .free))
        let voice = desk.add("audio", inBand("r-ch01", .free), ["ak": "commentary"])
        let hidden = desk.card([], ["vis": "hidden"])
        let content = desk.model.contents()["r-ch01"]!
        #expect(content.flow.strokes == [onText])
        #expect(content.flow.objects.first == image)
        #expect(content.margin.strokes == [margin])
        #expect(content.free.strokes == [free])
        #expect(content.free.objects.contains(note))
        #expect(content.needsReanchor.strokes == [old])
        #expect(content.commentary == voice)
        #expect(!content.free.objects.contains(hidden) && !content.strip.map(\.oid).contains(hidden))
        #expect(desk.model.contents()["r-ch02"]!.flow.isEmpty)
    }

    /// 実物の版と同じ入れ子（場合分け・例題・図の列）を、読む順に引ける。
    @Test func 版の索引は入れ子の要素と図をたどる() {
        let figure = UUID(), kept = UUID()
        let index = PrintIndex(printJSON("e-1", [
            block("b1", "p", "限界", src: [at("11-3")]),
            [
                "bid": "b2", "k": "cases",
                "items": [["bid": "b2a", "label": "ⅰ", "smd": "小さい", "src": [.string(at("11-4").description)], "fig": .string("obj:" + figure.rsString)], ["bid": "b2b", "smd": "大きい"]],
            ],
            ["bid": "b3", "k": "fig", "ref": .string(fig("f0011-1").description), "caption": "容器"],
            ["bid": "b4", "k": "keep", "ref": .string("obj:" + kept.rsString)],
        ]))
        #expect(index.blocks.map(\.bid) == ["b1", "b2", "b2a", "b2b", "b3", "b4"])
        #expect(index.block("b2a")?.root == "b2")
        #expect(index.text(ofRoot: "b2") == "ⅰ 小さい\n大きい")
        #expect(index.headings == ["蒸気圧"])
        #expect(index.kept == [kept])
        let (before, after) = index.neighbors(of: "b2b", count: 1)
        #expect(before == ["b1"])
        #expect(after == ["b3"])
        func showing(_ ref: SourceRef) -> String? { index.block(showing: ref, objects: { $0 == figure ? fig("f0012-1") : nil })?.bid }
        #expect(showing(at("11-4")) == "b2a")
        #expect(showing(fig("f0011-1")) == "b3")
        #expect(showing(fig("f0012-1")) == "b2a")
        #expect(showing(.object(kept)) == "b4")
        #expect(showing(at("99-1")) == nil)
    }
}
