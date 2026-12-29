import Foundation
import RSFormat
import RSLLM

/// 台本どおりに答える通信。受け取った要求も残す。実 API には触れない。
public final class MockTransport: HTTPTransport, @unchecked Sendable {
    public struct Reply: Sendable {
        public var status = 200
        public var headers: [String: String] = [:]
        public var chunks: [Data] = []
        /// 断片を出し切った後の終わり方
        public var ending: Ending = .finish
        public enum Ending: Sendable { case finish, fail(any Error), hang }
        public init(status: Int = 200, headers: [String: String] = [:], chunks: [Data] = [], ending: Ending = .finish) {
            self.status = status; self.headers = headers; self.chunks = chunks; self.ending = ending
        }

        public static func json(_ v: JSONValue, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, chunks: [try! v.serialized()])
        }
        public static func error(_ status: Int, _ type: String, code: String? = nil, headers: [String: String] = [:]) -> Reply {
            var e: JSONObject = ["type": .string(type), "message": "試験の誤り"]
            if let code { e["details"] = ["error_code": .string(code)] }
            return .json(["type": "error", "error": .object(e), "request_id": "req_1"], status: status, headers: headers)
        }
        /// SSE の本文を、`size` バイトずつに切って送る（0 なら 1 つにまとめる）
        public static func sse(_ text: String, size: Int = 0, ending: Ending = .finish) -> Reply {
            let bytes = Data(text.utf8)
            let chunks = size == 0 ? [bytes] : stride(from: 0, to: bytes.count, by: size).map { bytes[$0..<min($0 + size, bytes.count)] }
            return Reply(headers: ["request-id": "req_1"], chunks: chunks, ending: ending)
        }
        public static func message(_ m: Message, size: Int = 0) -> Reply { .sse(m.sse, size: size) }
    }

    /// 1 つの応答の中身。
    public struct Message: Sendable {
        public enum Block: Sendable {
            case text(String)
            case thinking(signature: String)
            case tool(id: String, name: String, input: String)
        }
        public var blocks: [Block]
        public var stop: String
        public var model: String
        public var usage: LLMUsage
        public init(_ blocks: [Block], stop: String = "end_turn", model: String = "claude-fable-5-2", usage: LLMUsage = LLMUsage(input: 100, output: 20)) {
            self.blocks = blocks; self.stop = stop; self.model = model; self.usage = usage
        }
        public static func text(_ s: String, stop: String = "end_turn", model: String = "claude-fable-5-2", usage: LLMUsage = LLMUsage(input: 100, output: 20)) -> Message {
            Message([.text(s)], stop: stop, model: model, usage: usage)
        }

        public var sse: String {
            var out = ""
            func event(_ name: String, _ v: JSONObject) {
                var o: JSONObject = ["type": .string(name)]
                o.appendMissing(from: v)
                out += "event: \(name)\ndata: \(String(decoding: try! JSONValue.object(o).serialized(), as: UTF8.self))\n\n"
            }
            let input: JSONObject = [
                "input_tokens": JSONValue(usage.input), "cache_read_input_tokens": JSONValue(usage.cacheRead), "cache_creation_input_tokens": JSONValue(usage.cacheWrite),
                "cache_creation": ["ephemeral_5m_input_tokens": JSONValue(usage.cacheWrite5m), "ephemeral_1h_input_tokens": JSONValue(usage.cacheWrite1h)],
                "output_tokens": 1,
            ]
            event("message_start", ["message": ["id": "msg_1", "type": "message", "role": "assistant", "content": [], "model": .string(model), "usage": .object(input)]])
            for (i, b) in blocks.enumerated() {
                let index = JSONValue(i)
                switch b {
                case .text(let s):
                    event("content_block_start", ["index": index, "content_block": ["type": "text", "text": ""]])
                    let half = s.index(s.startIndex, offsetBy: s.count / 2)
                    for part in [s[..<half], s[half...]] { event("content_block_delta", ["index": index, "delta": ["type": "text_delta", "text": .string(String(part))]]) }
                case .thinking(let signature):
                    event("content_block_start", ["index": index, "content_block": ["type": "thinking", "thinking": "", "signature": ""]])
                    event("content_block_delta", ["index": index, "delta": ["type": "signature_delta", "signature": .string(signature)]])
                case let .tool(id, name, input):
                    event("content_block_start", ["index": index, "content_block": ["type": "tool_use", "id": .string(id), "name": .string(name), "input": [:]]])
                    let half = input.index(input.startIndex, offsetBy: input.count / 2)
                    for part in [input[..<half], input[half...]] {
                        event("content_block_delta", ["index": index, "delta": ["type": "input_json_delta", "partial_json": .string(String(part))]])
                    }
                }
                event("content_block_stop", ["index": index])
                event("ping", [:])
            }
            event("message_delta", ["delta": ["stop_reason": .string(stop), "stop_sequence": nil], "usage": ["output_tokens": JSONValue(usage.output)]])
            event("message_stop", [:])
            return out
        }
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private var log: [HTTPRequest] = []
    /// トークン数の問い合わせに返す値。台本は消費しない
    private let tokens: @Sendable (JSONValue) -> Int

    /// 台本が尽きた後に、要求の本文を見て返事を決める
    private let respond: (@Sendable (JSONValue) -> Reply)?

    public init(_ replies: [Reply] = [], tokens: @escaping @Sendable (JSONValue) -> Int = { _ in 1_000 }, respond: (@Sendable (JSONValue) -> Reply)? = nil) {
        self.replies = replies; self.tokens = tokens; self.respond = respond
    }
    public convenience init(_ messages: [Message]) { self.init(messages.map { Reply.message($0) }) }

    public func add(_ reply: Reply) { lock.withLock { replies.append(reply) } }

    /// トークン数の問い合わせを除いた、受け取った要求
    public var requests: [HTTPRequest] { lock.withLock { log.filter { !$0.url.path.hasSuffix("count_tokens") } } }
    public var allRequests: [HTTPRequest] { lock.withLock { log } }
    /// `n` 番目の要求の本文
    public func body(_ n: Int) -> JSONValue { try! JSONValue(parsing: requests[n].body!) }
    public var remaining: Int { lock.withLock { replies.count } }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let reply: Reply? = lock.withLock {
            log.append(request)
            if request.url.path.hasSuffix("count_tokens") {
                return .json(["input_tokens": JSONValue(tokens(try! JSONValue(parsing: request.body!)))])
            }
            if replies.isEmpty { return respond.map { $0(request.body.flatMap { try? JSONValue(parsing: $0) } ?? nil) } }
            return replies.removeFirst()
        }
        guard let reply else { throw LLMError(.badResponse, "台本に無い要求: \(request)") }
        if case .fail(let e) = reply.ending, reply.chunks.isEmpty { throw e }
        let (stream, out) = AsyncThrowingStream<Data, any Error>.makeStream()
        for c in reply.chunks { out.yield(c) }
        switch reply.ending {
        case .finish: out.finish()
        case .fail(let e): out.finish(throwing: e)
        case .hang: break
        }
        return HTTPResponse(status: reply.status, headers: reply.headers, body: stream)
    }
}

extension LLMClient {
    /// モックにつないだ窓口。待ち時間は無い。
    public static func mock(
        _ transport: MockTransport, settings: LLMSettings = LLMSettings(), budget: Budget? = nil, refs: FileRefs = FileRefs(files: nil), fallback: Bool = true,
        stallTimeout: Double = 60, now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (Double) async throws -> Void = { _ in }
    ) -> LLMClient {
        var retry = RetryPolicy()
        retry.sleep = sleep
        retry.usesFallbackModels = fallback
        let provider = AnthropicProvider(transport: transport, key: APIKeySource { "test-key" }, stallTimeout: stallTimeout)
        return LLMClient(providers: ["anthropic": provider], settings: settings, budget: budget, refs: refs, retry: retry, now: now)
    }
}

/// メモリの中のファイル。
public actor MemoryFiles: SystemFiles {
    public private(set) var contents: [String: Data]
    public init(_ contents: [String: Data] = [:]) { self.contents = contents }
    public func set(_ path: String, _ data: Data) { contents[path] = data }
    public func text(_ path: String) -> String? { contents[path].map { String(decoding: $0, as: UTF8.self) } }

    public func read(_ path: String) -> Data? { contents[path] }
    public func write(_ path: String, _ data: Data, expectedHash: String?) throws {
        guard contents[path].map(Digest.sha256Hex) == expectedHash else { throw SystemFileError.conflict(path) }
        contents[path] = data
    }
    public func append(_ path: String, _ data: Data) { contents[path, default: Data()].append(data) }
    public func list(_ path: String) -> [String] {
        Set(contents.keys.filter { $0.hasPrefix(path + "/") }.map { String($0.dropFirst(path.count + 1).split(separator: "/")[0]) }).sorted()
    }
}
