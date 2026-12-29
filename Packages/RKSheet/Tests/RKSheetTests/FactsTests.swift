import Foundation
import RSFormat
import Testing

@testable import RKSheet

@Suite("段と材料と事象") struct FactsTests {
    private func phases(_ desk: Desk) -> [RegionPhase?] { ["r-ch01", "r-ch02", "r-ch03"].map { desk.facts.regions[$0]?.phase } }

    @Test func 版の採用から段が決まる() {
        let desk = Desk()
        #expect(phases(desk) == [.material, .material, .material])
        #expect(desk.facts.phase == .draft)
        #expect(desk.facts.chaptersTotal == 3)
        #expect(desk.facts.lap == 0 && desk.facts.lapKind == nil)
        desk.adopt("e-1", [block("b1")])
        desk.adopt("e-2", in: "r-ch02", [block("b1")])
        #expect(phases(desk) == [.first, .first, .material])
        #expect(desk.facts.phase == .draft)
        let group = desk.adopt("e-3", in: "r-ch03", [block("b1")])
        #expect(desk.facts.phase == .firstComplete)
        #expect(desk.facts.phase.rawValue == "first_complete")
        desk.adopt("e-4", [block("b1")])
        #expect(phases(desk) == [.revised, .first, .first])
        #expect(desk.facts.phase == .growing)
        #expect(desk.facts.regions["r-ch01"]?.edition == "e-4")
        // 初版の採用を取り消せば、段も戻る
        desk.write([.undo(grp: group)])
        #expect(desk.facts.phase == .draft)
    }

    @Test func 初版に戻せば初版の段になる() {
        let desk = Desk()
        desk.adopt("e-1", [block("b1")])
        desk.adopt("e-2", [block("b1")])
        desk.write([.edAdopt(rid: "r-ch01", eid: "e-1", prev: "e-2")])
        #expect(phases(desk)[0] == .first)
        // `edition.json` が届いていなければ、採用の記録だけで判定する
        desk.metas = [:]
        #expect(phases(desk)[0] == .revised)
    }

    @Test func 材料は今の版より後のものだけを数える() {
        let desk = Desk()
        desk.pick(); desk.card([]); desk.card([], kind: "concl")
        #expect(desk.facts.regions["r-ch01"]?.material == RegionMaterial(picks: 1, qas: 1, conclusions: 1))
        desk.adopt("e-1", [block("b1")])
        #expect(desk.facts.regions["r-ch01"]?.material.total == 0)
        let a = desk.pick(), group = desk.log.last!.grp!
        desk.pick(); desk.pick(rid: "r-ch02")
        desk.card([], kind: "concl", ["state": "ghost"])
        #expect(desk.facts.regions["r-ch01"]?.material == RegionMaterial(picks: 2))
        #expect(desk.facts.regions["r-ch02"]?.material == RegionMaterial(picks: 1))
        // 元の版に戻すと、その版ができた後のものがまた材料になる
        desk.adopt("e-2", [block("b1")])
        #expect(desk.facts.regions["r-ch01"]?.material.total == 0)
        desk.write([.edAdopt(rid: "r-ch01", eid: "e-1", prev: "e-2")])
        #expect(desk.facts.regions["r-ch01"]?.material == RegionMaterial(picks: 2))
        desk.write([.undo(grp: group)])
        #expect(desk.state.object(a) == nil)
        #expect(desk.facts.regions["r-ch01"]?.material == RegionMaterial(picks: 1))
    }

    @Test func スレッドの往復と対象を数える() {
        let desk = Desk()
        let a = desk.card([at("11-1")], thread: "th-1")
        desk.card([at("11-1"), at("11-2")], thread: "th-1")
        desk.card([], thread: "th-2")
        desk.set(a, ["props.turns.2": ["q": ["text": "もっと"], "a": ["smd": "はい", "state": "done"]]])
        #expect(desk.facts.threads == ["th-1": .init(turns: 3, targets: 2), "th-2": .init(turns: 1, targets: 0)])
    }

    @Test func 状態の変化を語彙どおりの事象にする() throws {
        let desk = Desk()
        desk.pick("前から")
        var watcher = SheetWatcher(desk.model, desk.facts)
        #expect(watcher.update(desk.model, desk.facts).isEmpty)

        let a = desk.pick("甲"), group = desk.log.last!.grp!
        let signals = watcher.update(desk.model, desk.facts)
        #expect(signals == [.pickAdded(oid: a, rid: "r-ch01", kind: "term"), .materialChanged(rid: "r-ch01", RegionMaterial(picks: 2))])
        #expect(signals.map(\.name) == ["pick.added", "region.material.changed"])
        #expect(signals[0].args == ["oid": .string(a.rsString), "rid": "r-ch01", "pk": "term"])
        #expect(signals[1].args == ["rid": "r-ch01", "picks": 2, "qas": 0, "concls": 0])

        // 取り消してやり直しても、拾いは 1 度しか知らせない
        desk.write([.undo(grp: group)])
        #expect(watcher.update(desk.model, desk.facts).map(\.name) == ["region.material.changed"])
        desk.write([.redo(grp: group)])
        #expect(watcher.update(desk.model, desk.facts).map(\.name) == ["region.material.changed"])

        for (n, rid) in ["r-ch01", "r-ch02", "r-ch03"].enumerated() { desk.adopt("e-\(n)", in: rid, [block("b1")]) }
        #expect(watcher.update(desk.model, desk.facts) == [.materialChanged(rid: "r-ch01", RegionMaterial()), .firstComplete])
        desk.adopt("e-9", [block("b1")])
        #expect(watcher.update(desk.model, desk.facts).isEmpty)
    }

    @Test func 章に入った事象は見出しをはさんでも前の章を覚えている() {
        let desk = Desk()
        var watcher = SheetWatcher(desk.model, desk.facts)
        #expect(watcher.viewportEntered("r-header", in: desk.state) == nil)
        #expect(watcher.viewportEntered("r-ch02", in: desk.state) == .regionEntered(rid: "r-ch02", index: 2, from: nil))
        #expect(watcher.viewportEntered("r-ch02", in: desk.state) == nil)
        #expect(watcher.viewportEntered("r-appendix", in: desk.state) == nil)
        let back = watcher.viewportEntered("r-ch01", in: desk.state)
        #expect(back == .regionEntered(rid: "r-ch01", index: 1, from: 2))
        #expect(back?.args == ["rid": "r-ch01", "index": 1, "from_index": 2])
    }
}
