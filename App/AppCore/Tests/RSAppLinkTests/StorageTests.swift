import Foundation
import RKTypeset
import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjectsCore
import RSStore
import Testing

@testable import RSAppLink

/// 端末 1 台分。`Application Support/` と、選べるフォルダ。
final class Pad: Sendable {
    let root: URL, device: String
    init(_ device: String = "ipad-3fa1c2d0") {
        self.device = device
        root = FileManager.default.temporaryDirectory.appending(path: "link-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    var support: URL { root.appending(path: "support") }
    func folder(_ name: String) -> URL {
        let url = root.appending(path: name)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    /// 待ち時間を縮めたもの
    static var quick: StoreTuning {
        var t = StoreTuning.proposed
        t.flushInterval = 20; t.idleDelay = 40; t.minimumInterval = 0; t.retryDelays = [20]; t.scanInterval = 100
        return t
    }
    func launch(start: Bool = true) async throws -> Storage {
        let s = try Storage(support: support, device: device, tuning: Self.quick)
        if start { try await s.start() }
        return s
    }
}

func record(_ sid: UUID = UUID()) -> StrokeRecord {
    let some = [Float](repeating: 0.5, count: 3)
    return StrokeRecord(
        sid: sid, inkType: "pen", color: [0, 0, 0, 1], seed: 1, createdAt: 1_800_000_000, x: [0, 20, 40], y: [0, 4, 0], time: [0, 0.05, 0.1],
        width: [2, 2, 2], height: [2, 2, 2], opacity: some, force: some, azimuth: some, altitude: some)
}
func free(_ rid: String, _ x: Double, _ y: Double) -> RSFormat.Anchor { RSFormat.Anchor(.region(rid: rid, band: .free, x: x, y: y, eid: nil)) }

extension RSAppCore.SheetSession {
    /// 1 本書く。
    @discardableResult func draw(_ rid: String = "r-ch01") -> UUID {
        let r = record()
        append([.inkAdd(InkAdd(sid: r.sid, chunk: "よそのファイル", rid: rid, anchor: free(rid, 10, 10)))], ink: [r], group: .new)
        return r.sid
    }
}

extension SheetState {
    func isStrokeAlive(_ sid: UUID) -> Bool { strokes.contains { $0.sid == sid } }
}

/// `ok` が真になるまで待つ（2 秒まで）。
@MainActor func eventually(_ ok: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return ok()
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 保存場所 {
    private let chapters = [(id: "ch01", title: "蒸気圧"), (id: "ch02", title: "沸騰")]
    private func open(_ s: Storage) async throws -> StoreSheetSession { try await s.sheet(book: "b1", title: "本", chapters: chapters) }
    private func packages(_ vault: URL) -> [String] { Files.names(vault.appending(path: "library")) }

    @Test func 選ぶ前から書けて_開き直しても残る() async throws {
        let pad = Pad(), storage = try await pad.launch()
        #expect(storage.isLocal && storage.status.isReachable)
        let s = try await open(storage)
        #expect(s.state.regions.map(\.rid) == ["r-header", "r-ch01", "r-ch02", "r-appendix"] && !s.canUndo)
        var heard: [SheetChange.Source] = []
        s.observe { heard.append($0.source) }
        let sid = s.draw()
        #expect(s.ink(sid) != nil && s.state.isStrokeAlive(sid) && s.canUndo && s.journal.pending > 0)
        #expect(s.state.strokes[0].chunk != "よそのファイル")
        #expect(s.undo().count == 1 && !s.state.isStrokeAlive(sid) && s.canRedo)
        #expect(s.redo().count == 1 && s.state.isStrokeAlive(sid))
        #expect(heard == [.local, .undo, .undo])
        #expect(s.history(limit: 10).steps.map(\.title) == ["ストローク"])
        await s.flush()
        #expect(s.journal.pending == 0 && s.journal.lastError == nil && s.journal.lastFlushAt != nil)
        try await s.close()

        let again = try await pad.launch()
        #expect(await again.sheets().map(\.title) == ["本"])
        let t = try await again.sheet(RSID.sheet(bookID: "b1"))
        #expect(t.state.isStrokeAlive(sid) && t.ink(sid) != nil && t.state.regions.count == 4)
        // 履歴も続きから
        #expect(await eventually { t.canUndo && t.history(limit: 10).steps.map(\.title) == ["ストローク"] })
        t.undo()
        #expect(!t.state.isStrokeAlive(sid))
    }

    @Test func 自動のopは1つにまとまり_戻す対象にならない() async throws {
        let pad = Pad(), storage = try await pad.launch(), s = try await open(storage)
        let ops = s.append(automatic: [(.lapStart(lap: 1, kind: "pass"), 1), (.sheetSet(path: "title", value: "新しい題"), nil)])
        #expect(ops.count == 2 && Set(ops.map(\.grp)).count == 1 && ops[0].lap == 1 && !s.canUndo)
    }

    @Test func 後でフォルダを選ぶと_書いたものがそのまま移る() async throws {
        let pad = Pad(), storage = try await pad.launch(), s = try await open(storage)
        let sid = s.draw(), sha = try await s.writeAsset(Data("絵".utf8), ext: "png")
        try storage.store.system().write("flows/active.json", Data("{}".utf8), expectedHash: nil)
        try await s.close()
        let folder = pad.folder("iCloud"), before = storage.store.openedVault!.id
        let gitFile = storage.localRoot.appending(path: ".git/refs/heads/main")
        try FileManager.default.createDirectory(at: gitFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("commit\n".utf8).write(to: gitFile)
        try await storage.choose(.folder(folder))
        #expect(!storage.isLocal && storage.store.openedVault?.id == before && !Files.exists(storage.localRoot))
        #expect((try? String(contentsOf: folder.appending(path: ".git/refs/heads/main"), encoding: .utf8)) == "commit\n")
        let t = try await open(storage)
        #expect(t.state.isStrokeAlive(sid) && t.ink(sid) != nil && Files.exists(t.assetURL(sha, ext: "png")))
        let later = t.draw()
        await storage.enterBackground()
        // 選んだフォルダだけから読み直しても、両方ある。
        let package = try SheetPackage(opening: folder.appending(path: "library").appending(path: try #require(packages(folder).first)))
        var state = SheetState()
        state.merge(try package.loadOps().ops)
        #expect(state.isStrokeAlive(sid) && state.isStrokeAlive(later) && Files.exists(package.url.appending(path: "assets/\(sha).png")))
        #expect(Files.exists(folder.appending(path: "_system/flows/active.json")))
        // 次の起動では、選んだ方を開く。
        try await t.close()
        let again = try await pad.launch()
        #expect(!again.isLocal && again.store.openedVault?.root.lastPathComponent == "iCloud")
    }

    @Test func もう使っているフォルダを選ぶと_両方のノートが合わさる() async throws {
        let folder: URL, theirs: UUID
        let mac = Pad("ipad-bbbbbbbb")
        folder = mac.folder("iCloud")
        do {
            let storage = try await mac.launch()
            try await storage.choose(.folder(folder))
            let s = try await open(storage)
            theirs = s.draw()
            await storage.enterBackground()
            try await s.close()
        }
        let pad = Pad("ipad-aaaaaaaa"), storage = try await pad.launch(), s = try await open(storage), mine = s.draw()
        let memo = try await storage.sheet(book: "memo-x", title: "メモ", chapters: []), note = memo.draw("r-header")
        try await s.close(); try await memo.close()
        let old = storage.store.openedVault!.id
        try await storage.choose(.folder(folder))
        let titles = Set(await storage.sheets().map(\.title))
        #expect(storage.store.openedVault!.id != old && titles == ["本", "メモ"])
        let t = try await open(storage)
        #expect(await eventually { t.state.isStrokeAlive(theirs) && t.state.isStrokeAlive(mine) && t.ink(theirs) != nil })
        #expect(try await storage.sheet(RSID.sheet(bookID: "memo-x")).state.isStrokeAlive(note))
        await storage.enterBackground()
        #expect(packages(folder).count == 2 && storage.status.transfer.pendingBytes == 0 && storage.status.transfer.lastError == nil)
    }

    @Test func 目印の無いノートがあるフォルダは_確かめてから使う() async throws {
        let pad = Pad(), storage = try await pad.launch(), folder = pad.folder("iCloud")
        try Files.write(Data("{}".utf8), to: folder.appending(path: "library/古い本 [b9].sheet/sheet.json"))
        await #expect(throws: Storage.Failure.unmarked) { try await storage.choose(.folder(folder)) }
        #expect(storage.isLocal)
        try await storage.choose(.folder(folder), confirmed: true)
        #expect(!storage.isLocal)
        await #expect(throws: Storage.Failure.unavailable) { try await storage.choose(.folder(pad.root.appending(path: "無い"))) }
    }

    @Test func 引っ越しの途中で落ちても_次の起動で続きをする() async throws {
        let pad = Pad(), storage = try await pad.launch(), s = try await open(storage), sid = s.draw()
        try await s.close()
        let old = storage.store.openedVault!.id, folder = pad.folder("iCloud")
        _ = try Store(home: .init(applicationSupport: pad.root.appending(path: "other")), device: "ipad-cccccccc").openVault(.folder(folder))
        // 目印の違う Vault に切り替えた直後に落ちた、という形を作る。
        try storage.store.openVault(.folder(folder), switching: true)
        try Files.write(Data(#"{"from":"\#(old.uuidString)"}"#.utf8), to: pad.support.appending(path: "RSLocal/move.json"))
        #expect(await storage.sheets().isEmpty)
        let again = try await pad.launch()
        #expect(try await again.sheet(RSID.sheet(bookID: "b1")).state.isStrokeAlive(sid))
        #expect(!Files.exists(pad.support.appending(path: "RSLocal/move.json")))
    }

    @Test func ほかの端末の変更は_ペンが離れてから入る() async throws {
        let folder: URL, a = Pad("ipad-aaaaaaaa"), b = Pad("ipad-bbbbbbbb")
        folder = a.folder("iCloud")
        let one = try await a.launch(), two = try await b.launch()
        try await one.choose(.folder(folder))
        let s = try await open(one)
        await one.enterBackground()
        try await two.choose(.folder(folder))
        let t = try await open(two)
        t.mergeDelay = .milliseconds(10)
        final class Pen { var isDown = true }
        let pen = Pen()
        var heard: [SheetChange] = []
        t.holdMerges { pen.isDown }
        t.observe { heard.append($0) }
        two.enterForeground { _ in }
        let sid = s.draw()
        await one.enterBackground()
        #expect(await eventually { t.base.pendingMerge != nil })
        try await Task.sleep(for: .milliseconds(50))
        #expect(!t.state.isStrokeAlive(sid) && heard.isEmpty)
        pen.isDown = false
        #expect(await eventually { t.state.isStrokeAlive(sid) && t.ink(sid) != nil })
        #expect(heard.first?.source == .foreign && heard.first?.regions == ["r-ch01"] && heard.last?.source == .ink)
        // 相手の行為は、こちらの「戻す」の対象にならない。
        #expect(!t.canUndo)
    }

    @Test func 手放したシートは書き終えて閉じ_すぐに開き直せる() async throws {
        let pad = Pad(), storage = try await pad.launch()
        var s: StoreSheetSession? = try await open(storage)
        let sid = s!.draw(), ref = s!.base.ref
        s = nil
        let t = try await open(storage)
        #expect(t.state.isStrokeAlive(sid) && t.ink(sid) != nil)
        _ = t.draw()
        #expect(await eventually { storage.store.openedSheet(ref.sheetID) != nil })
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 届いた本 {
    private static let sample = URL(filePath: #filePath).appending(path: "../../../../../Packages/RKBooks/Tests/RKBooksTests/Fixtures/b0042").standardizedFileURL

    @Test func 届くとシートができて_読み上げと図の一覧が使える() async throws {
        let pad = Pad(), storage = try await pad.launch(), folder = pad.folder("iCloud")
        try await storage.choose(.folder(folder))
        let share = pad.folder("SMB").appending(path: "books")
        let books = try BookShelf(storage, deliveryRoot: { .external(share) })
        #expect(await books.shelf().isEmpty)
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sample, to: share.appending(path: "b0042"))
        #expect(books.takeDeliveries() == ["b0042"] && books.takeDeliveries().isEmpty)

        let shelf = await books.shelf(), chapters = await books.chapters(of: "b0042")
        #expect(shelf.map(\.id) == ["b0042"] && shelf[0].arrival == .ready && shelf[0].title != "b0042" && !chapters.isEmpty)
        let sheet = try await storage.sheet(RSID.sheet(bookID: "b0042"))
        let regions = sheet.state.regions.filter { $0.kind == "chapter" }
        #expect(regions.map(\.chapterID) == chapters.map(\.id))
        // 取り込みの時点で、全章に原文の初版が採用されている。
        #expect(regions.allSatisfy { $0.currentEdition != nil })
        let first = try #require(regions.first?.currentEdition)
        let edition = try #require(await sheet.edition(first))
        let doc = try PrintDoc(json: edition.print)
        #expect(edition.meta.reason == .original && edition.meta.details["engine"]?["name"]?.stringValue == "original")
        #expect(doc.sections.first?.head?.text == "第1章 ｜飽和《ほうわ》蒸気圧")
        #expect(doc.nodes.contains { $0.main == "この限界圧力を｜飽和《ほうわ》蒸気圧と言い、温度だけで決まる。容器の体積には関係しない。" })
        #expect(doc.nodes.contains { $0.kind == "formula" })
        let figureRef = try #require(doc.nodes.flatMap(\.figs).first { $0.hasPrefix("kocr://b0042/fig/f0004-1") })
        let asset = try #require(sheet.state.assets.first { $0.src == "kocr://b0042/fig/f0004-1" })
        #expect(FigureRef.unpin(figureRef) == "kocr://b0042/fig/f0004-1")
        #expect(FigureRef.sha256(figureRef) == asset.sha256)
        let second = try #require(regions.last?.currentEdition)
        let secondEdition = try #require(await sheet.edition(second))
        let secondDoc = try PrintDoc(json: secondEdition.print)
        #expect(secondDoc.nodes.filter { $0.kind == "list.items" }.map(\.main) == ["計算が速い", "単位を間違えにくい"])
        // 開いた直後は、残りの履歴を読み終えるまで「戻せるかもしれない」。
        #expect(await eventually { !sheet.canUndo })
        var spoken = 0, figures = 0
        for c in chapters {
            let content = try #require(await books.content(of: "b0042", chapter: c.id))
            let listen = ListenChapter(bookID: "b0042", bookTitle: shelf[0].title, chapter: c, content: content)
            spoken += listen.script(.init()).count; figures += content.figures.count
            #expect(content.figures.allSatisfy { Files.exists($0.image) && $0.uri.hasPrefix("kocr://b0042/fig/") })
            // 知らない種類の名前が、画面の側に漏れない。
            #expect(content.blocks.allSatisfy { ["heading", "paragraph", "figure", "formula", "table", "code", "note", "toc", "index"].contains($0.type) })
        }
        #expect(spoken > 0 && figures > 0)
        // 問いの文脈も、同じ本から引ける。
        let source = books.source("b0042", title: "", state: sheet.state)
        #expect(source.outline.chapters.count == chapters.count && !source.passages(inChapter: chapters[0].id).isEmpty)
        #expect(books.source("memo-1", title: "メモ", state: sheet.state).outline.title == "メモ")
    }

    @Test func 受信中と壊れた本は_開けないと分かる() async throws {
        let pad = Pad(), storage = try await pad.launch(), folder = storage.localRoot.appending(path: "books")
        let books = try BookShelf(storage, deliveryRoot: { .external(folder) })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sample, to: folder.appending(path: "b0042"))
        let text = folder.appending(path: "b0042/blocks.jsonl"), good = try Data(contentsOf: text)
        try FileManager.default.removeItem(at: text)
        #expect(books.takeDeliveries().isEmpty)
        #expect(await books.shelf().map(\.arrival) == [.receiving])
        var bad = good
        bad[bad.count / 2] = bad[bad.count / 2] &+ 1
        try bad.write(to: text)
        #expect(books.takeDeliveries().isEmpty)
        #expect(await books.shelf().first?.arrival.isReadable == false)
        try good.write(to: text)
        #expect(books.takeDeliveries() == ["b0042"])
        #expect(await books.shelf().map(\.arrival) == [.ready])
    }

    @Test func 共有が消えても取り込んだ本と図は開ける() async throws {
        let pad = Pad(), storage = try await pad.launch(), share = pad.folder("SMB").appending(path: "books")
        let books = try BookShelf(storage, deliveryRoot: { .external(share) })
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sample, to: share.appending(path: "b0042"))
        #expect(books.takeDeliveries() == ["b0042"])

        try FileManager.default.removeItem(at: share)
        #expect(await books.shelf().map(\.id) == ["b0042"])
        #expect(books.isDeliveryUnreachable)
        let chapters = await books.chapters(of: "b0042")
        let content = try #require(await books.content(of: "b0042", chapter: chapters[0].id))
        #expect(content.figures.allSatisfy { Files.exists($0.image) })
    }
}
