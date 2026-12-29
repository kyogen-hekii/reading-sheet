import Foundation
import RSFormat

/// Claude API（Messages・Files・Token counting・Message Batches）のアダプタ。
///
/// Swift には公式の SDK が無いので、HTTP を直接話す。仕様は 2026-12 時点の API の版 `2026-10-21`。
public struct AnthropicProvider: LLMProvider {
    public static let version = "2026-10-21"

    let transport: any HTTPTransport
    let key: APIKeySource
    let baseURL: URL
    /// これだけ何も届かなければ打ち切る（§6.9。API は長い間、ping を最大 30 秒おきに送る）
    let stallTimeout: TimeInterval

    public init(
        transport: any HTTPTransport, key: APIKeySource, baseURL: URL = URL(string: "https://api.anthropic.com")!, stallTimeout: TimeInterval = 60
    ) {
        self.transport = transport; self.key = key; self.baseURL = baseURL; self.stallTimeout = stallTimeout
    }

    // MARK: 要求

    func request(_ method: String, _ path: String, betas: [String] = [], contentType: String? = nil, body: Data? = nil) async throws -> HTTPRequest {
        var headers: [(name: String, value: String)] = [("x-api-key", try await key.key().value), ("anthropic-version", Self.version)]
        if !betas.isEmpty { headers.append(("anthropic-beta", betas.joined(separator: ","))) }
        if let contentType { headers.append(("content-type", contentType)) }
        return HTTPRequest(method: method, url: baseURL.appending(path: path), headers: headers, body: body)
    }

    /// ツール・スキーマ・システムの並びとキーの順はいつも同じ。1 バイトでも変わるとキャッシュが効かない。
    static func body(_ r: LLMRequest) -> JSONObject {
        var o: JSONObject = ["model": .string(r.model), "max_tokens": JSONValue(r.maxTokens)]
        var config = JSONObject()
        config.put("effort", r.effort.map(JSONValue.string))
        config.put("format", r.outputSchema.map { ["type": "json_schema", "schema": $0] })
        if !config.isEmpty { o["output_config"] = .object(config) }
        if !r.tools.isEmpty {
            // 引数を生成の途中から流してもらう。検証はこちらでする。
            o["tools"] = .array(r.tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.schema, "eager_input_streaming": true]
            })
        }
        if !r.system.isEmpty {
            o["system"] = .array(r.system.map { part in
                var b: JSONObject = ["type": "text", "text": .string(part.text)]
                b.put("cache_control", part.cache.map { ["type": "ephemeral", "ttl": .string($0.rawValue)] })
                return .object(b)
            })
        }
        var messages = r.messages.map { m -> JSONValue in ["role": .string(m.role.rawValue), "content": .array(m.content.map(block))] }
        if let effort = r.turnEffort, let last = r.messages.lastIndex(where: { m in
            m.role == .user && !m.content.allSatisfy { if case .toolResult = $0 { true } else { false } }
        }) {
            // 新しい入力のある user ターンのすぐ後に置くと、その返事から効く
            messages.insert(["role": "system", "content": [], "output_config": ["effort": .string(effort)]], at: last + 1)
        }
        o["messages"] = .array(messages)
        return o
    }

    static func betas(_ r: LLMRequest) -> [String] { r.turnEffort == nil ? [] : ["mid-conversation-output-config-2026-07-01"] }

    static func block(_ c: LLMContent) -> JSONValue {
        switch c {
        case .text(let s): return ["type": "text", "text": .string(s)]
        case .image(let i):
            return ["type": "image", "source": ["type": "base64", "media_type": .string(i.mime), "data": .string(i.data.base64EncodedString())]]
        case .file(let id): return ["type": "image", "source": ["type": "file", "file_id": .string(id)]]
        case let .toolResult(id, content, isError):
            var o: JSONObject = ["type": "tool_result", "tool_use_id": .string(id), "content": .array(content.map(block))]
            if isError { o["is_error"] = true }
            return .object(o)
        case .raw(let v): return v
        }
    }

    // MARK: Messages

    public func stream(_ r: LLMRequest) -> LLMEventStream {
        let (stream, out) = LLMEventStream.makeStream()
        let activity = Activity()
        let reader = Task {
            do {
                var body = Self.body(r)
                body["stream"] = true
                let http = try await transport.send(
                    request("POST", "v1/messages", betas: Self.betas(r), contentType: "application/json", body: JSONValue.object(body).serialized()))
                activity.touch()
                guard http.status == 200 else { throw Self.error(http, try await http.data()) }
                var parser = SSEParser(), message = MessageAssembler(requestID: http.header("request-id"))
                for try await chunk in http.body {
                    activity.touch()
                    for event in parser.push(chunk) {
                        for e in try message.handle(event) { out.yield(e) }
                    }
                    if message.isFinished { break }
                }
                try Task.checkCancellation()
                // 200 の後に接続が切れても、エラーは届かないことがある。`message_stop` が来たかで確かめる。
                guard message.isFinished else { throw LLMError(.connection, "応答が途中で切れた", requestID: http.header("request-id")) }
                out.finish()
            } catch {
                let e = activity.stalled ? LLMError(.stalled, "\(Int(stallTimeout)) 秒のあいだ何も届かなかった") : LLMError(transport: error)
                out.yield(.error(e))
                out.finish(throwing: e)
            }
        }
        let watchdog = Task {
            while !Task.isCancelled {
                let idle = activity.idle
                if idle >= stallTimeout {
                    activity.markStalled()
                    reader.cancel()
                    return
                }
                try? await Task.sleep(for: .seconds(stallTimeout - idle))
            }
        }
        out.onTermination = { _ in
            reader.cancel()
            watchdog.cancel()
        }
        return stream
    }

    public func countTokens(_ r: LLMRequest) async throws -> Int {
        var body = Self.body(r)
        body["max_tokens"] = nil
        let v = try await json(request("POST", "v1/messages/count_tokens", betas: Self.betas(r), contentType: "application/json", body: JSONValue.object(body).serialized()))
        guard let n = v["input_tokens"]?.intValue else { throw LLMError(.badResponse, "トークン数が読めない") }
        return n
    }

    // MARK: Files

    public func uploadFile(_ data: Data, mime: String, name: String) async throws -> UploadedFile {
        // 境界の文字列は中身から作る。画像の中に同じ並びが現れることは無い。
        let boundary = "rs-" + Digest.sha256Hex(data)
        let safe = String(name.unicodeScalars.map { $0.value < 32 || "<>:\"|?*\\/".unicodeScalars.contains($0) ? "_" : Character($0) })
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let v = try await json(request("POST", "v1/files", contentType: "multipart/form-data; boundary=\(boundary)", body: body))
        guard let id = v["id"]?.stringValue else { throw LLMError(.badResponse, "file_id が読めない") }
        return UploadedFile(id: id, bytes: v["size_bytes"]?.intValue ?? data.count)
    }

    func json(_ r: HTTPRequest) async throws -> JSONValue {
        let data = try await self.data(r)
        guard let v = try? JSONValue(parsing: data) else { throw LLMError(.badResponse, "応答が JSON ではない") }
        return v
    }

    func data(_ r: HTTPRequest) async throws -> Data {
        do {
            let http = try await transport.send(r)
            let data = try await http.data()
            guard (200..<300).contains(http.status) else { throw Self.error(http, data) }
            return data
        } catch { throw LLMError(transport: error) }
    }

    // MARK: エラー

    static func error(_ http: HTTPResponse, _ data: Data) -> LLMError {
        let v = try? JSONValue(parsing: data)
        var e = error(v?["error"], status: http.status)
        e.requestID = http.header("request-id") ?? v?["request_id"]?.stringValue
        e.retryAfter = http.header("retry-after").flatMap(Double.init).flatMap { $0 >= 0 && $0.isFinite ? $0 : nil }
        e.shouldRetry = http.header("x-should-retry").flatMap { $0 == "true" ? true : $0 == "false" ? false : nil }
        return e
    }

    /// `type` と状態番号で分ける。文言（`message`）は表示にだけ使う。
    static func error(_ v: JSONValue?, status: Int?) -> LLMError {
        let kind: LLMError.Kind
        switch (v?["type"]?.stringValue, status) {
        case ("rate_limit_error", _): kind = v?["details"]?["error_code"]?.stringValue == "enforced_spend_limit_reached" ? .spendLimit : .rateLimited
        case ("overloaded_error", _): kind = .overloaded
        case ("api_error", _), ("timeout_error", _): kind = .server
        case ("authentication_error", _): kind = .authentication
        case ("billing_error", _): kind = .billing
        case ("permission_error", _): kind = .permission
        case ("not_found_error", _): kind = .notFound
        case ("conflict_error", _): kind = .conflict
        case ("request_too_large", _): kind = .tooLarge
        case (_, 401?): kind = .authentication
        case (_, 402?): kind = .billing
        case (_, 403?): kind = .permission
        case (_, 404?): kind = .notFound
        case (_, 409?): kind = .conflict
        case (_, 413?): kind = .tooLarge
        case (_, 429?): kind = .rateLimited
        case (_, 529?): kind = .overloaded
        case (_, let s?) where s >= 500 || s == 408: kind = .server
        case ("invalid_request_error", _), (_, 400?): kind = .invalidRequest
        default: kind = .badResponse
        }
        return LLMError(kind, v?["message"]?.stringValue ?? "HTTP \(status ?? 0)", status: status)
    }
}

/// 最後に何かが届いた時刻。
private final class Activity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ContinuousClock.now
    private var isStalled = false
    func touch() { lock.withLock { last = .now } }
    func markStalled() { lock.withLock { isStalled = true } }
    var stalled: Bool { lock.withLock { isStalled } }
    var idle: TimeInterval {
        let d = lock.withLock { ContinuousClock.now - last }
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}

/// SSE の事象から 1 つのメッセージを組み立てる。
///
/// 会話を続けるときは assistant の中身をそのまま返さなければならない（思考ブロックの署名が、前の中身に結び付いている）。
/// 知らない種類のブロックや差分も、届いたものを落とさずに持っておく。
struct MessageAssembler {
    private struct Block {
        var json: JSONObject
        var text = "", partialInput = "", thinking = "", signature = ""
    }
    let requestID: String?
    private var blocks: [Int: Block] = [:]
    private var order: [Int] = []
    private var model = ""
    private(set) var usage = LLMUsage()
    private var stopReason: LLMStop.Reason?
    private(set) var isFinished = false

    init(requestID: String?) { self.requestID = requestID }

    mutating func handle(_ event: SSEEvent) throws -> [LLMEvent] {
        guard let v = try? JSONValue(parsing: event.data) else {
            throw LLMError(.badResponse, "事象 \(event.name) が JSON ではない", requestID: requestID)
        }
        switch v["type"]?.stringValue ?? event.name {
        case "message_start":
            model = v["message"]?["model"]?.stringValue ?? ""
            read(usage: v["message"]?["usage"])
            return [.usage(usage)]
        case "content_block_start":
            guard let i = v["index"]?.intValue, let b = v["content_block"]?.objectValue else { return [] }
            if blocks[i] == nil { order.append(i) }
            var block = Block(json: b)
            block.text = b["text"]?.stringValue ?? ""
            block.thinking = b["thinking"]?.stringValue ?? ""
            block.signature = b["signature"]?.stringValue ?? ""
            blocks[i] = block
            return block.text.isEmpty ? [] : [.textDelta(block.text)]
        case "content_block_delta":
            guard let i = v["index"]?.intValue, let d = v["delta"], blocks[i] != nil else { return [] }
            switch d["type"]?.stringValue {
            case "text_delta":
                let s = d["text"]?.stringValue ?? ""
                blocks[i]!.text += s
                return s.isEmpty ? [] : [.textDelta(s)]
            case "input_json_delta":
                let s = d["partial_json"]?.stringValue ?? ""
                blocks[i]!.partialInput += s
                return s.isEmpty ? [] : [.toolInputDelta(id: blocks[i]!.json["id"]?.stringValue ?? "", partial: s)]
            case "thinking_delta": blocks[i]!.thinking += d["thinking"]?.stringValue ?? ""
            case "signature_delta": blocks[i]!.signature += d["signature"]?.stringValue ?? ""
            default: break
            }
            return []
        case "content_block_stop":
            guard let i = v["index"]?.intValue, let b = blocks[i], b.json["type"]?.stringValue == "tool_use" else { return [] }
            return [.toolUse(Self.toolUse(b))]
        case "message_delta":
            if let s = v["delta"]?["stop_reason"]?.stringValue { stopReason = LLMStop.Reason(s) }
            read(usage: v["usage"])
            return [.usage(usage)]
        case "message_stop":
            guard let stopReason else { throw LLMError(.badResponse, "停止理由が無い", requestID: requestID) }
            isFinished = true
            let all = order.compactMap { blocks[$0] }
            return [.stop(LLMStop(
                reason: stopReason, model: model, content: all.map { .raw(Self.finished($0)) },
                texts: all.filter { $0.json["type"]?.stringValue == "text" }.map(\.text),
                toolUses: all.filter { $0.json["type"]?.stringValue == "tool_use" }.map(Self.toolUse)))]
        case "error":
            var e = AnthropicProvider.error(v["error"], status: nil)
            e.requestID = requestID
            throw e
        default:
            return []  // ping と、これから増える事象
        }
    }

    private static func toolUse(_ b: Block) -> LLMToolUse {
        // 引数の無いツールでは、差分が空のまま終わることがある
        let raw = b.partialInput
        let input = raw.isEmpty ? (b.json["input"] ?? [:]) : (try? JSONValue(parsing: raw))
        return LLMToolUse(id: b.json["id"]?.stringValue ?? "", name: b.json["name"]?.stringValue ?? "", input: input?.objectValue == nil ? nil : input, rawInput: raw)
    }

    private static func finished(_ b: Block) -> JSONValue {
        var o = b.json
        switch o["type"]?.stringValue {
        case "text": o["text"] = .string(b.text)
        case "thinking":
            o["thinking"] = .string(b.thinking)
            o["signature"] = .string(b.signature)
        case "tool_use":
            let t = toolUse(b)
            o["input"] = t.input ?? ["INVALID_JSON": .string(t.rawInput)]
        default: break
        }
        return .object(o)
    }

    /// `message_delta` の値は累計。書いてある項目だけを置き換える。
    private mutating func read(usage v: JSONValue?) {
        guard let v else { return }
        if let n = v["input_tokens"]?.intValue { usage.input = n }
        if let n = v["output_tokens"]?.intValue { usage.output = n }
        if let n = v["cache_read_input_tokens"]?.intValue { usage.cacheRead = n }
        let five = v["cache_creation"]?["ephemeral_5m_input_tokens"]?.intValue, hour = v["cache_creation"]?["ephemeral_1h_input_tokens"]?.intValue
        if five != nil || hour != nil {
            usage.cacheWrite5m = five ?? 0
            usage.cacheWrite1h = hour ?? 0
        } else if let n = v["cache_creation_input_tokens"]?.intValue, n != usage.cacheWrite {
            // 内訳が無いときは、高い方（1 時間）で数える
            usage.cacheWrite5m = 0
            usage.cacheWrite1h = n
        }
    }
}
