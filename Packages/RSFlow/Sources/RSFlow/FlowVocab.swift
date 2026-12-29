import Foundation
import RSFormat

/// 運び方の語彙（rs-flow-vocab/1。§15.4.4）。閉じた一覧で、パターンはここにある名前しか使えない。
public enum FlowVocab {
    public static let version = "rs-flow-vocab/1"

    public indirect enum ValueType: Equatable, Sendable {
        case string
        case int
        case number
        case bool
        case oneOf([String])
        case nullable(ValueType)
        /// 清書の範囲 `{"kind":"sheet"}`・`{"kind":"region","rid"}`・`{"kind":"section","rid","sid"}`
        case typesetScope
        case object
    }

    public struct Parameter: Equatable, Sendable {
        public let name: String
        public let type: ValueType
        init(_ name: String, _ type: ValueType) { self.name = name; self.type = type }
    }

    public struct Event: Equatable, Sendable {
        public let name: String
        public let source: String
        public let parameters: [Parameter]
        public func type(of parameter: String) -> ValueType? { parameters.first { $0.name == parameter }?.type }
    }

    public struct Action: Equatable, Sendable {
        public let name: String
        public let owner: String
        /// LLM を使う。予算ガードを通る
        public let isCostly: Bool
        /// すべて必須
        public let parameters: [Parameter]
        public func type(of parameter: String) -> ValueType? { parameters.first { $0.name == parameter }?.type }
    }

    public static let stepStates = ["done", "failed", "skipped", "dismissed", "expired"]
    static let lapKind = ValueType.oneOf(["pass", "deepen", "reharvest"])

    private static let chapterParameters: [Parameter] = [
        .init("chapter_id", .string), .init("rid", .string), .init("index", .int), .init("is_last", .bool),
        .init("next_chapter_id", .nullable(.string)), .init("next_rid", .nullable(.string)),
    ]
    private static let editionParameters: [Parameter] = [
        .init("job", .string), .init("rid", .string), .init("eid", .string), .init("first", .bool),
        .init("reason", .oneOf(["typeset", "akapen", "pattern_apply", "manual", "restore"])),
    ]
    private static let lapParameters: [Parameter] = [.init("lap", .int), .init("kind", lapKind)]

    /// ツールが出す事象。
    public static let events: [Event] = [
        Event(name: "book.delivered", source: "RKBooks", parameters: [.init("book_id", .string)]),
        Event(name: "sheet.opened", source: "RKSheet", parameters: [.init("sheet_id", .string)]),
        Event(name: "chapter.play.started", source: "RKListen", parameters: chapterParameters),
        Event(name: "chapter.play.near_end", source: "RKListen", parameters: chapterParameters),
        Event(name: "chapter.play.ended", source: "RKListen", parameters: chapterParameters),
        Event(name: "region.entered", source: "RKSheet", parameters: [
            .init("rid", .string), .init("index", .int), .init("from_index", .nullable(.int)),
        ]),
        Event(name: "pick.added", source: "RKListen・RKSheet", parameters: [
            .init("oid", .string), .init("rid", .string), .init("pk", .oneOf(["term", "passage", "figure"])),
        ]),
        Event(name: "ask.done", source: "RSLLM", parameters: [.init("oid", .string), .init("rid", .string), .init("thread", .string)]),
        Event(name: "thread.closed", source: "RKSheet", parameters: [
            .init("thread", .string), .init("turns", .int), .init("targets", .int),
        ]),
        Event(name: "region.material.changed", source: "RKSheet", parameters: [
            .init("rid", .string), .init("picks", .int), .init("qas", .int), .init("concls", .int),
        ]),
        Event(name: "job.preview.ready", source: "RKTypeset", parameters: editionParameters),
        Event(name: "edition.adopted", source: "RKTypeset", parameters: editionParameters),
        Event(name: "sheet.first_complete", source: "RKSheet", parameters: []),
        Event(name: "akapen.pending", source: "RKBible", parameters: [.init("rid", .string), .init("marks", .int)]),
        Event(name: "proposal.created", source: "RKBible", parameters: [
            .init("proposal_id", .string), .init("source", .oneOf(["akapen", "adoption"])),
        ]),
        Event(name: "pattern.nominated", source: "RKBible", parameters: [
            .init("pattern_id", .string), .init("tidy_pending", .bool),
        ]),
        Event(name: "lap.started", source: "RKFlow", parameters: lapParameters),
        Event(name: "lap.ended", source: "RKFlow", parameters: lapParameters),
        Event(name: "app.foreground", source: "RSApp", parameters: []),
        Event(name: "app.background", source: "RSApp", parameters: []),
        Event(name: "online", source: "RSLLM", parameters: []),
        // 加えて、終わったステップを始めた事象の引数を引き継ぐ（FlowValidate が照らす）。
        Event(name: "step.ended", source: "RKFlow", parameters: [
            .init("sid", .string), .init("key", .string), .init("state", .oneOf(stepStates)), .init("result", .nullable(.object)),
        ]),
        Event(name: "flow.signal", source: "RKFlow", parameters: [.init("name", .string), .init("args", .object)]),
    ]

    /// ツールが公開する操作。
    public static let actions: [Action] = [
        Action(name: "lap.start", owner: "RKSheet・RKFlow", isCostly: false, parameters: [.init("kind", lapKind)]),
        Action(name: "lap.end", owner: "RKFlow", isCostly: false, parameters: []),
        Action(name: "player.preload", owner: "RKListen", isCostly: false, parameters: [.init("chapter", .string)]),
        Action(name: "player.set", owner: "RKListen", isCostly: false, parameters: [.init("after_chapter", .oneOf(["stop", "continue"]))]),
        Action(name: "sheet.prefetch", owner: "RKSheet・RSCanvas", isCostly: false, parameters: [.init("rid", .string)]),
        Action(name: "sheet.focus", owner: "RKSheet・RSCanvas", isCostly: false, parameters: [
            .init("rid", .string), .init("at", .oneOf(["pick_strip", "header", "end"])),
        ]),
        Action(name: "tray.show", owner: "RSApp", isCostly: false, parameters: [.init("chapter", .string)]),
        Action(name: "panel.set", owner: "RSApp", isCostly: false, parameters: [.init("height", .string)]),
        Action(name: "mic.arm", owner: "RSSpeech", isCostly: false, parameters: []),
        Action(name: "notify.local", owner: "RSApp", isCostly: false, parameters: [.init("text", .string)]),
        Action(name: "typeset.run", owner: "RKTypeset", isCostly: true, parameters: [.init("scope", .typesetScope), .init("batch", .bool)]),
        Action(name: "typeset.open_preview", owner: "RKTypeset", isCostly: false, parameters: [.init("job", .string)]),
        Action(name: "typeset.adopt", owner: "RKTypeset", isCostly: false, parameters: [.init("job", .string)]),
        Action(name: "akapen.run", owner: "RKBible", isCostly: true, parameters: [.init("rid", .string)]),
        Action(name: "conclude.run", owner: "RSLLM・RKSheet", isCostly: true, parameters: [.init("thread", .string)]),
        Action(name: "conclusion.place", owner: "RSLLM・RKSheet", isCostly: false, parameters: [
            .init("thread", .string), .init("mode", .oneOf(["provisional", "ghost"])),
        ]),
        Action(name: "mindmap.update", owner: "RKExtras", isCostly: true, parameters: []),
        Action(name: "commentary.make", owner: "RKExtras", isCostly: true, parameters: [.init("rid", .string)]),
        Action(name: "pattern.tidy", owner: "RKBible", isCostly: true, parameters: [.init("pattern_id", .string)]),
        Action(name: "pattern.review", owner: "RKBible", isCostly: false, parameters: [.init("lap", .int)]),
        Action(name: "proposal.show", owner: "RKBible・RSApp", isCostly: false, parameters: [.init("id", .string)]),
        Action(name: "digest.show", owner: "RKBible・RSApp", isCostly: false, parameters: [.init("lap", .int)]),
        Action(name: "checklist.show", owner: "RSApp", isCostly: false, parameters: [.init("text", .string)]),
        Action(name: "flow.emit", owner: "RKFlow", isCostly: false, parameters: [.init("name", .string), .init("args", .object)]),
        Action(name: "flow.offer_save", owner: "RKFlow", isCostly: false, parameters: []),
    ]

    /// 条件と引数に書ける変数（`$event.*`・`$start.*`・`$params.*` を除く）。
    public static let variables: [Parameter] = [
        .init("lap.n", .int), .init("lap.kind", .nullable(lapKind)), .init("chapters.listened", .int), .init("chapters.total", .int),
        .init("region.phase", .nullable(.oneOf(["material", "first", "revised"]))),
        .init("region.material_since_edition", .nullable(.int)),
        .init("sheet.phase", .oneOf(["draft", "first_complete", "growing"])), .init("thread.turns", .nullable(.int)),
        .init("thread.targets", .nullable(.int)), .init("online", .bool), .init("budget.day_left", .nullable(.number)),
        .init("run.patched", .bool), .init("today", .string),
    ]

    private static let eventsByName = Dictionary(uniqueKeysWithValues: events.map { ($0.name, $0) })
    private static let actionsByName = Dictionary(uniqueKeysWithValues: actions.map { ($0.name, $0) })
    public static func event(_ name: String) -> Event? { eventsByName[name] }
    public static func action(_ name: String) -> Action? { actionsByName[name] }

    /// アプリが知っている大版か。知らなければ、そのパターンは読み取り専用になる（§15.4.10）。
    public static func supports(_ vocab: String) -> Bool { vocab == version }

    /// `_system/flows/vocab.json` に書き出す中身。
    public static var json: JSONValue {
        func parameters(_ list: [Parameter]) -> JSONValue {
            .object(JSONObject(list.map { ($0.name, $0.type.json) }))
        }
        return [
            "format": .string(version),
            "events": .array(events.map { ["name": .string($0.name), "from": .string($0.source), "args": parameters($0.parameters)] }),
            "actions": .array(actions.map {
                ["name": .string($0.name), "owner": .string($0.owner), "cost": .string($0.isCostly ? "llm" : "none"), "args": parameters($0.parameters)]
            }),
            "conditions": ["operators": JSONValue(strings: FlowCondition.operators), "variables": parameters(variables)],
        ]
    }
}

extension FlowVocab.ValueType {
    var json: JSONValue {
        switch self {
        case .string: return "string"
        case .int: return "int"
        case .number: return "number"
        case .bool: return "bool"
        case .oneOf(let options): return JSONValue(strings: options)
        case .nullable(let inner): return ["nullable": inner.json]
        case .typesetScope: return "typeset_scope"
        case .object: return "object"
        }
    }

    /// 決まった値がこの型に合うか。
    func accepts(_ value: JSONValue) -> Bool {
        switch self {
        case .string: return value.stringValue.map { !$0.isEmpty } ?? false
        case .int: return value.intValue != nil
        case .number: return value.doubleValue != nil
        case .bool: return value.boolValue != nil
        case .oneOf(let options): return value.stringValue.map(options.contains) ?? false
        case .nullable(let inner): return value.isNull || inner.accepts(value)
        case .object: return value.objectValue != nil
        case .typesetScope:
            func has(_ keys: [String]) -> Bool {
                value.objectValue?.count == keys.count + 1 && keys.allSatisfy { value[$0]?.stringValue?.isEmpty == false }
            }
            switch value["kind"]?.stringValue {
            case "sheet": return has([])
            case "region": return has(["rid"])
            case "section": return has(["rid", "sid"])
            default: return false
            }
        }
    }

    /// `other` 型の変数をここに渡せるか。null になりうるものは、条件で除いてから使う書き方があるので通す。
    func accepts(type other: FlowVocab.ValueType) -> Bool {
        switch (self, other) {
        case (_, .nullable(let inner)): return accepts(type: inner)
        case (.nullable(let inner), _): return inner.accepts(type: other)
        case (.string, .string), (.string, .oneOf), (.int, .int), (.number, .number), (.number, .int), (.bool, .bool), (.object, .object):
            return true
        case (.oneOf(let mine), .oneOf(let theirs)): return !Set(mine).isDisjoint(with: theirs)
        case (.oneOf, .string): return true
        default: return false
        }
    }

    /// 引数の既定値から分かる型。
    init?(of value: JSONValue) {
        switch value {
        case .string(let s): self = .oneOf([s])
        case .int: self = .int
        case .double: self = .number
        case .bool: self = .bool
        case .object: self = .object
        case .null, .array: return nil
        }
    }
}
