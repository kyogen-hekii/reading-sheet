import Foundation
import RSFormat
import Testing

@testable import RSStore

/// ほかの書き手の変更の合流（§4.16）。
@Suite(.timeLimit(.minutes(1))) struct MergeTests {
    @Test func 計画を作ってから反映する() throws {
        let w = try World(), (store, sheet) = try w.start()
        let mine = try sheet.draw()
        w.settle()
        let theirs = UUID(), other = Writer()
        try w.deliver([other.op(inkAdd(theirs, rid: "r-ch04"))], [stroke(theirs)])
        #expect(try store.scan().foreignOps.map(\.sheetID) == [w.sheetID])
        w.scheduler.drain()
        let plan = try #require(sheet.pendingMerge)
        #expect(plan.addedStrokes == [theirs] && plan.changedRegions == ["r-ch04"])
        // 反映するまで、画面の状態は変わらない。
        #expect(sheet.sids == [mine])
        #expect(sheet.applyMerge(plan))
        #expect(sheet.sids == [mine, theirs] && sheet.pendingMerge == nil)
        #expect(!sheet.applyMerge(plan))
        #expect(sheet.loadInk(sheet.state.strokes).waiting.isEmpty)
    }

    @Test func 待っている間に書いた分もundoも残る() throws {
        let w = try World(), (_, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        w.settle()
        try w.deliver([Writer().op(addText(UUID(), "よそ"))])
        let plan = try #require(try sheet.refresh())
        try sheet.perform([setText(oid, "二")])
        let late = try sheet.draw()
        #expect(sheet.applyMerge(plan))
        #expect(sheet.text(oid) == "二" && sheet.sids == [late])
        #expect(sheet.state.objects.count == 2)
        try sheet.undo()
        try sheet.undo()
        #expect(sheet.text(oid) == "一" && sheet.sids.isEmpty)
        // よそで書いたものは、こちらの undo では戻らない。
        try sheet.undo()
        #expect(sheet.state.objects.map { $0.props["smd"] } == ["よそ"])
        #expect(try sheet.undo().isEmpty)
        let state = canon(sheet.state)
        w.settle()
        let (_, again) = try w.start()
        #expect(canon(again.state) == state)
    }

    @Test func さらに新しい変更が来たら古い計画は使わない() throws {
        let w = try World(), (_, sheet) = try w.start()
        w.settle()
        let other = Writer(), a = UUID(), b = UUID()
        try w.deliver([other.op(inkAdd(a))])
        let first = try #require(try sheet.refresh())
        try w.deliver([other.op(inkAdd(b))])
        let mine = try sheet.draw()
        let second = try #require(try sheet.refresh())
        #expect(!sheet.applyMerge(first))
        #expect(second.addedStrokes == [a, b])
        #expect(sheet.applyMerge(second))
        #expect(sheet.sids == [a, b, mine])
    }

    @Test func opより後に届いたインクは届いてから見える() throws {
        let w = try World(), (_, sheet) = try w.start()
        w.settle()
        let sid = UUID(), other = Writer()
        try w.deliver([other.op(inkAdd(sid))])
        sheet.applyMerge(try #require(try sheet.refresh()))
        #expect(sheet.loadInk(sheet.state.strokes).waiting == [sid])
        try w.deliver([], [stroke(sid)])
        let ink = sheet.loadInk(sheet.state.strokes)
        #expect(ink.waiting.isEmpty && ink.records[sid] == stroke(sid))
    }

    @Test func 競合コピーに入った行も拾い重なりは一度だけ数える() throws {
        let w = try World(), (_, sheet) = try w.start()
        w.settle()
        let other = Writer(), a = other.op(inkAdd(UUID())), b = other.op(inkAdd(UUID())), c = other.op(inkAdd(UUID()))
        try w.deliver([a, b])
        try w.deliver([a, c], session: "20261230T100000-aaaa 2")
        sheet.applyMerge(try #require(try sheet.refresh()))
        #expect(sheet.sids.count == 3)
        #expect(Set(sheet.watermark.keys).isSuperset(of: ["\(mac)/20261230T100000-aaaa", "\(mac)/20261230T100000-aaaa 2"]))
    }

    @Test func 変わるものが無ければ待たずに終わる() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.draw()
        #expect(try sheet.refresh() == nil)
        #expect(sheet.pendingMerge == nil && sheet.sids.count == 1)
    }

    @Test func 版の採用と問答の差し込みも計画に入る() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.perform([.regionAdd(RegionAdd(rid: region, kind: "chapter", order: "a0"))])
        try sheet.perform([.edAdopt(rid: region, eid: "e-1", prev: nil)])
        w.settle()
        let other = Writer(at: w.scheduler.nowMS)
        try w.deliver([other.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1")), other.op(.lapStart(lap: 2, kind: "deepen"))])
        let plan = try #require(try sheet.refresh())
        #expect(plan.editionChanges == [region: .init(from: "e-1", to: "e-2")])
        #expect(plan.changedRegions == [region] && plan.sheetChanged)
        #expect(sheet.applyMerge(plan))
        // 周回は、以後に書く op に付く。
        #expect(sheet.stamp([inkAdd(UUID())])[0].lap == 2)
    }

    @Test func 書いている最中に別の列で合流しても何も落ちない() async throws {
        let w = try World(), (store, sheet) = try w.start()
        w.settle()
        let other = Writer(), log = w.package
        let theirs = Task.detached {
            for _ in 0..<40 {
                try SegmentWriter(package: log, device: mac, session: "20261230T100000-aaaa").append(ops: [other.box.op(inkAdd(UUID()))])
                if let plan = try sheet.refresh() { sheet.applyMerge(plan) }
            }
        }
        for n in 0..<200 {
            try sheet.draw()
            if n % 10 == 0 { try sheet.flush() }
        }
        try await theirs.value
        if let plan = try sheet.refresh() { sheet.applyMerge(plan) }
        try sheet.flush()
        #expect(sheet.sids.count == 240)
        #expect(try ops(w.journal(store)).count == 200)
        let state = canon(sheet.state)
        w.settle()
        let (_, again) = try w.start()
        #expect(canon(again.state) == state)
    }

    @Test func 起動用キャッシュの水位より後の自分のopをジャーナルから読める() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.draw()
        try sheet.flush()
        let watermark = sheet.watermark
        try sheet.draw()
        try sheet.draw()
        try sheet.flush()
        let last = sheet.state.strokes.map(\.sid)
        let store = try w.launch(open: false)
        let late = try store.journalOps(sheet.ref, after: watermark)
        #expect(late.count == 2 && late == late.sorted { $0.hlc < $1.hlc })
        #expect(try store.journalOps(sheet.ref, after: [:]).count == 3)
        #expect(try store.journalOps(sheet.ref, after: sheet.watermark).isEmpty)
        #expect(last.count == 3)
    }

    @Test func 知らせが届く() async throws {
        let w = try World(), (_, sheet) = try w.start()
        var updates = sheet.updates.makeAsyncIterator()
        let sid = try sheet.draw()
        guard case .appended(let ops)? = await updates.next() else { Issue.record("appended が来ない"); return }
        #expect(ops.count == 1)
        try sheet.undo()
        guard case .toggled(_, let items)? = await updates.next() else { Issue.record("toggled が来ない"); return }
        #expect(items.strokes == [sid])
        w.faults.fail(.sync, "jsonl")
        w.wait(500)
        guard case .flushFailed? = await updates.next() else { Issue.record("flushFailed が来ない"); return }
        try w.deliver([Writer().op(inkAdd(UUID()))])
        w.settle()
        let plan = try #require(try sheet.refresh())
        guard case .mergeReady(let ready)? = await updates.next() else { Issue.record("mergeReady が来ない"); return }
        #expect(ready == plan)
    }
}

extension Writer {
    /// 1 つのタスクだけが使う前提で、別のタスクへ渡す。
    fileprivate var box: Box { Box(writer: self) }
    fileprivate struct Box: @unchecked Sendable {
        let writer: Writer
        func op(_ body: OpBody) -> Op { writer.op(body) }
    }
}
