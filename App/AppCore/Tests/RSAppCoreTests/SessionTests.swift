import Foundation
import RSCanvasCore
import RSFormat
import Testing

@testable import RSAppCore

let device = "ipad-00000001"

func record(_ sid: UUID = UUID(), at time: Double = 1_800_000_000, points: [(Float, Float)] = [(0, 0), (20, 4), (40, 0)], ink: String = "pen") -> StrokeRecord {
    let n = points.count, some = [Float](repeating: 0.5, count: n)
    return StrokeRecord(
        sid: sid, inkType: ink, color: [0, 0, 0, 1], seed: 1, createdAt: time, x: points.map(\.0), y: points.map(\.1),
        time: (0..<n).map { Float($0) * 0.05 }, width: [Float](repeating: 2, count: n), height: [Float](repeating: 2, count: n), opacity: some, force: some,
        azimuth: some, altitude: some)
}

func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: "rs-app-" + UUID().uuidString) }

func free(_ rid: String, _ x: Double, _ y: Double) -> Anchor { Anchor(.region(rid: rid, band: .free, x: x, y: y, eid: nil)) }

@MainActor @Suite struct セッション {
    private func open(_ root: URL) async throws -> LocalSheetSession {
        try await JournalStore(applicationSupport: root, vaultID: "v").openSheet(
            bookID: "b0042", title: "蒸気圧の本", chapters: [("ch01", "はじめに"), ("ch02", "沸点")], device: device)
    }

    @Test func 無ければリージョンごと作り_開き直しても増えない() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let s = try await open(root)
        #expect(s.state.regions.map(\.rid) == ["r-header", "r-ch01", "r-ch02", "r-appendix"])
        await s.flush()
        #expect(s.journal.pending == 0 && s.journal.lastError == nil)
        #expect(!s.canUndo)  // シートを作ったことは undo の単位にしない
        let again = try await open(root)
        #expect(again.state.regions.map(\.rid) == s.state.regions.map(\.rid))
        let more = try await JournalStore(applicationSupport: root, vaultID: "v").openSheet(
            bookID: "b0042", title: "蒸気圧の本", chapters: [("ch01", "はじめに"), ("ch01b", "追補"), ("ch02", "沸点")], device: device)
        #expect(more.state.regions.map(\.rid) == ["r-header", "r-ch01", "r-ch01b", "r-ch02", "r-appendix"])
        #expect(JournalStore(applicationSupport: root, vaultID: "v").sheets().map(\.bookID) == ["b0042"])
    }

    @Test func 書いた線は閉じても残り_undoもredoも再起動を越える() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let s = try await open(root), a = record(), b = record()
        var changes: [SheetChange] = []
        s.observe { changes.append($0) }
        s.append([.inkAdd(InkAdd(sid: a.sid, chunk: "", rid: "r-ch01", anchor: free("r-ch01", 10, 10)))], ink: [a], group: .new)
        s.append([.inkAdd(InkAdd(sid: b.sid, chunk: "", rid: "r-ch02", anchor: free("r-ch02", 10, 10)))], ink: [b], group: .new)
        #expect(changes.map(\.regions) == [["r-ch01"], ["r-ch02"]])
        s.undo()
        #expect(changes.last?.regions == ["r-ch02"] && changes.last?.source == .undo)
        await s.flush()

        let t = try await open(root)
        #expect(t.state.strokeIDs == [a.sid] && t.canRedo)
        #expect(t.ink(a.sid) == a && t.ink(b.sid) == b)  // 消えている線の実体も、redo のために読んでおく
        t.redo()
        #expect(t.state.strokeIDs == [a.sid, b.sid])
        t.undo(); t.undo()
        #expect(t.state.strokeIDs.isEmpty && !t.canUndo)
        #expect(t.state.stroke(a.sid) == nil)
    }

    @Test func 大きくなったセグメントは区切る() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let s = try await open(root)
        s.segmentLimit = 10
        for _ in 0..<3 {
            let r = record()
            s.append([.inkAdd(InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: free("r-ch01", 0, 0)))], ink: [r], group: .new)
            await s.flush()
        }
        let package = try SheetPackage(opening: s.url)
        #expect(package.opsFiles().count >= 3)
        let t = try await open(root)
        #expect(t.state.strokes.count == 3 && t.state.strokes.allSatisfy { t.ink($0.sid) != nil })
    }

    @Test func 書けないときは持ったままやり直す() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let s = try await open(root)
        await s.flush()
        s.retryDelay = .milliseconds(20)
        // ops の置き場所をファイルでふさぐ
        let ops = s.url.appending(path: "ops"), aside = s.url.appending(path: "ops-aside")
        s.segmentLimit = 0
        s.append([.sheetSet(path: "title", value: "x")]); await s.flush()  // ここで区切られ、次は新しいファイルになる
        try FileManager.default.moveItem(at: ops, to: aside); try Data().write(to: ops)
        s.append([.sheetSet(path: "title", value: "y")]); await s.flush()
        #expect(s.journal.pending == 1 && s.journal.lastError != nil)
        try FileManager.default.removeItem(at: ops); try FileManager.default.moveItem(at: aside, to: ops)
        await s.flush()
        #expect(s.journal.pending == 0 && s.journal.lastError == nil)
        #expect(try await open(root).state.fields["title"] == "y")
    }

    @Test func ほかの端末の分を足す() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let s = try await open(root), r = record()
        var other = OpAuthor(clock: HLC(device: "pc-00000002", last: s.state.latestHLC)), changed: [Set<String>] = []
        s.observe { changed.append($0.regions) }
        let grp = other.beginGroup()
        s.merge(foreign: [other.op(.inkAdd(InkAdd(sid: r.sid, chunk: other.chunk, rid: "r-ch02", anchor: free("r-ch02", 0, 0))), grp: grp)], ink: [])
        s.merge(foreign: [], ink: [r])
        s.merge(foreign: [other.op(.undo(grp: grp))], ink: [])
        #expect(changed == [["r-ch02"], ["r-ch02"], ["r-ch02"]])
        #expect(s.state.strokes.isEmpty && !s.canUndo)
        await s.flush()
        #expect(try SheetPackage(opening: s.url).opsFiles().allSatisfy { $0.segment.hasPrefix(device) })
    }
}
