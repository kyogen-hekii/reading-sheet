import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

@Suite("一括とジョブファイル")
struct BatchTests {
    private func job() -> LLMJob { LLMJob(role: "typeset", prompt: "typeset@1", system: [LLMSystemText("決まり", cache: .oneHour)], content: [.text("材料")], schema: ["type": "object"]) }
    private func make(_ t: MockTransport, _ files: MemoryFiles, budget: Budget? = nil) -> (BatchJobs, LLMClient) {
        let client = LLMClient.mock(t, budget: budget)
        return (BatchJobs(client: client, provider: AnthropicProvider(transport: t, key: APIKeySource { "k" }), files: files), client)
    }

    @Test func 送って取りに行く() async throws {
        let files = MemoryFiles(), log = MemoryLog()
        let t = MockTransport([.json(["id": "msgbatch_1", "processing_status": "in_progress"]), .json(["id": "msgbatch_1", "processing_status": "in_progress"])], tokens: { _ in 45_000 })
        let (jobs, client) = make(t, files)
        let record = try await jobs.submit([.init(sheetID: "s1", rid: "r-ch01", job: job()), .init(sheetID: "s1", rid: "r-ch02", job: job())], options: LLMCallOptions(scope: BudgetScope(bookID: "b1")))
        #expect(record.batchID == "msgbatch_1" && record.items.map(\.rid) == ["r-ch01", "r-ch02"])
        let sent = try #require(t.body(0)["requests"]?.arrayValue)
        #expect(sent.map { $0["custom_id"]?.stringValue } == record.items.map(\.id))
        #expect(sent[0]["params"]?["stream"] == nil && sent[0]["params"]?["output_config"]?["format"] != nil)
        let held = await client.budget.total(.day)
        #expect(held > 0 && abs(held - record.items.reduce(0) { $0 + $1.estimateUSD }) < 1e-9)
        #expect(try await jobs.collect(record, log: log) == nil)  // まだ終わっていない

        // 起動し直しても、記録から取り置きが戻る
        let (again, restarted) = make(t, files)
        #expect(try await again.pending() == [record])
        #expect(abs(await restarted.budget.total(.day) - held) < 1e-9)

        t.add(.json(["id": "msgbatch_1", "processing_status": "ended"]))
        func line(_ id: String, _ result: JSONValue) -> Data { try! JSONValue.object(["custom_id": .string(id), "result": result]).serialized() + Data([0x0A]) }
        // 結果は送った順とは限らない
        t.add(.init(chunks: [
            line(record.items[1].id, ["type": "errored", "error": ["type": "error", "error": ["type": "overloaded_error", "message": "x"]]]),
            line(record.items[0].id, ["type": "succeeded", "message": ["model": "claude-fable-5-2", "stop_reason": "end_turn", "content": [["type": "text", "text": "{\"ok\":true}"]], "usage": ["input_tokens": 45_000, "output_tokens": 16_000]]]),
        ]))
        let out = try #require(try await again.collect(record, log: log))
        #expect(try out[0].result.get() == ["ok": true] && out[0].item.rid == "r-ch01")
        #expect(throws: LLMError.self) { try out[1].result.get() }
        #expect(abs(await restarted.budget.total(.book, bookID: "b1") - 0.5) < 1e-9)  // 半額の実費に置き換わる
        #expect(await log.list.map(\.isBatch) == [true])
        #expect(try await again.pending().isEmpty)
    }

    @Test func 予算と失敗() async throws {
        let t = MockTransport([.error(500, "api_error")], tokens: { _ in 45_000 }), files = MemoryFiles()
        let (jobs, client) = make(t, files)
        let one = BatchJobs.Request(sheetID: "s1", rid: "r", job: job())
        await #expect(throws: LLMError.self) { try await jobs.submit([one], options: LLMCallOptions()) }
        #expect(await client.budget.total(.day) == 0)  // 送れなければ取り置きを戻す

        // 決まりの分（キャッシュの区切りまで）が 3,000
        let (many, _) = make(MockTransport([], tokens: { $0["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]["text"] == "。" ? 3_000 : 45_000 }), files)
        let list = Array(repeating: one, count: 31)
        #expect(abs(try await many.estimate(list).projectedUSD - 31 * 0.512) < 1e-6)
        await #expect(throws: BudgetStop.self) { try await many.submit(list, options: LLMCallOptions()) }
        #expect(await files.contents.isEmpty)
    }

    @Test func 実行役へのジョブ() async throws {
        let files = MemoryFiles(), jobs = AgentJobs(files: files)
        let id = try await jobs.submit(role: "typeset", request: ["scope": "r-ch03"], prompt: "typeset@4", sheetID: "s1", rid: "r-ch03")
        let v = try JSONValue(parsing: try #require(await files.read("_system/jobs/inbox/\(id).json")))
        #expect(v["job_id"]?.stringValue == id && v["role"] == "typeset" && v["prompt"] == "typeset@4" && v["budget_usd"]?.isNull == true)
        await #expect(throws: LLMError.self) { try await jobs.submit(role: "ask", request: [:], prompt: "", sheetID: "s1", rid: nil) }

        #expect(try await jobs.result(id) == nil)
        await files.set("_system/jobs/out/\(id).json", Data("{\"job_id\":".utf8))  // 同期の途中
        #expect(try await jobs.result(id) == nil)
        await files.set("_system/jobs/out/\(id).json", try JSONValue.object(["job_id": .string(id), "status": "done", "result": ["a": 1], "engine": "agent_session"]).serialized())
        #expect(try await jobs.result(id) == .success(["a": 1]))
        await files.set("_system/jobs/out/\(id).json", try JSONValue.object(["job_id": .string(id), "status": "error", "error": "だめ"]).serialized())
        #expect(try await jobs.result(id) == .failure(LLMError(.server, "だめ")))
    }
}
