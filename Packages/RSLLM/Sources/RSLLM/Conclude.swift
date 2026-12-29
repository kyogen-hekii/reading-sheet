import Foundation
import RSFormat

/// 会話の結論（§15.3.3・§15.8）。
///
/// 候補を集めることと、置くこと（`obj.add`・`ed.insert`）は RKSheet が受け持つ。ここは依頼と検証だけを持つ。
public struct ConcludeInput: Sendable {
    public struct Candidate: Equatable, Sendable {
        public var uri: String
        public var kind: String
        public var text: String
        public init(uri: String, kind: String, text: String) { self.uri = uri; self.kind = kind; self.text = text }
    }
    public var turns: [(question: String, answer: String)]
    public var targets: [AskTarget]
    /// 落とす場所の候補。最大 12 件
    public var candidates: [Candidate]
    public var lapKind: String?
    public init(turns: [(question: String, answer: String)], targets: [AskTarget], candidates: [Candidate], lapKind: String?) {
        self.turns = turns; self.targets = targets; self.candidates = Array(candidates.prefix(12)); self.lapKind = lapKind
    }

    /// 答えはそれぞれ最初の 3 行まで、合わせて 1,500 字まで。長い会話では、新しい往復を残す。
    var json: JSONValue {
        var rest = 1_500, list: [JSONValue] = []
        for t in turns.reversed() {
            guard rest > 0 else { break }
            let q = String(t.question.prefix(rest))
            rest -= q.count
            let a = String(t.answer.split(separator: "\n").prefix(3).joined(separator: "\n").prefix(rest))
            rest -= a.count
            list.insert(["q": .string(q), "a": .string(a)], at: 0)
        }
        var o: JSONObject = [
            "thread": .array(list), "targets": .array(targets.map(\.json)),
            "candidates": .array(candidates.map { ["uri": .string($0.uri), "kind": .string($0.kind), "text": .string($0.text)] }),
        ]
        o.put("lap_kind", lapKind.map(JSONValue.string))
        return .object(o)
    }
}

public struct Conclusion: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        public var uri: String
        public var reason: String
        public var confidence: Double
    }
    public static let kinds = ["definition", "correction", "example", "relation", "open"]
    public var smd: String
    public var kind: String
    /// 確度の高い順。候補に無い URI は除いてある
    public var targets: [Target]
    public var openQuestion: String?

    /// 置く場所。確度が 0.6 に届くものが無ければ nil（スレッドのカードの直後に置く）。
    public var place: Target? { targets.first { $0.confidence >= 0.6 } }

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["conclusion_smd", "kind", "targets", "open_question"],
        "properties": [
            "conclusion_smd": ["type": "string", "description": "結論。200 字以内の一文か二文"],
            "kind": ["type": "string", "enum": JSONValue(strings: kinds)],
            "targets": ["type": "array", "description": "落とす場所。候補の中から、合うものだけを確度の高い順に", "items": [
                "type": "object", "additionalProperties": false, "required": ["uri", "reason", "confidence"],
                "properties": ["uri": ["type": "string"], "reason": ["type": "string"], "confidence": ["type": "number", "description": "0〜1"]],
            ]],
            "open_question": ["type": ["string", "null"], "description": "会話で答えの出なかった問い。無ければ null"],
        ],
    ]

    static func read(_ v: JSONValue, candidates: Set<String>) throws -> Conclusion {
        var issues: [String] = []
        let smd = v["conclusion_smd"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if smd.isEmpty { issues.append("conclusion_smd が空") }
        if smd.count > 200 { issues.append("conclusion_smd が \(smd.count) 字ある（200 字まで）") }
        let kind = v["kind"]?.stringValue ?? ""
        if !kinds.contains(kind) { issues.append("kind「\(kind)」は \(kinds.joined(separator: " / ")) のどれか") }
        var targets: [Target] = []
        for t in v["targets"]?.arrayValue ?? [] {
            guard let uri = t["uri"]?.stringValue, let c = t["confidence"]?.doubleValue else { issues.append("targets の形が違う"); continue }
            if !(0...1).contains(c) { issues.append("targets の confidence \(c) は 0〜1 で書く") }
            // 候補に無い場所は、問題にせず捨てる（置く場所が無くなれば、カードの直後に置く）
            if candidates.contains(uri) { targets.append(Target(uri: uri, reason: t["reason"]?.stringValue ?? "", confidence: c)) }
        }
        guard issues.isEmpty else { throw JobFailure(issues: issues) }
        let open = v["open_question"]?.stringValue
        return Conclusion(smd: smd, kind: kind, targets: targets.sorted { $0.confidence > $1.confidence }, openQuestion: open?.isEmpty == true ? nil : open)
    }

    /// LLM が使えない間の仮置き: 最後の答えの 1 行目（§15.9）。`xid` を付けないので、後で待ち行列が作り直す。
    public static func provisional(_ input: ConcludeInput) -> String? {
        input.turns.last?.answer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    /// LLM を呼ぶか。1 往復で対象も 1 つなら、答えの 1 行目が結論なので呼ばない（§15.3.3）。
    public static func isNeeded(turns: Int, targets: Int) -> Bool { turns >= 2 || targets >= 2 }
}

extension LLMClient {
    public func conclude(_ input: ConcludeInput, options: LLMCallOptions) async throws -> (value: Conclusion, exchange: Exchange) {
        let prompt = settings.prompts["conclude"]
        let job = LLMJob(
            role: "conclude", prompt: prompt?.name, system: [LLMSystemText(prompt?.text ?? "")],
            content: [.text(String(decoding: try input.json.serialized(), as: UTF8.self))], schema: Conclusion.schema,
            summary: .init(target: input.targets.map(\.ref), ctx: input.candidates.map(\.uri)))
        let uris = Set(input.candidates.map(\.uri))
        return try await run(job, options: options) { try Conclusion.read($0, candidates: uris) }
    }
}
