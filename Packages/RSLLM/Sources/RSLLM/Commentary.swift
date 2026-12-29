import Foundation
import RSFormat

/// 音声解説の台本を書く（役割 `commentary`。§5.11・§6.7）。声にするのは端末の側。
public struct CommentaryInput: Sendable {
    public struct Block: Equatable, Sendable {
        public var bid: String
        public var kind: String
        public var text: String
        public init(bid: String, kind: String, text: String) { self.bid = bid; self.kind = kind; self.text = text }
    }
    public var title: String
    public var lapKind: String?
    /// 章の順
    public var blocks: [Block]
    public init(title: String, lapKind: String?, blocks: [Block]) { self.title = title; self.lapKind = lapKind; self.blocks = blocks }

    /// 台本の長さの目安（字）。短い章でも一通り話せて、長い章でも 6 分ほどに収まるようにする。
    public var length: Int { min(2_000, max(400, blocks.reduce(0) { $0 + $1.text.count })) }

    var json: JSONValue {
        var o: JSONObject = [
            "title": .string(title), "chars": JSONValue(length),
            "blocks": .array(blocks.map { ["bid": .string($0.bid), "k": .string($0.kind), "text": .string($0.text)] }),
        ]
        o.put("lap_kind", lapKind.map(JSONValue.string))
        return .object(o)
    }
}

public struct CommentaryScript: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var bid: String
        public var text: String
    }
    public var segments: [Segment]

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["segments"],
        "properties": ["segments": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["bid", "text"], "properties": ["bid": ["type": "string"], "text": ["type": "string"]],
        ]]],
    ]

    static func read(_ v: JSONValue, _ input: CommentaryInput) throws -> CommentaryScript {
        let order = Dictionary(input.blocks.enumerated().map { ($1.bid, $0) }) { a, _ in a }
        var issues: [String] = [], out: [Segment] = [], last = 0
        for s in v["segments"]?.arrayValue ?? [] {
            guard let bid = s["bid"]?.stringValue, let text = s["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { issues.append("segments の形が違う"); continue }
            guard let at = order[bid] else { issues.append("bid「\(bid)」は、入力のブロックに無い"); continue }
            // 声にできる字が無いものは、黙って飛ばす。
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if at < last { issues.append("「\(bid)」が、後のブロックの話の後に出てくる（ブロックの順に話す）") }
            last = max(last, at)
            out.append(Segment(bid: bid, text: text))
        }
        if out.isEmpty, issues.isEmpty { issues.append("segments が空") }
        let count = out.reduce(0) { $0 + $1.text.count }
        if count > input.length * 2 { issues.append("台本が \(count) 字ある（\(input.length) 字くらいにする）") }
        guard issues.isEmpty else { throw JobFailure(issues: issues) }
        return CommentaryScript(segments: out)
    }
}

extension LLMClient {
    public func commentary(_ input: CommentaryInput, options: LLMCallOptions) async throws -> (value: CommentaryScript, exchange: Exchange) {
        let prompt = settings.prompts["commentary"]
        let job = LLMJob(
            role: "commentary", prompt: prompt?.name, system: [LLMSystemText(prompt?.text ?? "")],
            content: [.text(String(decoding: try input.json.serialized(), as: UTF8.self))], schema: CommentaryScript.schema, summary: .init(ctx: input.blocks.map(\.bid)))
        return try await run(job, options: options) { try CommentaryScript.read($0, input) }
    }
}
