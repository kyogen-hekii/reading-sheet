import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore
import Testing

@testable import RSAppCore

private struct Binder {
    var state = SheetState()
    var resources = ComposerResources()
    var author = OpAuthor(clock: HLC(device: "d1"))
    var records: [UUID: StrokeRecord] = [:]

    mutating func put(_ bodies: [OpBody], ink: [StrokeRecord] = []) {
        let grp = author.beginGroup()
        state.merge(bodies.map { author.op($0, grp: grp, lap: nil) })
        for r in ink { records[r.sid] = r; resources.ink[r.sid] = InkFacts(r) }
    }
    var pages: [DocPage] { DocPage.all(state) }
    var sheet: ComposedSheet { SheetComposer().compose(pages: state, source: "s", resources) }

    mutating func write(on pid: String, at p: Point2D) -> UUID {
        let xs: [Float] = [0, 20, 40], n = xs.count
        func flat(_ v: Float) -> [Float] { Array(repeating: v, count: n) }
        let r = StrokeRecord(sid: UUID(), inkType: "pen", color: [0, 0, 0, 1], createdAt: 1_800_000_000, x: xs, y: [0, 4, 0], time: [0, 0.05, 0.1],
                             width: flat(2), height: flat(2), opacity: flat(1), force: flat(1), azimuth: flat(0), altitude: flat(1))
        let region = sheet.regions[pid]!.scene
        let anchor = WriteAnchor.decide(.init(origin: p, bounds: Rect2D(p.x, p.y, 40, 4)), in: region)
        put([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: pid, anchor: anchor))], ink: [r])
        return r.sid
    }
}

@Suite struct PDFのページ {
    private func binder(_ count: Int = 3) -> Binder {
        var b = Binder()
        b.put(PageOps.importing(sizes: Array(repeating: (width: 612.0, height: 792.0), count: count)))
        return b
    }

    @Test func 取り込むと_全部のページが順に並ぶ() {
        let b = binder(12), sheet = b.sheet
        #expect(b.pages.map(\.source) == (0..<12).map { .pdf(index: $0) })
        #expect(sheet.scene.regions.map(\.height).allSatisfy { $0 == 792 } && sheet.scene.width == 612)
        #expect(sheet.regions["pg-src-4"]?.title == "5")
        #expect(sheet.regions["pg-src-4"]?.planes.under.first == .pdfPage(source: "s", index: 4, Rect2D(0, 0, 612, 792)))
    }

    @Test func 白紙を差し込み_並べ替え_消せる() throws {
        var b = binder()
        b.put([PageOps.blank(.grid, after: "pg-src-0", in: b.pages, id: "x")])
        #expect(b.pages.map(\.id) == ["pg-src-0", "x", "pg-src-1", "pg-src-2"])
        #expect(b.pages[1].width == 612 && b.pages[1].source == .blank(.grid))
        // 差し込んだ所の前のページが消えても、並びは変わらない
        b.put([.pageDel(pid: "pg-src-0")])
        #expect(b.pages.map(\.id) == ["x", "pg-src-1", "pg-src-2"])
        b.put([try #require(PageOps.move("pg-src-2", after: nil, in: b.pages))])
        #expect(b.pages.map(\.id) == ["pg-src-2", "x", "pg-src-1"])
        b.put([try #require(PageOps.move("x", after: "pg-src-1", in: b.pages))])
        #expect(b.pages.map(\.id) == ["pg-src-2", "pg-src-1", "x"])
        #expect(PageOps.move("x", after: "x", in: b.pages) == nil)
    }

    @Test func 書き込みは_ページを並べ替えても付いて動く() throws {
        var b = binder()
        let sid = b.write(on: "pg-src-1", at: Point2D(100, 200))
        b.put([try #require(PageOps.move("pg-src-1", after: nil, in: b.pages))])
        let page = try #require(b.sheet.regions["pg-src-1"])
        #expect(b.sheet.scene.regions.first?.rid == "pg-src-1")
        #expect(page.strokes.map(\.sid) == [sid] && page.strokes[0].bounds.x == 100 && page.strokes[0].bounds.y == 200)
        #expect(page.scene.height == 792)
    }

    @Test func ページの複製は_書き込みごと写す() throws {
        var b = binder()
        let sid = b.write(on: "pg-src-1", at: Point2D(100, 200))
        let before = b.sheet
        let clip = try #require(Clipping(Selection(strokeIDs: [sid]), in: before, state: b.state) { b.records[$0] })
        b.put([PageOps.copy(b.pages[1], in: b.pages, id: "copy")])
        let pasted = clip.paste(at: Point2D(100, 200), in: b.sheet.regions["copy"]!.scene)
        b.put(pasted.bodies, ink: pasted.records)
        #expect(b.pages.map(\.id) == ["pg-src-0", "pg-src-1", "copy", "pg-src-2"])
        let a = b.sheet.regions["pg-src-1"]!.strokes, c = b.sheet.regions["copy"]!.strokes
        #expect(a.count == 1 && c.count == 1 && a[0].bounds == c[0].bounds && a[0].sid != c[0].sid)
    }

    @Test func 同じPDFは_1つの文書になる() async throws {
        let store = JournalStore(applicationSupport: FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)"), vaultID: "v")
        defer { try? FileManager.default.removeItem(at: store.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let data = Data("%PDF-1.7 仮".utf8)
        try await Task { @MainActor in
            let (doc, session) = try await store.importDocument(data, title: "講義", sizes: [(595, 842), (595, 842)], device: "d1")
            session.append([.pageDel(pid: PageOps.pdfPage(0))])
            await session.flush()
            let (again, reopened) = try await store.importDocument(data, title: "別の名前", sizes: [(595, 842), (595, 842)], device: "d1")
            #expect(again == doc && again.title == "講義")
            #expect(DocPage.all(reopened.state).map(\.id) == ["pg-src-1"])
            #expect(store.documents() == [doc])
            #expect(try Data(contentsOf: store.sourceURL(doc.id)) == data)
        }.value
    }
    /// 取り込んだ画面は、セッションを持たずに文書を開き直す。書く前に手放すと、ページが 1 枚も無い文書になる。
    @Test func 取り込んですぐ手放しても_ページは残る() async throws {
        let store = JournalStore(applicationSupport: FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)"), vaultID: "v")
        defer { try? FileManager.default.removeItem(at: store.root.deletingLastPathComponent().deletingLastPathComponent()) }
        try await Task { @MainActor in
            let doc = try await store.importDocument(Data("%PDF-1.7 仮".utf8), title: "講義", sizes: [(595, 842), (595, 842)], device: "d1").0
            let reopened = try await store.openDocument(doc, device: "d1")
            #expect(DocPage.all(reopened.state).map(\.id) == ["pg-src-0", "pg-src-1"])
        }.value
    }

    @Test func 上限以上のPDFは_取り込まず残さない() async throws {
        let limit = PDFImportFailure.maximumSourceBytes
        var acceptsBelowLimit = false
        do { try PDFImportFailure.check(size: limit - 1); acceptsBelowLimit = true } catch {}
        #expect(acceptsBelowLimit)
        #expect(throws: PDFImportFailure.tooLarge(size: limit, limit: limit)) { try PDFImportFailure.check(size: limit) }

        let store = JournalStore(applicationSupport: FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)"), vaultID: "v")
        defer { try? FileManager.default.removeItem(at: store.root.deletingLastPathComponent().deletingLastPathComponent()) }
        try await Task { @MainActor in
            let data = Data(repeating: 0x25, count: limit)
            await #expect(throws: PDFImportFailure.tooLarge(size: limit, limit: limit)) {
                _ = try await store.importDocument(data, title: "大きい講義", sizes: [(595, 842)], device: "d1")
            }
            #expect(store.documents().isEmpty)
        }.value
    }
}

@Suite struct 写しと貼り付け {
    @Test func 見た目のまま_ひとまとまりで貼れる() throws {
        var b = Binder()
        b.put(PageOps.importing(sizes: [(595, 842), (595, 842)]))
        let one = b.write(on: "pg-src-0", at: Point2D(50, 60)), two = b.write(on: "pg-src-0", at: Point2D(70, 90))
        b.put([.inkXform(items: [StrokeTransform(sid: one, m: Linear2D(2, 0, 0, 2))]), .inkStyle(sids: [one], color: [1, 0, 0, 1], inkType: nil)])
        b.put(ObjectFactory.text("メモ", at: Point2D(60, 120), in: b.sheet.regions["pg-src-0"]!.scene))
        let sheet = b.sheet, oid = try #require(b.state.objects.first?.oid)
        let clip = try #require(Clipping(Selection(strokeIDs: [one, two], objectIDs: [oid]), in: sheet, state: b.state) { b.records[$0] })
        #expect(clip.ink.count == 2 && clip.objects.count == 1)

        let pasted = clip.paste(at: Point2D(200, 300), in: sheet.regions["pg-src-1"]!.scene)
        b.put(pasted.bodies, ink: pasted.records)
        let page = b.sheet.regions["pg-src-1"]!, old = b.sheet.regions["pg-src-0"]!
        #expect(page.strokes.count == 2 && page.scene.objects.count == 1)
        let shift = Point2D(200, 300) - clipOrigin(old, [one, two], oid)
        for (a, c) in zip(old.strokes.sorted { $0.bounds.y < $1.bounds.y }, page.strokes.sorted { $0.bounds.y < $1.bounds.y }) {
            #expect(abs(a.bounds.x + shift.x - c.bounds.x) < 1e-6 && abs(a.bounds.width - c.bounds.width) < 1e-3)
        }
        let red = pasted.records.filter { $0.color == [1, 0, 0, 1] }
        #expect(red.count == 1 && red[0].xf == Linear2D(2, 0, 0, 2))
        #expect(Set(pasted.records.map(\.sid)).isDisjoint(with: [one, two]))
    }
    private func clipOrigin(_ r: ComposedRegion, _ sids: [UUID], _ oid: UUID) -> Point2D {
        let boxes = r.strokes.filter { sids.contains($0.sid) }.map(\.bounds) + r.scene.objects.filter { $0.oid == oid }.map(\.bounds)
        return Point2D(boxes.map(\.x).min()!, boxes.map(\.y).min()!)
    }

    @Test func 何も選んでいなければ作らない() {
        let b = Binder()
        #expect(Clipping(Selection(), in: b.sheet, state: b.state) { _ in nil } == nil)
    }
}
