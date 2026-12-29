import Foundation
import RSFormat

/// 運び方が動く相手のシート。RKSheet の `SheetSession` が実装する。
public protocol FlowSheet: Sendable {
    var sheetID: String { get }
    var bookID: String { get }
    var bookTitle: String { get }
    /// この端末の ID
    var device: String { get }
    /// 有効な `flow.*` の op（`SheetState.flowOps`）
    func flowOps() async -> [Op]
    /// ID と時刻を振ってシートのログに書き、状態に反映し終えてから返る。書いた op を同じ順で返す。
    /// 1 回の呼び出しを 1 つのグループ（`OpAuthor.beginAutomaticGroup`）にする。
    func append(_ drafts: [FlowDraft]) async throws -> [Op]
    func facts() async -> FlowFacts
}

/// まだ ID と時刻の付いていない op。
public struct FlowDraft: Equatable, Sendable {
    public var body: OpBody
    public var lap: Int?
    public init(body: OpBody, lap: Int?) { self.body = body; self.lap = lap }
}

/// 操作の結果（§15.7）。
public enum ActionResult: Equatable, Sendable {
    case done(JSONObject? = nil, xid: String? = nil, costUSD: Double? = nil)
    /// 待ち行列に入った。後で `FlowRunner.finish` に結果を渡す
    case queued
    case failed(String)
}

/// 操作の呼び出しの鍵。同じ鍵で 2 度呼ばれたら、済んだ結果を返すか、続きを待つ（2 度は課金しない）。
public struct FlowActionContext: Hashable, Sendable {
    public var id: FlowInstanceID
    /// ステップの `do` の何番目か
    public var index: Int
    /// 失敗の後のやり直しの回数（`on_fail.retry`）。0 から
    public var attempt: Int
    public init(id: FlowInstanceID, index: Int, attempt: Int) { self.id = id; self.index = index; self.attempt = attempt }
}

/// 語彙の操作を、ツールの側で実行する。費用のある操作は `Budget.check` を通す。
public protocol FlowActionHandler: Sendable {
    func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) async -> ActionResult
}

public protocol FlowEventSource: Sendable {
    var events: AsyncStream<FlowEvent> { get }
}

/// 1 冊のシートの運び方を動かす。事象を順に 1 つずつ判定し、op を書き、操作を呼ぶ。
///
/// 判定は `FlowEngine`（純粋な関数）が行い、ここは順序と入出力だけを受け持つ。時間のかかる操作は判定の列の外で走り、
/// 終わったら `step.ended` として列に戻る。
public actor FlowRunner {
    private let sheet: any FlowSheet
    private let handler: any FlowActionHandler
    private let store: FlowStore?
    private let now: @Sendable () -> Int64
    private var engine: FlowEngine
    private var systemBindings: [FlowRun.Stamped<FlowBinding>]
    public private(set) var state = FlowState()
    /// 次の区切りで行う乗り換え
    public private(set) var pendingSwitches: [String: FlowSwitch] = [:]
    /// 動かせなかった理由など、画面で知らせること
    public private(set) var problems: [String] = []

    private struct Work: Sendable {
        var actions: [FlowStep.Action]
        var index = 0
        var attempt = 0
        var results: [JSONObject] = []
        var xid: String?
        var cost: Double?
        var depth: Int
    }
    /// 待ち行列に入っている操作
    private var waiting: [FlowInstanceID: Work] = [:]
    /// `queued` が返るより先に届いた結果
    private var early: [FlowInstanceID: ActionResult] = [:]

    /// これより深く事象が事象を呼んだら打ち切る。
    static let maxDepth = 32

    public init(
        sheet: any FlowSheet, handler: any FlowActionHandler, library: FlowLibrary = .seeds,
        systemBindings: [FlowRun.Stamped<FlowBinding>] = [], store: FlowStore? = nil,
        now: @escaping @Sendable () -> Int64 = HLC.systemNow
    ) {
        self.sheet = sheet; self.handler = handler; self.store = store; self.now = now
        self.systemBindings = systemBindings
        engine = FlowEngine(library: library)
    }

    // MARK: 1 つずつ順に

    private var isBusy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private func lock() async {
        guard isBusy else { isBusy = true; return }
        await withCheckedContinuation { queue.append($0) }
    }
    private func unlock() {
        if queue.isEmpty { isBusy = false } else { queue.removeFirst().resume() }
    }

    private var running: Set<FlowInstanceID> = []
    private var idle: [CheckedContinuation<Void, Never>] = []
    /// 走っている操作が終わり、その続きの判定も済むまで待つ（待ち行列に入ったものは待たない）。
    public func settle() async {
        while true {
            await lock()
            unlock()
            if running.isEmpty { return }
            await withCheckedContinuation { idle.append($0) }
        }
    }

    // MARK: 開く

    /// 実行を復元し、足りない実行を作り、終わっていない操作を同じ鍵で呼び直す。
    public func attach() async throws {
        await lock()
        defer { unlock() }
        state = FlowState(ops: await sheet.flowOps())
        let facts = await sheet.facts()
        try await ensureRuns(lap: max(facts.lap, 1), kind: facts.lapKind ?? "pass", facts: facts)
        let last = engine.lastTriggered(state.runs, device: sheet.device)
        for run in state.runs {
            // 費用のかかる操作を 2 台で行わないよう、続けるのは始めた端末だけ。
            for instance in run.liveInstances where instance.state == .running && !instance.pending.isEmpty && instance.device == sheet.device {
                launch(instance.id, Work(actions: instance.pending, depth: 0))
            }
            for event in engine.missedEndings(run, device: sheet.device, last: last, facts: facts) { try await process(event) }
        }
        // 周回を始めた直後に終了していたら、前の周回の実行がまだ終わっていない。
        if facts.lap > 1, let kind = facts.lapKind, state.runs.contains(where: { $0.isActive && $0.lap < facts.lap }) {
            try await process(FlowEvent("lap.started", ["lap": JSONValue(facts.lap), "kind": .string(kind)]))
        }
        try await reconcile(facts)
    }

    /// ほかの端末の op を取り込んだ後や、undo の後に呼ぶ。
    public func reload() async throws {
        await lock()
        defer { unlock() }
        state = FlowState(ops: await sheet.flowOps())
        try await reconcile(await sheet.facts())
    }

    /// パターンか、期間・いつもの割り当てが変わったときに呼ぶ。
    public func update(library: FlowLibrary, systemBindings: [FlowRun.Stamped<FlowBinding>]) async throws {
        await lock()
        defer { unlock() }
        engine = FlowEngine(library: library)
        self.systemBindings = systemBindings
        try await reconcile(await sheet.facts())
    }

    /// ツールの流す事象を受け取り続ける。戻り値のタスクを取り消すと止まる。
    public nonisolated func listen(to sources: [any FlowEventSource]) -> [Task<Void, Never>] {
        sources.map { source in
            Task {
                for await event in source.events {
                    do { try await handle(event) } catch { await report("\(event.name): \(error)") }
                }
            }
        }
    }

    private func report(_ problem: String) { problems.append(problem) }

    // MARK: 事象

    @discardableResult
    public func handle(_ event: FlowEvent) async throws -> [StepDecision] {
        await lock()
        defer { unlock() }
        return try await process(event)
    }

    /// 判定の列の中で呼ぶ。引き起こされた `step.ended` まで、続けて判定する。
    @discardableResult
    private func process(_ first: FlowEvent) async throws -> [StepDecision] {
        var events = [first], out: [StepDecision] = []
        while !events.isEmpty {
            let event = events.removeFirst()
            guard event.depth <= Self.maxDepth else {
                report("事象が事象を呼び続けているので打ち切った: \(event.name)")
                continue
            }
            let facts = await sheet.facts()
            if event.name == "lap.started", let lap = event.args["lap"]?.intValue {
                // 終わる側の実行に渡してから、新しい周回の実行を作る。
                for run in state.runs where run.isActive && run.lap < lap {
                    let decisions = engine.decide(run, event, facts: facts, now: now())
                    events += try await commit(decisions, depth: event.depth + 1)
                    guard let rest = state.run(run.id) else { continue }
                    let leftovers = engine.leftovers(rest, except: event.cause)
                    events += try await commit(leftovers, depth: event.depth + 1)
                    out += decisions + leftovers
                    try await write([.end(run: run.id, .nextLap)], lap: run.lap)
                    pendingSwitches[run.id] = nil
                }
                try await ensureRuns(lap: lap, kind: event.args["kind"]?.stringValue, isStarting: true, facts: facts)
            }

            var decisions: [StepDecision] = []
            for run in state.runs where event.name != "lap.started" || run.lap == event.args["lap"]?.intValue {
                decisions += engine.decide(run, event, facts: facts, now: now())
                if event.name == "app.foreground" { decisions += engine.review(run, facts: facts, now: now()) }
            }
            out += decisions
            events += try await commit(decisions, depth: event.depth + 1)
            if event.name == "app.foreground" { try await reconcile(facts) }
            if !pendingSwitches.isEmpty {
                for (id, change) in pendingSwitches.sorted(by: { $0.key < $1.key }) {
                    guard let run = state.run(id), run.isActive else { pendingSwitches[id] = nil; continue }
                    if isBoundary(event, run) { try await perform(change, in: run, facts: facts) }
                }
            }
        }
        return out
    }

    /// 決めたことを op にして書き、操作を始める。終わったものの `step.ended` を返す。
    private func commit(_ decisions: [StepDecision], depth: Int) async throws -> [FlowEvent] {
        guard !decisions.isEmpty else { return [] }
        // 1 つの事象から決まったことは、まとめて 1 回で書く（`FlowEngine.lastTriggered`）。
        for op in try await sheet.append(decisions.map { decision in
            FlowDraft(body: FlowOp.step(decision.record).body, lap: state.run(decision.id.run)?.lap)
        }) { state.merge(op) }
        var events: [FlowEvent] = []
        for decision in decisions {
            guard let instance = state.instance(decision.id) else { continue }
            switch decision.kind {
            case .perform:
                if instance.state == .running { launch(instance.id, Work(actions: instance.pending, depth: depth)) }
            case .end:
                if instance.state.isEnded { events.append(.ended(instance, depth: depth)) }
            case .offer, .begin: break
            }
        }
        return events
    }

    private func write(_ ops: [FlowOp], lap: Int) async throws {
        for op in try await sheet.append(ops.map { FlowDraft(body: $0.body, lap: lap) }) { state.merge(op) }
    }

    // MARK: 操作

    private func launch(_ id: FlowInstanceID, _ work: Work) {
        // もう走っているか、待ち行列の結果を待っている。
        guard waiting[id] == nil, running.insert(id).inserted else { return }
        Task {
            do { try await run(id, work) } catch { report("\(id.sid): \(error)") }
            stopped(id)
        }
    }

    private func stopped(_ id: FlowInstanceID) {
        running.remove(id)
        guard running.isEmpty else { return }
        let waiters = idle
        idle = []
        for waiter in waiters { waiter.resume() }
    }

    private func run(_ id: FlowInstanceID, _ start: Work) async throws {
        var work = start
        while work.index < work.actions.count {
            let action = work.actions[work.index]
            let context = FlowActionContext(id: id, index: work.index, attempt: work.attempt)
            var result = try await performOwn(action, id, depth: work.depth)
            if result == nil { result = await handler.perform(action.name, action.args, context) }
            if result == .queued {
                if let arrived = early.removeValue(forKey: id) {
                    result = arrived
                } else {
                    return try await wait(id, work)
                }
            }
            guard try await take(result!, id, &work) else { return }
        }
        try await succeed(id, work)
    }

    /// 結果を 1 つ取り込む。続けてよければ true。
    private func take(_ result: ActionResult, _ id: FlowInstanceID, _ work: inout Work) async throws -> Bool {
        switch result {
        case let .done(value, xid, cost):
            if let value { work.results.append(value) }
            work.xid = xid ?? work.xid
            if let cost { work.cost = (work.cost ?? 0) + cost }
            work.index += 1
            work.attempt = 0
            return true
        case .failed(let reason):
            guard let run = state.run(id.run), let instance = state.instance(id) else { return false }
            if work.attempt < engine.originalStep(of: instance, in: run)?.onFail?.retry ?? 0 {
                work.attempt += 1
                return true
            }
            await lock()
            defer { unlock() }
            guard let instance = state.instance(id), !instance.state.isEnded else { return false }
            let decisions = engine.fail(instance, in: state.run(id.run)!, reason: reason)
            for event in try await commit(decisions, depth: work.depth) { try await process(event) }
            return false
        case .queued:
            return false
        }
    }

    private func wait(_ id: FlowInstanceID, _ work: Work) async throws {
        waiting[id] = work
        await lock()
        defer { unlock() }
        // 書くまでの間に結果が届いていれば、もう待っていない。
        guard waiting[id] != nil, let run = state.run(id.run), let instance = state.instance(id), instance.state == .running else { return }
        guard instance.result?["queued"] != true else { return }
        let record = FlowStepRecord(id: id, state: .running, by: instance.by, result: ["queued": true], pending: instance.pending)
        try await write([.step(record)], lap: run.lap)
    }

    private func succeed(_ id: FlowInstanceID, _ work: Work) async throws {
        await lock()
        defer { unlock() }
        early[id] = nil
        guard let run = state.run(id.run), let instance = state.instance(id), instance.state == .running else { return }
        let result: JSONObject? = work.results.count > 1 ? ["results": .array(work.results.map(JSONValue.object))] : work.results.first
        let decision = engine.succeed(instance, in: run, result: result, xid: work.xid, costUSD: work.cost)
        for event in try await commit([decision], depth: work.depth) { try await process(event) }
    }

    /// `queued` を返した操作の結果を渡す。
    public func finish(_ id: FlowInstanceID, _ result: ActionResult) async throws {
        guard result != .queued else { return }
        guard var work = waiting.removeValue(forKey: id) else {
            if state.instance(id)?.state == .running { early[id] = result }
            return
        }
        running.insert(id)
        defer { stopped(id) }
        if try await take(result, id, &work) { try await run(id, work) }
    }

    /// RKFlow が自分で行う操作。ほかの操作なら nil。
    ///
    /// 続きの判定（`lap.ended` など）を済ませてから戻る。途中で終了しても、このステップは `running` のまま残り、次の起動で
    /// 同じところからやり直せる。やり直しても、同じ周回が 2 つできることは無い。
    private func performOwn(_ action: FlowStep.Action, _ id: FlowInstanceID, depth: Int) async throws -> ActionResult? {
        guard ["lap.start", "lap.end", "flow.emit"].contains(action.name), let run = state.run(id.run) else { return nil }
        await lock()
        defer { unlock() }
        let facts = await sheet.facts()
        var event: FlowEvent
        switch action.name {
        case "lap.start":
            let target = run.lap == 1 && facts.lap == 0 ? 1 : run.lap + 1
            event = try await beginLap(target, kind: action.args["kind"]?.stringValue ?? "deepen", facts: facts)
        case "lap.end":
            event = FlowEvent("lap.ended", ["lap": JSONValue(run.lap), "kind": facts.lapKind.map(JSONValue.string) ?? JSONValue.null])
        default:
            event = FlowEvent("flow.signal", ["name": action.args["name"] ?? "", "args": action.args["args"] ?? [:]], id: id.key)
        }
        event.cause = id
        event.depth = depth
        try await process(event)
        return .done(action.name == "lap.start" ? ["lap": event.args["lap"]!] : nil)
    }

    private func beginLap(_ target: Int, kind: String, facts: FlowFacts) async throws -> FlowEvent {
        var kind = kind
        if facts.lap < target {
            for op in try await sheet.append([FlowDraft(body: .lapStart(lap: target, kind: kind), lap: target)]) { state.merge(op) }
        } else if facts.lap == target {
            kind = facts.lapKind ?? kind
        }
        return FlowEvent("lap.started", ["lap": JSONValue(target), "kind": .string(kind)])
    }

    /// ユーザーがチップによらずに周回を始めたとき。
    public func startLap(kind: String) async throws {
        await lock()
        defer { unlock() }
        let facts = await sheet.facts()
        try await process(try await beginLap(facts.lap + 1, kind: kind, facts: facts))
    }

    // MARK: 実行を作る

    private func resolver() -> FlowResolver {
        FlowResolver(sheet: state.bindings, system: systemBindings, library: engine.library)
    }

    /// 周回の実行のうち、まだ無いものを作る。
    /// - Parameters:
    ///   - kind: 段を合わせる周回の種類。nil なら段に触らない
    ///   - isStarting: 周回が始まったところか。真なら、すでにある実行の段も合わせ直す（ユーザーの選んだ段は、途中では変えない）
    private func ensureRuns(lap: Int, kind: String?, isStarting: Bool = false, facts: FlowFacts) async throws {
        let resolver = resolver()
        var ops: [FlowOp] = []
        func add(_ resolution: FlowResolution, _ slot: FlowSlot) {
            let id = runID(slot, lap, binding: slot == .extra ? resolution.binding : "")
            if state.run(id) == nil {
                ops.append(.start(.init(run: id, slot: slot, pattern: resolution.pattern, lap: lap, binding: resolution.binding)))
            }
            guard slot == .lap, let kind else { return }
            let pattern = state.run(id).map(\.pattern) ?? resolution.pattern
            let phase = engine.library.pattern(pattern)?.phases.first { $0.lapKind == kind }?.id
            let current = state.run(id)?.phase
            if let phase, current == nil || isStarting && current != phase { ops.append(.phase(run: id, phase: phase)) }
        }
        for slot in FlowSlot.standard {
            if let resolution = resolver.resolve(slot: slot, lap: lap, today: facts.today) { add(resolution, slot) }
        }
        for resolution in resolver.extras(lap: lap, today: facts.today) { add(resolution, .extra) }
        if !ops.isEmpty { try await write(ops, lap: lap) }
    }

    /// 本・周回・区分から決まる ID。2 台の端末が別々に作っても同じ実行になり、ステップが二重に発動しない。
    private func runID(_ slot: FlowSlot, _ lap: Int, binding: String) -> String {
        let digest = Digest.sha256(Data("\(sheet.sheetID)|\(lap)|\(slot.rawValue)|\(binding)".utf8))
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        let suffix = String((0..<4).map { alphabet[(Int(digest[$0 * 2]) << 8 | Int(digest[$0 * 2 + 1])) % 36] })
        return "fr-\(lap)-\(slot.rawValue)-\(suffix)"
    }

    // MARK: 割り当ての変化と乗り換え

    /// 解決の結果が変わった区分に、次の区切りでの乗り換えを予約する（§15.4.5）。
    private func reconcile(_ facts: FlowFacts) async throws {
        let lap = max(facts.lap, 1), resolver = resolver()
        for run in state.runs where run.isActive && run.lap == lap && run.slot != .extra {
            guard let wanted = resolver.resolve(slot: run.slot, lap: lap, today: facts.today) else { continue }
            if pendingSwitches[run.id]?.cause == .binding { pendingSwitches[run.id] = nil }
            // ユーザーがこの周回だけ乗り換えたものは、その後に割り当てを変えるまでそのままにする。
            if let last = run.switches.last, last.value.cause == .user {
                let bound = resolver.bindings.last { $0.value.id == wanted.binding }?.stamp
                guard let bound, bound > last.stamp else { continue }
            }
            let isPinned = if case .fixed = wanted.rev { true } else { false }
            // 同じパターンの新しい版には、黙って移らない（`revisionNotices` で知らせる）。
            if wanted.pattern.flow != run.pattern.flow || isPinned && wanted.pattern != run.pattern {
                pendingSwitches[run.id] = FlowSwitch(to: wanted.pattern, mode: .boundary, cause: .binding)
            }
        }
        // 割り当ての無くなった `extra` を終え、増えたものを始める。
        let extras = Set(resolver.extras(lap: lap, today: facts.today).map(\.binding))
        for run in state.runs where run.isActive && run.slot == .extra && run.lap == lap && !extras.contains(run.binding) {
            for event in try await commit(engine.leftovers(run, except: nil), depth: 1) { try await process(event) }
            try await write([.end(run: run.id, .abandoned)], lap: run.lap)
        }
        try await ensureRuns(lap: lap, kind: nil, facts: facts)
    }

    /// 区切り: 章の境目、ジョブの終わり、ジョブが動いていないときの前面。
    private func isBoundary(_ event: FlowEvent, _ run: FlowRun) -> Bool {
        switch event.name {
        case "chapter.play.ended", "job.preview.ready": return true
        case "app.foreground":
            return !run.liveInstances.contains { instance in
                instance.state == .running && instance.pending.contains { FlowVocab.action($0.name)?.isCostly == true }
            }
        default: return false
        }
    }

    private func perform(_ change: FlowSwitch, in run: FlowRun, facts: FlowFacts) async throws {
        pendingSwitches[run.id] = nil
        guard change.to != run.pattern else { return }
        let old = Set(engine.definition(of: run)?.steps.map { change.map[$0.sid] ?? $0.sid } ?? [])
        try await write([.switchPattern(run: run.id, change)], lap: run.lap)
        try await tidy(run.id, added: old, facts: facts)
    }

    /// 定義が変わった後の片付け: 無くなったステップのチップを取り下げ、増えた `catch_up` のステップを 1 回だけ判定する。
    /// - Parameter old: 変わる前にあったステップ
    private func tidy(_ id: String, added old: Set<String>?, facts: FlowFacts) async throws {
        guard let run = state.run(id), let definition = engine.definition(of: run) else { return }
        var decisions = engine.expirations(run, definition, facts: facts, now: now())
        if let old {
            decisions += engine.catchUp(run, newSteps: Set(definition.steps.map(\.sid)).subtracting(old), facts: facts, now: now())
        }
        for event in try await commit(decisions, depth: 1) { try await process(event) }
    }

    /// 進行中の実行を、別のパターンか版に乗り換える（§15.4.8）。
    public func switchTo(
        run id: String, _ reference: FlowReference, mode: FlowSwitch.Mode, cause: FlowSwitch.Cause = .user, map: [String: String] = [:]
    ) async throws {
        await lock()
        defer { unlock() }
        let run = try activeRun(id)
        guard let pattern = engine.library.pattern(reference), pattern.slot == run.slot else { throw FlowError.unknownPattern(reference.flow) }
        guard FlowLibrary.isUsable(pattern) else { throw FlowError.unavailable("このパターンは使える状態ではない: \(pattern.status.rawValue)") }
        let change = FlowSwitch(to: reference, mode: mode, cause: cause, map: map)
        switch mode {
        case .now: try await perform(change, in: run, facts: await sheet.facts())
        case .boundary: pendingSwitches[id] = change
        }
    }

    /// 動いている周回のパターンに、新しい版があること（§15.4.8 のチップ）。
    public struct RevisionNotice: Equatable, Sendable {
        public var run: String
        public var from: FlowReference
        public var to: FlowReference
        /// 変わったステップと引数の数
        public var changes: Int
    }
    public func revisionNotices() async -> [RevisionNotice] {
        let facts = await sheet.facts(), resolver = resolver()
        return state.runs.filter(\.isActive).compactMap { run in
            guard let latest = engine.library.latest(run.pattern.flow), latest.rev > run.pattern.rev, FlowLibrary.isUsable(latest) else { return nil }
            let resolved = run.slot == .extra
                ? resolver.extras(lap: run.lap, today: facts.today).first { $0.binding == run.binding }
                : resolver.resolve(slot: run.slot, lap: run.lap, today: facts.today)
            guard resolved?.pattern == latest.reference, let old = engine.library.pattern(run.pattern) else { return nil }
            return RevisionNotice(run: run.id, from: run.pattern, to: latest.reference, changes: latest.changes(from: old))
        }
    }

    private func activeRun(_ id: String) throws -> FlowRun {
        guard let run = state.run(id) else { throw FlowError.unknownRun(id) }
        guard run.isActive else { throw FlowError.unavailable("もう終わった周回の実行") }
        return run
    }

    // MARK: 割り当て（周回・本）

    /// 周回か本の割り当てを書く。期間・いつものものは `FlowStore.bind` に書いてから `update` を呼ぶ。
    public func bind(_ binding: FlowBinding) async throws {
        guard binding.belongsToSheet else { throw FlowError.unavailable("期間といつもの割り当ては、_system/flows/bindings/ に書く") }
        await lock()
        defer { unlock() }
        let facts = await sheet.facts()
        try await write([.bind(binding)], lap: max(facts.lap, 1))
        try await reconcile(facts)
    }
    public func unbind(_ id: String) async throws {
        await lock()
        defer { unlock() }
        let facts = await sheet.facts()
        try await write([.unbind(id)], lap: max(facts.lap, 1))
        try await reconcile(facts)
    }

    // MARK: 差し込み

    /// 差し込みで足すステップに付ける、空いている sid（`u-0001` の形）。
    public func nextStepID(run id: String) throws -> String {
        guard let run = state.run(id) else { throw FlowError.unknownRun(id) }
        let used = (engine.definition(of: run)?.steps.map(\.sid) ?? []) + run.instances.keys + run.patchHistory.flatMap { patch in
            patch.value.edits.compactMap { if case .insert(_, let step) = $0 { step.sid } else { nil } }
        }
        let number = used.filter(FlowEdit.isUserStepID).compactMap { Int($0.dropFirst(2)) }.max() ?? 0
        return String(format: "u-%04d", number + 1)
    }

    /// 進行中の周回に差し込む。検証を通らなければ `FlowError.invalid` を投げ、何も書かない。
    @discardableResult
    public func patch(run id: String, _ edits: [FlowEdit], reason: String? = nil, via: FlowPatch.Via) async throws -> String {
        await lock()
        defer { unlock() }
        let run = try activeRun(id)
        guard let definition = engine.definition(of: run) else { throw FlowError.unknownPattern(run.pattern.flow) }
        var overlaid = definition.pattern
        for member in definition.overrides.members { overlaid.params[member.key] = member.value }
        let issues = FlowValidate.check(edits, on: overlaid).filter { $0.severity == .error }
        guard issues.isEmpty else { throw FlowError.invalid(issues) }
        let patch = FlowPatch(edits: edits, reason: reason, via: via)
        try await write([.patch(run: id, patch)], lap: run.lap)
        try await tidy(id, added: nil, facts: await sheet.facts())
        return patch.id
    }

    public func unpatch(run id: String, _ patch: String) async throws {
        await lock()
        defer { unlock() }
        let run = try activeRun(id)
        try await write([.unpatch(run: id, patch: patch)], lap: run.lap)
        try await tidy(id, added: nil, facts: await sheet.facts())
    }

    /// 今の段がパターンに無いときに、ユーザーが選んだ段（§15.4.8）。
    public func choosePhase(run id: String, _ phase: String) async throws {
        await lock()
        defer { unlock() }
        let run = try activeRun(id)
        guard engine.definition(of: run)?.pattern.phases.contains(where: { $0.id == phase }) == true else {
            throw FlowError.unavailable("このパターンに無い段: \(phase)")
        }
        try await write([.phase(run: id, phase: phase)], lap: run.lap)
    }

    // MARK: チップ

    /// 出ているチップ。古い順だが、`ordered` の決まりで前に出るものがある。
    public func offers() async -> [FlowOffer] {
        let facts = await sheet.facts()
        return Self.ordered(state.runs.flatMap { engine.offers($0, facts: facts) })
    }

    /// 古い順。ただし、LLM に作らせるチップ（「初版を作る」など）は、同じ場所に出ている、周回を進めるチップの前に出す。
    ///
    /// 周回を進めると、その周回のチップはすべて片付く。後ろに隠れていると、知らないうちに初版の提案が消えてしまう（§15.6）。
    static func ordered(_ offers: [FlowOffer]) -> [FlowOffer] {
        var out = offers.sorted { $0.offeredAt < $1.offeredAt }
        for lap in out where lap.advancesLap {
            func isHidden(_ other: FlowOffer) -> Bool {
                other.isCostly && other.place == lap.place && other.region == lap.region && lap.offeredAt < other.offeredAt
            }
            let hidden = out.filter(isHidden)
            out.removeAll(where: isHidden)
            out.insert(contentsOf: hidden, at: out.firstIndex { $0.id == lap.id }!)
        }
        return out
    }

    /// 画面に見せるもの。置き場所ごとに 1 つまでで、残りは待ち行列に置く（§15.6）。
    public static func visible(_ offers: [FlowOffer]) -> [FlowOffer] {
        var places: Set<String> = []
        return offers.filter { places.insert($0.place).inserted }
    }

    /// チップを押した。`option` は選択肢の番号。
    @discardableResult
    public func accept(_ id: FlowInstanceID, option: Int? = nil) async throws -> [StepDecision] {
        await lock()
        defer { unlock() }
        let run = try activeRun(id.run)
        let facts = await sheet.facts()
        guard let offer = engine.offers(run, facts: facts).first(where: { $0.id == id }), let decision = engine.accept(offer, option: option, in: run)
        else { throw FlowError.unavailable("このチップは、もう出ていない") }
        for event in try await commit([decision], depth: 0) { try await process(event) }
        return [decision]
    }

    /// チップを閉じた。同じ単位では二度と出さない。
    public func dismiss(_ id: FlowInstanceID) async throws {
        await lock()
        defer { unlock() }
        _ = try activeRun(id.run)
        guard state.instance(id)?.state == .offered else { return }
        let decision = StepDecision(kind: .end, record: FlowStepRecord(id: id, state: .dismissed, by: .user))
        for event in try await commit([decision], depth: 0) { try await process(event) }
    }

    /// 失敗したまま止めてあるもの（`on_fail: hold`）を、もう一度行う。
    public func retry(_ id: FlowInstanceID) async throws {
        await lock()
        defer { unlock() }
        let run = try activeRun(id.run)
        guard let instance = state.instance(id), instance.state == .failed, let decision = engine.retry(instance, in: run) else {
            throw FlowError.unavailable("やり直せない")
        }
        _ = try await commit([decision], depth: 0)
    }

    // MARK: 運び方のシートに出すもの

    /// その区分の、今の周回の実行と定義。
    public func current(_ slot: FlowSlot) -> (run: FlowRun, definition: FlowDefinition)? {
        guard let run = state.runs.last(where: { $0.isActive && $0.slot == slot }), let definition = engine.definition(of: run) else { return nil }
        return (run, definition)
    }

    /// 今効いている引数。ツールが読むもの（`idle_s` など）は、ここから取る。
    public func parameters(_ slot: FlowSlot) -> JSONObject {
        current(slot).map { $0.definition.parameters(phase: $0.run.phase) } ?? [:]
    }

    // MARK: 運び方を残す

    public enum SaveAs: Equatable, Sendable {
        case new(name: String)
        /// もとのパターンの改訂
        case revision
    }

    /// この周回の運び方（差し込みを含む）を、パターンとして残す（§15.4.9）。終わった周回のものも残せる。
    @discardableResult
    public func save(run id: String, as kind: SaveAs, reason: String? = nil) async throws -> FlowReference {
        guard let store else { throw FlowError.unavailable("パターンの保存先が無い") }
        await lock()
        defer { unlock() }
        guard let run = state.run(id) else { throw FlowError.unknownRun(id) }
        let patches = run.patches.map(\.value)
        let from: JSONValue = [
            "run": .string(id), "sheet_id": .string(sheet.sheetID), "lap": JSONValue(run.lap), "patches": JSONValue(strings: patches.map(\.id)),
        ]
        let library = try await store.reload()
        var saved: FlowPattern
        var isSame = false
        switch kind {
        case .new(let name):
            guard let base = library.pattern(run.pattern) else { throw FlowError.unknownPattern(run.pattern.flow) }
            saved = Self.fold(FlowDefinition(base, patches: patches), phase: run.phase)
            saved.id = RSID.dated("wf", at: Date(timeIntervalSince1970: Double(now()) / 1000))
            saved.key = nil
            saved.name = name
            saved.status = .active
            saved.rev = 1
            saved.origin = [
                "kind": "practice", "book_id": .string(sheet.bookID), "book_title": .string(sheet.bookTitle), "sheet_id": .string(sheet.sheetID),
                "lap": JSONValue(run.lap), "lap_kind": lapKind(of: run).map(JSONValue.string) ?? JSONValue.null, "run": .string(id), "base": run.pattern.json,
                "patches": JSONValue(strings: patches.map(\.id)),
                "saved_at": .string(Timestamp.local(Date(timeIntervalSince1970: Double(now()) / 1000))), "saved_by": .string(sheet.device),
            ]
            saved.changelog = []
            saved.parents = [run.pattern.json]
            saved.supersededBy = nil
            saved = try await store.save(saved, expectedHash: nil, reason: reason ?? "周回の運び方を残す", from: from)
        case .revision:
            guard !patches.isEmpty else { throw FlowError.unavailable("差し込みが無いので、改訂するものが無い") }
            guard let base = library.latest(run.pattern.flow) else { throw FlowError.unknownPattern(run.pattern.flow) }
            // もとが先に改訂されていたら、その最新の版に重ねる。
            isSame = base.reference == run.pattern
            let folded = Self.fold(FlowDefinition(base, patches: patches), phase: run.phase)
            saved = try await store.save(folded, expectedHash: try await store.hash(of: base.id), reason: reason ?? "周回の差し込みを取り込む", from: from)
        }
        engine = FlowEngine(library: await store.currentLibrary())
        var ops: [FlowOp] = [.saved(run: id, saved.reference, isRevision: kind == .revision, patches: patches.map(\.id))]
        if kind == .revision, isSame, run.isActive {
            // 中身は今の運びと同じなので、その場で移って差し込みを片付ける。
            ops.append(.switchPattern(run: id, FlowSwitch(to: saved.reference, mode: .now, cause: .revision)))
            ops += patches.map { .unpatch(run: id, patch: $0.id) }
        }
        try await write(ops, lap: run.lap)
        return saved.reference
    }

    /// その実行の周回の種類（周回の運び方の段から分かる）。
    private func lapKind(of run: FlowRun) -> String? {
        guard let lap = state.runs.first(where: { $0.slot == .lap && $0.lap == run.lap }), let phase = lap.phase else { return nil }
        return engine.library.pattern(lap.pattern)?.phases.first { $0.id == phase }?.lapKind
    }

    /// 差し込みをパターンの中身に織り込む。変えた引数は、その周回の段に書く（ほかの段の運びは変えない）。
    static func fold(_ definition: FlowDefinition, phase: String?) -> FlowPattern {
        var pattern = definition.pattern
        for member in definition.overrides.members {
            if let i = pattern.phases.firstIndex(where: { $0.id == phase }) {
                pattern.phases[i].params[member.key] = member.value
            } else {
                pattern.params[member.key] = member.value
            }
        }
        return pattern
    }
}

extension FlowPattern {
    /// 変わったステップ・引数・段の数。
    public func changes(from old: FlowPattern) -> Int {
        let before = Dictionary(old.steps.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(steps.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
        let changedSteps = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.count
        let changedParameters = Set(old.params.keys).union(params.keys).filter { old.params[$0] != params[$0] }.count
        let changedPhases = Set(old.phases.map(\.id)).union(phases.map(\.id)).filter { id in
            old.phases.first { $0.id == id } != phases.first { $0.id == id }
        }.count
        return changedSteps + changedParameters + changedPhases
    }
}
