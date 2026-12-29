import Foundation
import RSFormat

/// キャッシュの寿命（`cache_control.ttl`）
public enum CacheTTL: String, Sendable { case fiveMinutes = "5m", oneHour = "1h" }

public struct LLMImage: Equatable, Sendable {
    public var data: Data
    public var mime: String
    /// 何度も送る画像か（本の図、型の見本）。真なら Files API に 1 回だけ上げる。
    /// 選択範囲の描画や手書きのように 1 回きりのものは偽にして、提供者の側に残さない。
    public var isReusable: Bool
    public init(data: Data, mime: String, isReusable: Bool) { self.data = data; self.mime = mime; self.isReusable = isReusable }

    public var sha256: String { Digest.sha256Hex(data) }

    /// トークン数の見込み（§6.5）: ⌈幅/28⌉ × ⌈高さ/28⌉。超えた分はサーバが縮めるので、上限で頭打ちになる。
    public static func tokens(width: Int, height: Int) -> Int {
        guard width > 0, height > 0 else { return 0 }
        let scale = min(1, 2576 / Double(max(width, height)))
        let w = (Double(width) * scale / 28).rounded(.up), h = (Double(height) * scale / 28).rounded(.up)
        return min(Int(w * h), 4784)
    }
}

/// メッセージの中身 1 つ。
public enum LLMContent: Equatable, Sendable {
    case text(String)
    case image(LLMImage)
    /// Files API に上げてある画像
    case file(id: String)
    case toolResult(id: String, content: [LLMContent], isError: Bool)
    /// 受け取ったままの assistant の中身（思考の署名を含む）。同じ会話の続きでは、変えずにそのまま返す。
    case raw(JSONValue)
}

public struct LLMMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var content: [LLMContent]
    public init(_ role: Role, _ content: [LLMContent]) { self.role = role; self.content = content }
    public static func user(_ text: String) -> LLMMessage { LLMMessage(.user, [.text(text)]) }
    public static func assistant(_ text: String) -> LLMMessage { LLMMessage(.assistant, [.text(text)]) }
}

/// システムプロンプトの 1 区切り。変わりにくいものから順に並べる（§6.4）。
public struct LLMSystemText: Equatable, Sendable {
    public var text: String
    /// ここまでをキャッシュの区切りにする
    public var cache: CacheTTL?
    public init(_ text: String, cache: CacheTTL? = nil) { self.text = text; self.cache = cache }
}

/// アプリの中で実行するツールの定義。
public struct LLMTool: Equatable, Sendable {
    public var name: String
    public var description: String
    public var schema: JSONValue
    public init(name: String, description: String, schema: JSONValue) { self.name = name; self.description = description; self.schema = schema }
}

/// 1 回の問い合わせ。提供者によらない形で、API の形への変換は `LLMProvider` が受け持つ。
public struct LLMRequest: Equatable, Sendable {
    public var role: String
    public var model: String
    public var maxTokens: Int
    /// `output_config.effort`。途中で変えるとキャッシュが無効になる
    public var effort: String?
    /// 最後の user ターンにだけ効かせる effort。キャッシュを保ったまま深さを変える（§6.4）
    public var turnEffort: String?
    public var tools: [LLMTool]
    public var system: [LLMSystemText]
    public var messages: [LLMMessage]
    /// 構造化出力の JSON スキーマ
    public var outputSchema: JSONValue?

    public init(
        role: String, model: String, maxTokens: Int, effort: String? = nil, turnEffort: String? = nil, tools: [LLMTool] = [],
        system: [LLMSystemText] = [], messages: [LLMMessage], outputSchema: JSONValue? = nil
    ) {
        self.role = role; self.model = model; self.maxTokens = maxTokens; self.effort = effort; self.turnEffort = turnEffort
        self.tools = tools; self.system = system; self.messages = messages; self.outputSchema = outputSchema
    }

    public init(_ config: RoleConfig, tools: [LLMTool] = [], system: [LLMSystemText] = [], messages: [LLMMessage], outputSchema: JSONValue? = nil) {
        self.init(
            role: config.role, model: config.model, maxTokens: config.maxTokens, effort: config.effort, tools: tools, system: system,
            messages: messages, outputSchema: outputSchema)
    }
}

/// 使ったトークン（§4.14 の `usage`）。
public struct LLMUsage: Equatable, Sendable {
    /// キャッシュに当たらなかった入力
    public var input: Int
    public var cacheRead: Int
    public var cacheWrite5m: Int
    public var cacheWrite1h: Int
    /// 思考を含む出力
    public var output: Int
    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, output: Int = 0) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h; self.output = output
    }
    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    /// 入力の全体（単価の段の判定に使う）
    public var prompt: Int { input + cacheRead + cacheWrite }

    public static func + (a: LLMUsage, b: LLMUsage) -> LLMUsage {
        LLMUsage(
            input: a.input + b.input, cacheRead: a.cacheRead + b.cacheRead, cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m,
            cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h, output: a.output + b.output)
    }
}

public struct LLMToolUse: Equatable, Sendable {
    public var id: String
    public var name: String
    /// 引数。JSON として読めなければ nil（`rawInput` に受け取ったままの文字列がある）
    public var input: JSONValue?
    public var rawInput: String
    public init(id: String, name: String, input: JSONValue?, rawInput: String) { self.id = id; self.name = name; self.input = input; self.rawInput = rawInput }
}

/// 応答の終わり。
public struct LLMStop: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case endTurn, maxTokens, stopSequence, toolUse, refusal, contextWindow, schemaFailed
        case other(String)

        public init(_ raw: String) {
            switch raw {
            case "end_turn": self = .endTurn
            case "max_tokens": self = .maxTokens
            case "stop_sequence": self = .stopSequence
            case "tool_use": self = .toolUse
            case "refusal": self = .refusal
            case "model_context_window_exceeded": self = .contextWindow
            case "schema_enforcement_failed": self = .schemaFailed
            default: self = .other(raw)
            }
        }
        public var name: String {
            switch self {
            case .endTurn: return "end_turn"
            case .maxTokens: return "max_tokens"
            case .stopSequence: return "stop_sequence"
            case .toolUse: return "tool_use"
            case .refusal: return "refusal"
            case .contextWindow: return "model_context_window_exceeded"
            case .schemaFailed: return "schema_enforcement_failed"
            case .other(let s): return s
            }
        }
    }
    public var reason: Reason
    /// 実際に答えたモデル
    public var model: String
    /// 会話を続けるときに、そのまま返す assistant の中身
    public var content: [LLMContent]
    /// 本文（text ブロックごと）。構造化出力は最後の 1 つを読む
    public var texts: [String]
    public var toolUses: [LLMToolUse]
    public init(reason: Reason, model: String, content: [LLMContent] = [], texts: [String] = [], toolUses: [LLMToolUse] = []) {
        self.reason = reason; self.model = model; self.content = content; self.texts = texts; self.toolUses = toolUses
    }
}

/// ストリームの事象（§3.4）。
public enum LLMEvent: Equatable, Sendable {
    case textDelta(String)
    case toolInputDelta(id: String, partial: String)
    /// 引数がそろったツールの呼び出し。実行するのは `stop` の理由が `toolUse` のときだけ
    case toolUse(LLMToolUse)
    /// ここまでの使用量（累計）
    case usage(LLMUsage)
    case stop(LLMStop)
    /// 失敗。続けてストリームも同じ値を投げて終わる
    case error(LLMError)
    /// 最初からやり直す（再試行・予備のモデル）。ここまでの `textDelta` は捨てる
    case restarted(model: String, because: LLMError)
}

public typealias LLMEventStream = AsyncThrowingStream<LLMEvent, any Error>

public struct UploadedFile: Equatable, Sendable {
    public var id: String
    public var bytes: Int
    public init(id: String, bytes: Int) { self.id = id; self.bytes = bytes }
}

/// LLM の提供者の差し込み口（§6.2 の D）。実装してあるのは Anthropic だけ。
public protocol LLMProvider: Sendable {
    /// 1 回だけ送る。再試行・予備・予算は `LLMClient` が受け持つ。画像は `.file` か base64 で送る。
    func stream(_ request: LLMRequest) -> LLMEventStream
    func countTokens(_ request: LLMRequest) async throws -> Int
    func uploadFile(_ data: Data, mime: String, name: String) async throws -> UploadedFile
}
