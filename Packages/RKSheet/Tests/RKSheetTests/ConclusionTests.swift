import Foundation
import RSFormat
import RSStore
import Testing

@testable import RKSheet

@Suite("会話の結論を置く") struct ConclusionTests {
    private let room: Room, sheet: BookSheet
    init() throws {
        room = try Room()
        sheet = try room.open()
    }
    private func printed(_ bid: String, _ rid: String = "r-ch01", _ eid: String = "e-1") -> SourceRef { .printed(sheet: sheet.sheetID, rid: rid, bid: bid, eid: eid) }
    private func draft(_ smd: String = "結論", _ target: SourceRef? = nil, _ rid: String? = nil, _ confidence: Double? = nil, xid: String? = nil) -> ConclusionDraft {
        ConclusionDraft(thread: "th-1", smd: smd, kind: .definition, target: target, rid: rid, confidence: confidence, xid: xid)
    }
    private func object(_ oid: UUID) throws -> SheetObject { try #require(sheet.session.state.object(oid)) }
    private func inserts(_ rid: String = "r-ch01") -> [UUID?] { sheet.session.state.inserts(in: rid).map(\.ref) }
    private var conclusions: [UUID] { sheet.session.state.objects.filter { $0.kind == "concl" }.map(\.oid) }

    @Test func 選ばれたブロックの直後に置きundoで戻る() throws {
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1"), block("b2")])
        let card = try sheet.ask([printed("b1")], thread: "th-1")
        let oid = try sheet.placeConclusion(draft("定義は三つ", printed("b2"), "r-ch01", 0.8, xid: "x-1"), in: "r-ch01")
        #expect(try object(oid).props == [
            "smd": "定義は三つ", "kind": "definition", "thread": "th-1", "from": [.string(card.rsString)], "placed": "auto", "state": "provisional",
            "target": .string(printed("b2").description), "conf": 0.8, "xid": "x-1",
        ])
        let insert = try #require(sheet.session.state.inserts(in: "r-ch01").last)
        #expect(insert.ref == oid && insert.after == "b2" && insert.kind == "obj")
        // 運び方が同じ操作を呼び直しても、増えない
        #expect(try sheet.placeConclusion(draft("定義は三つ", printed("b2"), "r-ch01", 0.8, xid: "x-1"), in: "r-ch01") == oid)
        #expect(conclusions == [oid])
        try sheet.session.undo()
        #expect(conclusions.isEmpty)
        #expect(inserts() == [card])
    }

    /// 会話をした章ではなく、選ばれた場所の章に落ちる。
    @Test func 候補が別の章の本文ならその章の拾いの直後に置く() throws {
        let here = try sheet.pick(PickDraft(.term, source: at("11-1"), text: "ここ"), in: "r-ch01")
        let there = try sheet.pick(PickDraft(.term, source: at("21-4"), text: "むこう"), in: "r-ch02")
        try sheet.ask([.object(here)], "番目", "答え", thread: "th-1")
        let clock = room.clock
        let candidates = AskContextBuilder(sheet: sheet, book: SampleBook(), region: "r-ch01", now: { clock.ms }).conclusionCandidates(thread: "th-1")
        #expect(candidates.first?.rid == "r-ch01")
        #expect(candidates.allSatisfy { $0.rid != nil })
        let oid = try sheet.placeConclusion(draft("結論", at("21-4"), "r-ch02", 0.9), in: "r-ch01")
        #expect(sheet.model().strips()["r-ch02"]?.map(\.oid) == [there, oid])
        // 同じ出典の拾いが無ければ、その章の帯の末尾
        let end = try sheet.placeConclusion(draft("結論", at("31-4"), "r-ch03", 0.9), in: "r-ch01")
        #expect(sheet.model().strips()["r-ch03"]?.map(\.oid) == [end])
    }

    @Test func 確度が足りなければスレッドのカードに続け場所は記録しない() throws {
        let a = try sheet.pick(PickDraft(.term, source: at("11-1"), text: "甲"), in: "r-ch01")
        let b = try sheet.pick(PickDraft(.term, source: at("11-2"), text: "乙"), in: "r-ch01")
        let card = try sheet.ask([.object(a)], thread: "th-1")
        let oid = try sheet.placeConclusion(draft("結論", at("21-4"), "r-ch02", 0.5), in: "r-ch01")
        #expect(sheet.model().strips()["r-ch01"]?.map(\.oid) == [a, card, oid, b])
        #expect(try object(oid).props["target"] == nil)
        #expect(try object(oid).props["conf"] == 0.5)
    }

    /// §15.9: オフラインの間の仮置きを、戻ってから作り直す。
    @Test func 手を入れていない仮置きだけを置き換える() throws {
        try sheet.ask([at("11-1")], thread: "th-1")
        let first = try sheet.placeConclusion(draft("一行目"), in: "r-ch01")
        let second = try sheet.placeConclusion(draft("作り直し", xid: "x-1"), in: "r-ch01")
        #expect(conclusions == [second])
        // 1 回の undo で、置き換える前に戻る
        try sheet.session.undo()
        #expect(conclusions == [first])
        try sheet.session.redo()
        try sheet.keepConclusion(second)
        let third = try sheet.placeConclusion(draft("続きの結論", xid: "x-2"), in: "r-ch01")
        #expect(conclusions == [second, third])
        #expect(try object(second).props["state"] == "kept")
    }

    @Test func 場所を変えると前の差し込みは外れ手を入れたものになる() throws {
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1"), block("b2")])
        let a = try sheet.pick(PickDraft(.term, source: at("21-1"), text: "甲"), in: "r-ch02")
        try sheet.ask([printed("b1")], thread: "th-1")
        let oid = try sheet.placeConclusion(draft("結論", printed("b2"), "r-ch01", 0.9), in: "r-ch01")
        try sheet.moveConclusion(oid, to: .object(a), in: "r-ch02")
        #expect(!inserts().contains(oid))
        #expect(sheet.model().strips()["r-ch02"]?.map(\.oid) == [a, oid])
        try sheet.moveConclusion(oid, to: printed("b1"), in: "r-ch01")
        #expect(sheet.session.state.inserts(in: "r-ch01").filter { $0.ref == oid }.map(\.after) == ["b1"])
        #expect(try object(oid).props["placed"] == "user")
        #expect(try object(oid).props["state"] == "kept")
        // 1 回で前の場所に戻る
        try sheet.session.undo()
        #expect(sheet.model().strips()["r-ch02"]?.map(\.oid) == [a, oid])
        // 拾いの無い章へ動かしても、スレッドのカードには引き戻されない
        try sheet.moveConclusion(oid, to: at("31-1"), in: "r-ch03")
        #expect(sheet.model().strips()["r-ch03"]?.map(\.oid) == [oid])
    }

    @Test func やめれば結論だけが消え無いリージョンには置かない() throws {
        try sheet.ask([at("11-1")], thread: "th-1")
        var ghost = draft("置く前に")
        ghost.mode = .ghost
        let oid = try sheet.placeConclusion(ghost, in: "r-ch01")
        #expect(try object(oid).props["state"] == "ghost")
        #expect(sheet.facts().regions["r-ch01"]?.material.conclusions == 0)
        let pick = try sheet.pick(PickDraft(.term, source: at("11-2"), text: "後"), in: "r-ch01")
        try sheet.removeConclusion(oid)
        #expect(conclusions.isEmpty)
        #expect(sheet.session.state.object(pick) != nil)
        var lost = draft()
        lost.thread = "th-9"
        #expect(throws: SheetError.unknownRegion("r-ch99")) { try sheet.placeConclusion(lost, in: "r-ch99") }
        #expect(throws: SheetError.unknownRegion("r-ch99")) { try sheet.moveConclusion(try sheet.placeConclusion(lost, in: "r-ch01"), to: at("1-1"), in: "r-ch99") }
    }
}
