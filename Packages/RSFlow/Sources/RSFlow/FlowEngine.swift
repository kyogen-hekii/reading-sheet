import Foundation
import RSFormat

/// 判定の本体。状態と事象と、そのときの事実だけから決まる純粋な関数で、ファイルにも時計にも触らない。
public struct FlowEngine: Sendable {
    public let library: FlowLibrary
    private let cache = DefinitionCache()
    public init(library: FlowLibrary) { self.library = library }

    // MARK: 定義

    /// 実行に効いている定義。`moment` を渡すと、その時点のもの。
    public func definition(of run: FlowRun, at moment: Stamp? = nil) -> FlowDefinition? {
        guard let moment else { return definition(run.pattern, run.patches) }
        let reference = run.switches.last { $0.stamp <= moment }?.value.to ?? run.startPattern
        return definition(reference, run.patchHistory.filter { patch in
            patch.stamp <= moment && run.unpatched[patch.value.id].map { moment < $0 } ?? true
        })
    }

    private func definition(_ reference: FlowReference, _ patches: [FlowRun.Stamped<FlowPatch>]) -> FlowDefinition? {
        guard let pattern = library.pattern(reference) else { return nil }
        return cache.value(DefinitionCache.Key(reference: reference, patches: patches.map(\.stamp))) {
            FlowDefinition(pattern, patches: patches.map(\.value))
        }
    }

    /// 始まったときの定義でのステップ。実行中のものは、途中で改訂されても古い定義のまま終える（§15.4.8）。
    func originalStep(of instance: FlowInstance, in run: FlowRun) -> FlowStep? {
        definition(of: run, at: instance.began)?.step(instance.id.sid)
    }

    private func scope(
        _ run: FlowRun, _ definition: FlowDefinition, args: JSONObject, facts: FlowFacts
    ) -> FlowScope {
        FlowScope(
            event: args, start: args, params: definition.parameters(phase: run.phase),
            variables: facts.variables(rid: args["rid"]?.stringValue, thread: args["thread"]?.stringValue, isPatched: run.isPatched))
    }

    /// 実例の単位（§15.4.6）。決める材料が無ければ nil。
    func key(for step: FlowStep, run: FlowRun, args: JSONObject, eventID: String, facts: FlowFacts) -> String? {
        switch step.repeats {
        case .once: return "once"
        case .perLap: return "lap\(run.lap)"
        case .perChapter: return args["chapter_id"]?.stringValue ?? args["rid"]?.stringValue
        case .perRegionEdition:
            guard let rid = args["rid"]?.stringValue else { return nil }
            return rid + "@" + (args["eid"]?.stringValue ?? facts.regions[rid]?.edition ?? "none")
        case .perThread: return args["thread"]?.stringValue
        case .perEvent: return eventID
        }
    }

    // MARK: 事象 → 判定

    /// 1 つの実行で、1 つの事象から決まること。
    ///
    /// 順番: ユーザーのステップの完了 → 古くなったチップの片付け → 新しい発動。
    public func decide(_ run: FlowRun, _ event: FlowEvent, facts: FlowFacts, now: Int64) -> [StepDecision] {
        if let target = event.run, target != run.id { return [] }
        guard let definition = definition(of: run) else { return [] }
        var out: [StepDecision] = []
        if run.isActive, event.only == nil {
            out += completions(run, event)
            let done = Set(out.map(\.id))
            out += expirations(run, definition, facts: facts, now: now).filter { !done.contains($0.id) }
        }
        // 終わった実行には `step.ended` だけを届ける。前の周回で頼んだ操作（オフラインで待っていた結論の取り出しなど）の
        // 続きを、周回が変わっても最後まで進めるため。
        guard run.isActive || event.name == "step.ended" else { return out }
        // 周回が始まったことは、終わる側の実行にも渡る（ユーザーのステップの完了のため）が、発動は新しい周回の実行だけで行う。
        if event.name == "lap.started", let lap = event.args["lap"]?.intValue, lap != run.lap { return out }

        for step in definition.steps where step.on.event == event.name && event.only?.contains(step.sid) ?? true {
            if let decision = fire(step, run, definition, event, facts: facts, now: now) { out.append(decision) }
        }
        return out
    }

    private func completions(_ run: FlowRun, _ event: FlowEvent) -> [StepDecision] {
        run.liveInstances.compactMap { instance in
            guard instance.id != event.cause else { return nil }
            guard let step = originalStep(of: instance, in: run), !step.doneOn.isEmpty else { return nil }
            let scope = FlowScope(start: instance.start.args)
            guard step.doneOn.contains(where: { $0.event == event.name && scope.matches($0.filter, event.args) }) else { return nil }
            return end(instance, .done, by: .user)
        }
    }

    private func end(_ instance: FlowInstance, _ state: FlowStepState, by: FlowStepRecord.Author, reason: String? = nil) -> StepDecision {
        StepDecision(kind: .end, record: FlowStepRecord(
            id: instance.id, state: state, by: by, result: reason.map { ["reason": .string($0)] }))
    }

    /// 期限の過ぎたチップと、条件の成り立たなくなったチップを消す（§15.6）。
    func expirations(_ run: FlowRun, _ definition: FlowDefinition, facts: FlowFacts, now: Int64) -> [StepDecision] {
        run.liveInstances.compactMap { instance in
            guard instance.state != .running else { return nil }
            let sid = run.currentID(of: instance.id.sid)
            guard definition.isLive(sid), let step = definition.step(sid) else { return end(instance, .cancelled, by: .app, reason: "revision") }
            if let hours = step.offer?.ttlHours, Double(now - instance.began.hlc.wallMS) >= hours * 3_600_000 {
                return end(instance, .expired, by: .app, reason: "ttl")
            }
            if let condition = step.condition {
                var scope = scope(run, definition, args: instance.start.args, facts: facts)
                // 引数が足りないまま（今の状態から）判定して出したチップでは、分からないものを偽とは見なさない。
                scope.isPartial = true
                if condition.judge(scope) == false { return end(instance, .expired, by: .app, reason: "condition") }
            }
            return nil
        }
    }

    private func fire(
        _ step: FlowStep, _ run: FlowRun, _ definition: FlowDefinition, _ event: FlowEvent, facts: FlowFacts, now: Int64
    ) -> StepDecision? {
        guard canFire(step, run, definition, now: now) else { return nil }
        var args = event.args
        guard FlowScope().matches(step.on.filter, args) else { return nil }
        guard let key = key(for: step, run: run, args: args, eventID: event.id, facts: facts), !run.hasFired(step.sid, key) else { return nil }
        let scope = scope(run, definition, args: args, facts: facts)
        if let condition = step.condition, condition.judge(scope) != true { return nil }
        // 前のステップの結果は、使うステップの記録にだけ残す（同じ中身を op に何度も書かない）。
        let names = step.actions.flatMap { JSONValue.object($0.args).variableNames } + (step.condition?.operands.flatMap(\.variableNames) ?? [])
        if !names.contains("event.result"), !names.contains("start.result") { args["result"] = nil }
        return start(step, FlowInstanceID(run: run.id, sid: step.sid, key: key), FlowStart(event: event.name, args: args), scope)
    }

    private func canFire(_ step: FlowStep, _ run: FlowRun, _ definition: FlowDefinition, now: Int64) -> Bool {
        guard definition.isLive(step.sid), step.phase == nil || step.phase == run.phase else { return false }
        if let cooldown = step.cooldownSeconds, let last = run.instances[step.sid]?.values.map(\.began.hlc.wallMS).max() {
            return Double(now - last) >= cooldown * 1000
        }
        return true
    }

    private func start(_ step: FlowStep, _ id: FlowInstanceID, _ start: FlowStart, _ scope: FlowScope) -> StepDecision? {
        var record = FlowStepRecord(id: id, state: .running, by: .app, start: start)
        switch step.confirm {
        case .auto:
            guard let actions = resolve(step.actions, scope) else { return nil }
            record.pending = actions
            if actions.isEmpty { return idle(step, record) }
            return StepDecision(kind: .perform, record: record)
        case .chip, .ask:
            record.state = .offered
            return StepDecision(kind: .offer, record: record)
        case .none:
            return idle(step, record)
        }
    }

    /// 操作の無いステップ。待つ事象があれば続き、無ければ記録だけして終わる。
    private func idle(_ step: FlowStep, _ record: FlowStepRecord) -> StepDecision {
        var record = record
        if step.actor == .user { record.by = .user }
        if step.doneOn.isEmpty { record.state = .done }
        return StepDecision(kind: step.doneOn.isEmpty ? .end : .begin, record: record)
    }

    private func resolve(_ actions: [FlowStep.Action], _ scope: FlowScope) -> [FlowStep.Action]? {
        let out = actions.compactMap { action in scope.resolve(action.args).map { FlowStep.Action(action.name, $0) } }
        return out.count == actions.count ? out : nil
    }

    // MARK: 今の状態からの見直し

    /// 取りこぼした事象を、今の状態から判定できる範囲で補う（§15.9）。
    ///
    /// 事象の代わりになる数（聞いた章の数、材料の数）が条件を真にしているステップだけを見る。それ以外は、事象が
    /// 起きたかどうかを状態からは言えないので、作り直さない。
    public func review(_ run: FlowRun, facts: FlowFacts, now: Int64) -> [StepDecision] {
        guard run.isActive, let definition = definition(of: run) else { return [] }
        return definition.steps.flatMap { step -> [StepDecision] in
            switch step.on.event {
            case "chapter.play.ended": judge(step, run, definition, facts, now, becauseOf: "chapters.listened")
            case "region.material.changed": judge(step, run, definition, facts, now, becauseOf: "region.material_since_edition")
            default: []
            }
        }
    }

    /// 乗り換えで増えた `catch_up` のステップを、今の状態で 1 回だけ判定する（§15.4.8）。
    public func catchUp(_ run: FlowRun, newSteps: Set<String>, facts: FlowFacts, now: Int64) -> [StepDecision] {
        guard run.isActive, let definition = definition(of: run) else { return [] }
        return definition.steps.filter { $0.catchUp && newSteps.contains($0.sid) }
            .flatMap { judge($0, run, definition, facts, now, becauseOf: nil) }
    }

    /// きっかけの事象の引数が無いまま判定する。分からない引数に頼るものは発動しない。
    private func judge(
        _ step: FlowStep, _ run: FlowRun, _ definition: FlowDefinition, _ facts: FlowFacts, _ now: Int64, becauseOf progress: String?
    ) -> [StepDecision] {
        guard canFire(step, run, definition, now: now) else { return [] }
        let candidates: [JSONObject]
        if step.on.event.hasPrefix("chapter.") {
            candidates = [[:]]
        } else if FlowVocab.event(step.on.event)?.type(of: "rid") != nil {
            candidates = facts.regions.keys.sorted().map { ["rid": .string($0)] }
        } else if FlowVocab.event(step.on.event)?.type(of: "thread") != nil {
            candidates = facts.threads.keys.sorted().map { ["thread": .string($0)] }
        } else {
            candidates = [[:]]
        }
        return candidates.compactMap { args in
            // `where` は起きた事象の引数を見るものなので、手元に無い引数を指していれば判定しない。
            guard step.on.filter.keys.allSatisfy({ args[$0] != nil }), FlowScope().matches(step.on.filter, args) else { return nil }
            guard let key = key(for: step, run: run, args: args, eventID: "state", facts: facts), !run.hasFired(step.sid, key) else { return nil }
            var scope = scope(run, definition, args: args, facts: facts)
            scope.isPartial = true
            if let progress {
                guard let condition = step.condition, condition.judge(scope) == true else { return nil }
                var without = scope
                without.hidden = [progress]
                guard condition.judge(without) != true else { return nil }
            } else if let condition = step.condition, condition.judge(scope) != true {
                return nil
            }
            // チップは押されたときに引数を決めるが、決められないものは出さない。
            guard resolve(step.actions, scope) != nil else { return nil }
            return start(step, FlowInstanceID(run: run.id, sid: step.sid, key: key), FlowStart(event: step.on.event, args: args), scope)
        }
    }

    // MARK: 起動時の続き

    /// ほかの事象で最後に始まったステップ。
    ///
    /// 判定は 1 つずつ順に行い、1 つの事象から決まったことは 1 回の追記にまとめる。だから、これより前の追記にある終わりの
    /// `step.ended` は、もう判定が済んでいる。同じ追記か、それより後のものだけが、出しそびれているかもしれない。
    func lastTriggered(_ runs: [FlowRun], device: String) -> FlowInstance? {
        var last: FlowInstance?
        for run in runs {
            for instance in run.instances.values.joined().map(\.value) where instance.began.hlc.device == device {
                let isDerived = instance.start.event == "step.ended" || instance.start.event == "lap.started"
                if !isDerived, last.map({ instance.began > $0.began }) ?? true { last = instance }
            }
        }
        return last
    }

    /// 終わったのに、続きがまだ始まっていない実例の `step.ended`（§15.4.4）。
    ///
    /// 出すのは、終わった時点の定義にすでにあった続きのステップだけ。後から足したものは、過ぎた事象では発動しない。
    ///
    func missedEndings(_ run: FlowRun, device: String, last: FlowInstance?, facts: FlowFacts) -> [FlowEvent] {
        guard let current = definition(of: run) else { return [] }
        let followers = current.steps.filter { $0.on.event == "step.ended" }
        guard !followers.isEmpty else { return [] }
        return run.allInstances.compactMap { instance in
            guard instance.state.isEnded, instance.device == device else { return nil }
            if let last, instance.updated < last.began, instance.updatedGroup != last.beganGroup { return nil }
            var event = FlowEvent.ended(instance, depth: 0)
            let then = definition(of: run, at: instance.updated)
            let waiting = followers.filter { step in
                then?.step(step.sid) != nil && FlowScope().matches(step.on.filter, event.args)
                    && !(key(for: step, run: run, args: event.args, eventID: event.id, facts: facts).map { run.hasFired(step.sid, $0) } ?? true)
            }
            guard !waiting.isEmpty else { return nil }
            event.only = Set(waiting.map(\.sid))
            return event
        }
    }

    // MARK: チップ

    public func offers(_ run: FlowRun, facts: FlowFacts) -> [FlowOffer] {
        guard run.isActive, let definition = definition(of: run) else { return [] }
        return run.liveInstances.compactMap { instance in
            guard instance.state == .offered, let step = definition.step(run.currentID(of: instance.id.sid)) else { return nil }
            let actions = instance.pending.isEmpty
                ? step.actions.map { action in
                    FlowStep.Action(action.name, scope(run, definition, args: instance.start.args, facts: facts).resolve(action.args) ?? action.args)
                } : instance.pending
            let isRetry = !instance.pending.isEmpty
            return FlowOffer(
                id: instance.id, slot: run.slot, title: step.title, text: isRetry ? "失敗しました（再試行）" : step.offer?.text ?? step.title,
                place: step.offer?.place ?? "lap_mark", region: instance.start.args["rid"]?.stringValue, isQuestion: step.confirm == .ask,
                isRetry: isRetry, isCostly: actions.contains { FlowVocab.action($0.name)?.isCostly == true },
                options: isRetry ? [] : step.offer?.options.map(\.text) ?? [], actions: actions, offeredAt: instance.began)
        }
    }

    /// チップが押されたときの記録。
    func accept(_ offer: FlowOffer, option: Int?, in run: FlowRun) -> StepDecision? {
        guard let instance = run.instances[offer.id.sid]?[offer.id.key], instance.state == .offered else { return nil }
        guard let step = definition(of: run)?.step(run.currentID(of: offer.id.sid)) else { return nil }
        var record = FlowStepRecord(id: offer.id, state: .running, by: .user, start: instance.start, pending: offer.actions)
        if let option, let chosen = step.offer?.options, chosen.indices.contains(option) {
            // 選択肢の引数で、その引数を持つ操作を上書きする。
            for i in record.pending.indices {
                for member in chosen[option].args.members where FlowVocab.action(record.pending[i].name)?.type(of: member.key) != nil {
                    record.pending[i].args[member.key] = member.value
                }
            }
        }
        if record.pending.isEmpty { return idle(step, record) }
        return StepDecision(kind: .perform, record: record)
    }

    // MARK: 操作の結果

    /// 操作がすべて済んだとき。待つ事象のあるユーザーのステップは、まだ続く。
    func succeed(_ instance: FlowInstance, in run: FlowRun, result: JSONObject?, xid: String?, costUSD: Double?) -> StepDecision {
        let waits = originalStep(of: instance, in: run)?.doneOn.isEmpty == false
        let record = FlowStepRecord(id: instance.id, state: waits ? .running : .done, by: instance.by, result: result, xid: xid, costUSD: costUSD)
        return StepDecision(kind: waits ? .begin : .end, record: record)
    }

    /// 決めた回数だけやり直しても失敗したとき（`on_fail`。§15.9）。
    ///
    /// 終わった実例には戻れないので、再試行は別の単位（`<key>#2`）の新しい実例にする。操作の側の「同じ鍵なら
    /// 済んだ結果を返す」とも、ぶつからない。
    func fail(_ instance: FlowInstance, in run: FlowRun, reason: String) -> [StepDecision] {
        let policy = originalStep(of: instance, in: run)?.onFail ?? .standard
        let state: FlowStepState = policy.then == .skip ? .skipped : .failed
        var record = FlowStepRecord(id: instance.id, state: state, by: .app, result: ["error": .string(reason)])
        // 止めておくものは、後でやり直せるように、済んでいない操作を残す。
        if policy.then == .hold { record.pending = instance.pending }
        var out = [StepDecision(kind: .end, record: record)]
        if policy.then == .chip, run.isActive, let retry = retry(instance, in: run) { out.append(retry) }
        return out
    }

    /// 失敗した実例をもう一度行うためのチップ。
    func retry(_ instance: FlowInstance, in run: FlowRun) -> StepDecision? {
        guard !instance.pending.isEmpty, definition(of: run)?.isLive(run.currentID(of: instance.id.sid)) == true else { return nil }
        let parts = instance.id.key.split(separator: "#", omittingEmptySubsequences: false)
        let number = parts.count > 1 ? Int(parts.last!) : nil
        let base = number == nil ? instance.id.key : parts.dropLast().joined(separator: "#")
        let id = FlowInstanceID(run: run.id, sid: instance.id.sid, key: "\(base)#\((number ?? 1) + 1)")
        guard run.instances[id.sid]?[id.key] == nil else { return nil }
        return StepDecision(kind: .offer, record: FlowStepRecord(
            id: id, state: .offered, by: .app, start: instance.start, pending: instance.pending))
    }

    // MARK: 実行の終わりと乗り換え

    /// 実行が終わるとき、残っているチップとユーザーのステップを片付ける。頼んだ操作（running）は、そのまま終わりまで待つ。
    func leftovers(_ run: FlowRun, except cause: FlowInstanceID?) -> [StepDecision] {
        run.liveInstances.compactMap { instance in
            guard instance.id != cause else { return nil }
            if instance.state == .running, !instance.pending.isEmpty, originalStep(of: instance, in: run)?.actor != .user { return nil }
            return end(instance, .expired, by: .app, reason: "run_ended")
        }
    }
}

/// パターンの版と差し込みから作った定義の控え。どちらも書き換わらないので、作り直す必要が無い。
private final class DefinitionCache: @unchecked Sendable {
    struct Key: Hashable {
        var reference: FlowReference
        var patches: [Stamp]
    }
    private let lock = NSLock()
    private var values: [Key: FlowDefinition] = [:]

    func value(_ key: Key, make: () -> FlowDefinition) -> FlowDefinition {
        lock.lock()
        defer { lock.unlock() }
        if let known = values[key] { return known }
        let made = make()
        values[key] = made
        return made
    }
}
