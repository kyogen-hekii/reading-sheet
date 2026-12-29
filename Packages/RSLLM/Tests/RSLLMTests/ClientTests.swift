import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

/// 待った秒数を覚える。
actor Waits {
    private(set) var list: [Double] = []
    func add(_ s: Double) { list.append(s) }
}

actor MemoryLog: ExchangeSink {
    private(set) var list: [Exchange] = []
    func append(_ e: Exchange) { list.append(e) }
}

@Suite("再試行・予備のモデル・ファイル")
struct ClientTests {
    private let request = LLMRequest(role: "ask", model: "claude-fable-5-2", maxTokens: 100, messages: [.user("問い")])
    private func collect(_ client: LLMClient, _ r: LLMRequest) async -> (events: [LLMEvent], error: LLMError?) {
        var events: [LLMEvent] = []
        do {
            for try await e in client.stream(r) { events.append(e) }
            return (events, nil)
        } catch { return (events, error as? LLMError) }
    }
    private func text(_ events: [LLMEvent]) -> String {
        events.reduce(into: "") { out, e in
            if case .textDelta(let s) = e { out += s }
            if case .restarted = e { out = "" }
        }
    }

    @Test func 混雑なら待って送り直す() async {
        let waits = Waits()
        let t = MockTransport([.error(529, "overloaded_error"), .error(429, "rate_limit_error", headers: ["retry-after": "9"]), .error(500, "api_error"), .message(.text("答え"))])
        let (events, error) = await collect(.mock(t, sleep: { await waits.add($0) }), request)
        #expect(error == nil && text(events) == "答え")
        #expect(await waits.list == [1, 9, 4])  // 指数で延ばし、長く待つように言われたら従う
        #expect((0..<4).allSatisfy { t.body($0)["model"] == "claude-fable-5-2" })
    }

    @Test func だめなら予備のモデル() async throws {
        let busy = Array(repeating: MockTransport.Reply.error(529, "overloaded_error"), count: 4)
        let t = MockTransport(busy + [.message(.text("予備の答え", model: "claude-opus-5-5"))])
        let (events, error) = await collect(.mock(t), request)
        #expect(error == nil && text(events) == "予備の答え")
        #expect(t.requests.count == 5 && t.body(4)["model"] == "claude-opus-5-5")
        #expect(events.contains { if case .restarted("claude-opus-5-5", _) = $0 { true } else { false } })

        // 設定で切れる
        let off = MockTransport(busy)
        #expect(await collect(.mock(off, fallback: false), request).error?.kind == .overloaded)
        #expect(off.requests.count == 4)
        // 予備の無い役割
        var akapen = request
        akapen.role = "akapen"
        #expect(await collect(.mock(MockTransport(busy)), akapen).error?.kind == .overloaded)
    }

    @Test func 直らないものは送り直さない() async {
        let cases: [(MockTransport.Reply, LLMError.Kind?)] = [
            (.error(400, "invalid_request_error"), .invalidRequest), (.error(401, "authentication_error"), .authentication),
            (.error(429, "rate_limit_error", code: "enforced_spend_limit_reached"), .spendLimit), (.init(ending: .fail(URLError(.notConnectedToInternet))), .offline),
            (.message(.text("", stop: "refusal")), nil),
        ]
        for (reply, kind) in cases {
            let t = MockTransport([reply])
            #expect(await collect(.mock(t), request).error?.kind == kind)
            #expect(t.requests.count == 1)
        }
    }

    /// 途中で切れたときは 1 回だけ。やり直しが分かるように `restarted` を挟む。
    @Test func 切れたら一回だけ作り直す() async {
        let cut = MockTransport.Reply.sse(String(MockTransport.Message.text("途中まで").sse.prefix(500)))
        let t = MockTransport([cut, .message(.text("全部"))])
        let (events, error) = await collect(.mock(t), request)
        #expect(error == nil && text(events) == "全部")
        #expect(await collect(.mock(MockTransport([cut, cut]), fallback: false), request).error?.kind == .connection)
    }

    @Test func 画像は一度だけ上げる() async throws {
        let files = MemoryFiles()
        let figure = LLMImage(data: Data("図".utf8), mime: "image/png", isReusable: true), drawing = LLMImage(data: Data("手書き".utf8), mime: "image/png", isReusable: false)
        var r = request
        r.messages = [LLMMessage(.user, [.image(figure), .image(drawing), .text("これは")])]
        let t = MockTransport([.json(["id": "file_1"]), .message(.text("a")), .message(.text("b"))])
        let client = LLMClient.mock(t, refs: FileRefs(files: files))
        _ = await collect(client, r)
        #expect(t.requests[0].url.path == "/v1/files" && t.requests.count == 2)
        let content = try #require(t.body(1)["messages"]?.arrayValue?[0]["content"]?.arrayValue)
        #expect(content[0]["source"] == ["type": "file", "file_id": "file_1"])
        #expect(content[1]["source"]?["type"] == "base64")  // 1 回きりの画像は、提供者の側に残さない
        // 作り直した窓口でも、files.json から引ける
        let again = LLMClient.mock(t, refs: FileRefs(files: files))
        _ = await collect(again, r)
        #expect(t.requests.count == 3)
        let saved = try JSONValue(parsing: try #require(await files.read("_system/llm/files.json")))
        #expect(saved["files"]?[figure.sha256]?["file_id"] == "file_1")
    }

    @Test func 上げられない画像は中身を送る() async throws {
        var r = request
        r.messages = [LLMMessage(.user, [.image(LLMImage(data: Data("図".utf8), mime: "image/png", isReusable: true)), .text("これは")])]
        let refused = MockTransport([.error(403, "permission_error"), .message(.text("a"))])
        #expect(await collect(.mock(refused), r).error == nil)
        #expect(refused.body(1)["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]["source"]?["type"] == "base64")

        // 上げてあったものが消えていた
        let refs = FileRefs(files: nil)
        try await refs.remember(Digest.sha256Hex(Data("図".utf8)), .init(id: "file_old", mime: "image/png", bytes: 3))
        let gone = MockTransport([.error(404, "not_found_error"), .message(.text("b"))])
        #expect(await collect(.mock(gone, refs: refs), r).error == nil)
        #expect(gone.body(1)["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]["source"]?["type"] == "base64")
        #expect(try await refs.ref(Digest.sha256Hex(Data("図".utf8))) == nil)
    }

    @Test func 呼び出しの記録() async throws {
        let log = MemoryLog(), t = MockTransport([.error(529, "overloaded_error"), .message(.text("答え", usage: LLMUsage(input: 1000, output: 100)))])
        let client = LLMClient.mock(t)
        let call = try LLMCall(client, role: "ask", prompt: "ask@1", options: LLMCallOptions(scope: BudgetScope(bookID: "b1"), log: log))
        let stop = try await call.send(request)
        await call.finish(stop: stop.reason.name, summary: .init(q: "問い"), oid: "o1", chars: 2)
        let e = try #require(await log.list.first)
        #expect(e.usage == LLMUsage(input: 1000, output: 100) && abs(e.costUSD! - 0.012) < 1e-9 && e.bookID == "b1" && e.latency.ttft != nil && e.stop == "end_turn")
        #expect(abs(await client.budget.total(.book, bookID: "b1") - 0.012) < 1e-9)
        // 書いたログを読み直しても、2 度数えない
        await client.load(await log.list)
        #expect(abs(await client.budget.total(.book, bookID: "b1") - 0.012) < 1e-9)
    }

    @Test func 予算を超えたら送らない() async throws {
        // 1 回の問いで $0.8 の入力
        let t = MockTransport([.message(.text("答え"))], tokens: { _ in 100_000 })
        let client = LLMClient.mock(t)
        let call = try LLMCall(client, role: "ask", prompt: nil, options: LLMCallOptions())
        await #expect(throws: BudgetStop.self) { try await call.send(request) }
        #expect(t.requests.isEmpty)
        #expect(await client.budget.total(.day) == 0)

        let asked = Counter()
        let ok = try LLMCall(client, role: "ask", prompt: nil, options: LLMCallOptions(confirm: { e in
            #expect(e.limits == [.ask])
            await asked.add()
            return true
        }))
        _ = try await ok.send(request)
        #expect(t.requests.count == 1)
        #expect(await asked.value == 1)
    }
}

@Suite("構造化出力のジョブ")
struct JobTests {
    private let job = LLMJob(role: "mindmap", prompt: "mindmap@1", system: [LLMSystemText("決まり")], content: [.text("材料")], schema: ["type": "object"])
    private func read(_ v: JSONValue) throws -> Int {
        guard let n = v["n"]?.intValue, n > 0 else { throw JobFailure(issues: ["n は 1 以上", "形が違う"]) }
        return n
    }

    @Test func 一回で通る() async throws {
        let t = MockTransport([MockTransport.Message([.text("考え中"), .text("{\"n\":3}")])])
        let (n, e) = try await LLMClient.mock(t).run(job, options: LLMCallOptions(), read: read)
        #expect(n == 3 && e.role == "mindmap" && e.prompt == "mindmap@1")
        #expect(t.body(0)["output_config"]?["format"] == ["type": "json_schema", "schema": ["type": "object"]])
    }

    /// 検証に落ちたら、問題の一覧を付けて 1 回だけやり直す。前のターンは思考の署名まで含めてそのまま返す。
    @Test func 問題を付けてやり直す() async throws {
        let log = MemoryLog()
        let t = MockTransport([MockTransport.Message([.thinking(signature: "s1"), .text("{\"n\":0}")]), .text("{\"n\":5}")])
        let (n, e) = try await LLMClient.mock(t).run(job, options: LLMCallOptions(log: log), read: read)
        #expect(n == 5 && e.usage == LLMUsage(input: 200, output: 40))
        let messages = try #require(t.body(1)["messages"]?.arrayValue)
        #expect(messages.count == 3 && messages[0] == t.body(0)["messages"]?.arrayValue?[0])
        #expect(messages[1]["content"]?.arrayValue?[0] == ["type": "thinking", "thinking": "", "signature": "s1"])
        #expect(messages[2]["content"]?.arrayValue?[0]["text"]?.stringValue?.hasSuffix("- n は 1 以上\n- 形が違う") == true)
        #expect(t.body(1)["system"] == t.body(0)["system"])
        #expect(await log.list.count == 1)  // 2 回送っても 1 行
    }

    @Test func 二回だめなら失敗() async throws {
        let log = MemoryLog(), t = MockTransport([.text("{\"n\":0}"), .text("JSON ではない"), .text("{\"n\":1}")])
        await #expect(throws: JobFailure(issues: ["出力が JSON として読めない"])) { try await LLMClient.mock(t).run(job, options: LLMCallOptions(log: log), read: read) }
        #expect(t.remaining == 1)
        #expect(await log.list.map(\.stop) == ["error:invalidOutput"])
    }

    @Test func 停止理由を見る() async throws {
        for (stop, kind) in [("max_tokens", LLMError.Kind.outputLimit), ("refusal", .refusal), ("model_context_window_exceeded", .contextLimit)] {
            let t = MockTransport([.text("{\"n\":1}", stop: stop)])
            let e = await #expect(throws: LLMError.self) { try await LLMClient.mock(t).run(job, options: LLMCallOptions(), read: read) }
            #expect(e?.kind == kind)
        }
        // スキーマに落ちた応答は会話に残さず、同じ要求を送り直す
        let t = MockTransport([.text("{", stop: "schema_enforcement_failed"), .text("{\"n\":2}")])
        #expect(try await LLMClient.mock(t).run(job, options: LLMCallOptions(), read: read).value == 2)
        #expect(t.body(0) == t.body(1))
    }
}
