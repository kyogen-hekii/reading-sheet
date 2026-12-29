import Foundation
import RSFlow
import RSFormat
import RSStore
import Testing

@testable import RKSheet

/// 手で進める裏の仕事。予約は `settle` で走る。
final class TestScheduler: StoreScheduler, @unchecked Sendable {
    let clock: Clock
    private let lock = NSLock()
    private var timers: [(at: Int64, work: @Sendable () -> Void)] = []
    private var queue: [@Sendable () -> Void] = []
    init(_ clock: Clock) { self.clock = clock }
    var nowMS: Int64 { clock.ms }
    func after(_ ms: Int64, _ work: @escaping @Sendable () -> Void) { lock.withLock { timers.append((clock.ms + ms, work)) } }
    func background(_ work: @escaping @Sendable () -> Void) { lock.withLock { queue.append(work) } }

    /// 時計を進め、その間に来る仕事を済ませる。
    func settle(_ ms: Int64 = 120 * second) {
        let end = clock.ms + ms
        while true {
            let work = lock.withLock { () -> (@Sendable () -> Void)? in
                if !queue.isEmpty { return queue.removeFirst() }
                guard let i = timers.indices.min(by: { timers[$0].at < timers[$1].at }), timers[i].at <= end else { return nil }
                clock.advance(max(0, timers[i].at - clock.ms))
                return timers.remove(at: i).work
            }
            guard let work else { break }
            work()
        }
        clock.advance(max(0, end - clock.ms))
    }
}

/// Vault 1 つと端末 1 台。`Store` は本物。
final class Room {
    let root = FileManager.default.temporaryDirectory.appending(path: "rksheet-" + UUID().uuidString)
    let clock = Clock()
    let scheduler: TestScheduler
    private(set) var store: Store
    var vault: URL { root.appending(path: "vault") }

    init(open: Bool = true) throws {
        scheduler = TestScheduler(clock)
        try FileManager.default.createDirectory(at: root.appending(path: "vault"), withIntermediateDirectories: true)
        store = try Store(home: StoreHome(applicationSupport: root.appending(path: "app")), device: "ipad-3fa1c2d0", scheduler: scheduler)
        if open { try store.openVault(.folder(vault)) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    /// アプリを起動し直す。
    func relaunch(open: Bool = true) throws {
        scheduler.settle()
        store = try Store(home: StoreHome(applicationSupport: root.appending(path: "app")), device: "ipad-3fa1c2d0", scheduler: scheduler)
        if open { try store.openVault(.folder(vault)) }
    }

    /// 本を届ける（目録は最後に書く）。
    func deliver(_ id: String = book, version: Int = 1, title: String = "定量分析", chapters: [Int] = [1, 2, 3]) throws {
        let directory = vault.appending(path: "books/" + id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try bookJSON(id, title: title, chapters: chapters).serialized()
        try data.write(to: directory.appending(path: "book.json"))
        clock.advance(second)
        let delivery: JSONValue = [
            "format": "kocr-note/1", "book_id": .string(id), "delivery_version": JSONValue(version),
            "generated_at": .string(Timestamp.utcMilliseconds(clock.ms)), "generator": "試験",
            "files": [["path": "book.json", "bytes": JSONValue(data.count), "sha256": .string(Digest.sha256Hex(data))]],
        ]
        try delivery.serialized().write(to: directory.appending(path: "delivery.json"))
    }

    /// 本のシートを開き、リージョンを作っておく。
    func open() throws -> BookSheet {
        let sheet = BookSheet(try store.openSheet(try store.ensureSheet(bookID: book, title: "定量分析")))
        try sheet.prepareRegions(outline())
        clock.advance(second)
        return sheet
    }
}

extension BookSheet {
    func typeset(_ eid: String, in rid: String = "r-ch01", at ms: Int64, unused: [UUID] = [], _ blocks: [JSONValue]) throws {
        let previous = session.state.currentEdition(of: rid)
        let meta = EditionMeta(
            eid: eid, rid: rid, sheetID: sheetID, createdAt: Timestamp.utcMilliseconds(ms), lap: 1, lapKind: "pass", parent: previous, reason: .typeset)
        try session.writeEdition(Edition(meta: meta, print: printJSON(eid, in: rid, unused: unused, blocks)))
        try session.perform([.edAdopt(rid: rid, eid: eid, prev: previous)])
    }
    @discardableResult
    func ask(_ targets: [SourceRef], in rid: String = "r-ch01", _ question: String = "これ何", _ answer: String = "答え", thread: String? = nil, state: String = "done") throws -> UUID {
        let oid = UUID(), place = placement(for: targets, in: rid)
        var props: JSONObject = [
            "q": ["text": .string(question)], "a": ["smd": .string(answer), "state": .string(state)], "vis": "shown",
            "targets": .array(targets.map { ["kind": "x", "ref": .string($0.description)] }),
        ]
        props.put("thread", thread.map(JSONValue.string))
        try session.perform(
            [.objAdd(ObjectAdd(oid: oid, kind: "qa", rid: place.rid, anchor: place.anchor, size: place.size, z: place.z, props: props))]
                + [place.insertOp(oid: oid, kind: "qa")].compactMap { $0 })
        return oid
    }
}
