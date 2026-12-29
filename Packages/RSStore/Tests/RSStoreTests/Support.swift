import Foundation
import RSFormat
import Testing

@testable import RSStore

/// 手で進める時計と、裏の列。予約した仕事は `advance`、裏の仕事は `drain` で走る。
final class TestScheduler: StoreScheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Int64
    private var next = 0
    private var timers: [(at: Int64, order: Int, work: @Sendable () -> Void)] = []
    private var queue: [@Sendable () -> Void] = []

    init(now: Int64 = HLC.systemNow()) { self.now = now }
    var nowMS: Int64 { lock.withLock { now } }

    func after(_ ms: Int64, _ work: @escaping @Sendable () -> Void) {
        lock.withLock { next += 1; timers.append((now + ms, next, work)) }
    }
    func background(_ work: @escaping @Sendable () -> Void) { lock.withLock { queue.append(work) } }

    /// 裏の列にあるものを、増えた分も含めて済ませる。
    func drain() {
        while let work = lock.withLock({ queue.isEmpty ? nil : queue.removeFirst() }) { work() }
    }

    /// 時計を進めながら、その間に来る予約と裏の仕事をすべて済ませる。
    func advance(_ ms: Int64) {
        let end = nowMS + ms
        drain()
        while true {
            let work = lock.withLock { () -> (@Sendable () -> Void)? in
                guard let i = timers.indices.min(by: { (timers[$0].at, timers[$0].order) < (timers[$1].at, timers[$1].order) }), timers[i].at <= end
                else { return nil }
                now = max(now, timers[i].at)
                return timers.remove(at: i).work
            }
            guard let work else { break }
            work()
            drain()
        }
        lock.withLock { now = end }
    }

    /// 予約と裏の仕事を捨てる（アプリの強制終了）。
    func kill() { lock.withLock { timers = []; queue = [] } }
}

struct Broken: Error, Equatable {}

/// 書き込みの失敗を起こす。
final class Faults: @unchecked Sendable {
    enum Kind: CaseIterable, Sendable { case partial, sync, truncate }
    private let lock = NSLock()
    private var plan: [(kind: Kind, suffix: String)] = []

    /// 名前が `suffix` で終わるファイルへの次の書き込みを失敗させる。
    func fail(_ kind: Kind, _ suffix: String) { lock.withLock { plan.append((kind, suffix)) } }
    fileprivate func take(_ kind: Kind, _ name: String) -> Bool {
        lock.withLock {
            guard let i = plan.firstIndex(where: { $0.kind == kind && name.hasSuffix($0.suffix) }) else { return false }
            plan.remove(at: i)
            return true
        }
    }

    func open(_ url: URL) throws -> any AppendFile { File(try DiskAppendFile(url: url), url.lastPathComponent, self) }

    private final class File: AppendFile {
        let disk: DiskAppendFile, name: String, faults: Faults
        init(_ disk: DiskAppendFile, _ name: String, _ faults: Faults) { self.disk = disk; self.name = name; self.faults = faults }
        func length() throws -> UInt64 { try disk.length() }
        func append(_ data: Data) throws {
            if faults.take(.partial, name) {
                try disk.append(data.prefix(data.count / 2))
                throw Broken()
            }
            try disk.append(data)
        }
        func synchronize() throws {
            if faults.take(.sync, name) { throw Broken() }
            try disk.synchronize()
        }
        func truncate(to length: UInt64) throws {
            if faults.take(.truncate, name) { throw Broken() }
            try disk.truncate(to: length)
        }
    }
}

/// 協調ロックの代わり。取れない・失敗する・取っている間に何かする、を起こす。
final class TestCoordinator: VaultCoordinator, @unchecked Sendable {
    private let lock = NSLock()
    private var failure: StoreError?
    private var during: (@Sendable () throws -> Void)?
    private(set) var writes: [String] = []

    /// nil に戻すまで、読み書きとも失敗する。
    func fail(_ error: StoreError?) { lock.withLock { failure = error } }
    /// 次に書くロックを取っている間に 1 回だけ呼ぶ。
    func onNextWrite(_ body: @escaping @Sendable () throws -> Void) { lock.withLock { during = body } }

    func write(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws {
        let (failure, during) = lock.withLock { () -> (StoreError?, (@Sendable () throws -> Void)?) in
            defer { self.during = nil }
            writes.append(url.lastPathComponent)
            return (self.failure, self.during)
        }
        if let failure { throw failure }
        try during?()
        try body(url)
    }
    func read(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws {
        if let failure = lock.withLock({ failure }) { throw failure }
        try body(url)
    }
}

let ipad = "ipad-3fa1c2d0"
let mac = "mac-0badc0de"
let region = "r-ch03"

/// Vault 1 つと、端末 1 台。
final class World {
    let root: URL
    let scheduler: TestScheduler
    let coordinator = TestCoordinator()
    let faults = Faults()
    var tuning = StoreTuning.proposed
    var device = ipad
    var vault: URL { root.appending(path: "vault") }
    private(set) var home: StoreHome
    /// `Store` はアプリが動いている間ずっと持つもの。試験で捨てられないように持っておく。
    private var running: Store?

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "rsstore-" + UUID().uuidString)
        scheduler = TestScheduler()
        home = StoreHome(applicationSupport: root.appending(path: "app"))
        try FileManager.default.createDirectory(at: root.appending(path: "vault"), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    /// アプリの起動。前の起動の予約は捨てる（強制終了と同じ）。
    func launch(open: Bool = true) throws -> Store {
        scheduler.kill()
        scheduler.advance(5 * StoreTuning.second)
        let store = try Store(
            home: home, device: device, coordinator: coordinator, scheduler: scheduler, tuning: tuning, openFile: { [faults] in try faults.open($0) })
        running = store
        if open { try store.openVault(.folder(vault)) }
        return store
    }

    /// 起動して、いつものシートを開く。
    func start(open: Bool = true) throws -> (store: Store, sheet: SheetSession) {
        let store = try launch(open: open)
        let ref = try store.ensureSheet(bookID: "b0042", title: "定量分析")
        let sheet = try store.openSheet(ref)
        scheduler.drain()
        return (store, sheet)
    }

    /// アプリを入れ直す（端末の中のものがすべて消える）。
    func reinstall() { Files.remove(home.root) }

    var sheetID: UUID { RSID.sheet(bookID: "b0042") }
    var package: URL { vault.appending(path: "library/定量分析 [b0042].sheet") }
    func journal(_ store: Store) -> URL { JournalPaths(home: home, vaultID: store.openedVault?.id ?? currentVaultID).sheet(sheetID) }
    private var currentVaultID: UUID {
        Files.names(in: home.journal).compactMap(UUID.init(rsString:)).first ?? UUID()
    }

    func wait(_ ms: Int64) { scheduler.advance(ms) }
    /// 書き終えて、移し終えるまで待つ。
    func settle() { scheduler.advance(2 * StoreTuning.minute) }

    /// ほかの端末が、同期で届けたファイルを置く。
    func deliver(_ ops: [Op], _ strokes: [StrokeRecord] = [], device: String = mac, session: String = "20261230T100000-aaaa") throws {
        let writer = SegmentWriter(package: package, device: device, session: session)
        try writer.append(ops: ops, strokes: strokes)
    }
}

/// 別の書き手（notectl など）。
final class Writer {
    var author: OpAuthor
    private let clock: Clock
    final class Clock: @unchecked Sendable { var ms: Int64; init(_ ms: Int64) { self.ms = ms } }

    init(_ device: String = mac, session: String = "20261230T100000-aaaa", at ms: Int64 = HLC.systemNow()) {
        let clock = Clock(ms)
        self.clock = clock
        author = OpAuthor(clock: HLC(device: device, now: { clock.ms }), session: session)
    }
    func op(_ body: OpBody, _ grp: String? = nil) -> Op {
        clock.ms += 10
        var body = body
        if case .inkAdd(var add) = body, add.chunk.isEmpty {
            add.chunk = author.chunk
            body = .inkAdd(add)
        }
        return author.op(body, grp: grp ?? author.beginGroup(), lap: 1)
    }
}

func freeAnchor(_ x: Double = 0, _ y: Double = 0, rid: String = region) -> Anchor {
    Anchor(.region(rid: rid, band: .free, x: x, y: y, eid: nil))
}
func inkAdd(_ sid: UUID, rid: String = region) -> OpBody {
    .inkAdd(InkAdd(sid: sid, chunk: "", rid: rid, anchor: freeAnchor(rid: rid)))
}
func addText(_ oid: UUID, _ text: String = "字", rid: String = region) -> OpBody {
    .objAdd(ObjectAdd(oid: oid, kind: "text", rid: rid, anchor: freeAnchor(rid: rid), size: [100, 50], z: "a0", props: ["smd": .string(text)]))
}
func setText(_ oid: UUID, _ text: String) -> OpBody { .objSet(oid: oid, set: ["props.smd": .string(text)]) }

func stroke(_ sid: UUID = UUID(), points: Int = 5) -> StrokeRecord {
    let ramp = (0..<points).map(Float.init)
    return StrokeRecord(
        sid: sid, inkType: "pen", color: [0, 0, 0, 1], seed: 42, createdAt: 1_767_052_542.02, x: ramp, y: ramp.map { $0 / 2 },
        time: ramp.map { $0 / 128 }, width: ramp.map { _ in 2.5 }, height: ramp.map { _ in 2.5 }, opacity: ramp.map { _ in 1 },
        force: ramp.map { _ in 0.5 }, azimuth: ramp.map { _ in 0.25 }, altitude: ramp.map { _ in 1 })
}

extension SheetSession {
    /// 1 画書く。
    @discardableResult
    func draw(_ sid: UUID = UUID(), rid: String = region) throws -> UUID {
        try perform([inkAdd(sid, rid: rid)], strokes: [stroke(sid)])
        return sid
    }
    func text(_ oid: UUID) -> String? { state.object(oid)?.props["smd"]?.stringValue }
    var sids: Set<UUID> { Set(state.strokes.map(\.sid)) }
}

/// フォルダの中の、拡張子が `ext` のファイル（名前の順）。
func files(_ root: URL, _ ext: String) -> [URL] { Files.tree(root).filter { $0.hasSuffix("." + ext) }.map { root.appending(path: $0) } }
/// フォルダの中のすべての op。
func ops(_ package: URL) throws -> [Op] { try files(package.appending(path: "ops"), "jsonl").flatMap { Ops.read(try Data(contentsOf: $0)).ops } }
func inkIDs(_ package: URL) throws -> Set<UUID> {
    Set(try files(package.appending(path: "ink"), "inkc").flatMap { Ink.read(try Data(contentsOf: $0)).strokes.map(\.record.sid) })
}
/// 状態を比べるための形。
func canon(_ state: SheetState) -> [Op] { state.compactedOps() }
func write(_ text: String, _ url: URL) throws { try Files.write(Data(text.utf8), to: url) }
