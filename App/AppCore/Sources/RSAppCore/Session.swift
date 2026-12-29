import Foundation
import RSFormat

/// op をどのグループに入れるか（§4.17）。
public enum OpGroup: Equatable, Sendable {
    /// ユーザーの新しい行為 1 回
    case new
    /// 続いている行為（問い、続けて動かしているドラッグ）
    case named(String)
    /// アプリが自動で出すもの。undo の単位にならない
    case automatic
}

/// 状態の変化の知らせ。
public struct SheetChange: Sendable {
    public enum Source: Equatable, Sendable { case local, undo, foreign, ink }
    public var source: Source
    public var ops: [Op]
    /// 組み直しの要るリージョン
    public var regions: Set<String>
    public init(source: Source, ops: [Op], regions: Set<String>) { self.source = source; self.ops = ops; self.regions = regions }
}

/// 書き込みの様子（画面H とバナー）。
public struct JournalStatus: Equatable, Sendable {
    /// まだファイルに書いていない op の数
    public var pending = 0
    public var lastFlushAt: Date?
    public var lastError: String?
    public init() {}
}

/// 開いているシート（§3.4 の `SheetSession`）。画面はこのプロトコルだけを見る。
///
/// シートは RSStore で開いたもの（`RSAppLink.StoreSheetSession`）、PDF 文書は端末の中だけのもの（`LocalSheetSession`）。
@MainActor public protocol SheetSession: AnyObject, Sendable {
    var manifest: SheetManifest { get }
    var state: SheetState { get }
    var journal: JournalStatus { get }
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    /// undo の履歴。戻せる方は、新しい `limit` 段まで
    func history(limit: Int) -> UndoHistory

    /// 新しい行為の名前。続けて書き足す行為（問い、清書）で使う。
    func beginGroup() -> String
    /// メモリに積んで、すぐに状態へ反映する。`ink.add` の `chunk` はセッションが入れるので、呼ぶ側は空でよい。
    @discardableResult func append(_ bodies: [OpBody], ink: [StrokeRecord], group: OpGroup) -> [Op]
    /// 周回を指定して、1 つの自動のグループとして書く（運び方の `flow.*`。§15.4.6）。
    @discardableResult func append(automatic drafts: [(body: OpBody, lap: Int?)]) -> [Op]
    @discardableResult func undo() -> [Op]
    @discardableResult func redo() -> [Op]

    func ink(_ sid: UUID) -> StrokeRecord?
    func writeAsset(_ data: Data, ext: String) async throws -> String
    func assetURL(_ sha256: String, ext: String) -> URL
    func writeEdition(_ edition: Edition) async throws -> String
    func edition(_ eid: String) async -> Edition?
    /// すべての版の `edition.json`（新しい順）
    func editions() async -> [EditionMeta]
    /// 積んである分をファイルに書き終えるまで待つ。
    func flush() async
    func observe(_ handler: @escaping @MainActor (SheetChange) -> Void)
    /// ペンを下ろしているかを教える。ほかの端末の変更で、書いている線の下が動かないようにする
    func holdMerges(while isWriting: @escaping @MainActor () -> Bool)
}

extension SheetSession {
    /// ほかの端末の変更を受け取らないもの（PDF 文書）では、することが無い。
    public func holdMerges(while isWriting: @escaping @MainActor () -> Bool) {}
    @discardableResult public func append(_ bodies: [OpBody], group: OpGroup = .new) -> [Op] { append(bodies, ink: [], group: group) }
    public func assetURL(_ sha256: String) -> URL? { state.assets.first { $0.sha256 == sha256 }.map { assetURL(sha256, ext: $0.ext) } }
}

/// 1 つの行為が触った項目。
public struct Touched: Equatable, Sendable {
    public var strokes: Set<UUID> = []
    public var objects: Set<UUID> = []
    public var regions: Set<String> = []
    public var editions: Set<String> = []

    public init(_ bodies: some Sequence<OpBody>) {
        for body in bodies {
            switch body {
            case .regionAdd(let r): regions.insert(r.rid)
            case .regionSet(let rid, _, _), .edAdopt(let rid, _, _), .edUninsert(let rid, _): regions.insert(rid)
            case .edInsert(let i): regions.insert(i.rid)
            case .edOverride(let eid, _, _): editions.insert(eid)
            case .inkAdd(let a): strokes.insert(a.sid); regions.insert(a.rid)
            case .inkDel(let sids), .inkStyle(let sids, _, _), .inkTag(let sids, _, _, _): strokes.formUnion(sids)
            case .inkXform(let items): strokes.formUnion(items.map(\.sid))
            case .inkAnchor(let items): strokes.formUnion(items.map(\.sid))
            case .objAdd(let o): objects.insert(o.oid); regions.insert(o.rid)
            case .objSet(let oid, _), .objDel(let oid): objects.insert(oid)
            case .sheetSet, .lapStart, .assetAdd, .patNominate, .undo, .redo, .pageAdd, .pageMove, .pageDel, .pageSet, .flow, .unknown, .invalid: break
            }
        }
    }

    /// 触った項目が、この状態でどのリージョンにあるか。変わる前と後の両方で呼ぶ。
    public func regions(in state: SheetState) -> Set<String> {
        var out = regions
        for sid in strokes { if let rid = state.effectiveAnchor(ofStroke: sid)?.rid { out.insert(rid) } }
        for oid in objects { if let rid = state.effectiveAnchor(ofObject: oid)?.rid { out.insert(rid) } }
        if !editions.isEmpty { out.formUnion(state.regions.filter { $0.currentEdition.map(editions.contains) ?? false }.map(\.rid)) }
        return out
    }
}

// MARK: - ジャーナル

/// ジャーナルへの追記を 1 列に並べる（§4.20）。
actor JournalWriter {
    private let package: URL
    private let device: String
    private var open: (session: String, writer: SegmentWriter)?

    init(package: URL, device: String) { self.package = package; self.device = device }

    /// 書き終えた後の、このセグメントの大きさ（ops と inkc の大きい方）を返す。投げたときは、同じ引数でやり直してよい。
    func write(session: String, ops: [Op], ink: [StrokeRecord]) throws -> Int {
        let writer: SegmentWriter
        if let open, open.session == session { writer = open.writer } else {
            writer = SegmentWriter(package: package, device: device, session: session)
            open = (session, writer)
        }
        try writer.append(ops: ops, strokes: ink)
        return ["ops/\(device)/\(session).jsonl", "ink/\(device)/\(session).inkc"].map { path in
            (try? FileManager.default.attributesOfItem(atPath: package.appending(path: path).path)[.size] as? Int) ?? 0
        }.max() ?? 0
    }

    func writeAsset(_ data: Data, ext: String) throws -> String {
        let sha = Digest.sha256Hex(data)
        let url = package.appending(path: "assets/\(sha).\(ext)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        return sha
    }
    func writeEdition(_ edition: Edition) throws -> String { try SheetPackage(opening: package).writeEdition(edition) }
    func edition(_ eid: String) -> Edition? { try? SheetPackage(opening: package).edition(eid) }
    func editions() -> [EditionMeta] {
        guard let p = try? SheetPackage(opening: package) else { return [] }
        return p.editionIDs().compactMap { try? p.edition($0).meta }
    }
}

/// 端末の中のジャーナルだけで動くセッション。
///
/// Vault への移し替え、起動用でない全体のキャッシュ、チェックポイントは RSStore（レーン E）の仕事で、ここには無い。
/// ファイルの形（パッケージの中と同じ名前・同じ中身）は §4.20 のとおりなので、RSStore はこのジャーナルをそのまま引き継げる。
@MainActor public final class LocalSheetSession: SheetSession {
    public let url: URL
    public let manifest: SheetManifest
    public private(set) var state: SheetState
    public private(set) var journal = JournalStatus()

    /// 書き始めから書き込みまでの間（§4.20: 500ms）
    var flushDelay = Duration.milliseconds(500)
    /// 書けなかったときに、やり直すまでの間
    var retryDelay = Duration.seconds(1)
    /// セグメントを区切る大きさ（§4.20: 1MB）
    var segmentLimit = 1_000_000

    private let clock: HLC
    private var author: OpAuthor
    private let writer: JournalWriter
    private var stack: UndoStack
    private var records: [UUID: StrokeRecord]
    /// グループごとの op。undo のときに、何が変わるかを引く
    private var groups: [String: [OpBody]] = [:]
    /// グループごとの、最初の op の時刻（ミリ秒）
    private var times: [String: Int64] = [:]
    private var pendingOps: [Op] = []
    private var pendingInk: [StrokeRecord] = []
    private var timer: Task<Void, Never>?
    private var flushing: Task<Void, Never>?
    private var handlers: [@MainActor (SheetChange) -> Void] = []
    private var segmentIsFull = false

    /// 裏で読み終えた中身。
    struct Loaded: Sendable {
        var manifest: SheetManifest
        var state: SheetState
        var stack: UndoStack
        var groups: [String: [OpBody]]
        var times: [String: Int64]
        var ink: [UUID: StrokeRecord]
        var issues: Int
    }

    nonisolated static func load(_ url: URL, manifest: SheetManifest?, device: String) throws -> Loaded {
        let package = try manifest.map { try SheetPackage.ensure(at: url, manifest: $0) } ?? SheetPackage(opening: url)
        let loaded = try package.loadOps()
        var state = SheetState()
        state.merge(loaded.ops)
        var groups: [String: [OpBody]] = [:], times: [String: Int64] = [:]
        for op in loaded.ops { if let grp = op.grp { groups[grp, default: []].append(op.body); times[grp] = min(times[grp] ?? .max, op.hlc.wallMS) } }
        // undo で消えているストロークの実体も要る（redo で戻すため）。undo を除いて再生すると、全部が見える。
        var all = SheetState()
        all.merge(loaded.ops.filter { if case .inkAdd = $0.body { true } else { false } })
        return Loaded(manifest: package.manifest, state: state, stack: UndoStack(device: device, ops: loaded.ops), groups: groups, times: times,
                      ink: try package.loadInk(for: all.strokes).records, issues: loaded.issues.count)
    }

    /// シートを開く。読み込みと再生は裏で行う。
    /// - Parameter manifest: 無いときに作る中身。nil なら、無ければ投げる
    public static func open(at url: URL, manifest: SheetManifest? = nil, device: String) async throws -> LocalSheetSession {
        let loaded = try await Task.detached(priority: .userInitiated) { try load(url, manifest: manifest, device: device) }.value
        return LocalSheetSession(url: url, device: device, loaded: loaded)
    }

    private init(url: URL, device: String, loaded: Loaded) {
        self.url = url; manifest = loaded.manifest; state = loaded.state; stack = loaded.stack; records = loaded.ink; groups = loaded.groups; times = loaded.times
        clock = HLC(device: device, last: loaded.state.latestHLC)
        author = OpAuthor(clock: clock)
        writer = JournalWriter(package: url, device: device)
        if loaded.issues > 0 { journal.lastError = "読めない行が \(loaded.issues) 行あった" }
    }

    public var canUndo: Bool { stack.undoTarget != nil }
    public var canRedo: Bool { stack.redoTarget != nil }
    public func history(limit: Int) -> UndoHistory {
        UndoHistory(stack, limit: limit, groups: groups, times: times) { state.region($0)?.title }
    }
    public func observe(_ handler: @escaping @MainActor (SheetChange) -> Void) { handlers.append(handler) }
    public func ink(_ sid: UUID) -> StrokeRecord? { records[sid] }
    public func beginGroup() -> String { author.beginGroup() }

    @discardableResult public func append(_ bodies: [OpBody], ink: [StrokeRecord], group: OpGroup) -> [Op] {
        guard !bodies.isEmpty else { return [] }
        let grp = switch group {
        case .new: author.beginGroup()
        case .named(let name): name
        case .automatic: author.beginAutomaticGroup()
        }
        let lap = state.currentLap?.number
        let ops = bodies.map { body -> Op in
            if case .inkAdd(var add) = body { add.chunk = author.chunk; return author.op(.inkAdd(add), grp: grp, lap: lap) }
            return author.op(body, grp: grp, lap: lap)
        }
        for r in ink { records[r.sid] = r }
        commit(ops, ink: ink, source: .local)
        return ops
    }

    @discardableResult public func append(automatic drafts: [(body: OpBody, lap: Int?)]) -> [Op] {
        guard !drafts.isEmpty else { return [] }
        let grp = author.beginAutomaticGroup()
        let ops = drafts.map { author.op($0.body, grp: grp, lap: $0.lap) }
        commit(ops, ink: [], source: .local)
        return ops
    }

    @discardableResult public func undo() -> [Op] { stack.undoTarget.map { toggle(.undo(grp: $0), $0) } ?? [] }
    @discardableResult public func redo() -> [Op] { stack.redoTarget.map { toggle(.redo(grp: $0), $0) } ?? [] }

    private func toggle(_ body: OpBody, _ grp: String) -> [Op] {
        let op = author.op(body)
        commit([op], ink: [], source: .undo, touched: Touched(groups[grp] ?? []))
        return [op]
    }

    private func commit(_ ops: [Op], ink: [StrokeRecord], source: SheetChange.Source, touched: Touched? = nil) {
        let touched = touched ?? Touched(ops.map(\.body))
        var regions = touched.regions(in: state)
        state.merge(ops)
        regions.formUnion(touched.regions(in: state))
        for op in ops { stack.record(op); if let grp = op.grp { groups[grp, default: []].append(op.body); if times[grp] == nil { times[grp] = op.hlc.wallMS } } }
        if source != .foreign {
            pendingOps += ops; pendingInk += ink
            journal.pending = pendingOps.count
            schedule(after: flushDelay)
        }
        let change = SheetChange(source: source, ops: ops, regions: regions)
        for h in handlers { h(change) }
    }

    /// ほかの端末のログ（RSStore の走査で見つかったもの）を足す。順番によらない（§4.16）。
    public func merge(foreign ops: [Op], ink: [StrokeRecord]) {
        for op in ops { clock.observe(op.hlc) }
        for r in ink { records[r.sid] = r }
        guard !ops.isEmpty else {
            let touched = Set(ink.compactMap { state.effectiveAnchor(ofStroke: $0.sid)?.rid })
            for h in handlers { h(SheetChange(source: .ink, ops: [], regions: touched)) }
            return
        }
        // undo は、相手のグループが何をしたかまで見る。
        let bodies = ops.flatMap { op -> [OpBody] in
            switch op.body { case .undo(let g), .redo(let g): groups[g] ?? []; default: [op.body] }
        }
        commit(ops, ink: ink, source: .foreign, touched: Touched(bodies))
    }

    // MARK: ファイルへ

    private func schedule(after delay: Duration) {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            await self.flush()
        }
    }

    public func flush() async {
        timer?.cancel(); timer = nil
        // 前の書き込みの間に積まれた分まで、書き終えてから戻る。
        while let running = flushing { await running.value }
        guard !pendingOps.isEmpty else { return }
        let task = Task { await self.writePending() }
        flushing = task
        await task.value
    }

    private func writePending() async {
        defer { flushing = nil }
        let ops = pendingOps, ink = pendingInk, session = author.session
        do {
            let size = try await writer.write(session: session, ops: ops, ink: ink)
            pendingOps.removeFirst(ops.count); pendingInk.removeFirst(ink.count)
            journal.lastFlushAt = Date(); journal.lastError = nil
            segmentIsFull = segmentIsFull || size > segmentLimit
        } catch {
            // 落とさずに持ったまま、間を空けてやり直す。
            journal.lastError = String(describing: error)
        }
        journal.pending = pendingOps.count
        // op の ID と `chunk` はセグメントの名前を含むので、積んだものが無いときにだけ区切れる。
        if segmentIsFull, pendingOps.isEmpty { author = OpAuthor(clock: clock); segmentIsFull = false }
        if !pendingOps.isEmpty { schedule(after: journal.lastError == nil ? flushDelay : retryDelay) }
    }

    public func writeAsset(_ data: Data, ext: String) async throws -> String { try await writer.writeAsset(data, ext: ext) }
    public func assetURL(_ sha256: String, ext: String) -> URL { url.appending(path: "assets/\(sha256).\(ext)") }
    public func writeEdition(_ edition: Edition) async throws -> String { try await writer.writeEdition(edition) }
    public func edition(_ eid: String) async -> Edition? { await writer.edition(eid) }
    public func editions() async -> [EditionMeta] { await writer.editions() }
}

/// ジャーナルの置き場所（§4.20 の `RSJournal/<vault_id>/`）。
public struct JournalStore: Sendable {
    public let root: URL
    public init(applicationSupport: URL, vaultID: String) { root = applicationSupport.appending(path: "RSJournal").appending(path: vaultID) }

    public func sheetURL(_ id: UUID) -> URL { root.appending(path: "sheets").appending(path: id.rsString) }

    public struct Summary: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var bookID: String
        public var title: String
        public var modifiedAt: Date
        public init(id: UUID, bookID: String, title: String, modifiedAt: Date) { self.id = id; self.bookID = bookID; self.title = title; self.modifiedAt = modifiedAt }
    }

    /// 端末の中にあるシート（最後に書いた順）。
    public func sheets() -> [Summary] {
        let dir = root.appending(path: "sheets"), fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { name -> Summary? in
            let url = dir.appending(path: name)
            guard let m = (try? SheetPackage(opening: url))?.manifest else { return nil }
            let logs = (try? fm.subpathsOfDirectory(atPath: url.appending(path: "ops").path)) ?? []
            let dates = (logs.map { "ops/" + $0 } + ["sheet.json"]).compactMap {
                (try? fm.attributesOfItem(atPath: url.appending(path: $0).path))?[.modificationDate] as? Date
            }
            return Summary(id: m.sheetID, bookID: m.bookID, title: m.title, modifiedAt: dates.max() ?? .distantPast)
        }.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    /// 本のシートを開く。無ければ、見出し・章・付録のリージョンごと作る（§4.7。冪等）。
    @MainActor public func openSheet(bookID: String, title: String, chapters: [(id: String, title: String)], device: String) async throws -> LocalSheetSession {
        let manifest = SheetManifest(bookID: bookID, title: title, device: device)
        let session = try await LocalSheetSession.open(at: sheetURL(manifest.sheetID), manifest: manifest, device: device)
        let missing = Self.regions(title: title, chapters: chapters, existing: session.state)
        if !missing.isEmpty { session.append(missing, ink: [], group: .automatic) }
        return session
    }

    public static func regions(title: String, chapters: [(id: String, title: String)], existing: SheetState) -> [OpBody] {
        let wanted = [RegionAdd(rid: RSID.headerRegion, kind: "header", title: title, order: "")]
            + chapters.map { RegionAdd(rid: RSID.region(chapterID: $0.id), kind: "chapter", chapterID: $0.id, title: $0.title, order: "") }
            + [RegionAdd(rid: RSID.appendixRegion, kind: "appendix", title: "付録", order: "")]
        var out: [OpBody] = [], last: String?
        for (n, var region) in wanted.enumerated() {
            if let have = existing.region(region.rid) { last = have.order; continue }
            // 後から増えた章は、隣の章の間に入れる。
            let next = wanted[(n + 1)...].lazy.compactMap { existing.region($0.rid)?.order }.first { o in last.map { $0 < o } ?? true }
            region.order = FractionalIndex.between(last, next) ?? (last ?? "a") + "5"
            last = region.order
            out.append(.regionAdd(region))
        }
        return out
    }
}
