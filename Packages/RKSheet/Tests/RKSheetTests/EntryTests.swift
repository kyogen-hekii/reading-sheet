import Foundation
import RSFormat
import RSStore
import Testing

@testable import RKSheet

@Suite("起動と配送") struct EntryTests {
    /// 届いてから、最初に開くまで（§5.4 A）。
    @Test func 走査で見つけた本のシートを作り第一章を開く() throws {
        let room = try Room(), entry = ReadingEntry(store: room.store)
        #expect(entry.launchTarget() == nil)
        try room.deliver()
        let notice = try #require(try room.store.scan().newDeliveries.first)
        let ref = try entry.onDelivery(notice)
        try room.store.acknowledge(notice)
        #expect(ref == SheetRef(sheetID: sheetID, bookID: book))
        #expect(room.store.openedSheet(ref.sheetID) == nil)
        #expect(entry.launchTarget() == LaunchTarget(sheet: ref, region: "r-ch01"))
        #expect(try room.store.scan().newDeliveries.isEmpty)
        let session = try room.store.openSheet(ref)
        #expect(session.state.regions.map(\.rid) == ["r-header", "r-ch01", "r-ch02", "r-ch03", "r-appendix"])
        // 自動で作ったものなので、undo では消えない
        #expect(try session.undo().isEmpty)
        #expect(session.state.regions.count == 5)
    }

    @Test func 配送し直しで増えた章だけを足し書いたものは残る() throws {
        let room = try Room(), entry = ReadingEntry(store: room.store)
        try room.deliver()
        let first = try #require(try room.store.scan().newDeliveries.first)
        let ref = try entry.onDelivery(first)
        try room.store.acknowledge(first)
        // シートを開いたまま届く
        let sheet = BookSheet(try room.store.openSheet(ref))
        let pick = try sheet.pick(PickDraft(.term, source: at("11-1"), text: "語"), in: "r-ch03")
        try room.deliver(version: 2, chapters: [1, 2, 3, 4])
        let second = try #require(try room.store.scan().updatedDeliveries.first)
        #expect(try entry.onDelivery(second) == ref)
        #expect(sheet.session.state.regions.map(\.rid) == ["r-header", "r-ch01", "r-ch02", "r-ch03", "r-ch04", "r-appendix"])
        // 開いている画面は閉じられていない
        try sheet.pick(PickDraft(.term, source: at("11-1"), text: "語"), in: "r-ch04")
        #expect(sheet.model().strips()["r-ch03"]?.map(\.oid) == [pick])
        let count = sheet.session.state.regions.count
        #expect(try entry.onDelivery(second) == ref)
        #expect(sheet.session.state.regions.count == count)
    }

    /// 新しいアプリの op を含むシートには書けない（§4.18）。失敗しても、開いたままにしない。
    @Test func 書けないシートに章が増えたら投げてシートを閉じる() throws {
        let room = try Room()
        try room.deliver()
        let ref = try ReadingEntry(store: room.store).onDelivery(try #require(try room.store.scan().newDeliveries.first))
        room.scheduler.settle()
        let ops = room.vault.appending(path: "library/定量分析 [b0042].sheet/ops/mac-0badc0de")
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)
        let line = #"{"v":9,"id":"mac-0badc0de.20261230T100000-aaaa.1","hlc":"2026-12-30T00:00:01.000Z~0000~mac-0badc0de","op":"future.thing"}"#
        try Data((line + "\n").utf8).write(to: ops.appending(path: "20261230T100000-aaaa.jsonl"))
        let session = try room.store.openSheet(ref)
        if let plan = try session.refresh() { session.applyMerge(plan) }
        #expect(session.isReadOnly)
        try room.deliver(version: 2, chapters: [1, 2, 3, 4])
        let notice = try #require(try room.store.scan().newDeliveries.first)
        #expect(throws: (any Error).self) { try ReadingEntry(store: room.store).onDelivery(notice) }
        // 開いていた画面の分だけが残る
        #expect(room.store.openedSheet(ref.sheetID) === session)
        try room.store.close(session)
        #expect(room.store.openedSheet(ref.sheetID) == nil)
    }

    @Test func 本の中身が違えばシートを作らない() throws {
        let room = try Room(), entry = ReadingEntry(store: room.store)
        try room.deliver()
        var notice = try #require(try room.store.scan().newDeliveries.first)
        notice.bookID = "b0099"
        #expect(throws: SheetError.self) { try entry.onDelivery(notice) }
        #expect(try room.store.sheets().isEmpty)
    }

    @Test func 前回の続きはVaultが無くても開け消えたシートは開かない() throws {
        let room = try Room()
        let sheet = try room.open()
        let state = LaunchState(sheetID: sheet.sheetID, bookID: book, region: "r-ch02", viewport: Viewport(x: 0, y: 120, zoom: 1.5), tool: #"{"pen":1}"#)
        room.store.updateLaunchState(state)
        try room.store.close(sheet.session)
        try room.relaunch(open: false)
        #expect(ReadingEntry(store: room.store).launchTarget()
            == LaunchTarget(sheet: sheet.session.ref, region: "r-ch02", viewport: state.viewport, tool: state.tool))
        room.store.updateLaunchState(LaunchState(sheetID: UUID(), bookID: "b0099"))
        #expect(ReadingEntry(store: room.store).launchTarget() == nil)
    }

    @Test func 初めてなら最後に届いた本を開く() throws {
        let room = try Room(), entry = ReadingEntry(store: room.store)
        for id in ["b0050", "b0010"] {
            try room.deliver(id, title: id)
            for notice in try room.store.scan().newDeliveries { _ = try entry.onDelivery(notice); try room.store.acknowledge(notice) }
        }
        #expect(entry.launchTarget()?.sheet.bookID == "b0010")
    }

    /// §5.4 B「最後に触ったリージョンの次の章」
    @Test func 外で聞いた後は最後に触った章の次を開く() throws {
        let room = try Room(), entry = ReadingEntry(store: room.store)
        let sheet = try room.open()
        #expect(entry.targetAfterListeningElsewhere(sheet).region == "r-ch01")
        try sheet.pick(PickDraft(.term, source: at("11-1"), text: "語"), in: "r-ch01")
        #expect(entry.targetAfterListeningElsewhere(sheet).region == "r-ch02")
        room.clock.advance(second)
        let sid = UUID()
        try sheet.session.perform([.inkAdd(InkAdd(sid: sid, chunk: "", rid: "r-ch02", anchor: inBand("r-ch02", .free)))], strokes: [stroke(sid)])
        #expect(entry.targetAfterListeningElsewhere(sheet).region == "r-ch03")
        room.store.updateLaunchState(LaunchState(sheetID: sheet.sheetID, bookID: book, region: "r-ch03", tool: "t"))
        let last = entry.targetAfterListeningElsewhere(sheet)
        #expect(last.region == "r-ch03" && last.tool == "t")
    }

    @Test func 本のシートの窓口は無いリージョンに拾わせず周回を始める() throws {
        let room = try Room(), sheet = try room.open()
        #expect(throws: SheetError.unknownRegion("r-ch99")) { try sheet.pick(PickDraft(.term, source: at("11-1"), text: "語"), in: "r-ch99") }
        let started = try sheet.startLap(1)
        #expect(started.map(\.lap) == [1])
        let pick = try sheet.pick(PickDraft(.figure, source: fig("f0011-1"), text: "容器", figure: "f0011-1"), in: "r-ch01")
        let object = try #require(sheet.session.state.object(pick))
        #expect(object.lap == 1)
        #expect(object.props == ["pk": "figure", "src": "kocr://b0042/fig/f0011-1", "text": "容器", "state": "new", "fig": "f0011-1"])
        #expect(throws: SheetError.lapNotAhead(current: 1, requested: 0)) { try sheet.startLap(0) }
        try sheet.session.undo()
        #expect(sheet.session.state.object(pick) == nil)
        // 同じ版は 1 度読めば覚えておく。無い版は nil
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1")])
        #expect(sheet.edition("e-1")?.print.blocks.count == 1)
        #expect(sheet.edition("e-9") == nil)
        #expect(sheet.model().prints["r-ch01"]?.eid == "e-1")
        #expect(sheet.facts().regions["r-ch01"]?.phase == .first)
    }
}
