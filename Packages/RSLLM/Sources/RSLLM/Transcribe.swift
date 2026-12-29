import Foundation
import RSFormat

/// 手書きの文字起こし（役割 `transcribe`。§6.7）。端末の認識器が日本語を読めないときに使う。
public struct Transcription: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var text: String
        /// 合っている見込み（0〜1）
        public var confidence: Double
    }
    /// 上から順に
    public var items: [Item]
    public var text: String { items.map(\.text).joined(separator: "\n") }

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["items"],
        "properties": ["items": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["gid", "text", "conf"],
            "properties": ["gid": ["type": "integer"], "text": ["type": "string"], "conf": ["type": "number", "description": "0〜1"]],
        ]]],
    ]

    static func read(_ v: JSONValue) throws -> Transcription {
        guard let list = v["items"]?.arrayValue else { throw JobFailure(issues: ["items が無い"]) }
        return Transcription(items: try list.compactMap { i in
            guard let text = i["text"]?.stringValue, let conf = i["conf"]?.doubleValue, (0...1).contains(conf) else { throw JobFailure(issues: ["items の形が違う（conf は 0〜1）"]) }
            return text.isEmpty ? nil : Item(text: text, confidence: conf)
        })
    }
}

extension LLMClient {
    /// - Parameter image: 書いた線だけを描いた PNG
    public func transcribe(_ image: Data, options: LLMCallOptions) async throws -> (value: Transcription, exchange: Exchange) {
        let prompt = settings.prompts["transcribe"]
        let job = LLMJob(
            role: "transcribe", prompt: prompt?.name, system: [LLMSystemText(prompt?.text ?? "")],
            content: [.image(LLMImage(data: image, mime: "image/png", isReusable: false)), .text("この画像の手書きを読み取る。")], schema: Transcription.schema)
        return try await run(job, options: options) { try Transcription.read($0) }
    }
}
