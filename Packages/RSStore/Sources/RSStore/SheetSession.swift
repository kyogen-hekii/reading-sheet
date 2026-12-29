import Foundation
import RSFormat

public struct SheetRef: Hashable, Sendable {
    public var sheetID: UUID
    public var bookID: String
    public init(sheetID: UUID, bookID: String) { self.sheetID = sheetID; self.bookID = bookID }
}

/// 一覧に出す 1 行。
public struct SheetInfo: Equatable, Sendable {
    public var ref: SheetRef
    public var title: String
    /// 最後に書いた時刻（UNIX ミリ秒）
    public var modifiedAt: Int64
}

public enum SessionUpdate: Sendable {
    /// この端末で書いた。
    case appended([Op])
    /// undo・redo した。描き直すのは `items` だけでよい。
    case toggled([Op], items: TouchedItems)
    /// 裏の再生が終わり、反映を待っている。
    case mergeReady(MergePlan)
    case merged(MergePlan)
    /// ジャーナルに書けなかった（空き容量が無い、など）。中身はメモリに残っていて、書けるまでやり直す。
    case flushFailed(String)
}

/// 開いているシート 1 枚（§3.4）。
///
/// 書いたものは、すぐ状態に反映してメモリにため、500ms ごとにジャーナルへ書いて fsync する。Vault には触らない。
/// どのメソッドも、どのスレッドから呼んでもよい。画面から呼ぶ `append`・`applyMerge` はファイルを待たない。
public final class SheetSession: @unchecked Sendable {
    struct Environment: Sendable {
        var device: String
        /// ジャーナルの中のパッケージ
        var journal: URL
        var clock: HLC
        var tuning: StoreTuning
        var scheduler: any StoreScheduler
        var coordinator: any VaultCoordinator
        var openFile: @Sendable (URL) throws -> any AppendFile
        /// Vault の中のパッケージ（無ければ nil）
        var vaultPackage: @Sendable () -> URL?
        /// ジャーナルに足した
        var journalChanged: @Sendable (_ bytes: Int) -> Void
    }

    public enum Grouping: Equatable, Sendable {
        /// ユーザーの新しい行為
        case user
        /// アプリが自動で出す op。undo のスタックには積まない
        case automatic
        /// 前に始めた行為の続き（問いの答えの流し込みなど）
        case existing(String)
    }

    /// 1 つのセグメントに書く分。
    private struct Batch {
        var session: String
        var ops: [Op]
        var strokes: [StrokeRecord]
    }
    /// 開いているセグメントのファイル。`io` を取っている間だけ触る。
    private final class Segment {
        let writer: SegmentWriter
        init(_ env: Environment, session: String, created: Date) {
            let files = Box()
            writer = SegmentWriter(
                header: InkHeader(device: env.device, session: session, created: Timestamp.local(created)),
                ops: {
                    let file = try env.openFile(env.journal.appending(path: SegmentPath.ops(env.device, session)))
                    files.ops = file
                    return file
                },
                ink: {
                    let file = try env.openFile(env.journal.appending(path: SegmentPath.ink(env.device, session)))
                    files.ink = file
                    return file
                })
            self.files = files
        }
        private final class Box {
            var ops: (any AppendFile)?
            var ink: (any AppendFile)?
        }
        private let files: Box
        func lengths() -> (ops: Int, ink: Int) {
            (Int((try? files.ops?.length()) ?? 0), Int((try? files.ink?.length()) ?? 0))
        }
    }
    private struct Pending {
        var plan: MergePlan
        var loaded: LogLoader.Loaded
        /// `loaded` に入っている、このセッションで書いた op の数
        var mark: Int
    }

    public let ref: SheetRef
    public let manifest: SheetManifest
    public let cache: SheetCache
    private let env: Environment

    /// 下の状態を守る。ファイルは触らないので、すぐ返る。
    private let lock = NSLock()
    private var view: LogView
    private var author: OpAuthor
    private var buffer: [Batch] = []
    /// このセッションで書いた op（時刻順）。
    private var localOps: [Op] = []
    private var pending: Pending?
    private var nextPlan = 1
    private var isFlushScheduled = false
    private var isClosed = false
    private var logIssues: [LogIssue]
    /// fsync が済んだ長さ（パッケージの中の相対パス → バイト）
    private var synced: [String: Int] = [:]
    /// まだ書いていないものも含む、ストロークの実体
    private var unflushedInk: [UUID: StrokeRecord] = [:]
    private var sessionNames: Set<String>
    /// 端末の中のチェックポイントに、まだ入っていないもの
    private var uncached = (ops: 0, others: true)

    /// ファイルへの書き込みを 1 つずつにする。`lock` より先に取る。
    private let io = NSLock()
    private var segments: [String: Segment] = [:]
    private var exchange: (session: String, log: LineLog)?

    /// 裏の再生を 1 つずつにする。
    private let refreshing = NSLock()
    private var seen: [String: FileStamp]
    private var unreadable: [String]

    private let ink: InkLocator
    private let updatesOut = Broadcaster<SessionUpdate>()

    init(ref: SheetRef, manifest: SheetManifest, cache: SheetCache, env: Environment, loaded: LogLoader.Loaded) {
        self.ref = ref; self.manifest = manifest; self.cache = cache; self.env = env
        view = loaded.view
        seen = loaded.seen
        unreadable = loaded.unreadable
        logIssues = loaded.issues
        if let latest = loaded.view.latestHLC { env.clock.observe(latest) }
        author = OpAuthor(clock: env.clock, session: Self.newSession(env))
        sessionNames = [author.session]
        ink = InkLocator(journal: env.journal, vault: env.vaultPackage, coordinator: env.coordinator, timeout: env.tuning.lockTimeout)
    }

    private static func newSession(_ env: Environment) -> String {
        RSID.session(at: Date(timeIntervalSince1970: Double(env.scheduler.nowMS) / 1000))
    }

    // MARK: 見る

    /// この端末の ID（op の書き手）
    public var device: String { env.device }

    public var state: SheetState { lock.withLock { view.state } }
    /// 状態を写さずに見る。長く持たないこと（書き込みが待つ）。
    public func withState<T>(_ body: (SheetState) throws -> T) rethrows -> T { try lock.withLock { try body(view.state) } }
    public var updates: AsyncStream<SessionUpdate> { updatesOut.stream() }

    /// 知らない op か形式を含むので、書けない（§4.18）。
    public var isReadOnly: Bool { !manifest.isSupported || withState(\.isReadOnly) }
    /// 履歴をすべて読み終えたか。まだでも、見る・書く・書いた分を戻すことはできる。
    public var isHistoryComplete: Bool { lock.withLock { view.base == nil } }
    /// ログの中の読めなかった行。
    public var issues: [LogIssue] { lock.withLock { logIssues } }
    /// inkc の置き場所。`ink.add` の `chunk` に入れる（空なら `perform` が入れる）。
    public var chunk: String { lock.withLock { author.chunk } }
    /// ジャーナルの中のパッケージ。
    public var journal: URL { env.journal }
    /// まだジャーナルに書いていない op の数（画面H とバナー）。
    public var unwrittenOps: Int { lock.withLock { buffer.reduce(0) { $0 + $1.ops.count } } }
    /// 戻せる行為と、やり直せる行為。履歴の画面が使う。履歴を途中までしか読んでいない間は、読んだ分だけ。
    public var undoStack: UndoStack { lock.withLock { view.undo } }
    /// どこまで反映したか。キャッシュの `meta.json` に入れる。
    public var watermark: [String: Int] { lock.withLock { view.positions.mapValues(\.lines).filter { $0.value > 0 } } }

    // MARK: 書く

    /// 1 回の行為を始める。`perform` を何度かに分けるときに使う。
    /// - Parameter automatic: アプリが自動で行うもの（待ち行列からの送り直しなど）。undo のスタックに積まない
    public func beginGroup(automatic: Bool = false) -> String {
        lock.withLock { automatic ? author.beginAutomaticGroup() : author.beginGroup() }
    }

    /// op に ID・時刻・グループ・周回を振る。`append` に渡すまでは、どこにも残らない。
    public func stamp(_ bodies: [OpBody], _ grouping: Grouping = .user, lap: Int? = nil) -> [Op] {
        lock.withLock { stampLocked(bodies, grouping, lap: lap) }
    }

    private func stampLocked(_ bodies: [OpBody], _ grouping: Grouping, lap: Int?) -> [Op] {
        guard !bodies.isEmpty else { return [] }
        let group =
            switch grouping {
            case .user: author.beginGroup()
            case .automatic: author.beginAutomaticGroup()
            case .existing(let name): name
            }
        let lap = lap ?? view.state.currentLap?.number
        return bodies.map { body in
            if case .inkAdd(var add) = body, add.chunk.isEmpty {
                add.chunk = author.chunk
                return author.op(.inkAdd(add), grp: group, lap: lap)
            }
            return author.op(body, grp: group, lap: lap)
        }
    }

    /// メモリのバッファに積み、状態に反映する（§3.4）。ジャーナルには 500ms 以内に書く。
    ///
    /// 書けない形のもの（数でない座標など）は、ここで投げる。バッファに入れてしまうと、後の書き込みがすべて止まるため。
    public func append(_ ops: [Op], _ strokes: [StrokeRecord] = []) throws {
        for op in ops { _ = try op.line() }
        for stroke in strokes { try stroke.check() }
        try lock.withLock { try appendLocked(ops, strokes) }
        didAppend(ops)
        updatesOut.send(.appended(ops))
    }

    /// `stamp` と `append` を続けて行う。
    @discardableResult
    public func perform(
        _ bodies: [OpBody], strokes: [StrokeRecord] = [], _ grouping: Grouping = .user, lap: Int? = nil
    ) throws -> [Op] {
        let ops = stamp(bodies, grouping, lap: lap)
        try append(ops, strokes)
        return ops
    }

    private func appendLocked(_ ops: [Op], _ strokes: [StrokeRecord]) throws(StoreError) {
        guard !isClosed else { throw .closed }
        guard manifest.isSupported, !view.state.isReadOnly else { throw .readOnly }
        var batches: [Batch] = []
        for op in ops {
            guard let id = ScopedID(op.id), id.kind == .op, id.device == env.device, sessionNames.contains(id.session) else {
                throw .foreignOp(op.id)
            }
            if batches.last?.session == id.session {
                batches[batches.count - 1].ops.append(op)
            } else {
                batches.append(Batch(session: id.session, ops: [op], strokes: []))
            }
        }
        if !strokes.isEmpty {
            // 実体は、指す op と同じかそれより前のセグメントに入れる（ジャーナルでは、いつも指される側が先）。
            if batches.isEmpty { batches.append(Batch(session: author.session, ops: [], strokes: [])) }
            batches[0].strokes = strokes
            for stroke in strokes { unflushedInk[stroke.sid] = stroke }
        }
        for op in ops { view.append(op) }
        localOps += ops
        uncached.ops += ops.count
        buffer += batches
    }

    private func didAppend(_ ops: [Op]) {
        let schedule = lock.withLock { () -> Bool in
            guard !buffer.isEmpty, !isFlushScheduled else { return false }
            isFlushScheduled = true
            return true
        }
        if schedule { scheduleFlush() }
    }

    private func scheduleFlush() {
        env.scheduler.after(env.tuning.flushInterval) { [self] in
            lock.withLock { isFlushScheduled = false }
            do { try flush() } catch { updatesOut.send(.flushFailed("\(error)")) }
        }
    }

    /// たまっている分をジャーナルに書いて fsync する。
    ///
    /// 投げたときも中身はバッファに残り、500ms 後にやり直す。途中まで書けたファイルは、次に書くときに切り詰める（§4.20）。
    public func flush() throws {
        io.lock()
        defer { io.unlock() }
        let batches = lock.withLock { buffer }
        guard !batches.isEmpty else { return }
        var written = 0, bytes = 0
        defer {
            // 書けた分だけをバッファから外す。全部を書くまでの間に積まれた分は、後ろに残っている。
            let retry = lock.withLock { () -> Bool in
                for batch in batches[..<written] { for stroke in batch.strokes { unflushedInk[stroke.sid] = nil } }
                buffer.removeFirst(written)
                guard written < batches.count, !isFlushScheduled else { return false }
                isFlushScheduled = true
                return true
            }
            if retry { scheduleFlush() }
            if bytes > 0 { env.journalChanged(bytes) }
        }
        while written < batches.count {
            // 同じセグメントの続きは、1 回の fsync にまとめる。
            let session = batches[written].session
            var end = written
            while end < batches.count, batches[end].session == session { end += 1 }
            let segment = segments[session] ?? Segment(env, session: session, created: Date(timeIntervalSince1970: Double(env.scheduler.nowMS) / 1000))
            segments[session] = segment
            let before = segment.lengths()
            try segment.writer.append(ops: batches[written..<end].flatMap(\.ops), strokes: batches[written..<end].flatMap(\.strokes))
            written = end
            let after = segment.lengths()
            bytes += after.ops - before.ops + after.ink - before.ink
            lock.withLock {
                // ops と inkc の長さは必ず同時に進める。移し替えが、指す先の無い op だけを移すことは無い。
                synced[SegmentPath.ops(env.device, session)] = after.ops
                synced[SegmentPath.ink(env.device, session)] = after.ink
                if session == author.session, max(after.ops, after.ink) > env.tuning.segmentLimit {
                    author = OpAuthor(clock: env.clock, session: Self.newSession(env))
                    sessionNames.insert(author.session)
                }
            }
        }
        // 区切ったセグメントのうち、もう書き残しの無いものを閉じる。
        let open = lock.withLock { Set(buffer.dropFirst(written).map(\.session)).union([author.session]) }
        for session in segments.keys where !open.contains(session) { segments[session] = nil }
    }

    /// 移してよい長さ。書いている最中のファイルを、書きかけのまま移さないために使う。
    var activeLengths: [String: Int] {
        lock.withLock {
            var out = synced
            for session in sessionNames {
                for path in [SegmentPath.ops(env.device, session), SegmentPath.ink(env.device, session)] where out[path] == nil { out[path] = 0 }
            }
            return out
        }
    }

    // MARK: undo と redo（§4.17）

    /// 直前の行為を取り消す。戻すものが無ければ空。
    ///
    /// 履歴を途中までしか読んでいないときに、それより前の行為を戻そうとすると、先に残りの履歴を読む（ファイルを待つ）。
    @discardableResult
    public func undo() throws -> [Op] { try toggle { $0.undoTarget } _: { .undo(grp: $0) } }

    @discardableResult
    public func redo() throws -> [Op] { try toggle { $0.redoTarget } _: { .redo(grp: $0) } }

    private func toggle(_ target: (UndoStack) -> String?, _ body: (String) -> OpBody) throws -> [Op] {
        /// nil なら、履歴が足りない
        func attempt() throws -> [Op]? {
            try lock.withLock {
                guard let grp = target(view.undo) else { return view.base == nil ? [] : nil }
                var trial = author
                let op = trial.op(body(grp), lap: view.state.currentLap?.number)
                guard view.canToggle(op) else { return nil }
                author = trial
                try appendLocked([op], [])
                return [op]
            }
        }
        var ops = try attempt()
        if ops == nil {
            try loadHistory()
            ops = try attempt()
        }
        guard let ops, let op = ops.first else { return [] }
        didAppend(ops)
        updatesOut.send(.toggled(ops, items: items(touchedBy: op)))
        return ops
    }

    /// その `undo`・`redo` で変わる項目。
    public func items(touchedBy op: Op) -> TouchedItems {
        switch op.body {
        case .undo(let grp), .redo(let grp): return withState { $0.items(writtenBy: grp) }
        default: return op.grp.map { grp in withState { $0.items(writtenBy: grp) } } ?? TouchedItems()
        }
    }

    public var canUndo: Bool { lock.withLock { view.undo.undoTarget != nil || view.base != nil } }
    public var canRedo: Bool { lock.withLock { view.undo.redoTarget != nil } }

    // MARK: 裏の再生と合流（§4.16）

    private func loader() -> LogLoader {
        let ours = lock.withLock { Set(sessionNames.map { env.device + "/" + $0 }) }
        return LogLoader(
            device: env.device, journal: env.journal, vault: env.vaultPackage(), coordinator: env.coordinator, timeout: env.tuning.lockTimeout,
            excluding: ours)
    }

    /// 履歴をすべて読み直し、すぐに入れ替える。
    private func loadHistory() throws {
        refreshing.lock()
        defer { refreshing.unlock() }
        let (required, isDone) = lock.withLock { (view.positions, view.base == nil) }
        if isDone { return }
        let loaded = try loader().full(required: required)
        env.clock.observe(loaded.view.latestHLC)
        let (before, after) = lock.withLock { () -> (SheetState, SheetState) in
            let before = view.state
            install(loaded, mark: 0)
            return (before, view.state)
        }
        // ほかの端末の新しい op も一緒に入ることがある。画面に描き直す範囲を知らせる。
        let plan = MergePlan(from: before, to: after)
        if !plan.isEmpty { updatesOut.send(.merged(plan)) }
    }

    /// `lock` を取って呼ぶ。`mark` より後に書いた op を足してから入れ替える。
    private func install(_ loaded: LogLoader.Loaded, mark: Int) {
        view = loaded.view
        for op in localOps[mark...] { view.append(op) }
        logIssues = loaded.issues
        seen = loaded.seen
        unreadable = loaded.unreadable
        uncached.others = true
        pending = nil
    }

    /// まだ反映していない op を裏で読む。変わるものがあれば `pendingMerge` に置く（画面はまだ変えない）。
    ///
    /// 起動直後は、残りの履歴もここで読む。書き込みは止めない。ファイルと協調ロックを待つので、裏から呼ぶこと。
    @discardableResult
    public func refresh() throws -> MergePlan? {
        refreshing.lock()
        defer { refreshing.unlock() }
        let loader = loader()
        let (start, mark, displayed) = lock.withLock { () -> (LogLoader.Loaded, Int, SheetState) in
            var loaded = pending?.loaded ?? .init(view: view, seen: seen, issues: logIssues, unreadable: unreadable)
            if let pending { for op in localOps[pending.mark...] { loaded.view.append(op) } }
            return (loaded, localOps.count, view.state)
        }
        var loaded = start
        let wasComplete = loaded.view.base == nil

        func loadAll() throws {
            var all = try loader.full(required: loaded.view.positions)
            let local = lock.withLock { Array(localOps[..<mark]) }
            for op in local { all.view.append(op) }
            loaded = all
        }

        let changed = loader.files().filter { loaded.seen[$0.url.path] != Files.stamp($0.url) }
        // 途中から始めたのなら履歴をすべて読む。いま届かない分があれば、あるものだけを足しておく。
        if wasComplete || (try? loadAll()) == nil {
            guard !changed.isEmpty else { return lock.withLock { pending?.plan } }
            loaded.unreadable = []
            loaded.ownOps = []
            for file in changed { loader.read(file, into: &loaded) }
            // 自分の op がファイルから新しく見つかるのは、競合コピーか、端末を戻した後だけ。undo のスタックを時刻順に作り直す。
            if wasComplete, !loaded.ownOps.isEmpty { try loadAll() }
        }
        env.clock.observe(loaded.view.latestHLC)

        var plan = MergePlan(from: displayed, to: loaded.view.state)
        let hasNews = lock.withLock { () -> Bool in
            // 見えるものが変わらなければ、待たずに入れ替える。
            guard !plan.isEmpty else { install(loaded, mark: mark); return false }
            plan.id = nextPlan
            nextPlan += 1
            pending = Pending(plan: plan, loaded: loaded, mark: mark)
            return true
        }
        guard hasNews else { return nil }
        updatesOut.send(.mergeReady(plan))
        return plan
    }

    public var pendingMerge: MergePlan? { lock.withLock { pending?.plan } }

    /// 反映する。メインスレッドで、Pencil が離れているときに呼ぶ。
    /// - Returns: 計算の後にさらに新しい変更が見つかっていたら false。`pendingMerge` を読み直す。
    @discardableResult
    public func applyMerge(_ plan: MergePlan) -> Bool {
        let isApplied = lock.withLock { () -> Bool in
            guard let pending, pending.plan.id == plan.id else { return false }
            install(pending.loaded, mark: pending.mark)
            return true
        }
        if isApplied { updatesOut.send(.merged(plan)) }
        return isApplied
    }

    // MARK: インク・版・アセット

    /// ストロークの実体。まだ届いていないものは `waiting` に入る（描かずに待ち、次の走査で探し直す。§4.16）。
    public func loadInk(_ strokes: [Stroke]) -> InkBatch {
        let fresh = lock.withLock { unflushedInk }
        return ink.load(strokes, fresh: fresh)
    }

    /// 版を不変のファイルとして書く。採用（`ed.adopt`）はしない。
    @discardableResult
    public func writeEdition(_ edition: Edition) throws -> String {
        // ジャーナルから消した後の版も、Vault にあれば書き換えさせない。
        if let old = try? self.edition(edition.meta.eid) {
            guard old == edition else { throw PackageError.editionExists(edition.meta.eid) }
            return edition.meta.eid
        }
        let eid = try io.withLock {
            guard !lock.withLock({ isClosed }) else { throw StoreError.closed }
            return try SheetPackage(opening: env.journal).writeEdition(edition)
        }
        let root = env.journal.appending(path: "editions/" + eid)
        env.journalChanged(Files.tree(root).reduce(0) { $0 + (Files.size(root.appending(path: $1)) ?? 0) })
        return eid
    }

    public func edition(_ eid: String) throws -> Edition {
        if let found = try? SheetPackage(opening: env.journal).edition(eid) { return found }
        guard let package = env.vaultPackage() else { throw StoreError.missingEdition(eid) }
        var found: Edition?
        try env.coordinator.read(at: package.appending(path: "editions"), timeout: env.tuning.lockTimeout) { _ in
            found = try? SheetPackage(opening: package).edition(eid)
        }
        guard let found else { throw StoreError.missingEdition(eid) }
        return found
    }

    /// 採用されなかった版も含む、すべての版（新しい順）。
    public func editionIDs() -> [String] {
        let packages = [env.journal, env.vaultPackage()].compactMap { $0 }.compactMap { try? SheetPackage(opening: $0) }
        return Set(packages.flatMap { $0.editionIDs() }).sorted { $1.utf8.lexicographicallyPrecedes($0.utf8) }
    }

    /// 画像や音声を置く。名前は中身のハッシュで決まり、もうあれば書かない。戻ったときには fsync が済んでいる。
    public func writeAsset(_ data: Data, ext: String) throws -> String {
        let hash = Digest.sha256Hex(data)
        let path = try Self.assetPath(hash, ext)
        guard !lock.withLock({ isClosed }) else { throw StoreError.closed }
        // 名前が中身で決まるので、同時に 2 度書いても害は無い。
        if assetURL(hash, ext: ext, size: data.count) == nil {
            try Files.write(data, to: env.journal.appending(path: path))
            env.journalChanged(data.count)
        }
        return hash
    }

    /// アセットの今の場所。ジャーナルに無ければ Vault を見る。
    public func assetURL(_ sha256: String, ext: String) -> URL? { assetURL(sha256, ext: ext, size: nil) }

    private func assetURL(_ sha256: String, ext: String, size: Int?) -> URL? {
        guard let path = try? Self.assetPath(sha256, ext) else { return nil }
        return [env.journal, env.vaultPackage()].compactMap { $0?.appending(path: path) }.first { url in
            Files.size(url).map { found in size.map { $0 == found } ?? true } ?? false
        }
    }

    private static func assetPath(_ hash: String, _ ext: String) throws(StoreError) -> String {
        guard !ext.isEmpty, (hash + ext).utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) }) else {
            throw .unsafePath("assets/\(hash).\(ext)")
        }
        return "assets/\(hash).\(ext)"
    }

    /// 交換ログ（§4.14）に 1 行足す。op ではないので、状態には関係しない。
    public func appendExchange(_ entry: JSONValue) throws {
        let line = try entry.serialized() + Data([0x0A])
        try io.withLock {
            let session = try lock.withLock { () throws -> String in
                guard !isClosed else { throw StoreError.closed }
                return author.session
            }
            let path = SegmentPath.exchange(env.device, session)
            if exchange?.session != session {
                exchange = (session, try LineLog(env.openFile(env.journal.appending(path: path))))
            }
            try exchange!.log.append(line)
            let length = Int(exchange!.log.synced)
            lock.withLock { synced[path] = length }
        }
        env.journalChanged(line.count)
    }

    /// `view/` の派生物を置く（§4.15）。Vault には、次の移し替えで正本の後に置かれる。
    public func writeView(_ name: String, _ data: Data) throws {
        try Files.check(path: name)
        try io.withLock { try Files.write(data, to: env.journal.appending(path: "view/" + name)) }
        env.journalChanged(data.count)
    }

    // MARK: キャッシュと終わり

    /// いまの状態を、端末の中のチェックポイントに残す。次に開くときは、その後の op だけを再生する。裏で呼ぶ。
    ///
    /// ほかの端末の op も入るので、Vault が使えないまま開いても、前に見えていたものが見える。
    /// - Parameter always: false なら、前に作ってから自分が書いた分が少ないときは何もしない（アイドル時）。
    public func saveCheckpoint(always: Bool = false) throws {
        try flush()
        // 書き残しがあるうちは作らない。水位が、まだ書けていない op を指してしまう。
        let taken = lock.withLock { () -> LogView? in
            guard buffer.isEmpty, !view.positions.isEmpty,
                uncached.others || uncached.ops >= (always ? 1 : env.tuning.localCheckpointOps)
            else { return nil }
            uncached = (0, false)
            return view
        }
        guard let taken else { return }
        do {
            try cache.saveCheckpoint(Snapshot(state: taken.state, upto: taken.positions), latest: taken.latestHLC)
        } catch {
            lock.withLock { uncached.others = true }
            throw error
        }
    }

    /// 反映した分のログの量。
    var volume: Checkpoint.Volume { lock.withLock { .init(view.positions) } }

    /// 残りを書いて閉じる。以後は書けない。書き残しがあれば投げ、開いたままにする。
    func close() throws {
        // 先に閉じてから書く。逆の順だと、書き終えた直後に積まれた分が落ちる。
        lock.withLock { isClosed = true }
        do { try flush() } catch {
            lock.withLock { isClosed = false }
            throw error
        }
        try? saveCheckpoint(always: true)
        io.withLock {
            segments = [:]
            exchange = nil
        }
    }
}

extension HLC {
    func observe(_ time: HLCTime?) { if let time { observe(time) } }
}

/// 読めたストロークの実体。
public struct InkBatch: Equatable, Sendable {
    public var records: [UUID: StrokeRecord] = [:]
    /// `ink.add` はあるが、実体がまだ届いていないもの
    public var waiting: Set<UUID> = []
}

/// `sid` から、inkc の中の場所を引く。ファイルごとに 1 回だけ読んで覚える。
final class InkLocator: @unchecked Sendable {
    private struct Place { var file: String; var offset: Int }
    private let journal: URL
    private let vault: @Sendable () -> URL?
    private let coordinator: any VaultCoordinator
    private let timeout: Int64
    private let lock = NSLock()
    private var places: [UUID: Place] = [:]
    private var indexed: [String: FileStamp] = [:]

    init(journal: URL, vault: @escaping @Sendable () -> URL?, coordinator: any VaultCoordinator, timeout: Int64) {
        self.journal = journal; self.vault = vault; self.coordinator = coordinator; self.timeout = timeout
    }

    func load(_ strokes: [Stroke], fresh: [UUID: StrokeRecord]) -> InkBatch {
        lock.lock()
        defer { lock.unlock() }
        var out = InkBatch()
        var contents: [String: Data] = [:]
        for stroke in strokes {
            if let record = fresh[stroke.sid] { out.records[stroke.sid] = record } else { out.waiting.insert(stroke.sid) }
        }
        func pick() {
            for sid in out.waiting {
                guard let place = places[sid] else { continue }
                if contents[place.file] == nil { contents[place.file] = read(URL(filePath: place.file)) ?? Data() }
                // 移し替えや片付けでファイルが入れ替わっていたら合わないので、索引を作り直して探す。
                guard let data = contents[place.file], place.offset < data.count, let record = try? Ink.decodeStroke(data, at: place.offset),
                    record.sid == sid
                else { places[sid] = nil; indexed[place.file] = nil; continue }
                out.records[sid] = record
                out.waiting.remove(sid)
            }
        }
        pick()
        guard !out.waiting.isEmpty else { return out }
        // `chunk` の示すファイルから先に見る。そこに無くても、ほかの inkc を探す（F-15）。
        let hints = Set(strokes.filter { out.waiting.contains($0.sid) }.map(\.chunk))
        let files = list()
        for file in files.filter({ hints.contains($0.path) }) + files.filter({ !hints.contains($0.path) }) {
            if out.waiting.isEmpty { break }
            let stamp = Files.stamp(file.url)
            guard stamp != nil, indexed[file.url.path] != stamp, let data = read(file.url) else { continue }
            for located in Ink.read(data).strokes { places[located.record.sid] = Place(file: file.url.path, offset: located.offset) }
            indexed[file.url.path] = stamp
            contents[file.url.path] = data
            pick()
        }
        return out
    }

    private func read(_ url: URL) -> Data? {
        if url.path.hasPrefix(journal.path + "/") { return try? Data(contentsOf: url) }
        var out: Data?
        try? coordinator.read(at: url, timeout: timeout) { out = try Data(contentsOf: $0) }
        return out
    }

    /// ジャーナルにあるものは、Vault の写しより先に見る。
    private func list() -> [(path: String, url: URL)] {
        [journal, vault()].compactMap { $0 }.flatMap { package -> [(path: String, url: URL)] in
            let root = package.appending(path: "ink")
            return Files.names(in: root).flatMap { device in
                Files.names(in: root.appending(path: device)).filter { $0.hasSuffix(".inkc") }.map {
                    ("ink/\(device)/\($0)", root.appending(path: device).appending(path: $0))
                }
            }
        }
    }
}
