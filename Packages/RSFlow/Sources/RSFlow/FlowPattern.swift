import Foundation
import RSFormat

/// 運び方の区分（§15.4.2）。
public enum FlowSlot: String, CaseIterable, Sendable {
    /// 周回の運び方
    case lap
    /// 生成・清書の発動
    case typeset
    /// 結論の落下
    case landing
    /// 型の昇格
    case promotion
    /// そのほか。複数を同時に割り当てられる
    case extra

    /// 周回ごとに必ず 1 つ動かす区分。
    public static let standard: [FlowSlot] = [.lap, .typeset, .landing, .promotion]
}

/// パターンの版の指し先。
public struct FlowReference: Hashable, Sendable {
    public var flow: String
    public var rev: Int
    public init(flow: String, rev: Int) { self.flow = flow; self.rev = rev }

    init(json: JSONValue, at path: String) throws(FieldError) {
        var r = try FieldReader(json, at: path)
        flow = try r.string("flow")
        rev = try r.int("rev")
    }
    var json: JSONValue { ["flow": .string(flow), "rev": JSONValue(rev)] }
}

/// ワークフローパターン（rs-flow/1）。
public struct FlowPattern: Equatable, Sendable {
    public static let format = "rs-flow/1"

    public enum Status: String, Sendable { case candidate, active, paused, retired, withdrawn }

    public struct Phase: Equatable, Sendable {
        public var id: String
        public var lapKind: String?
        public var params: JSONObject
        public var extra = JSONObject()
        public init(id: String, lapKind: String?, params: JSONObject = [:]) {
            self.id = id; self.lapKind = lapKind; self.params = params
        }
    }

    public var id: String
    /// 初期在庫の名前（WS1〜WS7）
    public var key: String?
    public var slot: FlowSlot
    public var name: String
    public var rev: Int
    public var status: Status
    /// 必要な語彙の版
    public var vocab: String
    public var origin: JSONObject
    public var description: String
    public var params: JSONObject
    public var phases: [Phase]
    public var steps: [FlowStep]
    public var changelog: [JSONValue]
    public var parents: [JSONValue]
    public var supersededBy: String?
    public var extra = JSONObject()

    public var reference: FlowReference { FlowReference(flow: id, rev: rev) }

    public init(json: JSONValue) throws(FieldError) {
        var r = try FieldReader(json)
        let format = try r.string("format")
        guard format == Self.format else { throw FieldError(path: "format", message: "知らない形式: \(format)") }
        id = try r.string("id")
        key = try r.optionalString("key")
        slot = try r.enumeration("slot")
        name = try r.string("name")
        rev = try r.int("rev")
        status = try r.enumeration("status")
        var requires = FieldReader(try r.object("requires"), at: "requires")
        vocab = try requires.string("vocab")
        origin = try r.object("origin")
        description = try r.optionalString("description") ?? ""
        params = try r.optionalObject("params") ?? [:]
        phases = []
        for (i, item) in (r.optional("phases")?.arrayValue ?? []).enumerated() {
            var p = try FieldReader(item, at: "phases[\(i)]")
            var phase = Phase(id: try p.string("id"), lapKind: try p.optionalString("lap_kind"), params: try p.optionalObject("params") ?? [:])
            phase.extra = p.rest
            phases.append(phase)
        }
        steps = []
        for (i, item) in try r.array("steps").enumerated() { steps.append(try FlowStep(json: item, at: "steps[\(i)]")) }
        changelog = try r.array("changelog")
        parents = r.optional("parents")?.arrayValue ?? []
        supersededBy = try r.optionalString("superseded_by")
        extra = r.rest
    }

    public var json: JSONValue {
        var o: JSONObject = ["format": .string(Self.format), "id": .string(id)]
        o.put("key", key.map(JSONValue.string))
        o["slot"] = .string(slot.rawValue)
        o["name"] = .string(name)
        o["rev"] = JSONValue(rev)
        o["status"] = .string(status.rawValue)
        o["requires"] = ["vocab": .string(vocab)]
        o["origin"] = .object(origin)
        o["description"] = .string(description)
        o["params"] = .object(params)
        if !phases.isEmpty {
            o["phases"] = .array(phases.map { phase in
                var p: JSONObject = ["id": .string(phase.id)]
                p.put("lap_kind", phase.lapKind.map(JSONValue.string))
                if !phase.params.isEmpty { p["params"] = .object(phase.params) }
                p.appendMissing(from: phase.extra)
                return .object(p)
            })
        }
        o["steps"] = .array(steps.map(\.json))
        o["changelog"] = .array(changelog)
        o["parents"] = .array(parents)
        o["superseded_by"] = supersededBy.map(JSONValue.string) ?? .null
        o.appendMissing(from: extra)
        return .object(o)
    }

    public func step(_ sid: String) -> FlowStep? { steps.first { $0.sid == sid } }
}

/// きっかけ、または完了の条件になる事象。
public struct FlowTrigger: Equatable, Sendable {
    public var event: String
    /// 引数の一致。値は、決まった値・`$start.…`・`{"ne": 値}` のどれか
    public var filter: JSONObject

    public init(_ event: String, where filter: JSONObject = [:]) { self.event = event; self.filter = filter }

    init(json: JSONValue, at path: String) throws(FieldError) {
        var r = try FieldReader(json, at: path)
        event = try r.string("event")
        filter = try r.optionalObject("where") ?? [:]
    }
    var json: JSONValue {
        var o: JSONObject = ["event": .string(event)]
        if !filter.isEmpty { o["where"] = .object(filter) }
        return .object(o)
    }
}

/// パターンのステップ（§15.4.3）。
public struct FlowStep: Equatable, Sendable {
    public enum Actor: String, Sendable { case app, llm, user }
    public enum Confirm: String, Sendable {
        /// すぐ実行
        case auto
        /// チップで提案し、押されたら実行
        case chip
        /// はい／いいえのカード
        case ask
        /// 記録だけ（ユーザーのステップ用）
        case none
    }
    public enum Repeat: String, Sendable {
        case once
        case perLap = "per_lap"
        case perChapter = "per_chapter"
        case perRegionEdition = "per_region_edition"
        case perThread = "per_thread"
        case perEvent = "per_event"
    }
    public struct Action: Equatable, Sendable {
        public var name: String
        public var args: JSONObject
        public init(_ name: String, _ args: JSONObject = [:]) { self.name = name; self.args = args }
    }
    public struct Offer: Equatable, Sendable {
        public struct Option: Equatable, Sendable {
            public var text: String
            /// `do` の引数を上書きする
            public var args: JSONObject
        }
        public var text: String
        public var place: String
        public var ttlHours: Double?
        public var options: [Option]
    }
    public struct OnFail: Equatable, Sendable {
        public enum Then: String, Sendable { case chip, skip, hold }
        public var retry: Int
        public var then: Then
        /// 省略したときの扱い（§15.9「既定はチップ『再試行』」）
        public static let standard = OnFail(retry: 0, then: .chip)
    }

    public var sid: String
    public var title: String
    public var actor: Actor
    public var phase: String?
    public var on: FlowTrigger
    public var condition: FlowCondition?
    public var actions: [Action]
    public var confirm: Confirm
    public var offer: Offer?
    /// ユーザーのステップの完了。どれか 1 つが起きれば終わる
    public var doneOn: [FlowTrigger]
    public var repeats: Repeat
    public var cooldownSeconds: Double?
    public var catchUp: Bool
    public var onFail: OnFail?
    public var isEnabled: Bool
    public var origin: JSONObject
    public var extra = JSONObject()

    public init(json: JSONValue, at path: String = "") throws(FieldError) {
        var r = try FieldReader(json, at: path)
        sid = try r.string("sid")
        title = try r.string("title")
        actor = try r.enumeration("actor")
        phase = try r.optionalString("phase")
        on = try FlowTrigger(json: try r.required("on"), at: r.path("on"))
        condition = nil
        if let value = r.optional("if") { condition = try FlowCondition(json: value, at: r.path("if")) }
        actions = []
        for (i, item) in (r.optional("do")?.arrayValue ?? []).enumerated() {
            var a = try FieldReader(item, at: r.path("do[\(i)]"))
            actions.append(Action(try a.string("action"), try a.optionalObject("args") ?? [:]))
        }
        confirm = try r.enumeration("confirm")
        offer = nil
        if let value = r.optional("offer") {
            var o = try FieldReader(value, at: r.path("offer"))
            var options: [Offer.Option] = []
            for (i, item) in (o.optional("options")?.arrayValue ?? []).enumerated() {
                var e = try FieldReader(item, at: r.path("offer.options[\(i)]"))
                options.append(.init(text: try e.string("text"), args: try e.object("args")))
            }
            offer = Offer(text: try o.string("text"), place: try o.string("place"), ttlHours: try o.optionalDouble("ttl_h"), options: options)
        }
        doneOn = []
        for (i, item) in (r.optional("done_on")?.arrayValue ?? []).enumerated() {
            doneOn.append(try FlowTrigger(json: item, at: r.path("done_on[\(i)]")))
        }
        repeats = try r.enumeration("repeat")
        cooldownSeconds = try r.optionalDouble("cooldown_s")
        catchUp = try r.optionalBool("catch_up") ?? false
        onFail = nil
        if let value = r.optional("on_fail") {
            var f = try FieldReader(value, at: r.path("on_fail"))
            onFail = OnFail(retry: try f.optionalInt("retry") ?? 0, then: try f.enumeration("then"))
        }
        isEnabled = try r.optionalBool("enabled") ?? true
        origin = try r.optionalObject("origin") ?? [:]
        extra = r.rest
    }

    public var json: JSONValue {
        var o: JSONObject = ["sid": .string(sid), "title": .string(title), "actor": .string(actor.rawValue)]
        o.put("phase", phase.map(JSONValue.string))
        o["on"] = on.json
        o.put("if", condition?.json)
        if !actions.isEmpty { o["do"] = .array(actions.map { ["action": .string($0.name), "args": .object($0.args)] }) }
        o["confirm"] = .string(confirm.rawValue)
        if let offer {
            var p: JSONObject = ["text": .string(offer.text), "place": .string(offer.place)]
            p.put("ttl_h", offer.ttlHours.map(JSONValue.double))
            if !offer.options.isEmpty {
                p["options"] = .array(offer.options.map { ["text": .string($0.text), "args": .object($0.args)] })
            }
            o["offer"] = .object(p)
        }
        if !doneOn.isEmpty { o["done_on"] = .array(doneOn.map(\.json)) }
        o["repeat"] = .string(repeats.rawValue)
        o.put("cooldown_s", cooldownSeconds.map(JSONValue.double))
        if catchUp { o["catch_up"] = true }
        if let onFail { o["on_fail"] = ["retry": JSONValue(onFail.retry), "then": .string(onFail.then.rawValue)] }
        if !isEnabled { o["enabled"] = false }
        o["origin"] = .object(origin)
        o.appendMissing(from: extra)
        return .object(o)
    }
}

extension FieldReader {
    mutating func enumeration<T: RawRepresentable>(_ key: String) throws(FieldError) -> T where T.RawValue == String {
        let name = try string(key)
        guard let value = T(rawValue: name) else { throw FieldError(path: path(key), message: "知らない値: \(name)") }
        return value
    }
}
