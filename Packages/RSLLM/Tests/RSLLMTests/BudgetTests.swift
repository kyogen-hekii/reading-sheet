import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

@Suite("予算ガード")
struct BudgetTests {
    private static let zone = TimeZone(identifier: "Asia/Tokyo")!
    private static let noon = Date(timeIntervalSince1970: 1_798_686_000)  // 2026-12-31 12:00 JST
    private func budget(_ deny: Bool = false, now: Date = Self.noon) -> Budget {
        var limits = BudgetLimits.standard
        if deny { limits.onExceed = .deny }
        return Budget(limits: limits, timeZone: Self.zone, now: { now })
    }
    private func spent(_ usd: Double, _ at: String, book: String? = nil, xid: String = Exchange.newID()) -> Exchange {
        Exchange(xid: xid, role: "ask", model: "claude-fable-5-2", prompt: nil, at: at, bookID: book, request: .init(), stop: "end_turn", chars: 1, usage: LLMUsage(output: 10), costUSD: usd, latency: .init(total: 1))
    }
    private func limits(_ d: BudgetDecision) -> [BudgetLimit] {
        switch d {
        case .allow: return []
        case .confirm(let e), .deny(let e): return e.items.map(\.limit)
        }
    }

    @Test func 一回ごとの上限() async {
        let b = budget(), s = BudgetScope(bookID: "b0042")
        #expect(await b.check("ask", estimateUSD: 0.50, scope: s) == .allow)
        #expect(limits(await b.check("ask", estimateUSD: 0.51, scope: s)) == [.ask])
        for role in ["ask.deep", "conclude", "flow_edit"] { #expect(limits(await b.check(role, estimateUSD: 0.51, scope: s)) == [.ask]) }
        for role in ["typeset", "akapen", "commentary", "mindmap", "pattern_extract", "nominate"] {
            #expect(await b.check(role, estimateUSD: 3.00, scope: s) == .allow)
            #expect(limits(await b.check(role, estimateUSD: 3.01, scope: s)) == [.regionJob])
        }
        // ツールの往復は、もう使った分と合わせて比べる
        #expect(limits(await b.check("ask", estimateUSD: 0.30, spentUSD: 0.25, scope: s)) == [.ask])
        guard case .confirm(let e) = await b.check("ask", estimateUSD: 0.81, scope: s) else { Issue.record("確認が出ない"); return }
        #expect(e.message == "見込み $0.81。1 回の問いの上限 $0.50 を超えて $0.81 になる")
    }

    @Test func 日と月と本の合計() async {
        let b = budget()
        await b.load([
            spent(19, "2026-12-31T09:00:00+09:00", book: "b1"), spent(50, "2026-12-02T09:00:00+09:00", book: "b2"), spent(40, "2026-11-30T09:00:00+09:00", book: "b1"),
        ])
        #expect(await b.total(.day) == 19)
        #expect(await b.total(.month) == 69)
        #expect(await b.total(.book, bookID: "b1") == 59)
        #expect(await b.check("typeset", estimateUSD: 1, scope: BudgetScope(bookID: "b1")) == .allow)
        #expect(limits(await b.check("typeset", estimateUSD: 1.01, scope: BudgetScope(bookID: "b1"))) == [.day, .book])
        await b.load([spent(80, "2026-12-05T09:00:00+09:00")])
        #expect(limits(await b.check("typeset", estimateUSD: 2, scope: BudgetScope(bookID: "b2"))) == [.day, .month])
    }

    @Test func 同じログを二度数えない() async {
        let b = budget(), e = spent(3, "2026-12-31T09:00:00+09:00", book: "b1", xid: "x-1")
        await b.load([e])
        await b.load([e])
        #expect(await b.total(.day) == 3)
        // 行に book_id が無ければ、ログのあるシートの本に数える
        await b.load([spent(2, "2026-12-31T09:00:00+09:00")], bookID: "b9")
        #expect(await b.total(.book, bookID: "b9") == 2)
    }

    /// 見込み額を見せて始めたものは、1 回ごとの上限をもう一度聞かない。日・本・月は聞く（§6.10「確認は 1 回だけ」）。
    @Test func 確認は一回だけ() async {
        let b = budget(), chip = BudgetScope(bookID: "b1", confirmed: BudgetScope.shownEstimate)
        #expect(await b.check("typeset", estimateUSD: 9, scope: chip) == .allow)
        #expect(limits(await b.check("typeset", estimateUSD: 21, scope: chip)) == [.day])
        // 自動で始まるものは、どの上限でも確認になる
        #expect(limits(await b.check("typeset", estimateUSD: 9, scope: BudgetScope(bookID: "b1"))) == [.regionJob])
    }

    @Test func まとめた清書() async {
        let b = budget(), auto = BudgetScope(bookID: "b1")
        // 通常の API は 15 章まで、Batch は 30 章まで（§6.10）
        #expect(await b.check(BulkEstimate(estimates: Array(repeating: 1, count: 15)), scope: auto) == .allow)
        #expect(limits(await b.check(BulkEstimate(estimates: Array(repeating: 1, count: 16)), scope: auto)) == [.sheetJob])
        #expect(await b.check(BulkEstimate(estimates: Array(repeating: 0.5, count: 30)), scope: auto) == .allow)
        #expect(limits(await b.check(BulkEstimate(estimates: Array(repeating: 0.5, count: 31)), scope: auto)) == [.sheetJob])
        #expect(limits(await b.check(BulkEstimate(estimates: [1, 3.5, 1]), scope: auto)) == [.regionJob])
        #expect(await b.check(BulkEstimate(estimates: Array(repeating: 1, count: 16)), scope: BudgetScope(confirmed: BudgetScope.shownEstimate)) == .allow)
    }

    @Test func まとめた清書と使った額() async {
        let b = budget(), auto = BudgetScope(bookID: "b1")
        var bulk = BulkEstimate(estimates: Array(repeating: 1, count: 12), confirmedUSD: 12)
        await b.settle(await b.hold(8, bookID: "b1"), usd: 8)
        #expect(await b.check(bulk, scope: auto) == .allow)
        // 1 つずつも合計も上限の内だが、今日もう使った分を足すと超える
        let r = await b.hold(1, bookID: "b1")
        guard case .confirm(let e) = await b.check(bulk, scope: auto) else { Issue.record("止まらない"); return }
        #expect(e.items.map(\.limit) == [.day] && abs(e.items[0].projected! - 21) < 1e-9)
        // 済んだ分は、使った額のほうで数える。残りにもう一度は足さない
        await b.settle(r, usd: 1)
        bulk.finish(1)
        #expect(await b.check(bulk, scope: auto) == .allow)
        // 本と月の上限も同じように比べる
        await b.hold(41, bookID: "b1", day: "2026-12-30")
        #expect(limits(await b.check(bulk, scope: auto)) == [.book])
        await b.hold(95, bookID: "b2", day: "2026-12-30")
        #expect(limits(await b.check(bulk, scope: auto)) == [.book, .month])
        #expect(limits(await b.check(bulk, scope: BudgetScope(bookID: "b2"))) == [.book, .month])
    }

    @Test func 途中の見直し() async {
        let b = budget()
        var bulk = BulkEstimate(estimates: Array(repeating: 1, count: 12), confirmedUSD: 12)
        bulk.finish(1.2)
        #expect(abs(bulk.projectedUSD - 14.4) < 1e-9)
        #expect(await b.check(bulk, scope: BudgetScope(confirmed: BudgetScope.shownEstimate)) == .allow)
        bulk.finish(1.6)
        // 実費の割合（1.4 倍）で残りを見直すと 16.8。見せた額も上限も超えるので、止めて確かめる
        guard case .confirm(let e) = await b.check(bulk, scope: BudgetScope(confirmed: BudgetScope.shownEstimate)) else { Issue.record("止まらない"); return }
        #expect(e.items.map(\.limit) == [.sheetJob] && abs(e.items[0].projected! - 16.8) < 1e-9)
        // 始めに $18 と見せて始めていれば続ける
        bulk.confirmedUSD = 18
        #expect(await b.check(bulk, scope: BudgetScope(confirmed: BudgetScope.shownEstimate)) == .allow)
    }

    @Test func 取り置き() async {
        let b = budget(), s = BudgetScope(bookID: "b1", confirmed: BudgetScope.shownEstimate)
        guard case .allowed(let r) = await b.reserve("typeset", estimateUSD: 15, scope: s) else { Issue.record("取り置けない"); return }
        #expect(await b.total(.day) == 15)
        #expect(await b.total(.month) == 15)
        #expect(await b.total(.book, bookID: "b1") == 15)
        guard case .confirm = await b.reserve("typeset", estimateUSD: 6, scope: s) else { Issue.record("同時に送った分を数えていない"); return }
        await b.settle(r, usd: 2)
        #expect(await b.total(.day) == 2)
        await b.settle(r, usd: 2)  // 2 度目は何もしない
        #expect(await b.total(.day) == 2)
        guard case .allowed(let q) = await b.reserve("typeset", estimateUSD: 6, scope: s) else { Issue.record("戻っていない"); return }
        await b.settle(q, usd: nil)
        #expect(await b.total(.book, bookID: "b1") == 2)
        // Batch は送った日に数える
        let old = await b.hold(5, bookID: nil, day: "2026-12-30")
        #expect(await b.total(.day) == 2)
        #expect(await b.total(.month) == 7)
        await b.settle(old, usd: 4)
        #expect(await b.total(.day) == 2)
        #expect(await b.total(.month) == 6)
    }

    @Test func 禁止と単価不明と必ず確認() async {
        let b = budget(true)
        guard case .deny = await b.check("ask", estimateUSD: 1, scope: BudgetScope()) else { Issue.record("止まらない"); return }
        // 単価の分からないモデルは、黙って通さない
        #expect(limits(await b.check("ask", estimateUSD: nil, scope: BudgetScope())) == [.unpriced])
        guard case .confirm = await b.check("ask", estimateUSD: 0.1, scope: BudgetScope(alwaysConfirm: true)) else { Issue.record("確認が出ない"); return }
    }

    @Test func 実費の記録() async throws {
        let b = budget()
        let usd = try #require(await b.record(LLMUsage(input: 1_000_000), model: "claude-fable-5-2", role: "ask", bookID: "b1"))
        #expect(usd == 8)
        #expect(await b.total(.book, bookID: "b1") == 8)
        #expect(await b.record(LLMUsage(input: 1), model: "?", role: "ask", bookID: nil) == nil)
    }

    @Test func 交換ログの形() throws {
        let e = Exchange(
            xid: "x-7Q2M", role: "ask", model: "claude-fable-5-2", prompt: "ask@3", at: "2026-12-30T09:16:05+09:00", bookID: nil,
            request: .init(target: ["kocr://b0042/fig/f0041-1"], ctx: ["kocr://b0042/ch/ch03"], images: ["sha256:ab"], q: "これなんだっけ", tiers: ["T0", "T1", "T2"]),
            stop: "end_turn", oid: "9d21", chars: 584, usage: LLMUsage(input: 5312, cacheRead: 37011, output: 702), costUSD: 0.0779782,
            latency: .init(sttFinal: 420, ttft: 1840, total: 9100))
        let expected: JSONValue = [
            "xid": "x-7Q2M", "role": "ask", "model": "claude-fable-5-2", "prompt": "ask@3", "at": "2026-12-30T09:16:05+09:00",
            "req": ["target": ["kocr://b0042/fig/f0041-1"], "ctx": ["kocr://b0042/ch/ch03"], "images": ["sha256:ab"], "q": "これなんだっけ", "tiers": ["T0", "T1", "T2"]],
            "res": ["stop": "end_turn", "oid": "9d21", "chars": 584], "usage": ["input": 5312, "cache_read": 37011, "cache_write": 0, "output": 702],
            "cost_usd": 0.077978, "latency_ms": ["stt_final": 420, "ttft": 1840, "total": 9100],
        ]
        #expect(e.json == expected)
        var back = e
        back.costUSD = 0.077978
        let (list, skipped) = Exchange.readLines(try e.line() + Data("{\"書きかけ".utf8))
        #expect(list == [back] && skipped == 1)

        var five = e
        five.usage = LLMUsage(cacheWrite5m: 10, cacheWrite1h: 5)
        #expect(try Exchange(json: five.json).usage == five.usage)
    }

    @Test func 見込みはキャッシュを分けて数える() async throws {
        let clock = Clock(Self.noon)
        let e = Estimator(now: { clock.now })
        func request(_ pack: String) -> LLMRequest {
            LLMRequest(role: "ask", model: "claude-fable-5-2", maxTokens: 4000, system: [LLMSystemText("決まり"), LLMSystemText("カード", cache: .oneHour), LLMSystemText(pack, cache: .oneHour)], messages: [.user("問い")])
        }
        let calls = Counter()
        let count: @Sendable (LLMRequest) async throws -> Int = { r in
            await calls.add()
            if r.messages == [.user("。")] { return r.system.count == 2 ? 7_000 : 44_000 }
            return 49_300
        }
        #expect(try await e.estimate(request("章1"), count: count) == LLMUsage(input: 5_300, cacheWrite1h: 44_000, output: 1_600))
        #expect(await calls.value == 3)
        await e.sent(request("章1"))
        #expect(try await e.estimate(request("章1"), count: count) == LLMUsage(input: 5_300, cacheRead: 44_000, output: 1_600))
        #expect(await calls.value == 4)  // 接頭辞は数え直さない
        // 章が変わっても、本のカードまでは読める
        #expect(try await e.estimate(request("章2"), count: count) == LLMUsage(input: 5_300, cacheRead: 7_000, cacheWrite1h: 37_000, output: 1_600))
        clock.advance(3601)
        #expect(try await e.estimate(request("章1"), count: count).cacheRead == 0)

        // 出力は実績の平均。失敗したものは入れない
        var a = spent(0, "2026-12-31T09:00:00+09:00"), c = a, failed = a
        a.usage.output = 1000
        c.xid = "x-c"
        c.usage.output = 3000
        failed.xid = "x-f"
        failed.stop = "error:server"
        failed.usage.output = 9
        await e.learn([a, c, failed, a])
        #expect(await e.output("ask") == 2000)
        #expect(await e.output("typeset") == 16_000)
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: Date
    init(_ t: Date) { time = t }
    var now: Date { lock.withLock { time } }
    func advance(_ s: Double) { lock.withLock { time += s } }
}
actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
