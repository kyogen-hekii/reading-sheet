import Foundation
import RSFormat

/// ステップの実例。
public struct FlowInstance: Equatable, Sendable {
    public var id: FlowInstanceID
    public var state: FlowStepState
    public var by: FlowStepRecord.Author
    public var result: JSONObject?
    public var xid: String?
    public var costUSD: Double?
    public var start: FlowStart
    /// まだ済んでいない操作（引数は決め終えている）
    public var pending: [FlowStep.Action]
    /// いちばん早い記録。どの版の定義で始まったかは、これで決まる。
    public var began: Stamp
    /// 今の状態になった記録
    public var updated: Stamp

    /// `began`・`updated` の記録が入っていた、1 回の追記（op のグループ）
    var beganGroup: String?
    var updatedGroup: String?

    fileprivate var startStamp: Stamp?

    /// 今の状態を書いた端末。操作の続きは、この端末だけが行う。
    public var device: String { updated.hlc.device }

    fileprivate init(_ record: FlowStepRecord, _ stamp: Stamp, _ group: String?) {
        id = record.id; state = record.state; by = record.by; result = record.result; xid = record.xid; costUSD = record.costUSD
        start = record.start ?? FlowStart(event: "", args: [:])
        startStamp = record.start == nil ? nil : stamp
        pending = record.pending
        began = stamp; updated = stamp
        beganGroup = group; updatedGroup = group
    }

    /// 状態の順序で先へ進んでいる方を採る。届いた順番にはよらない。
    fileprivate mutating func merge(_ record: FlowStepRecord, _ stamp: Stamp, _ group: String?) {
        if let start = record.start, startStamp.map({ stamp < $0 }) ?? true { self.start = start; startStamp = stamp }
        if stamp < began { began = stamp; beganGroup = group }
        let wins: Bool
        if record.state.rank != state.rank {
            wins = record.state.rank > state.rank
        } else {
            // 終わりは最初の 1 回で決まる。途中の状態は新しい記録で上書きする。
            wins = state.isEnded ? stamp < updated : stamp > updated
        }
        guard wins else { return }
        state = record.state; by = record.by; result = record.result; xid = record.xid; costUSD = record.costUSD
        pending = record.pending
        updated = stamp; updatedGroup = group
    }
}

/// 実行（本 × 周回 × 区分）。
public struct FlowRun: Equatable, Sendable, Identifiable {
    public struct Stamped<Value: Equatable & Sendable>: Equatable, Sendable {
        public var stamp: Stamp
        public var value: Value
        public init(stamp: Stamp, value: Value) { self.stamp = stamp; self.value = value }
    }

    public var id: String
    public var slot: FlowSlot
    public var lap: Int
    /// 始めたときの割り当て（`fb-…` か `seed`）
    public var binding: String
    public var startPattern: FlowReference
    public var began: Stamp
    /// 時刻順
    public var switches: [Stamped<FlowSwitch>]
    /// 取り消したものも含む差し込みと、取り消した時刻。時刻順
    var patchHistory: [Stamped<FlowPatch>]
    var unpatched: [String: Stamp]
    public var phase: String?
    public var ended: FlowOp.EndReason?
    /// sid ごとの、key → 実例
    public var instances: [String: [String: FlowInstance]]

    public var isActive: Bool { ended == nil }
    /// 今のパターンの版
    public var pattern: FlowReference { switches.last?.value.to ?? startPattern }
    /// 有効な差し込み。時刻順
    public var patches: [Stamped<FlowPatch>] { patchHistory.filter { unpatched[$0.value.id] == nil } }
    public var isPatched: Bool { !patches.isEmpty }
    public var allInstances: [FlowInstance] {
        instances.values.flatMap(\.values).sorted { $0.began < $1.began }
    }

    /// まだ終わっていない実例（始まった順）。
    var liveInstances: [FlowInstance] {
        instances.values.flatMap { $0.values.lazy.filter { !$0.state.isEnded } }.sorted { $0.began < $1.began }
    }

    /// 改訂で名前の変わった sid を、今の名前に直す。
    public func currentID(of sid: String) -> String { switches.reduce(sid) { $1.value.map[$0] ?? $0 } }

    /// この単位で、もう発動しているか。名前の変わる前のステップも同じものとして見る。
    func hasFired(_ sid: String, _ key: String) -> Bool {
        if instances[sid]?[key] != nil { return true }
        guard switches.contains(where: { !$0.value.map.isEmpty }) else { return false }
        return instances.contains { currentID(of: $0.key) == sid && $0.value[key] != nil }
    }
}

/// 運び方の op から決まる状態。同じ op の集まりからは、順番や重なりによらず同じ状態になる。
public struct FlowState: Equatable, Sendable {
    private struct Track: Equatable, Sendable {
        var start: FlowRun.Stamped<FlowOp.RunStart>?
        var phase: FlowRun.Stamped<String>?
        var end: FlowRun.Stamped<FlowOp.EndReason>?
        var switches: [FlowRun.Stamped<FlowSwitch>] = []
        var patches: [FlowRun.Stamped<FlowPatch>] = []
        var unpatched: [String: Stamp] = [:]
        var instances: [String: [String: FlowInstance]] = [:]
    }
    private var tracks: [String: Track] = [:]
    private var binds: [String: FlowRun.Stamped<FlowBinding>] = [:]
    private var unbound: Set<String> = []
    public private(set) var saved: [FlowRun.Stamped<FlowReference>] = []
    /// 読めなかった `flow.*` の op（ID と理由）
    public private(set) var issues: [String: FieldError] = [:]

    public init() {}
    public init(ops: [Op]) { for op in ops { merge(op) } }

    public mutating func merge(_ op: Op) {
        let decoded: FlowOp?
        do { decoded = try FlowOp(op) } catch {
            issues[op.id] = error
            return
        }
        guard let decoded else { return }
        let stamp = Stamp(hlc: op.hlc, opID: op.id)
        func insert<V>(_ value: V, _ list: inout [FlowRun.Stamped<V>]) {
            let i = list.lastIndex { $0.stamp <= stamp }
            if let i, list[i].stamp == stamp { return }
            list.insert(.init(stamp: stamp, value: value), at: i.map { $0 + 1 } ?? 0)
        }
        /// `earliest`: 早い方を採る（和集合の op が、2 台で重なったとき）
        func keep<V>(_ value: V, _ slot: inout FlowRun.Stamped<V>?, earliest: Bool) {
            if let old = slot, earliest ? old.stamp <= stamp : old.stamp >= stamp { return }
            slot = .init(stamp: stamp, value: value)
        }
        switch decoded {
        case .bind(let binding): keep(binding, &binds[binding.id], earliest: true)
        case .unbind(let id): unbound.insert(id)
        case .start(let start): keep(start, &tracks[start.run, default: Track()].start, earliest: true)
        case let .phase(run, phase): keep(phase, &tracks[run, default: Track()].phase, earliest: false)
        case .step(let record):
            if tracks[record.id.run]?.instances[record.id.sid]?[record.id.key]?.merge(record, stamp, op.grp) == nil {
                tracks[record.id.run, default: Track()].instances[record.id.sid, default: [:]][record.id.key] = FlowInstance(record, stamp, op.grp)
            }
        case let .patch(run, patch): insert(patch, &tracks[run, default: Track()].patches)
        case let .unpatch(run, patch):
            let old = tracks[run]?.unpatched[patch]
            tracks[run, default: Track()].unpatched[patch] = old.map { min($0, stamp) } ?? stamp
        case let .switchPattern(run, change): insert(change, &tracks[run, default: Track()].switches)
        case let .end(run, reason): keep(reason, &tracks[run, default: Track()].end, earliest: true)
        case let .saved(_, reference, _, _): insert(reference, &saved)
        }
    }

    public func run(_ id: String) -> FlowRun? {
        guard let track = tracks[id], let start = track.start else { return nil }
        return FlowRun(
            id: id, slot: start.value.slot, lap: start.value.lap, binding: start.value.binding, startPattern: start.value.pattern,
            began: start.stamp, switches: track.switches, patchHistory: track.patches, unpatched: track.unpatched,
            phase: track.phase?.value, ended: track.end?.value, instances: track.instances)
    }

    /// すべての実行（始まった順）。
    public var runs: [FlowRun] { tracks.keys.compactMap(run).sorted { $0.began < $1.began } }

    /// 有効な割り当てと、書いた時刻（時刻順）。
    public var bindings: [FlowRun.Stamped<FlowBinding>] {
        binds.values.filter { !unbound.contains($0.value.id) }.sorted { $0.stamp < $1.stamp }
    }

    public func instance(_ id: FlowInstanceID) -> FlowInstance? { tracks[id.run]?.instances[id.sid]?[id.key] }
}
