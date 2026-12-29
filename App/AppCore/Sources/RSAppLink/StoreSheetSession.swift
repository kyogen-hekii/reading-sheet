import Foundation
import RSAppCore
import RSFormat
import RSStore

/// RSStore で開いたシートを、画面が見る形（`RSAppCore.SheetSession`）に合わせる。
///
/// 書いたものは RSStore がジャーナルに書き、裏で Vault に移す。ほかの端末の変更は、`isWriting` が偽になってから反映する（§4.16）。
/// 手放すと、残りを書いて閉じる。
@MainActor public final class StoreSheetSession: RSAppCore.SheetSession {
    /// 裏で読み終えた中身。
    struct Loaded: Sendable {
        var base: RSStore.SheetSession
        var ink: InkBatch
        var groups: [String: [OpBody]] = [:]
        var times: [String: Int64] = [:]
    }

    public nonisolated let base: RSStore.SheetSession
    private nonisolated let store: Store
    public nonisolated var manifest: SheetManifest { base.manifest }
    /// ペンを下ろしている間は、ほかの端末の変更を反映しない。どれかが真なら待つ
    private var writing: [@MainActor () -> Bool] = []
    /// ペンが離れてから待つ時間（§4.16）
    var mergeDelay = Duration.seconds(1)

    private var records: [UUID: StrokeRecord]
    private var waiting: Set<UUID>
    /// グループごとの op と、最初の op の時刻。履歴の名前と、undo で変わる所を引く
    private var groups: [String: [OpBody]]
    private var times: [String: Int64]
    private var status = JournalStatus()
    private var handlers: [@MainActor (SheetChange) -> Void] = []
    private var listener: Task<Void, Never>?
    private var merging: Task<Void, Never>?
    /// 自分で知らせ終えた op。RSStore からの同じ知らせを捨てる
    private var told: Set<String> = []
    private var isClosed = false
    /// 問いと清書の助手（`assistant(_:)` が作る）
    var helper: SheetAssistant?
    /// 見つけたアセットの場所と、最後に探した時刻
    private var assets: [String: URL] = [:]
    private var lookedFor: [String: ContinuousClock.Instant] = [:]

    /// シートを開く。読み込みと再生は裏で行う。
    public static func open(_ ref: SheetRef, in store: Store) async throws -> StoreSheetSession {
        let loaded = try await Task.detached(priority: .userInitiated) {
            let base = try store.openSheet(ref)
            var out = Loaded(base: base, ink: base.loadInk(base.state.strokes))
            // 履歴の名前は、手元のジャーナルにある分だけで付ける。
            for op in (try? SheetPackage(opening: base.journal).loadOps().ops) ?? [] {
                guard let grp = op.grp else { continue }
                out.groups[grp, default: []].append(op.body)
                out.times[grp] = min(out.times[grp] ?? .max, op.hlc.wallMS)
            }
            return out
        }.value
        return StoreSheetSession(loaded, store)
    }

    init(_ loaded: Loaded, _ store: Store) {
        base = loaded.base; self.store = store
        records = loaded.ink.records; waiting = loaded.ink.waiting; groups = loaded.groups; times = loaded.times
        if !base.issues.isEmpty { status.lastError = "読めない行が \(base.issues.count) 行あった" }
        let updates = base.updates
        listener = Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                self.received(update)
            }
        }
        // 開いてからここまでの間に、裏の再生が終わっていることがある。
        if base.pendingMerge != nil { scheduleMerge() }
    }

    deinit {
        listener?.cancel(); merging?.cancel()
        guard !isClosed else { return }
        let base = base, store = store
        Task.detached { try? store.close(base) }
    }

    /// 書き終えて閉じる。保存場所を切り替えるときに使う（ふだんは、手放すだけでよい）。
    public func close() async throws {
        guard !isClosed else { return }
        isClosed = true
        let base = base, store = store
        do { try await Task.detached { try store.close(base) }.value } catch { isClosed = false; throw error }
        listener?.cancel(); merging?.cancel()
    }

    // MARK: 見る

    public var state: SheetState { base.state }
    public var journal: JournalStatus {
        var out = status
        out.pending = base.unwrittenOps
        return out
    }
    public var canUndo: Bool { base.canUndo }
    public var canRedo: Bool { base.canRedo }
    /// 知らない版のアプリが書いた op を含むので、書けない（§4.18）
    public var isReadOnly: Bool { base.isReadOnly }

    public func history(limit: Int) -> UndoHistory {
        let regions = base.state.regions
        return UndoHistory(base.undoStack, limit: limit, groups: groups, times: times, isComplete: base.isHistoryComplete) { rid in regions.first { $0.rid == rid }?.title }
    }
    public func observe(_ handler: @escaping @MainActor (SheetChange) -> Void) { handlers.append(handler) }
    /// ペンを下ろしているかを教える。ほかの端末の変更で、書いている線の下が動かないようにする。
    public func holdMerges(while isWriting: @escaping @MainActor () -> Bool) { writing.append(isWriting) }
    public func ink(_ sid: UUID) -> StrokeRecord? { records[sid] }

    private func send(_ change: SheetChange) { for h in handlers { h(change) } }

    // MARK: 書く

    public func beginGroup() -> String { base.beginGroup() }

    @discardableResult public func append(_ bodies: [OpBody], ink: [StrokeRecord], group: OpGroup) -> [Op] {
        let grouping: RSStore.SheetSession.Grouping = switch group {
        case .new: .user
        case .named(let name): .existing(name)
        case .automatic: .automatic
        }
        // `chunk` はどのファイルに書くかなので、写してきたものを使わない。
        let bodies = bodies.map { body -> OpBody in
            guard case .inkAdd(var add) = body else { return body }
            add.chunk = ""
            return .inkAdd(add)
        }
        return commit(base.stamp(bodies, grouping), ink)
    }

    @discardableResult public func append(automatic drafts: [(body: OpBody, lap: Int?)]) -> [Op] {
        guard !drafts.isEmpty else { return [] }
        let group = base.beginGroup(automatic: true)
        return commit(drafts.flatMap { base.stamp([$0.body], .existing(group), lap: $0.lap) }, [])
    }

    private func commit(_ ops: [Op], _ ink: [StrokeRecord]) -> [Op] {
        guard !ops.isEmpty else { return [] }
        let touched = Touched(ops.map(\.body))
        var regions = base.withState { touched.regions(in: $0) }
        do { try base.append(ops, ink) } catch {
            // 書けない形か、読み取り専用。画面にも出さない（出すと、開き直したときに消えて見える）。
            status.lastError = Self.describe(error)
            return []
        }
        told.insert(ops[0].id)
        for r in ink { records[r.sid] = r }
        regions.formUnion(base.withState { touched.regions(in: $0) })
        note(ops)
        send(SheetChange(source: .local, ops: ops, regions: regions))
        return ops
    }
    private func note(_ ops: [Op]) {
        for op in ops { if let grp = op.grp { groups[grp, default: []].append(op.body); if times[grp] == nil { times[grp] = op.hlc.wallMS } } }
    }

    @discardableResult public func undo() -> [Op] { toggle(base.undoStack.undoTarget) { try base.undo() } }
    @discardableResult public func redo() -> [Op] { toggle(base.undoStack.redoTarget) { try base.redo() } }

    private func toggle(_ target: String?, _ perform: () throws -> [Op]) -> [Op] {
        let known = Touched(target.flatMap { groups[$0] } ?? [])
        var regions = base.withState { known.regions(in: $0) }
        let ops: [Op]
        do { ops = try perform() } catch {
            status.lastError = Self.describe(error)
            return []
        }
        guard let op = ops.first else { return [] }
        told.insert(op.id)
        let items = base.items(touchedBy: op)
        var touched = known
        touched.strokes.formUnion(items.strokes); touched.objects.formUnion(items.objects); touched.regions.formUnion(items.regions); touched.editions.formUnion(items.editions)
        regions.formUnion(base.withState { touched.regions(in: $0) })
        send(SheetChange(source: .undo, ops: ops, regions: regions))
        loadMissingInk()
        return ops
    }

    // MARK: ほかの端末の変更

    private func received(_ update: SessionUpdate) {
        switch update {
        case .appended(let ops), .toggled(let ops, _):
            guard let first = ops.first, told.remove(first.id) == nil else { return }
            // 画面を通らずに書かれたもの（届いた本の章を足した、など）。
            note(ops)
            let touched = Touched(ops.map(\.body))
            send(SheetChange(source: .local, ops: ops, regions: base.withState { touched.regions(in: $0) }))
        case .mergeReady: scheduleMerge()
        case .merged(let plan):
            // 自分で反映した分は、その場で知らせてある。ここに来るのは、残りの履歴を読んだときに一緒に入ったもの。
            if plan.id == 0 { announce(plan) }
        case .flushFailed(let why): status.lastError = why
        }
    }

    private func scheduleMerge() {
        guard merging == nil else { return }
        merging = Task { [weak self] in
            while let self, let plan = self.base.pendingMerge, !Task.isCancelled {
                if self.writing.contains(where: { $0() }) {
                    try? await Task.sleep(for: self.mergeDelay)
                    continue
                }
                if self.base.applyMerge(plan) { self.announce(plan) }
            }
            self?.merging = nil
        }
    }
    private func announce(_ plan: MergePlan) {
        send(SheetChange(source: .foreign, ops: [], regions: plan.changedRegions))
        loadMissingInk()
    }

    /// 見えているのに実体を持っていない線を、裏で読む。まだ届いていないものは、次の走査で探し直す。
    public func loadMissingInk() {
        let missing = base.withState { state in state.strokes.filter { records[$0.sid] == nil } }
        guard !missing.isEmpty else { return }
        let base = base
        Task { [weak self] in
            let batch = await Task.detached { base.loadInk(missing) }.value
            guard let self else { return }
            self.waiting = batch.waiting
            guard !batch.records.isEmpty else { return }
            self.records.merge(batch.records) { $1 }
            let regions = base.withState { state in Set(batch.records.keys.compactMap { state.effectiveAnchor(ofStroke: $0)?.rid }) }
            self.send(SheetChange(source: .ink, ops: [], regions: regions))
        }
    }

    // MARK: ファイル

    public func flush() async {
        let base = base
        let failure = await Task.detached { () -> (any Error)? in do { try base.flush(); return nil } catch { return error } }.value
        if let failure { status.lastError = Self.describe(failure) } else { status.lastFlushAt = Date(); status.lastError = nil }
    }
    public func writeAsset(_ data: Data, ext: String) async throws -> String {
        let base = base
        return try await Task.detached { try base.writeAsset(data, ext: ext) }.value
    }
    /// アセットの場所。画面を組むたびに全部を聞かれるので、見つけた場所は覚えておく。
    public func assetURL(_ sha256: String, ext: String) -> URL {
        let mine = base.journal.appending(path: "assets/\(sha256).\(ext)")
        if let known = assets[sha256], Files.exists(known) { return known }
        // 手元に無いものを探すと Vault のフォルダを歩くので、少し間を空ける。まだ届いていない絵は、後で見つかる。
        if let at = lookedFor[sha256], ContinuousClock.now - at < .seconds(5) { return mine }
        lookedFor[sha256] = .now
        guard let found = base.assetURL(sha256, ext: ext) else { return mine }
        assets[sha256] = found
        return found
    }
    /// `view/` の派生物（§4.15）を置く。次の移し替えで Vault に入る。
    public nonisolated func writeView(_ name: String, _ data: Data) throws { try base.writeView(name, data) }
    public func writeEdition(_ edition: Edition) async throws -> String {
        let base = base
        return try await Task.detached { try base.writeEdition(edition) }.value
    }
    public func edition(_ eid: String) async -> Edition? {
        let base = base
        return await Task.detached { try? base.edition(eid) }.value
    }
    public func editions() async -> [EditionMeta] {
        let base = base
        return await Task.detached { base.editionIDs().compactMap { try? base.edition($0).meta } }.value
    }

    /// 画面に出す文。
    nonisolated static func describe(_ error: any Error) -> String {
        switch error {
        case StoreError.readOnly: "新しい版のアプリで書かれたシートなので、読むだけにしています"
        case StoreError.historyUnavailable: "それより前の履歴に、いまは届きません"
        case StoreError.closed: "シートは閉じています"
        default: "\(error)"
        }
    }
}
