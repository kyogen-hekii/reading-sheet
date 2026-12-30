import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore
import Testing

@testable import RSAppCore

@MainActor @Suite struct 書く機能 {
    private let store = JournalStore(applicationSupport: FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)"), vaultID: "v")
    private func open() async throws -> (LocalSheetSession, SheetDocument) {
        let s = try await store.openSheet(bookID: "b1", title: "本", chapters: [("ch01", "蒸気圧"), ("ch02", "沸騰")], device: device)
        return (s, SheetDocument(session: s, measure: { _ in (400, 300) }))
    }
    private func ended() { try? FileManager.default.removeItem(at: store.root.deletingLastPathComponent().deletingLastPathComponent()) }
    @discardableResult private func write(_ s: LocalSheetSession, x: Double = 40, y: Double = 60, at time: Double = 1_800_000_000) -> UUID {
        let r = record(at: time)
        s.append([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: free("r-ch01", x, y), tags: []))], ink: [r], group: .new)
        return r.sid
    }

    private func isAlive(_ sid: UUID, _ s: LocalSheetSession) -> Bool { s.state.strokes.contains { $0.sid == sid } }

    // MARK: undo の履歴

    @Test func 履歴には行為の名前が並び_好きな所まで一気に戻せる() async throws {
        let (s, d) = try await open(); defer { ended() }
        let a = write(s), b = write(s, x: 120)
        d.delete(Selection(strokeIDs: [a]))
        d.pick(PickDraft(kind: .term, source: "kocr://b1/b/1-1", text: "蒸気圧", rid: "r-ch01"))
        var h = s.history(limit: 100)
        #expect(h.steps.map(\.title) == ["ストローク", "ストローク", "消しゴム", "拾い"])
        #expect(h.position == 4 && !h.isTruncated && h.steps.allSatisfy { $0.at != nil })
        #expect(h.label(at: 0) == "開いたときより前" && h.label(at: 4) == "拾い")

        s.jump(to: 1, in: h)
        #expect(isAlive(a, s) && !isAlive(b, s) && s.state.objects.isEmpty)
        h = s.history(limit: 100)
        #expect(h.position == 1 && h.steps.map(\.title) == ["ストローク", "ストローク", "消しゴム", "拾い"])
        s.jump(to: 4, in: h)
        #expect(!isAlive(a, s) && isAlive(b, s) && s.state.objects.count == 1)
    }
    @Test func 長い履歴は新しい方だけを出す() async throws {
        let (s, _) = try await open(); defer { ended() }
        for n in 0..<6 { write(s, x: Double(n) * 30) }
        let h = s.history(limit: 4)
        #expect(h.steps.count == 4 && h.position == 4 && h.isTruncated && h.label(at: 0) == "これより前")
        await s.flush()
        // 開き直しても、同じ履歴が出る
        let again = try await LocalSheetSession.open(at: s.url, device: device)
        #expect(again.history(limit: 4) == h)
    }

    // MARK: 録音との同期

    @Test func 録音している間に書いた線だけが_その時刻に光る() async throws {
        let (s, d) = try await open(); defer { ended() }
        let t0 = 1_800_000_000.0
        let before = write(s, at: t0 - 60), first = write(s, at: t0 + 3), second = write(s, at: t0 + 10), after = write(s, at: t0 + 90)
        let asset = AssetInfo(sha256: String(repeating: "a", count: 64), ext: "m4a", bytes: 10, mime: "audio/mp4"), region = try #require(d.region("r-ch01")).scene
        s.append(ObjectFactory.recording(asset, seconds: 30, startedAt: t0, at: Point2D(40, 200), in: region))
        let object = try #require(s.state.objects.first { $0.objectKind == .audio })
        let ink = try #require(RecordingInk(object, strokes: [after, second, before, first]) { s.ink($0) })
        #expect(ink.spans.map(\.sid) == [first, second])
        #expect(ink.lit(at: 0).isEmpty && ink.lit(at: 3.05) == [first] && ink.lit(at: 7).isEmpty && ink.lit(at: 10.5) == [second])
        #expect(ink.time(of: second) == 8 && ink.time(of: first) == 1 && ink.time(of: before) == nil)
        // 時刻の残っていない録音では、何も光らせない
        s.append(ObjectFactory.recording(asset, seconds: 30, at: Point2D(40, 240), in: region))
        let old = try #require(s.state.objects.first { $0.objectKind == .audio && $0.prop("t0") == nil })
        #expect(RecordingInk(old, strokes: [first]) { s.ink($0) } == nil)
    }

    // MARK: テキスト化

    @Test func 手書きを文字に置き換え_1回のundoで戻る() async throws {
        let (s, d) = try await open(); defer { ended() }
        let a = write(s), b = write(s, x: 90)
        let oid = try #require(d.replace([a, b], with: " 蒸気*圧 \n"))
        #expect(s.state.strokes.isEmpty && s.state.object(oid)?.text("smd") == Smd.escape("蒸気*圧"))
        s.undo()
        #expect(s.state.strokes.count == 2 && !s.state.isObjectAlive(oid))
        #expect(d.replace([a], with: "  ") == nil && s.state.strokes.count == 2)
    }
    @Test func 声で書いた文は_書いてあるものの下に置く() async throws {
        let (s, d) = try await open(); defer { ended() }
        let ink = write(s, x: 40, y: 200), box = try #require(d.bounds(of: Selection(strokeIDs: [ink])))
        let first = try #require(d.write(spoken: " 明日の*会議* ", at: box.origin, width: 200)), a = try #require(d.frame(of: first))
        #expect(s.state.object(first)?.text("smd") == Smd.escape("明日の*会議*") && a.y >= box.maxY)
        // 同じ所へ続けて話しても、重ならない
        let second = try #require(d.write(spoken: "資料は三枚", at: box.origin, width: 200)), b = try #require(d.frame(of: second))
        #expect(b.y >= a.maxY && !b.intersects(a))
        #expect(d.write(spoken: " \n", at: box.origin, width: 200) == nil)
        s.undo()
        #expect(!s.state.isObjectAlive(second) && s.state.isObjectAlive(first))
    }

    // MARK: 要素

    @Test func 選んだものを棚に置き_別のシートに貼れる() async throws {
        let (s, d) = try await open(); defer { ended() }
        let sid = write(s), sha = try await s.writeAsset(Data("絵".utf8), ext: "png")
        let info = AssetInfo(sha256: sha, ext: "png", bytes: 3, mime: "image/png", pixelWidth: 40, pixelHeight: 30), oid = UUID()
        s.append([info.op] + ObjectFactory.image(info, at: Point2D(60, 160), in: try #require(d.region("r-ch01")).scene, origin: "photo", oid: oid))
        let clip = try #require(d.copy(Selection(strokeIDs: [sid], objectIDs: [oid])))
        let shelf = ElementShelf(system: store.root.appending(path: "_system"))
        #expect(shelf.list().isEmpty)
        let entry = try shelf.save(clip, name: "矢印", picture: Data([1]), assets: [sha: s.assetURL(sha, ext: "png")])
        #expect(shelf.list() == [entry] && entry.name == "矢印")
        let back = try shelf.load(entry.id)
        #expect(back == clip)
        let file = try #require(shelf.asset(sha, of: entry.id)), data = try Data(contentsOf: file)
        #expect(data == Data("絵".utf8) && shelf.asset("ない", of: entry.id) == nil)
        try shelf.rename(entry.id, "右矢印")
        let renamed = try shelf.load(entry.id)
        #expect(shelf.list().map(\.name) == ["右矢印"] && renamed == clip)
        #expect(d.paste(back, at: Point2D(100, 400)).count == 2)
        try shelf.delete(entry.id)
        #expect(shelf.list().isEmpty)
    }

    // MARK: 破線・点線（U-28）

    @Test func 破線は_開き直しても_コピーしても_棚を通しても残る() async throws {
        let (s, d) = try await open(); defer { ended() }
        var r = record()
        r.dash = InkDash([5.5, 3.25], phase: 1.5)
        s.append([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: free("r-ch01", 40, 60), tags: []))], ink: [r], group: .new)
        await s.flush()
        let again = try await LocalSheetSession.open(at: s.url, device: device)
        #expect(again.ink(r.sid) == r)

        // 区切っても 1 本の線なので、選ぶのもコピーするのも 1 つ
        let clip = try #require(d.copy(Selection(strokeIDs: [r.sid])))
        let shelf = ElementShelf(system: store.root.appending(path: "_system"))
        let entry = try shelf.save(clip, name: "補助線", picture: Data([1]), assets: [:])
        let pasted = d.paste(try shelf.load(entry.id), at: Point2D(100, 400))
        #expect(pasted.strokeIDs.count == 1 && pasted.strokeIDs.allSatisfy { s.ink($0)?.dash == r.dash })
    }
}
