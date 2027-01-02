import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore
import Testing

@testable import RSAppCore

@MainActor @Suite struct 開いているシート {
    private let store = JournalStore(applicationSupport: FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)"), vaultID: "v")
    private func open() async throws -> (LocalSheetSession, SheetDocument) {
        let s = try await store.openSheet(bookID: "b1", title: "本", chapters: [("ch01", "蒸気圧"), ("ch02", "沸騰")], device: device)
        return (s, SheetDocument(session: s, measure: { _ in (400, 300) }))
    }
    private func ended() { try? FileManager.default.removeItem(at: store.root.deletingLastPathComponent().deletingLastPathComponent()) }
    private func edition(_ eid: String, _ blocks: [(String, String)], sheet: UUID) throws -> Edition {
        let doc = PrintDoc(eid: eid, rid: "r-ch01", chapterID: "ch01", sections: [Section(sid: "s1", head: Head(num: "1", style: .boxed, text: "蒸気圧"), blocks: blocks.map { Block(Meta($0.0), .p(smd: $0.1)) })])
        return Edition(meta: EditionMeta(eid: eid, rid: "r-ch01", sheetID: sheet, createdAt: "2027-01-01T00:00:00+09:00", lap: 1, lapKind: "pass", parent: nil, reason: .typeset), print: try doc.json())
    }

    @Test func 変わったリージョンだけを知らせる() async throws {
        let (s, d) = try await open(); defer { ended() }
        var heard: [Set<String>?] = []
        d.onChange = { heard.append($0) }
        let p = PickDraft(kind: .term, source: "kocr://b1/b/1-1", text: "蒸気圧", rid: "r-ch01")
        let oid = d.pick(p)
        #expect(heard == [["r-ch01"]] && d.frame(of: oid) != nil)
        // 同じものは 2 回拾わない
        #expect(d.pick(p) == oid && s.state.objects.count == 1)
        s.undo()
        #expect(heard.count == 2 && heard[1] == nil && d.frame(of: oid) == nil)
    }

    @Test func 図は版が違えば拾い直せる() async throws {
        let (s, d) = try await open(); defer { ended() }
        let uri = "kocr://b1/fig/f1"
        let oldPick = PickDraft(kind: .figure, source: uri, text: "同じ説明", figure: uri, figureSHA256: String(repeating: "a", count: 64), rid: "r-ch01")
        let newPick = PickDraft(kind: .figure, source: uri, text: "同じ説明", figure: uri, figureSHA256: String(repeating: "b", count: 64), rid: "r-ch01")
        let first = d.pick(oldPick)
        #expect(d.pick(oldPick) == first && s.state.objects.count == 1)
        #expect(d.pick(newPick) != first && s.state.objects.count == 2)
    }

    @Test func 版を採用すると印刷層が出て_1回のundoで戻る() async throws {
        let (s, d) = try await open(); defer { ended() }
        let e = try edition("e-20270101-000000-ch01-aaaa", [("b1", "液体が蒸発できる圧力には限界がある。"), ("b2", "温度だけで決まる。")], sheet: s.manifest.sheetID)
        _ = try await s.writeEdition(e)
        let before = d.composed
        #expect(try d.preview(e).preview.scene.blocks.count >= 2)
        #expect(d.composed == before)  // プレビューでは何も変わらない
        try d.adopt(e)
        #expect(d.region("r-ch01")?.scene.eid == e.meta.eid && d.region("r-ch01")?.scene.block("b2") != nil)
        s.undo()
        #expect(d.region("r-ch01")?.scene.eid == nil && d.composed.scene == before.scene)
        s.redo()
        await s.flush()
        // 開き直しても、版の中身はファイルから読む
        let again = SheetDocument(session: try await LocalSheetSession.open(at: s.url, device: device))
        #expect(again.region("r-ch01")?.scene.blocks.isEmpty == true)
        await again.load()
        #expect(again.region("r-ch01")?.scene.block("b2") != nil)
    }

    @Test func 流れ込んでいる答えは_opにしないで見せる() async throws {
        let (s, d) = try await open(); defer { ended() }
        let card = UUID()
        s.append(AskCard.begin(question: "なぜ", engine: "test", confidence: nil, targets: [.region(rid: "r-ch01")], thread: "t", sheetID: "s", in: d.region("r-ch01")!.scene, oid: card))
        let count = s.state.objects.count, h0 = try #require(d.frame(of: card)).height
        d.show(draft: String(repeating: "温度が上がると、飛び出す分子が増えるから。", count: 12), for: card)
        #expect(try #require(d.frame(of: card)).height > h0)
        #expect(s.state.objects.count == count && s.state.object(card)?.text("a.smd") == "")
        d.show(draft: nil, for: card)
        #expect(d.frame(of: card)?.height == h0)
    }

    @Test func 絵を入れ_写し_消して_戻せる() async throws {
        let (s, d) = try await open(); defer { ended() }
        let top = try #require(d.composed.scene.top(of: "r-ch02"))
        let freeY = try #require(d.composed.scene.region("r-ch02")?.bands[.free]?.y)
        let info = { (sha: String) in AssetInfo(sha256: sha, ext: "png", bytes: 3, mime: "image/png", pixelWidth: 400, pixelHeight: 300) }
        let oid = try #require(try await d.insert(Data([1, 2, 3]), info: info, ext: "png", at: Point2D(60, top + freeY + 10), origin: "paste"))
        let box = try #require(d.frame(of: oid))
        #expect(abs(box.width / box.height - 4.0 / 3) < 0.01)
        let copy = d.duplicate(Selection(objectIDs: [oid]))
        #expect(copy.objectIDs.count == 1 && d.bounds(of: copy)?.x == box.x + 14)
        d.delete(Selection(objectIDs: [oid]))
        #expect(d.frame(of: oid) == nil && d.bounds(of: copy) != nil)
        s.undo()
        #expect(d.frame(of: oid) == box)
        // 重なり順
        d.reorder(oid, toFront: true)
        #expect(d.region("r-ch02")?.scene.objects.last?.oid == oid)
        d.reorder(oid, toFront: false)
        #expect(d.region("r-ch02")?.scene.objects.first?.oid == oid)
    }

    @Test func テキストは_空にすると消える() async throws {
        let (s, d) = try await open(); defer { ended() }
        s.append(ObjectFactory.text("メモ", at: Point2D(60, 60), in: d.region("r-ch01")!.scene))
        let oid = try #require(s.state.objects.first?.oid)
        #expect(d.setText(oid, "メモ").isEmpty)
        d.setText(oid, "書き直し")
        #expect(s.state.object(oid)?.text("smd") == "書き直し")
        d.setText(oid, " \n")
        #expect(s.state.objects.isEmpty)
    }

    @Test func 赤ペンの版を採用したら_元の赤ペンだけを隠す() async throws {
        let (s, d) = try await open(); defer { ended() }
        try d.adopt(try edition("e-20270101-000000-ch01-aaaa", [("b1", "液体が蒸発できる圧力。")], sheet: s.manifest.sheetID))
        let used = record(), later = record()
        for r in [used, later] { s.append([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: free("r-ch01", 10, 300), tags: ["akapen"]))], ink: [r], group: .new) }
        var e = try edition("e-20270102-000000-ch01-bbbb", [("b1", "液体が蒸発できる圧力には限界がある。")], sheet: s.manifest.sheetID)
        e.meta.reason = .akapen
        e.meta.details = ["inputs": ["marks": [.string(used.sid.rsString)]]]
        func hidden() -> [UUID] { d.region("r-ch01")!.strokes.filter(\.isHidden).map(\.sid) }
        try d.adopt(e)
        #expect(s.state.strokes.count == 2 && hidden() == [used.sid])
        s.undo()
        #expect(hidden().isEmpty)
    }

    @Test func 触った所と囲んだ所が_指すもの() async throws {
        let (s, d) = try await open(); defer { ended() }
        #expect(d.target(rid: "r-ch01", at: Point2D(100, 60)) == .region(rid: "r-ch01"))
        let e = try edition("e-20270101-000000-ch01-bbbb", [("b1", "液体が蒸発できる圧力には限界がある。"), ("b2", "温度だけで決まる。")], sheet: s.manifest.sheetID)
        try d.adopt(e)
        let scene = try #require(d.region("r-ch01")?.scene), b1 = try #require(scene.block("b1")).frame, b2 = try #require(scene.block("b2")).frame
        let uri = "rs://sheet/\(s.manifest.sheetID.rsString)/r/r-ch01/b/b1"
        let first = AskCard.Target.block(rid: "r-ch01", bid: "b1", uri: uri)
        #expect(d.target(rid: "r-ch01", at: b1.center) == first && d.frame(of: first) == b1)
        let circle = [b1.origin, Point2D(b1.maxX, b1.y), Point2D(b1.maxX, b1.maxY), Point2D(b1.x, b1.maxY)]
        #expect(d.target(rid: "r-ch01", circle: circle) == first)
        // 節と、余白を開く所
        #expect(d.section(rid: "r-ch01", at: b2.center) == "s1" && d.section(rid: "r-ch02", at: .zero) == nil)
        d.openSpace(rid: "r-ch01", at: Point2D(100, b2.y - 1))
        #expect(d.region("r-ch01")?.scene.block("b1")?.frame == b1)
        #expect(try #require(d.region("r-ch01")?.scene.block("b2")).frame.y >= b2.y + 48)
        // 読む幅
        let narrow = try #require(d.reading(rid: "r-ch01", sid: "s1", width: 360))
        #expect(narrow.height > 0 && !narrow.planes.glyph.isEmpty && d.reading(rid: "r-ch01", sid: "無い", width: 360) == nil)
    }

    @Test func 設定は_足りない項目や壊れた値があっても読める() throws {
        let file = LocalFile<AppSettings>(store.root.appending(path: "settings.json")); defer { ended() }
        #expect(file.load() == nil)
        var a = AppSettings()
        a.isDarkPaper = true; a.favorites = ["b1"]; a.writeScale = 3
        try file.save(a)
        #expect(file.load() == a)
        try Data(#"{"writeScale":9,"voice":5,"allowsFinger":true,"neu":1}"#.utf8).write(to: file.url)
        let b = try #require(file.load())
        #expect(b.writeScale == 3.2 && b.voice == "" && b.allowsFinger && !b.hasFinishedSetup)
    }
}
