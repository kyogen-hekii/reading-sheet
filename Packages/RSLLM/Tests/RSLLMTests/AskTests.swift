import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

/// op を再生しながら受け取るシート。
actor FakeSheet: AskSheet {
    private var author = OpAuthor(clock: HLC(device: "ipad-3fa1c2d0"), session: "20261230T091203-k3x9")
    private(set) var ops: [Op] = []
    private(set) var state = SheetState()

    func beginGroup(automatic: Bool) -> String { automatic ? author.beginAutomaticGroup() : author.beginGroup() }
    func append(_ bodies: [OpBody], group: String, lap: Int?) {
        let new = bodies.map { author.op($0, grp: group, lap: lap) }
        ops += new
        state.merge(new)
    }
    func apply(_ body: OpBody) { append([body], group: beginGroup(automatic: false), lap: nil) }
    func card(_ oid: UUID) -> AskCard? { state.object(oid).flatMap(AskCard.init) }
    func props(_ oid: UUID) -> JSONObject? { state.object(oid)?.props }
}

struct FakeContext: ContextProvider {
    var tools: [LLMTool] = [.getFigure, .getBlocks, .searchBook]
    var failure: (any Error)?
    let calls = Waits()
    func context(target: [AskTarget], question: AskQuestion, depth: AskDepth) async throws -> AskContext {
        if let failure { throw failure }
        return AskContext(card: "本のカード", pack: "章の本文", detail: ["lap": 2], images: [LLMImage(data: Data("描画".utf8), mime: "image/png", isReusable: false)], ctx: ["kocr://b0042/ch/ch03"], tiers: ["T0", "T1", "T2"])
    }
    func runTool(_ name: String, _ input: JSONValue) async throws -> [LLMContent] {
        await calls.add(1)
        if name == "get_figure" { throw SystemFileError.unsafePath("図が無い") }
        return [.text("結果: \(input["query"]?.stringValue ?? "")")]
    }
}

@Suite("問いのループ")
struct AskTests {
    private let target = [AskTarget(kind: "figure", ref: "kocr://b0042/fig/f0041-1")]
    private let place = AskPlacement(
        rid: "r-ch03", anchor: Anchor(.region(rid: "r-ch03", band: nil, x: 28, y: 640, eid: nil)), size: [539, 0], z: "a1", lap: 2, insertion: .init(eid: "e-1", after: "b4"))
    private func loop(_ t: MockTransport, _ sheet: FakeSheet, _ context: FakeContext = FakeContext(), client: LLMClient? = nil) -> AskLoop {
        AskLoop(client: client ?? .mock(t), sheet: sheet, context: context, flushInterval: 0.01)
    }

    @Test func 作成から完了まで() async throws {
        let sheet = FakeSheet(), log = MemoryLog()
        let answer = "三重点の図。\n温度が一定なら[[box:飽和蒸気圧]]も一定[^kocr://b0042/b/41-3]。[^kocr://b0042/b/41-3][^kocr://b0042/b/41-4]"
        let t = MockTransport([.text(answer)])
        let (card, outcome) = try await loop(t, sheet).run(target, AskQuestion("これなんだっけ", stt: ["engine": "sa", "conf": 0.9], sttFinalMS: 420), at: place, options: LLMCallOptions(scope: BudgetScope(bookID: "b0042"), log: log))
        #expect(outcome == .done)
        let object = try #require(await sheet.state.object(card.oid)), a = object.props["a"]
        #expect(object.kind == "qa" && object.lap == 2 && object.bornRegion == "r-ch03")
        #expect(a?["smd"]?.stringValue == answer && a?["state"] == "done" && a?["model"] == "claude-fable-5-2" && a?["stop"] == "end_turn")
        #expect(object.props["q"] == ["text": "これなんだっけ", "stt": ["engine": "sa", "conf": 0.9]])
        #expect(object.props["targets"] == [["kind": "figure", "ref": "kocr://b0042/fig/f0041-1"]])
        #expect(object.props["cites"] == ["kocr://b0042/b/41-3", "kocr://b0042/b/41-4"])
        // 作成から完了までが 1 つの undo グループ
        let ops = await sheet.ops
        #expect(Set(ops.map(\.grp)).count == 1 && ops[1].body.name == "ed.insert")
        guard case .edInsert(let ins) = ops[1].body else { return }
        #expect(ins.eid == "e-1" && ins.after == "b4" && ins.ref == card.oid && ins.kind == "qa")

        let e = try #require(await log.list.first)
        #expect(e.xid == a?["xid"]?.stringValue && e.oid == card.oid.rsString && e.prompt == "ask@1" && e.latency.sttFinal == 420)
        #expect(e.request == .init(target: ["kocr://b0042/fig/f0041-1"], ctx: ["kocr://b0042/ch/ch03"], images: ["sha256:" + Digest.sha256Hex(Data("描画".utf8))], q: "これなんだっけ", tiers: ["T0", "T1", "T2"]))
        #expect(!String(decoding: try e.line(), as: UTF8.self).contains("三重点"))  // 答えの本文はログに持たない
    }

    /// 接頭辞は「ツール → プロンプト → 本のカード → 章パック」、中身は「画像 → 文脈 → 問い」の順（§6.3・§6.4）。
    @Test func 送る形() async throws {
        let t = MockTransport([.text("答え")])
        _ = try await loop(t, FakeSheet()).run(target, AskQuestion("これなんだっけ"), at: place, options: LLMCallOptions())
        let b = t.body(0)
        #expect(b["tools"]?.arrayValue?.map { $0["name"] } == ["search_book", "get_blocks", "get_figure"])
        let system = try #require(b["system"]?.arrayValue)
        #expect(system.count == 3 && system[0]["cache_control"] == nil && system[1]["text"] == "本のカード" && system[2]["text"] == "章の本文")
        #expect(system[1]["cache_control"] == ["type": "ephemeral", "ttl": "1h"] && system[2]["cache_control"] == system[1]["cache_control"])
        let content = try #require(b["messages"]?.arrayValue?[0]["content"]?.arrayValue)
        #expect(content.map { $0["type"] } == ["image", "text", "text"] && content[1]["text"] == "{\"lap\":2}" && content[2]["text"] == "これなんだっけ")
        #expect(b["max_tokens"] == 4000 && b["stream"] == true)
    }

    @Test func ツールの往復() async throws {
        func call(_ id: String, _ name: String, _ input: String) -> MockTransport.Message.Block { .tool(id: id, name: name, input: input) }
        let t = MockTransport([
            .init([.thinking(signature: "s"), call("t1", "search_book", "{\"query\":\"沸点\",\"scope\":\"book\"}"), call("t2", "get_figure", "{\"fig_id\":\"f1\"}"), call("t3", "get_blocks", "{\"uris\":[]}")], stop: "tool_use"),
            .init([call("t4", "search_book", "{\"query\"")], stop: "tool_use"), .text("答え"),
        ])
        let sheet = FakeSheet(), context = FakeContext(), log = MemoryLog()
        let (card, outcome) = try await loop(t, sheet, context).run(target, AskQuestion("沸点は"), at: place, options: LLMCallOptions(log: log))
        #expect(outcome == .done)
        #expect(await sheet.card(card.oid)?.turns[0].answer == "答え")
        #expect(await context.calls.list.count == 2)  // 3 つ目は上限を超えたので実行しない
        let messages = try #require(t.body(1)["messages"]?.arrayValue)
        #expect(messages[1]["content"]?.arrayValue?.count == 4)
        let results = try #require(messages[2]["content"]?.arrayValue)
        #expect(results.map { $0["tool_use_id"] } == ["t1", "t2", "t3"] && results.map { $0["is_error"] } == [nil, true, true])
        #expect(results[0]["content"]?.arrayValue?[0]["text"] == "結果: 沸点")
        #expect(t.body(2)["messages"]?.arrayValue?.count == 5)
        #expect(await log.list.map(\.usage) == [LLMUsage(input: 300, output: 60)])  // 往復を合わせて 1 行
    }

    @Test func ツールをやめないときは止める() async throws {
        let t = MockTransport(Array(repeating: MockTransport.Message([.tool(id: "t", name: "search_book", input: "{\"query\":\"a\",\"scope\":\"book\"}")], stop: "tool_use"), count: 9))
        let (_, outcome) = try await loop(t, FakeSheet()).run(target, AskQuestion("?"), at: place, options: LLMCallOptions())
        guard case .failed(let e) = outcome else { Testing.Issue.record("止まらない"); return }
        #expect(e.kind == .badResponse && t.requests.count == 4)
    }

    @Test func 続けて問う() async throws {
        let sheet = FakeSheet(), t = MockTransport([.text("一つ目の答え"), .text("二つ目の答え"), .text("作り直し")])
        let l = loop(t, sheet)
        let (first, _) = try await l.run(target, AskQuestion("一つ目"), at: place, options: LLMCallOptions())
        var card = try #require(await sheet.card(first.oid))
        #expect(try await l.followUp(card, AskQuestion("二つ目"), options: LLMCallOptions()) == .done)
        card = try #require(await sheet.card(first.oid))
        #expect(card.turns.map(\.answer) == ["一つ目の答え", "二つ目の答え"] && card.turns.map(\.number) == [1, 2])
        let messages = try #require(t.body(1)["messages"]?.arrayValue)
        #expect(messages.count == 3 && messages[0]["content"]?.arrayValue?[0]["text"] == "一つ目" && messages[1]["role"] == "assistant")
        #expect(t.body(1)["system"] == t.body(0)["system"] && t.body(1)["tools"] == t.body(0)["tools"])  // キャッシュの接頭辞は変わらない

        // 作り直しても、前の答えは残る
        let xid = try #require(card.turns[1].xid)
        #expect(try await l.regenerate(card, turn: 2, options: LLMCallOptions()) == .done)
        #expect(await sheet.card(first.oid)?.turns.map(\.answer) == ["一つ目の答え", "作り直し"])
        #expect(await sheet.props(first.oid)?["history"]?[xid] == ["turn": 2, "smd": "二つ目の答え"])
    }

    /// 深い問いでも、全体の effort は変えずに最後のターンにだけ効かせる（キャッシュを保つ）。
    @Test func 深い問い() async throws {
        var settings = LLMSettings()
        settings.router = try Router(json: ["format": "rs-routing/1", "roles": [
            "ask": ["provider": "anthropic", "model": "claude-fable-5-2", "max_tokens": 4000, "effort": "high", "tools": ["search_book"]],
            "ask.deep": ["provider": "anthropic", "model": "claude-fable-5-2", "max_tokens": 16000, "effort": "max"],
        ]])
        let t = MockTransport([.text("浅い"), .text("深い")]), sheet = FakeSheet(), l = loop(t, sheet, client: .mock(t, settings: settings))
        let (first, _) = try await l.run(target, AskQuestion("問い"), at: place, options: LLMCallOptions())
        #expect(try await l.regenerate(try #require(await sheet.card(first.oid)), turn: 1, depth: .deep, options: LLMCallOptions()) == .done)
        let deep = t.body(1)
        #expect(deep["output_config"] == t.body(0)["output_config"] && deep["tools"] == t.body(0)["tools"] && deep["max_tokens"] == 16000)
        #expect(deep["messages"]?.arrayValue?.last == ["role": "system", "content": [], "output_config": ["effort": "max"]])
        #expect(await sheet.card(first.oid)?.turns[0].depth == .deep)
    }

    @Test func 上限で切れたら続きを書く() async throws {
        let sheet = FakeSheet(), t = MockTransport([.text("前半は", stop: "max_tokens"), .text("後半。")]), l = loop(t, sheet)
        let (first, outcome) = try await l.run(target, AskQuestion("問い"), at: place, options: LLMCallOptions())
        let card = try #require(await sheet.card(first.oid))
        #expect(outcome == .done && card.turns[0].stop == "max_tokens")
        #expect(try await l.continueAnswer(card, turn: 1, options: LLMCallOptions()) == .done)
        #expect(await sheet.card(first.oid)?.turns[0].answer == "前半は後半。")
        #expect(await sheet.card(first.oid)?.turns[0].stop == "end_turn")
        #expect(t.body(1)["messages"]?.arrayValue?.map { $0["role"] } == ["user", "assistant", "user"])
    }

    @Test func オフラインなら待たせて送り直す() async throws {
        let sheet = FakeSheet(), t = MockTransport([.init(ending: .fail(URLError(.notConnectedToInternet)))]), log = MemoryLog(), l = loop(t, sheet)
        let (first, outcome) = try await l.run(target, AskQuestion("問い"), at: place, options: LLMCallOptions(log: log))
        #expect(outcome == .queued)
        #expect(await log.list.isEmpty)
        let queued = await sheet.state.queuedAsks
        #expect(queued.map(\.card.oid) == [first.oid] && queued.map(\.turn) == [1])
        t.add(.message(.text("答え")))
        #expect(try await l.resume(queued[0].card, turn: 1, options: LLMCallOptions()) == .done)
        #expect(await sheet.card(first.oid)?.turns[0].state == "done")
        #expect(await sheet.state.queuedAsks.isEmpty)
        // 自動の送り直しは、ユーザーの undo の単位に入れない
        #expect(ScopedID(await sheet.ops.last!.grp!)?.kind == .automaticGroup)
    }

    @Test func 予算で止まる() async throws {
        let sheet = FakeSheet(), t = MockTransport([.message(.text("答え"))], tokens: { _ in 100_000 }), l = loop(t, sheet)
        let (first, outcome) = try await l.run(target, AskQuestion("問い"), at: place, options: LLMCallOptions())
        guard case .stopped(let e) = outcome else { Testing.Issue.record("止まらない"); return }
        #expect(e.limits == [.ask] && t.requests.isEmpty)
        let card = try #require(await sheet.card(first.oid))
        #expect(card.turns[0].state == "queued" && card.turns[0].err == "budget")
        #expect(try await l.resume(card, turn: 1, options: LLMCallOptions(scope: BudgetScope(confirmed: [.ask]))) == .done)
        #expect(await sheet.card(first.oid)?.turns[0].err == nil)
    }

    /// 本の全体を送る問いは、上限に届かなくても見込み額を確かめる。
    @Test func 本全体は必ず確かめる() async throws {
        let t = MockTransport([.text("答え")]), asked = Counter()
        let (_, outcome) = try await loop(t, FakeSheet()).run(target, AskQuestion("問い"), at: place, depth: .wholeBook, options: LLMCallOptions(confirm: { e in
            #expect(e.limits == [.requested] && e.estimateUSD != nil)
            await asked.add()
            return true
        }))
        #expect(outcome == .done)
        #expect(await asked.value == 1)
    }

    @Test func 失敗の残し方() async throws {
        func run(_ replies: [MockTransport.Reply], _ context: FakeContext = FakeContext()) async throws -> (AskCard.Turn, AskOutcome) {
            let sheet = FakeSheet()
            let (c, o) = try await loop(MockTransport(replies), sheet, context).run(target, AskQuestion("問い"), at: place, options: LLMCallOptions())
            return (try #require(await sheet.card(c.oid)).turns[0], o)
        }
        // 断られたときの書きかけは残さない
        var (turn, outcome) = try await run([.message(.text("書きかけ", stop: "refusal"))])
        #expect(turn.state == "error" && turn.err == "refusal" && turn.answer.isEmpty)
        (turn, outcome) = try await run([.error(401, "authentication_error")])
        #expect(turn.state == "error" && turn.err == "authentication")
        var broken = FakeContext()
        broken.failure = SystemFileError.unsafePath("章が無い")
        (turn, outcome) = try await run([], broken)
        #expect(turn.err == "context")
        guard case .failed(let e) = outcome else { Testing.Issue.record("失敗になっていない"); return }
        #expect(e.kind == .context)
    }

    @Test func 途中で落ちても受け取った分は残る() async throws {
        let sheet = FakeSheet(), sse = MockTransport.Message.text("最初の半分と残りの半分").sse
        let partial = String(sse[..<sse.range(of: "event: content_block_delta", options: .backwards)!.lowerBound])
        let t = MockTransport([.sse(partial, ending: .hang)])
        let task = Task { try await loop(t, sheet).run(target, AskQuestion("問い"), at: place, options: LLMCallOptions()) }
        // 一定の間隔で、シートに書かれる
        var saved: AskCard?
        for _ in 0..<500 {
            saved = await sheet.state.objects.first.flatMap(AskCard.init)
            if saved?.turns[0].answer.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(saved?.turns[0].answer == "最初の半分")
        #expect(saved?.turns[0].state == "streaming")
        #expect(await sheet.state.interruptedAsks.count == 1)
        // アプリが裏に回って打ち切った
        task.cancel()
        let (_, outcome) = try await task.value
        #expect(outcome == .queued)
        #expect(await sheet.state.queuedAsks.count == 1)
    }

    @Test func undoで消える() async throws {
        let sheet = FakeSheet()
        let (card, _) = try await loop(MockTransport([.text("答え")]), sheet).run(target, AskQuestion("問い"), at: place, options: LLMCallOptions())
        await sheet.apply(.undo(grp: await sheet.ops[0].grp!))
        #expect(await sheet.state.object(card.oid) == nil)
    }
}

@Suite("結論と待ち行列")
struct QueueTests {
    private let input = ConcludeInput(
        turns: [("沸点とは", "蒸気圧が外圧と等しくなる温度。\n二行目\n三行目\n四行目"), ("では高地では", "\n低くなる。\n外圧が低いため。")], targets: [AskTarget(kind: "block", ref: "kocr://b/b/1-1")],
        candidates: [.init(uri: "kocr://b/b/1-1", kind: "block", text: "沸点の定義"), .init(uri: "kocr://b/b/2-1", kind: "block", text: "外圧")], lapKind: "deepen")
    private func reply(_ targets: String, smd: String = "沸点は外圧で決まる。") -> MockTransport.Message {
        .text("{\"conclusion_smd\":\"\(smd)\",\"kind\":\"relation\",\"targets\":[\(targets)],\"open_question\":null}")
    }

    @Test func 結論を取り出す() async throws {
        let t = MockTransport([reply(#"{"uri":"kocr://b/b/2-1","reason":"外圧","confidence":0.55},{"uri":"kocr://b/b/9-9","reason":"候補に無い","confidence":0.99},{"uri":"kocr://b/b/1-1","reason":"定義","confidence":0.8}"#)])
        let (c, e) = try await LLMClient.mock(t).conclude(input, options: LLMCallOptions())
        #expect(c.smd == "沸点は外圧で決まる。" && c.kind == "relation" && c.openQuestion == nil)
        #expect(c.targets.map(\.uri) == ["kocr://b/b/1-1", "kocr://b/b/2-1"])  // 候補に無い URI は捨て、確度の順に
        #expect(c.place?.uri == "kocr://b/b/1-1" && e.prompt == "conclude@1" && e.role == "conclude")
        let sent = try JSONValue(parsing: try #require(t.body(0)["messages"]?.arrayValue?[0]["content"]?.arrayValue?[0]["text"]?.stringValue))
        #expect(sent["thread"]?.arrayValue?[0]["a"] == "蒸気圧が外圧と等しくなる温度。\n二行目\n三行目")  // 答えは 3 行まで
    }

    @Test func 結論の検証() async throws {
        let long = String(repeating: "長", count: 201)
        let t = MockTransport([reply("", smd: long), reply(#"{"uri":"kocr://b/b/2-1","reason":"","confidence":0.5}"#)])
        let c = try await LLMClient.mock(t).conclude(input, options: LLMCallOptions()).value
        #expect(c.place == nil && c.targets.count == 1)  // 0.6 に届かなければ、カードの直後に置く
        #expect(t.body(1)["messages"]?.arrayValue?.last?["content"]?.arrayValue?[0]["text"]?.stringValue?.contains("201 字ある") == true)
    }

    @Test func 仮置き() {
        #expect(Conclusion.provisional(input) == "低くなる。")
        #expect(!Conclusion.isNeeded(turns: 1, targets: 1) && Conclusion.isNeeded(turns: 2, targets: 1) && Conclusion.isNeeded(turns: 1, targets: 2))
        let many = ConcludeInput(turns: Array(repeating: ("問", String(repeating: "答", count: 400)), count: 9), targets: [], candidates: Array(repeating: input.candidates[0], count: 20), lapKind: nil)
        #expect(many.candidates.count == 12)
        let total = many.json["thread"]!.arrayValue!.reduce(0) { $0 + $1["q"]!.stringValue!.count + $1["a"]!.stringValue!.count }
        #expect(total == 1500)
    }

    actor Record {
        private(set) var list: [String] = []
        private var running = 0
        private(set) var overlapped = false
        func begin(_ s: String) { list.append(s); running += 1; if running > 1 { overlapped = true } }
        func end() { running -= 1 }
    }

    @Test func 一件ずつ順に送る() async throws {
        let r = Record(), q = LLMQueue()
        for i in 1...3 {
            await q.enqueue(.init(id: "\(i)") { _ in
                await r.begin("\(i)")
                try? await Task.sleep(for: .milliseconds(5))
                await r.end()
                return i == 2 ? .failed : .finished
            })
        }
        await q.enqueue(.init(id: "1") { _ in .finished })  // 同じものは入れない
        await q.setOnline(true)
        await q.idle()
        #expect(await r.list.isEmpty)  // 前面に来るまで送らない
        await q.setForeground(true)
        await q.idle()
        #expect(await r.list == ["1", "2", "3"])
        #expect(await !r.overlapped)
        #expect(await q.waiting.isEmpty)
    }

    @Test func つながるまで残す() async {
        let r = Record(), q = LLMQueue(isOnline: true, isForeground: true)
        await q.enqueue(.init(id: "a") { _ in
            await r.begin("a")
            return await r.list.count == 1 ? .offline : .finished
        })
        await q.idle()
        #expect(await q.waiting == ["a"])
        await q.setForeground(true)
        await q.idle()
        #expect(await r.list == ["a"])
        await q.setOnline(true)
        await q.idle()
        #expect(await r.list == ["a", "a"])
        #expect(await q.waiting.isEmpty)
    }

    /// 予算の確認が要るものは飛ばして先へ進み、確かめたら送る。
    @Test func 確認を待つ() async {
        let r = Record(), q = LLMQueue(isOnline: true, isForeground: true)
        await q.enqueue(.init(id: "高い") { ok in
            await r.begin("高い\(ok)")
            return ok ? .finished : .needsConfirmation
        })
        await q.enqueue(.init(id: "安い") { _ in await r.begin("安い"); return .finished })
        await q.idle()
        #expect(await r.list == ["高いfalse", "安い"])
        #expect(await q.unconfirmed == ["高い"])
        await q.approve("高い")
        await q.idle()
        #expect(await r.list == ["高いfalse", "安い", "高いtrue"])
        #expect(await q.waiting.isEmpty)
    }

    @Test func 仮置きの結論を探す() async {
        let sheet = FakeSheet()
        func add(_ props: JSONObject) async -> UUID {
            let oid = UUID()
            await sheet.apply(.objAdd(ObjectAdd(oid: oid, kind: "concl", rid: "r", anchor: Anchor(.region(rid: "r", band: nil, x: 0, y: 0, eid: nil)), size: [1, 1], z: "a0", props: props)))
            return oid
        }
        let a = await add(["smd": "仮", "state": "provisional"])
        _ = await add(["smd": "済み", "state": "provisional", "xid": "x-1"])
        _ = await add(["smd": "直した", "state": "kept"])
        #expect(await sheet.state.provisionalConclusions == [a])
    }
}
