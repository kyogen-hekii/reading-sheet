import Foundation
import RSFormat

/// ステップの実例の状態（§15.4.6）。
public enum FlowStepState: String, Sendable, CaseIterable {
    case armed, offered, running
    case done, failed, skipped, dismissed, expired, cancelled

    /// 終わりの状態。ここから戻ることは無い。
    public var isEnded: Bool { rank >= FlowStepState.cancelled.rank }

    /// 進んだ順。終わりの状態どうしが 2 台の端末でぶつかったときは、実際に行われたことが分かる方を採る。
    var rank: Int {
        switch self {
        case .armed: 0
        case .offered: 1
        case .running: 2
        case .cancelled: 3
        case .expired: 4
        case .skipped: 5
        case .dismissed: 6
        case .failed: 7
        case .done: 8
        }
    }
}

/// 割り当て（§15.4.5）。
public struct FlowBinding: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        case lap(Int)
        case book
        /// 両端の日を含む
        case period(from: String, to: String)
        case always
    }
    public enum Revision: Equatable, Sendable {
        case latest
        case fixed(Int)
    }
    public var id: String
    public var slot: FlowSlot
    public var flow: String
    public var rev: Revision
    public var scope: Scope
    public var note: String?

    public init(id: String = RSID.dated("fb"), slot: FlowSlot, flow: String, rev: Revision = .latest, scope: Scope, note: String? = nil) {
        self.id = id; self.slot = slot; self.flow = flow; self.rev = rev; self.scope = scope; self.note = note
    }

    /// 本に属するか。属するものはシートの op に、属さないものは `_system/flows/bindings/` に書く。
    public var belongsToSheet: Bool {
        switch scope {
        case .lap, .book: true
        case .period, .always: false
        }
    }
}

/// 実例（run・sid・key）の記録 1 件。
public struct FlowStepRecord: Equatable, Sendable {
    public enum Author: String, Sendable { case app, user }
    public var id: FlowInstanceID
    public var state: FlowStepState
    public var by: Author
    public var result: JSONObject?
    public var xid: String?
    public var costUSD: Double?
    /// 始めた事象。`step.ended` に引き継ぐ引数と `$start.…` を、再起動の後でも使えるように残す（NOTES の「要判断」）。
    public var start: FlowStart?
    /// 引数を決め終えた、まだ済んでいない操作。再起動の後に同じ引数で呼び直すために残す（同上）。
    public var pending: [FlowStep.Action]

    public init(
        id: FlowInstanceID, state: FlowStepState, by: Author, result: JSONObject? = nil, xid: String? = nil, costUSD: Double? = nil,
        start: FlowStart? = nil, pending: [FlowStep.Action] = []
    ) {
        self.id = id; self.state = state; self.by = by; self.result = result; self.xid = xid; self.costUSD = costUSD
        self.start = start; self.pending = pending
    }
}

/// 実例の単位。同じものは 1 回しか発動しない。
public struct FlowInstanceID: Hashable, Sendable {
    public var run: String
    public var sid: String
    public var key: String
    public init(run: String, sid: String, key: String) { self.run = run; self.sid = sid; self.key = key }
}

/// ステップを始めた事象。
public struct FlowStart: Equatable, Sendable {
    public var event: String
    public var args: JSONObject
    public init(event: String, args: JSONObject) { self.event = event; self.args = args }
}

public struct FlowPatch: Equatable, Sendable {
    public enum Via: String, Sendable { case ui, voice, notectl }
    public var id: String
    public var edits: [FlowEdit]
    public var reason: String?
    public var via: Via
    public init(id: String = RSID.dated("fp"), edits: [FlowEdit], reason: String? = nil, via: Via) {
        self.id = id; self.edits = edits; self.reason = reason; self.via = via
    }
}

public struct FlowSwitch: Equatable, Sendable {
    public enum Mode: String, Sendable { case boundary, now }
    public enum Cause: String, Sendable { case binding, revision, user }
    public var to: FlowReference
    public var mode: Mode
    public var cause: Cause
    /// 名前の変わったステップの対応（旧 sid → 新 sid）
    public var map: [String: String]
    public init(to: FlowReference, mode: Mode, cause: Cause, map: [String: String] = [:]) {
        self.to = to; self.mode = mode; self.cause = cause; self.map = map
    }
}

/// `flow.*` の op の中身（§15.4.6）。
public enum FlowOp: Equatable, Sendable {
    public struct RunStart: Equatable, Sendable {
        public var run: String
        public var slot: FlowSlot
        public var pattern: FlowReference
        public var lap: Int
        /// `fb-…` か `seed`
        public var binding: String
        public init(run: String, slot: FlowSlot, pattern: FlowReference, lap: Int, binding: String) {
            self.run = run; self.slot = slot; self.pattern = pattern; self.lap = lap; self.binding = binding
        }
    }
    public enum EndReason: String, Sendable {
        case nextLap = "next_lap"
        case switched, abandoned
    }

    case bind(FlowBinding)
    case unbind(String)
    case start(RunStart)
    case phase(run: String, phase: String)
    case step(FlowStepRecord)
    case patch(run: String, FlowPatch)
    case unpatch(run: String, patch: String)
    case switchPattern(run: String, FlowSwitch)
    case end(run: String, EndReason)
    case saved(run: String, FlowReference, isRevision: Bool, patches: [String])

    /// `flow.*` でない op は nil。中身が読めなければ投げる（その op は状態に入れない）。
    public init?(_ op: Op) throws(FieldError) {
        guard case .flow(let name, let payload) = op.body else { return nil }
        var r = FieldReader(payload)
        switch name {
        case "flow.bind":
            var binding = FlowBinding(id: try r.string("bind_id"), slot: try r.enumeration("slot"), flow: try r.string("flow"), scope: .book)
            let rev = try r.required("rev")
            if rev == "latest" {
                binding.rev = .latest
            } else if let number = rev.intValue {
                binding.rev = .fixed(number)
            } else {
                throw FieldError(path: "rev", message: "latest か版の番号でなければならない")
            }
            var scope = FieldReader(try r.object("scope"), at: "scope")
            switch try scope.string("kind") {
            case "lap": binding.scope = .lap(try scope.int("lap"))
            case "book": binding.scope = .book
            case "period":
                let from = try scope.string("from"), to = try scope.string("to")
                guard Timestamp.isDay(from), Timestamp.isDay(to), from <= to else {
                    throw FieldError(path: "scope", message: "期間の日付が違う: \(from)〜\(to)")
                }
                binding.scope = .period(from: from, to: to)
            case "default": binding.scope = .always
            case let kind: throw FieldError(path: "scope.kind", message: "知らない範囲: \(kind)")
            }
            binding.note = try r.optionalString("note")
            self = .bind(binding)
        case "flow.unbind":
            self = .unbind(try r.string("bind_id"))
        case "flow.run.start":
            // `lap` は封筒の同じ名前の項目に入っている（RSFormat の Op）。
            guard let lap = op.lap else { throw FieldError(path: "lap", message: "必須の項目が無い") }
            self = .start(RunStart(
                run: try r.string("run"), slot: try r.enumeration("slot"),
                pattern: FlowReference(flow: try r.string("flow"), rev: try r.int("rev")), lap: lap, binding: try r.string("binding")))
        case "flow.phase":
            self = .phase(run: try r.string("run"), phase: try r.string("phase"))
        case "flow.step":
            var record = FlowStepRecord(
                id: FlowInstanceID(run: try r.string("run"), sid: try r.string("sid"), key: try r.string("key")),
                state: try r.enumeration("state"), by: try r.enumeration("by"))
            record.result = try r.optionalObject("result")
            record.xid = try r.optionalString("xid")
            record.costUSD = try r.optionalDouble("cost_usd")
            if let start = try r.optionalObject("start") {
                var s = FieldReader(start, at: "start")
                record.start = FlowStart(event: try s.string("event"), args: try s.optionalObject("args") ?? [:])
            }
            for (i, item) in (r.optional("do")?.arrayValue ?? []).enumerated() {
                var a = try FieldReader(item, at: "do[\(i)]")
                record.pending.append(FlowStep.Action(try a.string("action"), try a.optionalObject("args") ?? [:]))
            }
            self = .step(record)
        case "flow.run.patch":
            let run = try r.string("run"), id = try r.string("patch_id")
            var edits: [FlowEdit] = []
            for (i, item) in try r.array("edits").enumerated() { edits.append(try FlowEdit(json: item, at: "edits[\(i)]")) }
            self = .patch(run: run, FlowPatch(id: id, edits: edits, reason: try r.optionalString("reason"), via: try r.enumeration("via")))
        case "flow.run.unpatch":
            self = .unpatch(run: try r.string("run"), patch: try r.string("patch_id"))
        case "flow.run.switch":
            let run = try r.string("run")
            var change = FlowSwitch(
                to: try FlowReference(json: try r.required("to"), at: "to"), mode: try r.enumeration("mode"), cause: try r.enumeration("cause"))
            for member in try r.optionalObject("map")?.members ?? [] {
                guard let sid = member.value.stringValue else { throw FieldError(path: "map.\(member.key)", message: "sid でなければならない") }
                change.map[member.key] = sid
            }
            self = .switchPattern(run: run, change)
        case "flow.run.end":
            self = .end(run: try r.string("run"), try r.enumeration("reason"))
        case "flow.saved":
            let kind = try r.string("as")
            guard kind == "new" || kind == "revision" else { throw FieldError(path: "as", message: "知らない値: \(kind)") }
            self = .saved(
                run: try r.string("run"), FlowReference(flow: try r.string("flow"), rev: try r.int("rev")), isRevision: kind == "revision",
                patches: try r.strings("patches"))
        default:
            return nil
        }
    }

    public var body: OpBody {
        switch self {
        case .bind(let b):
            var o: JSONObject = ["bind_id": .string(b.id), "slot": .string(b.slot.rawValue), "flow": .string(b.flow)]
            switch b.rev {
            case .latest: o["rev"] = "latest"
            case .fixed(let rev): o["rev"] = JSONValue(rev)
            }
            switch b.scope {
            case .lap(let lap): o["scope"] = ["kind": "lap", "lap": JSONValue(lap)]
            case .book: o["scope"] = ["kind": "book"]
            case let .period(from, to): o["scope"] = ["kind": "period", "from": .string(from), "to": .string(to)]
            case .always: o["scope"] = ["kind": "default"]
            }
            o.put("note", b.note.map(JSONValue.string))
            return .flow(name: "flow.bind", payload: o)
        case .unbind(let id):
            return .flow(name: "flow.unbind", payload: ["bind_id": .string(id)])
        case .start(let s):
            return .flow(name: "flow.run.start", payload: [
                "run": .string(s.run), "slot": .string(s.slot.rawValue), "flow": .string(s.pattern.flow), "rev": JSONValue(s.pattern.rev),
                "binding": .string(s.binding),
            ])
        case let .phase(run, phase):
            return .flow(name: "flow.phase", payload: ["run": .string(run), "phase": .string(phase)])
        case .step(let s):
            var o: JSONObject = [
                "run": .string(s.id.run), "sid": .string(s.id.sid), "key": .string(s.id.key), "state": .string(s.state.rawValue),
                "by": .string(s.by.rawValue),
            ]
            o.put("result", s.result.map(JSONValue.object))
            o.put("xid", s.xid.map(JSONValue.string))
            o.put("cost_usd", s.costUSD.map(JSONValue.double))
            o.put("start", s.start.map { ["event": .string($0.event), "args": .object($0.args)] })
            if !s.pending.isEmpty { o["do"] = .array(s.pending.map { ["action": .string($0.name), "args": .object($0.args)] }) }
            return .flow(name: "flow.step", payload: o)
        case let .patch(run, p):
            var o: JSONObject = ["run": .string(run), "patch_id": .string(p.id), "edits": .array(p.edits.map(\.json))]
            o.put("reason", p.reason.map(JSONValue.string))
            o["via"] = .string(p.via.rawValue)
            return .flow(name: "flow.run.patch", payload: o)
        case let .unpatch(run, patch):
            return .flow(name: "flow.run.unpatch", payload: ["run": .string(run), "patch_id": .string(patch)])
        case let .switchPattern(run, s):
            var o: JSONObject = ["run": .string(run), "to": s.to.json, "mode": .string(s.mode.rawValue), "cause": .string(s.cause.rawValue)]
            if !s.map.isEmpty { o["map"] = .object(JSONObject(s.map.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) })) }
            return .flow(name: "flow.run.switch", payload: o)
        case let .end(run, reason):
            return .flow(name: "flow.run.end", payload: ["run": .string(run), "reason": .string(reason.rawValue)])
        case let .saved(run, reference, isRevision, patches):
            return .flow(name: "flow.saved", payload: [
                "run": .string(run), "flow": .string(reference.flow), "rev": JSONValue(reference.rev),
                "as": .string(isRevision ? "revision" : "new"), "patches": JSONValue(strings: patches),
            ])
        }
    }
}
