import Foundation
import RSFormat
import Testing

@testable import RSStore

/// 走査と配送の検出（§3.4・§4.2・§8.7）。
@Suite(.timeLimit(.minutes(1))) struct ScanTests {
    private func digest(_ text: String) -> String { Digest.sha256Hex(Data(text.utf8)) }

    /// kocr からの配送を置く。`files` は目録に載せるもので、値が nil のものはまだ届いていない。
    private func deliver(_ w: World, _ book: String = "b0100", version: Int = 1, files: [String: String?] = ["book.json": "{}"]) throws {
        let directory = w.vault.appending(path: "books/" + book)
        for (path, text) in files { if let text { try write(text, directory.appending(path: path)) } }
        let list = files.keys.sorted().map { path -> JSONValue in
            let text = files[path]! ?? "まだ"
            return ["path": .string(path), "sha256": .string(digest(text)), "bytes": JSONValue(Data(text.utf8).count)]
        }
        let json: JSONValue = [
            "format": "kocr-note/1", "book_id": .string(book), "delivery_version": JSONValue(version), "generated_at": "2026-12-30T08:10:00+09:00",
            "kocr": [:], "files": .array(list), "changes": ["since": JSONValue(version - 1)],
        ]
        try Files.write(try json.serialized(), to: directory.appending(path: "delivery.json"))
    }

    // MARK: 配送

    @Test func 新しい配送を取り込むまで知らせ続ける() throws {
        let w = try World(), store = try w.launch()
        #expect(try store.scan().isEmpty)
        try deliver(w)
        let first = try store.scan()
        #expect(first.newDeliveries.map(\.bookID) == ["b0100"] && first.updatedDeliveries.isEmpty)
        #expect(!first.newDeliveries[0].isReceiving && first.newDeliveries[0].previousVersion == nil)
        #expect(try store.scan() == first)
        try store.acknowledge(first.newDeliveries[0])
        #expect(try store.scan().isEmpty)
        // 起動し直しても覚えている。
        #expect(try w.launch().scan().isEmpty)
    }

    @Test func そろうまでは受信中() throws {
        let w = try World(), store = try w.launch()
        let figure = String(repeating: "図", count: 50)
        // 目録の前に届いた分だけでは、配送とみなさない。
        try write("{}", w.vault.appending(path: "books/b0100/book.json"))
        #expect(try store.scan().isEmpty)
        try deliver(w, files: ["book.json": "{}", "figures/f0041-1.png": nil])
        #expect(try store.scan().newDeliveries.map(\.missing) == [["figures/f0041-1.png"]])
        // 大きさが違ううちは、書きかけ。
        try deliver(w, files: ["book.json": "{}", "figures/f0041-1.png": figure])
        let url = w.vault.appending(path: "books/b0100/figures/f0041-1.png")
        try Data(figure.utf8).prefix(20).write(to: url)
        #expect(try store.scan().newDeliveries[0].isReceiving)
        try write(figure, url)
        #expect(try store.scan().newDeliveries[0].missing == [])
    }

    @Test func 配送し直された本は前の版と一緒に知らせる() throws {
        let w = try World(), store = try w.launch()
        try deliver(w, version: 1)
        try store.acknowledge(try store.scan().newDeliveries[0])
        try deliver(w, version: 2, files: ["book.json": "{\"v\":2}"])
        let changes = try store.scan()
        #expect(changes.newDeliveries.isEmpty)
        #expect(changes.updatedDeliveries.map(\.version) == [2] && changes.updatedDeliveries.map(\.previousVersion) == [1])
        try store.acknowledge(changes.updatedDeliveries[0])
        #expect(try store.scan().isEmpty)
    }

    @Test(arguments: ["壊れた目録", "形の違う目録", "名前と違う本", "外を指す目録"]) func 読めない配送は問題として知らせほかの本は続ける(_ kind: String) throws {
        let w = try World(), store = try w.launch()
        try deliver(w, "b0100")
        try deliver(w, "b0200")
        let url = w.vault.appending(path: "books/b0100/delivery.json"), text = try String(contentsOf: url, encoding: .utf8)
        switch kind {
        case "壊れた目録": try write(String(text.dropLast(5)), url)
        case "形の違う目録": try write(text.replacingOccurrences(of: "delivery_version", with: "version"), url)
        case "名前と違う本": try write(text.replacingOccurrences(of: "b0100", with: "b0101"), url)
        default: try write(text.replacingOccurrences(of: "book.json", with: "../../../x"), url)
        }
        let changes = try store.scan()
        #expect(changes.newDeliveries.map(\.bookID) == ["b0200"])
        #expect(changes.problems.map(\.path) == ["books/b0100/delivery.json"])
        #expect(!changes.problems[0].message.isEmpty)
    }

    // MARK: ほかの書き手のログ

    @Test func ほかの書き手のログは増えたときだけ知らせる() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        #expect(try store.scan().foreignOps.isEmpty)
        let other = Writer()
        try w.deliver([other.op(inkAdd(UUID()))])
        #expect(try store.scan().foreignOps == [ForeignLog(sheetID: w.sheetID, segment: mac + "/20261230T100000-aaaa")])
        #expect(try store.scan().foreignOps.isEmpty)
        try w.deliver([other.op(inkAdd(UUID()))])
        #expect(try store.scan().foreignOps.count == 1)
        try sheet.draw()
        w.settle()
        #expect(try store.scan().isEmpty)
        #expect(try w.launch().scan().isEmpty)
    }

    @Test func 自分のログの競合コピーと入れ直す前のログも拾う() throws {
        let w = try World(), (store, sheet) = try w.start()
        let sid = try sheet.draw()
        w.settle()
        let log = files(w.package, "jsonl")[0]
        try FileManager.default.copyItem(at: log, to: log.deletingPathExtension().appendingPathExtension("conflict.jsonl"))
        #expect(try store.scan().foreignOps.map(\.segment).allSatisfy { $0.hasPrefix(ipad) })
        w.reinstall()
        let again = try w.launch()
        #expect(try again.scan().foreignOps.count == 2)
        #expect(try again.openSheet(sheet.ref).sids == [sid])
    }

    @Test func 開いているシートには走査の後で計画が届く() throws {
        let w = try World(), (store, sheet) = try w.start()
        w.settle()
        let changes = Changes()
        store.enterForeground { changes.add($0) }
        w.scheduler.drain()
        #expect(changes.all.isEmpty)
        try w.deliver([Writer().op(inkAdd(UUID()))])
        w.wait(59_000)
        #expect(sheet.pendingMerge == nil)
        w.wait(1_000)
        #expect(changes.all.map(\.foreignOps.count) == [1])
        #expect(sheet.pendingMerge?.addedStrokes.count == 1)
        // 裏に回っている間は走査しない。戻ったらすぐ見る。
        store.enterBackground()
        try deliver(w)
        w.wait(10 * StoreTuning.minute)
        #expect(changes.all.count == 1)
        store.enterForeground { changes.add($0) }
        w.scheduler.drain()
        #expect(changes.all.last?.newDeliveries.count == 1)
    }

    @Test func 同じシートのパッケージが2つあれば知らせる() throws {
        let w = try World(), (store, _) = try w.start()
        w.settle()
        try FileManager.default.copyItem(at: w.package, to: w.vault.appending(path: "library/写し.sheet"))
        #expect(try store.scan().problems.map(\.path) == ["library/写し.sheet"])
        #expect(try store.sheets().count == 1)
    }

    // MARK: `_system/`

    @Test func システムのファイルの変化を知らせる() throws {
        let w = try World(), store = try w.launch(), root = w.vault.appending(path: "_system")
        try write("古い", root.appending(path: "bible/catalog.json"))
        try write("消える", root.appending(path: "bible/old.json"))
        // 最初の走査は、起動時に全部を読むので知らせない。
        #expect(try store.scan().isEmpty)
        try write("新しくなった", root.appending(path: "bible/catalog.json"))
        try write("足した", root.appending(path: "skills/a.md"))
        try write("0", root.appending(path: "metrics/2026-12.jsonl"))
        Files.remove(root.appending(path: "bible/old.json"))
        #expect(try store.scan().systemFileChanges == [
            .init(path: "bible/catalog.json", kind: .modified), .init(path: "skills/a.md", kind: .added), .init(path: "bible/old.json", kind: .removed),
        ])
        #expect(try store.scan().isEmpty)
        // 日時だけの変化は、変化ではない。
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: root.appending(path: "skills/a.md").path)
        #expect(try store.scan().isEmpty)
    }

    @Test func 自分が書いたシステムのファイルは知らせない() throws {
        let w = try World(), store = try w.launch()
        #expect(try store.scan().isEmpty)
        let system = try store.system()
        #expect(try system.write("llm/routing.json", Data("{}".utf8), expectedHash: nil) == .written)
        try system.append("flows/bindings/\(ipad).jsonl", Data("{\"a\":1}\n".utf8))
        w.settle()
        #expect(try store.scan().isEmpty)
        try write("{\"x\":1}", w.vault.appending(path: "_system/llm/routing.json"))
        #expect(try store.scan().systemFileChanges == [.init(path: "llm/routing.json", kind: .modified)])
    }

    @Test func 取り寄せ中のファイルは読めたときに知らせる() throws {
        let w = try World(), store = try w.launch()
        try write("{}", w.vault.appending(path: "_system/a.json"))
        _ = try store.scan()
        try write("{\"v\":2}", w.vault.appending(path: "_system/a.json"))
        w.coordinator.fail(.lockTimeout)
        #expect(try store.scan().systemFileChanges.isEmpty)
        w.coordinator.fail(nil)
        #expect(try store.scan().systemFileChanges.count == 1)
    }

    @Test func Vaultに届かないときの走査は消えたとみなさない() throws {
        let w = try World(), store = try w.launch()
        try write("{}", w.vault.appending(path: "_system/a.json"))
        _ = try store.scan()
        let away = w.root.appending(path: "away")
        try FileManager.default.moveItem(at: w.vault, to: away)
        #expect(throws: StoreError.unavailable) { try store.scan() }
        try FileManager.default.moveItem(at: away, to: w.vault)
        #expect(try store.scan().isEmpty)
        #expect(throws: StoreError.unavailable) { try w.launch(open: false).scan() }
    }
}

private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ChangeSet] = []
    func add(_ c: ChangeSet) { lock.withLock { items.append(c) } }
    var all: [ChangeSet] { lock.withLock { items } }
}
