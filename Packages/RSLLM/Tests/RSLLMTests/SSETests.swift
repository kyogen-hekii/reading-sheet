import Foundation
import RSLLM
import RSLLMTestSupport
import Testing

@Suite("SSE の分割受信")
struct SSETests {
    private func parse(_ chunks: [Data]) -> [SSEEvent] {
        var p = SSEParser()
        return chunks.flatMap { p.push($0) }
    }

    @Test func どこで切っても同じ() {
        let text = "event: a\r\ndata: {\"t\":\"飽和蒸気圧 𠮷\"}\r\n\r\n: ping\n\nevent: b\ndata: 一行目\ndata: 二行目\n\ndata:空白なし\r\r"
        let whole = Data(text.utf8)
        let expected = [
            SSEEvent(name: "a", data: "{\"t\":\"飽和蒸気圧 𠮷\"}"), SSEEvent(name: "b", data: "一行目\n二行目"), SSEEvent(name: "message", data: "空白なし"),
        ]
        #expect(parse([whole]) == expected)
        for i in 0...whole.count { #expect(parse([whole[..<i], whole[i...]]) == expected, "\(i) バイト目") }
        #expect(parse(whole.map { Data([$0]) }) == expected)
    }

    @Test func 細かい決まり() {
        #expect(parse([Data([0xEF, 0xBB, 0xBF]) + Data("data: x\n\n".utf8)]) == [SSEEvent(name: "message", data: "x")])
        // 空行が来るまでは事象にしない。data の無い事象は捨てる
        #expect(parse([Data("event: a\ndata: x\n".utf8)]).isEmpty)
        #expect(parse([Data("event: a\n\ndata: y\nid: 3\nretry: 5\n\n".utf8)]) == [SSEEvent(name: "message", data: "y")])
    }

    /// 通信の断片が何バイトでも、組み立てた応答は同じになる。
    @Test(arguments: [0, 1, 2, 3, 7, 64]) func 応答の組み立て(size: Int) async throws {
        let message = MockTransport.Message(
            [.thinking(signature: "sig=="), .text("温度が一定なら、飽和蒸気圧も一定。"), .tool(id: "toolu_1", name: "search_book", input: "{\"query\":\"蒸気圧\",\"scope\":\"book\"}")],
            stop: "tool_use", usage: LLMUsage(input: 10, cacheRead: 20, cacheWrite5m: 3, cacheWrite1h: 4, output: 50))
        let provider = AnthropicProvider(transport: MockTransport([.message(message, size: size)]), key: APIKeySource { "k" })
        var text = "", input = "", uses: [LLMToolUse] = [], usage = LLMUsage(), stop: LLMStop?
        for try await e in provider.stream(LLMRequest(role: "ask", model: "claude-fable-5-2", maxTokens: 10, messages: [.user("問い")])) {
            switch e {
            case .textDelta(let s): text += s
            case .toolInputDelta(let id, let s): #expect(id == "toolu_1"); input += s
            case .toolUse(let u): uses.append(u)
            case .usage(let u): usage = u
            case .stop(let s): stop = s
            default: Issue.record("余分な事象 \(e)")
            }
        }
        #expect(text == "温度が一定なら、飽和蒸気圧も一定。")
        #expect(input == "{\"query\":\"蒸気圧\",\"scope\":\"book\"}")
        #expect(uses.map(\.input) == [["query": "蒸気圧", "scope": "book"]])
        #expect(usage == LLMUsage(input: 10, cacheRead: 20, cacheWrite5m: 3, cacheWrite1h: 4, output: 50))
        #expect(stop?.reason == .toolUse)
        // 会話の続きで返す中身は、思考の署名まで受け取ったまま
        #expect(stop?.content == [
            .raw(["type": "thinking", "thinking": "", "signature": "sig=="]), .raw(["type": "text", "text": "温度が一定なら、飽和蒸気圧も一定。"]),
            .raw(["type": "tool_use", "id": "toolu_1", "name": "search_book", "input": ["query": "蒸気圧", "scope": "book"]]),
        ])
    }
}
