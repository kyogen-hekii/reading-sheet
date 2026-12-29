import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

@Suite("Claude API のアダプタ")
struct AnthropicTests {
    private let simple = LLMRequest(role: "ask", model: "claude-fable-5-2", maxTokens: 100, messages: [.user("問い")])
    private func provider(_ t: MockTransport, stall: Double = 60) -> AnthropicProvider {
        AnthropicProvider(transport: t, key: APIKeySource { " secret-key\n" }, stallTimeout: stall)
    }
    /// 最後まで読んで、投げられた誤りを返す。
    private func failure(_ replies: [MockTransport.Reply], stall: Double = 60) async -> LLMError? {
        var last: LLMError?
        do {
            for try await e in provider(MockTransport(replies), stall: stall).stream(simple) { if case .error(let x) = e { last = x } }
            return nil
        } catch {
            #expect(last == error as? LLMError, "最後の事象と、投げる値は同じ")
            return error as? LLMError
        }
    }

    @Test func 要求の形() async throws {
        let t = MockTransport([.text("答え")])
        let r = LLMRequest(
            role: "ask.deep", model: "claude-fable-5-2", maxTokens: 4000, effort: "high", turnEffort: "max", tools: [.getFigure],
            system: [LLMSystemText("決まり"), LLMSystemText("本のカード", cache: .oneHour)],
            messages: [.user("前の問い"), .assistant("前の答え"), LLMMessage(.user, [.file(id: "file_1"), .image(LLMImage(data: Data([1, 2]), mime: "image/png", isReusable: false)), .text("問い")])],
            outputSchema: ["type": "object"])
        for try await _ in provider(t).stream(r) {}
        let http = t.requests[0]
        #expect(http.method == "POST" && http.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(http.header("x-api-key") == "secret-key")
        #expect(http.header("anthropic-version") == "2026-10-21")
        #expect(http.header("anthropic-beta") == "mid-conversation-output-config-2026-07-01")
        let expected: JSONValue = [
            "model": "claude-fable-5-2", "max_tokens": 4000, "stream": true,
            "output_config": ["effort": "high", "format": ["type": "json_schema", "schema": ["type": "object"]]],
            "tools": [["name": "get_figure", "description": .string(LLMTool.getFigure.description), "input_schema": LLMTool.getFigure.schema, "eager_input_streaming": true]],
            "system": [["type": "text", "text": "決まり"], ["type": "text", "text": "本のカード", "cache_control": ["type": "ephemeral", "ttl": "1h"]]],
            "messages": [
                ["role": "user", "content": [["type": "text", "text": "前の問い"]]],
                ["role": "assistant", "content": [["type": "text", "text": "前の答え"]]],
                ["role": "user", "content": [
                    ["type": "image", "source": ["type": "file", "file_id": "file_1"]],
                    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AQI="]], ["type": "text", "text": "問い"],
                ]],
                ["role": "system", "content": [], "output_config": ["effort": "max"]],
            ],
        ]
        #expect(t.body(0) == expected)
    }

    @Test func キーは表示に出ない() async throws {
        let request = try await provider(MockTransport()).request("POST", "v1/messages", body: Data("本文".utf8))
        let key = try #require(APIKey("secret-key"))
        for text in ["\(request)", String(reflecting: request), "\(key)", String(reflecting: key), "\([request])"] { #expect(!text.contains("secret")) }
        var dumped = ""
        dump(request, to: &dumped)
        dump(key, to: &dumped)
        #expect(!dumped.contains("secret"))
        #expect(APIKey("  ") == nil)

        let noKey = AnthropicProvider(transport: MockTransport(), key: APIKeySource { nil })
        await #expect(throws: LLMError(.missingKey, "API キーが設定されていない")) { try await noKey.countTokens(simple) }
    }

    @Test func 状態番号と種類() async {
        func kind(_ status: Int, _ type: String, code: String? = nil) async -> LLMError.Kind? { await failure([.error(status, type, code: code)])?.kind }
        #expect(await kind(400, "invalid_request_error") == .invalidRequest)
        #expect(await kind(401, "authentication_error") == .authentication)
        #expect(await kind(402, "billing_error") == .billing)
        #expect(await kind(404, "not_found_error") == .notFound)
        #expect(await kind(413, "request_too_large") == .tooLarge)
        #expect(await kind(429, "rate_limit_error") == .rateLimited)
        #expect(await kind(429, "rate_limit_error", code: "enforced_spend_limit_reached") == .spendLimit)
        #expect(await kind(500, "api_error") == .server)
        #expect(await kind(504, "timeout_error") == .server)
        #expect(await kind(529, "overloaded_error") == .overloaded)
        #expect(await failure([MockTransport.Reply(status: 502, chunks: [Data("<html>".utf8)])])?.kind == .server)

        let e = await failure([.error(429, "rate_limit_error", headers: ["Retry-After": "7", "X-Should-Retry": "false", "request-id": "req_9"])])
        #expect(e?.retryAfter == 7 && e?.isRetryable == false && e?.requestID == "req_9" && e?.status == 429)
    }

    @Test func 途中の誤りと切断() async {
        let begin = "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"model\":\"m\",\"usage\":{\"input_tokens\":1}}}\n\n"
        #expect(await failure([.sse(begin + "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n")])?.kind == .overloaded)
        // 200 のまま、誤りも出ずに閉じた
        #expect(await failure([.sse(begin)])?.kind == .connection)
        #expect(await failure([.sse(begin, ending: .fail(URLError(.networkConnectionLost)))])?.kind == .connection)
        #expect(await failure([MockTransport.Reply(ending: .fail(URLError(.notConnectedToInternet)))])?.kind == .offline)
        #expect(await failure([.sse(begin + "data: {壊れた\n\n")])?.kind == .badResponse)
    }

    @Test func 止まったら打ち切る() async {
        let start = ContinuousClock.now
        #expect(await failure([.sse("event: ping\ndata: {\"type\":\"ping\"}\n\n", ending: .hang)], stall: 0.2)?.kind == .stalled)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func 引数がJSONではないツール() async throws {
        let t = MockTransport([.init([.tool(id: "t1", name: "get_blocks", input: "{\"uris\":[\"a\""), .tool(id: "t2", name: "x", input: "")], stop: "tool_use")])
        var stop: LLMStop?
        for try await e in provider(t).stream(simple) { if case .stop(let s) = e { stop = s } }
        #expect(stop?.toolUses == [LLMToolUse(id: "t1", name: "get_blocks", input: nil, rawInput: "{\"uris\":[\"a\""), LLMToolUse(id: "t2", name: "x", input: [:], rawInput: "")])
    }

    @Test func トークン数とファイル() async throws {
        let t = MockTransport([.json(["id": "file_9", "type": "file", "size_bytes": 4, "expires_at": nil])], tokens: { _ in 321 })
        #expect(try await provider(t).countTokens(simple) == 321)
        let count = try JSONValue(parsing: t.allRequests[0].body!)
        #expect(count["max_tokens"] == nil && count["stream"] == nil && count["messages"] != nil)

        let up = try await provider(t).uploadFile(Data("PNG!".utf8), mime: "image/png", name: "a\"/b\r\n.png")
        #expect(up == UploadedFile(id: "file_9", bytes: 4))
        let r = t.requests[0], boundary = "rs-" + Digest.sha256Hex(Data("PNG!".utf8))
        #expect(r.url.path == "/v1/files" && r.header("content-type") == "multipart/form-data; boundary=\(boundary)" && r.header("anthropic-beta") == nil)
        #expect(String(decoding: r.body!, as: UTF8.self) ==
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a__b__.png\"\r\nContent-Type: image/png\r\n\r\nPNG!\r\n--\(boundary)--\r\n")
    }

    @Test func 画像のトークン数() {
        #expect(LLMImage.tokens(width: 1092, height: 728) == 1014)  // §6.5 の例
        #expect(LLMImage.tokens(width: 28, height: 29) == 2)
        #expect(LLMImage.tokens(width: 6000, height: 6000) == 4784)
        #expect(LLMImage.tokens(width: 0, height: 10) == 0)
    }

    /// 名前で読む。無ければ、キーが無いと分かる形で失敗する。
    @Test func 環境変数から読む() async throws {
        #expect(try await APIKeySource { "k" }.key().value == "k")
        let name = "RSLLM_TEST_KEY_\(UInt32.random(in: 0...UInt32.max))"
        await #expect(throws: LLMError.self) { try await APIKeySource.environment(name).key() }
        setenv(name, "from-env", 1)
        defer { unsetenv(name) }
        #expect(try await APIKeySource.environment(name).key().value == "from-env")
    }
}
