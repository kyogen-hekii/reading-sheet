import Foundation
import RKBible
import RKSheet
import RSAppCore
import RSCanvasCore
import RSFlow
import RSFormat
import RSLLM
import RSLLMTestSupport
import RSObjectsCore
import RSSpeechCore
import RSStore
import Testing

@testable import RSAppLink

private typealias JSON = RSFormat.JSONValue
private func text(_ v: JSON) -> String { String(decoding: try! v.serialized(), as: UTF8.self) }
private func reply(_ v: JSON) -> MockTransport.Reply { .message(.text(text(v))) }
private func offline() -> MockTransport.Reply { .init(ending: .fail(URLError(.notConnectedToInternet))) }
private func block(_ bid: String, _ k: String, _ smd: String = "", _ attrs: KeyValuePairs<String, String> = [:], src: [String] = [], lineage: [String] = []) -> JSON {
    ["bid": .string(bid), "sid": "s1", "parent": nil, "slot": nil, "k": .string(k), "smd": .string(smd),
     "attrs": .array(attrs.map { ["key": .string($0.key), "value": .string($0.value)] }), "src": JSON(strings: src), "lineage": JSON(strings: lineage)]
}
private func page(_ blocks: [JSON], pattern: String? = nil) -> JSON {
    ["format": "rs-print-wire/1", "sections": [["sid": "s1", "pattern_ref": pattern.map(JSON.string) ?? nil, "head_num": "1", "head_num_style": "boxed", "head_text": "飽和蒸気圧"]], "blocks": .array(blocks), "unused": []]
}
private let first = "kocr://b0042/b/3-1", figure = "kocr://b0042/fig/f0004-1"
private func good(_ lineage: [String] = []) -> JSON {
    page([block("b1", "p", "密閉した容器の中で、[[box:液体]]が蒸発できる圧力には限界がある。", ["quote": "true"], src: [first], lineage: lineage), block("b2", "fig", "容器の様子", ["ref": figure, "size": "M"])])
}

/// 本を 1 冊取り込んだ端末と、台本どおりに答える Claude。
@MainActor private final class Desk {
    static let sample = URL(filePath: #filePath).appending(path: "../../../../../Packages/RKBooks/Tests/RKBooksTests/Fixtures/b0042").standardizedFileURL
    let pad = Pad(), storage: Storage, shelf: BookShelf, assistant: Assistant, session: StoreSheetSession, helper: SheetAssistant, document: SheetDocument
    let mock: MockTransport

    init(_ replies: [MockTransport.Reply] = [], key: String? = "k") async throws {
        storage = try await pad.launch()
        let books = storage.localRoot.appending(path: "books")
        shelf = try BookShelf(storage, deliveryRoot: { .external(books) })
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sample, to: books.appending(path: "b0042"))
        shelf.takeDeliveries()
        mock = MockTransport(replies)
        assistant = Self.make(storage, shelf, pad, mock, key)
        session = try await storage.sheet(RSID.sheet(bookID: "b0042"))
        helper = session.assistant(assistant)
        document = SheetDocument(session: session, measure: { _ in (400, 300) })
    }
    static func make(_ storage: Storage, _ shelf: BookShelf, _ pad: Pad, _ mock: MockTransport, _ key: String? = "k") -> Assistant {
        var retry = RetryPolicy()
        retry.sleep = { _ in }
        return Assistant(storage, books: shelf, device: pad.device, key: APIKeySource { key }, transport: mock, retry: retry)
    }

    /// 問う。答えが終わるまで待つ。
    func ask(_ question: String, _ target: RSObjectsCore.AskCard.Target = .figure(rid: "r-ch01", bid: nil, uri: figure), thread: String = "t1", marks: [AskRequest.Mark] = [], options: AskRequest.Options = [], picture: Data? = nil,
             with coordinator: AskCoordinator? = nil) async -> (UUID, [ScreenEvent]) {
        let c = coordinator ?? AskCoordinator(session: session, service: helper), card = UUID()
        final class Box { var events: [ScreenEvent] = [] }
        let box = Box()
        c.onEvent = { event, _ in box.events.append(event) }
        c.begin(AskRequest(card: card, question: question, target: target, marks: marks, options: options, picture: picture), card: RSObjectsCore.AskCard.begin(
            question: question, engine: "test", confidence: 0.9, targets: [target], thread: thread, sheetID: session.manifest.sheetID.rsString, in: document.region("r-ch01")!.scene, oid: card))
        while c.isRunning(card) { try? await Task.sleep(for: .milliseconds(2)) }
        return (card, box.events)
    }

    struct Ran { var editions: [Edition] = [], notes: [String] = [], questions: [JobQuestion] = [], failed: String?, confirm: Double?, wasSent = false }
    func run(_ request: JobRequest, confirmed: Bool = false, answer: Bool = true) async -> Ran {
        var out = Ran()
        for await event in helper.run(request, state: session.state, confirmed: confirmed) {
            switch event {
            case .preview(let e): out.editions = e
            case .note(let n): out.notes.append(n)
            case .ask(let q, let reply): out.questions += q; reply(Dictionary(uniqueKeysWithValues: q.map { ($0.id, answer) }))
            case .failed(let why): out.failed = why
            case .needsConfirm(let usd): out.confirm = usd
            case .sent: out.wasSent = true
            case .progress: break
            }
        }
        return out
    }
    func adopt(_ editions: [Edition]) async throws {
        for e in editions { _ = try await session.writeEdition(e); try document.adopt(e); await helper.finished(e, adopted: true) }
    }
    func step(_ action: String, _ args: JSONObject) async -> ActionResult { await helper.perform(action, args, .init(id: .init(run: "run", sid: "D1", key: "t1"), index: 0, attempt: 0)) }
    /// `n` 番目の要求の、最後のテキスト
    func sent(_ n: Int) -> [String] { mock.body(n)["messages"]?.arrayValue?.last?["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? [] }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 問いを送る {
    @Test func 本の文脈を付けて送り_答えと費用が残る() async throws {
        let answer = "[[box:飽和蒸気圧]]は、温度だけで決まる。[^kocr://b0042/b/3-2]"
        let d = try await Desk([.json(["id": "file_1", "size_bytes": 10]), .message(.text(answer))])
        let (card, events) = await d.ask("これは何の図", marks: [.init(number: 1, rid: "r-ch01", x: 0, y: 0, ref: figure, u: 0.25, v: 0.5)])
        #expect(events == [.firstToken, .askDone])
        let o = try #require(d.session.state.object(card))
        #expect(o.text("a.smd") == answer && o.text("a.state") == "done" && o.prop("cites")?.arrayValue == ["kocr://b0042/b/3-2"])
        #expect((o.prop("a.cost_usd")?.doubleValue ?? 0) > 0 && o.text("a.xid").hasPrefix("x-"))

        // 図そのもの、図の前後の文、章の本文、①の位置が届いている。
        let body = d.mock.body(1), all = text(body)
        #expect(all.contains("file_1") && all.contains("体積を変えたときの容器の様子") && all.contains("この限界圧力を"))
        let detail = try JSON(parsing: #require(d.sent(1).first { $0.contains("targets") }))
        #expect(detail["targets"]?.arrayValue?.first?["marks"]?.arrayValue?.first?["u"]?.doubleValue == 0.25)
        #expect(d.sent(1).last == "これは何の図")
        // 囲んだ手書きは、絵で見せる。「画像なしで」なら送らない。
        d.mock.add(.message(.text("合っている"))); d.mock.add(.message(.text("合っている")))
        let ink = Data("手書き".utf8)
        _ = await d.ask("合ってる？", .region(rid: "r-ch01"), picture: ink)
        #expect(text(d.mock.body(2)).contains(ink.base64EncodedString()))
        _ = await d.ask("合ってる？", .region(rid: "r-ch01"), options: .withoutImages, picture: ink)
        #expect(!text(d.mock.body(3)).contains(ink.base64EncodedString()))

        // 1 回の undo でカードごと消えるが、使った額は消えない。起動し直しても、ログから数え直せる。
        let spent = try await d.assistant.spending().day
        #expect(spent > 0)
        d.session.undo(); d.session.undo(); d.session.undo()
        #expect(d.session.state.object(card) == nil)
        let again = Desk.make(d.storage, d.shelf, d.pad, d.mock)
        #expect(abs(try await again.spending().day - spent) < 1e-6)
        #expect(abs(try await again.spent(on: "b0042") - spent) < 1e-6)
    }

    @Test func つながらなければ待ち_つながったら送り直す() async throws {
        let d = try await Desk([offline(), .message(.text("温度だけで決まる。"))])
        let c = AskCoordinator(session: d.session, service: d.helper)
        let (card, events) = await d.ask("なぜ", .region(rid: "r-ch01"), with: c)
        #expect(events == [.askQueued] && d.session.state.object(card)?.text("a.state") == "queued")
        c.resendOffline()
        while c.isRunning(card) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(d.session.state.object(card)?.text("a.smd") == "温度だけで決まる。")
        c.resendOffline()  // もう待っているものは無い
        #expect(d.mock.requests.count == 2)
    }

    @Test func キーが無ければ_何をすればよいかを言う() async throws {
        let d = try await Desk(key: nil)
        let (_, events) = await d.ask("なぜ", .region(rid: "r-ch01"))
        #expect(events == [.askFailed("API キーがまだ入っていません。設定の「API キーと予算」で入れてください")] && d.mock.allRequests.isEmpty)
        #expect(await d.assistant.checkKey() == "API キーがまだ入っていません。設定の「API キーと予算」で入れてください")
    }

    @Test func 予算を超えるときと本全体のときは_送る前に確かめる() async throws {
        let d = try await Desk([.message(.text("一")), .message(.text("二"))])
        try await d.assistant.setBudget { $0.perAsk = 0.0001 }
        #expect(try await d.assistant.spending().limits.perAsk == 0.0001)
        let c = AskCoordinator(session: d.session, service: d.helper)
        let (card, events) = await d.ask("なぜ", .region(rid: "r-ch01"), with: c)
        guard case .askNeedsConfirm(let usd)? = events.last else { Issue.record("確かめていない"); return }
        #expect(usd > 0 && d.mock.requests.isEmpty)
        c.resend(card, confirmed: true)
        while c.isRunning(card) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(d.session.state.object(card)?.text("a.smd") == "一")
        try await d.assistant.setBudget { $0.perAsk = 5 }
        let (_, whole) = await d.ask("全体の流れは", .region(rid: "r-ch01"), options: .wholeBook)
        guard case .askNeedsConfirm? = whole.last else { Issue.record("本全体なのに確かめていない"); return }
        #expect(d.mock.requests.count == 1)
        // 上限を変えても（道具を作り直しても）、使った額はそのまま
        #expect(try await d.assistant.spending().day > 0)
        // 決まりに合わない値は書かない
        await #expect(throws: (any Error).self) { try await d.assistant.setBudget { $0.perDay = -1 } }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 清書を頼む {
    @Test func 材料から版ができ_採用すると拾いが織り込まれる() async throws {
        let d = try await Desk()
        let pick = d.document.pick(.init(kind: .term, source: first, text: "液体", rid: "r-ch01"))
        d.mock.add(reply(good(["pick:" + pick.rsString])))
        let ran = await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01")))
        let e = try #require(ran.editions.first)
        #expect(ran.failed == nil && e.meta.reason == .typeset && e.meta.parent == nil && e.meta.details["inputs"]?["picks"]?.arrayValue == [.string(pick.rsString)])
        #expect(e.meta.details["job"]?["prompt"] == "typeset@1" && e.meta.details["inputs"]?["book"] == "kocr://b0042/ch/ch01")
        #expect(d.session.state.currentEdition(of: "r-ch01") == nil)  // 採用するまで、シートは変わらない
        try await d.adopt(ran.editions)
        #expect(d.session.state.currentEdition(of: "r-ch01") == e.meta.eid && d.session.state.object(pick)?.text("state") == "woven")
        #expect(d.document.region("r-ch01")?.scene.block("b2")?.figure != nil)

        // 送った材料: ルビ付きの本文（目次は除く）と、図と、拾い
        let sent = try JSON(parsing: #require(d.sent(0).last))
        #expect(sent["passages"]?.arrayValue?.contains { $0["text"]?.stringValue?.contains("｜飽和《ほうわ》") == true } == true)
        #expect(sent["passages"]?.arrayValue?.contains { $0["text"]?.stringValue?.contains("……") == true } == false)
        #expect(sent["figures"]?.arrayValue?.first?["uri"] == .string(figure) && sent["picks"]?.arrayValue?.count == 1 && sent["print"]?.isNull == true)

        // 2 回目は、今の版と書き込みの濃さも渡る。やめたら何も変わらない。
        _ = d.session.append([.inkAdd(InkAdd(sid: UUID(), chunk: "", rid: "r-ch01", anchor: Anchor(.block(rid: "r-ch01", eid: e.meta.eid, bid: "b2", dx: 0, dy: 0, figure: nil))))], ink: [], group: .new)
        d.mock.add(reply(good(["pick:" + pick.rsString])))
        let next = await d.run(JobRequest(kind: .typeset, scope: .section(rid: "r-ch01", sid: "s1")))
        #expect(next.editions.first?.meta.parent == e.meta.eid)
        let second = try JSON(parsing: #require(d.sent(1).last))
        #expect(second["ink_density"]?["fig"]?.doubleValue == 1 && second["scope"] == "section" && second["print"]?["blocks"]?.arrayValue?.count == 2)
        await d.helper.finished(next.editions[0], adopted: false)
        #expect(d.session.state.currentEdition(of: "r-ch01") == e.meta.eid)
        await d.session.flush()
    }

    @Test func 全体の清書は_できた章だけを出して理由を添える() async throws {
        let d = try await Desk([reply(good()), reply(page([])), reply(page([]))])
        let ran = await d.run(JobRequest(kind: .typeset, scope: .sheet))
        #expect(ran.editions.map(\.meta.rid) == ["r-ch01"] && ran.notes.count == 1 && ran.notes[0].hasPrefix("2 章のうち 1 章は作れませんでした"))
        // 合計が上限に掛かるなら、1 つも送らずに確かめる。
        try await d.assistant.setBudget { $0.perSheetJob = 0.001; $0.perRegionJob = 0.001 }
        let before = d.mock.requests.count, asked = await d.run(JobRequest(kind: .typeset, scope: .sheet))
        #expect((asked.confirm ?? 0) > 0 && d.mock.requests.count == before)
        d.mock.add(reply(good())); d.mock.add(reply(page([])));  d.mock.add(reply(page([])))
        #expect(await d.run(JobRequest(kind: .typeset, scope: .sheet), confirmed: true).editions.count == 1)
    }

    @Test func 登録した型を当てる() async throws {
        let d = try await Desk(), shelf = PatternShelf(files: VaultFolder(d.storage))
        let entry = try #require(shelf.load().entries.first), id = entry.pattern.id
        let refused = await d.run(JobRequest(kind: .pattern, scope: .region("r-ch01"), pattern: id))
        #expect(refused.failed == "その型が見つかりません" && d.mock.requests.isEmpty)  // 候補のままでは使えない
        try shelf.register(entry, device: d.pad.device)
        await d.assistant.reload()
        d.mock.add(reply({ var o = good().objectValue!; o["sections"] = page([], pattern: id)["sections"]; return .object(o) }()))
        let ran = await d.run(JobRequest(kind: .pattern, scope: .region("r-ch01"), pattern: id))
        #expect(ran.failed == nil && ran.editions.first?.meta.reason == .patternApply && ran.editions.first?.meta.details["patterns_used"]?.arrayValue?.first?["id"] == .string(id))
        try await d.adopt(ran.editions)
        #expect(shelf.load().entries.first { $0.pattern.id == id }?.pattern.stats.used == 1)
    }

    @Test func 半額のまとめ処理は_送っておいて後で受け取る() async throws {
        let d = try await Desk([.json(["id": "msgbatch_1", "processing_status": "in_progress"]), .json(["id": "msgbatch_1", "processing_status": "in_progress"])])
        let ran = await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01"), batch: true))
        #expect(ran.wasSent && ran.editions.isEmpty && ran.failed == nil)
        #expect(await d.helper.collect(state: d.session.state).editions.isEmpty)  // まだできていない
        let sent = try #require(d.mock.body(0)["requests"]?.arrayValue?.first?["custom_id"])
        d.mock.add(.json(["id": "msgbatch_1", "processing_status": "ended"]))
        let line: JSON = ["custom_id": sent, "result": ["type": "succeeded", "message": [
            "id": "msg_1", "type": "message", "role": "assistant", "model": "claude-fable-5-2", "stop_reason": "end_turn", "content": [["type": "text", "text": .string(text(good()))]],
            "usage": ["input_tokens": 1000, "output_tokens": 500],
        ]]]
        d.mock.add(.init(chunks: [Data((text(line) + "\n").utf8)]))
        let done = await d.helper.collect(state: d.session.state)
        #expect(done.editions.map(\.meta.rid) == ["r-ch01"] && done.note == nil)
        #expect(await d.helper.collect(state: d.session.state).editions.isEmpty)  // 2 度は受け取らない
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 赤ペンと結論 {
    @Test func 赤ペンを読み取り_自信が無ければ聞き_反映したら隠す() async throws {
        let d = try await Desk([reply(good())])
        try await d.adopt(await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01"))).editions)
        let scene = try #require(d.document.region("r-ch01")?.scene), frame = try #require(scene.block("b2")?.frame), r = record()
        var add = InkAdd(sid: r.sid, chunk: "", rid: "r-ch01", anchor: Anchor(.block(rid: "r-ch01", eid: scene.eid!, bid: "b2", dx: 10, dy: 10, figure: nil)))
        add.tags = ["akapen"]
        d.session.append([.inkAdd(add)], ink: [r], group: .new)
        let marks = AkapenMarks.pending(in: try #require(d.document.region("r-ch01")))
        #expect(marks.map(\.id) == ["m1"] && marks[0].sids == [r.sid] && marks[0].bids == ["b2"] && frame.width > 0)

        var request = JobRequest(kind: .akapen, scope: .region("r-ch01"))
        #expect(await d.run(request).failed == "まだ反映していない赤ペンがありません")
        request.pages = [AkapenPage(rid: "r-ch01", marks: marks, image: Data("png".utf8))]
        let enlarge: JSON = ["op": "set", "bid": "b2", "after": nil, "blocks": [block("b2", "fig", "容器の様子", ["ref": figure, "size": "L"])], "mark_ids": ["m1"]]
        let read: JSON = ["interpretations": [["mark_id": "m1", "as": "enlarge", "target": "b2", "confidence": 0.4, "question": "この丸は「図を大きく」ですか？"]], "patch": [enlarge], "proposals": []]
        d.mock.add(reply(read))
        #expect(await d.run(request, answer: false).failed == "直すところが残りませんでした")
        d.mock.add(reply(read))
        let ran = await d.run(request)
        #expect(ran.questions.map(\.text) == ["この丸は「図を大きく」ですか？"] && ran.editions.first?.meta.reason == .akapen)
        try await d.adopt(ran.editions)
        #expect(d.session.state.strokes.first { $0.sid == r.sid }?.tags.contains("akapen-done") == true)
        #expect(AkapenMarks.pending(in: try #require(d.document.region("r-ch01"))).isEmpty)
        #expect(try VaultFolder(d.storage, "bible/").list("cases").count == 1)
    }

    @Test func 改訂の提案を見比べて_承認すると型が変わる() async throws {
        let d = try await Desk(), shelf = PatternShelf(files: VaultFolder(d.storage)), entry = try #require(shelf.load().entries.first)
        try shelf.register(entry, device: d.pad.device)
        func write(_ id: String) throws {
            let p: JSON = [
                "format": "rs-proposal/1", "id": .string(id), "at": "2027-01-02T00:00:00+09:00", "source": "akapen", "target": "pattern", "target_id": .string(entry.pattern.id),
                "change": ["field": "name", "texts": ["新しい名前"], "patch": []], "reason": "2 回直した", "evidence": [], "status": "open",
            ]
            try VaultFolder(d.storage, "bible/").write("proposals/\(id).json", try p.serialized(), expectedHash: nil)
        }
        let yes = "pp-20270102-000000-aaaa", no = "pp-20270102-000000-bbbb"
        try write(yes); try write(no)
        #expect(try await d.assistant.openProposals().map(\.id) == [no, yes])
        #expect(try await d.assistant.skeletons(try await d.assistant.openProposals()[0]) == nil)
        try await d.assistant.decide(yes, approve: true)
        try await d.assistant.decide(no, approve: false)
        #expect(try await d.assistant.openProposals().isEmpty)
        #expect(shelf.load().entries.first { $0.pattern.id == entry.pattern.id }?.pattern.name == "新しい名前")
        #expect(AppCommand("proposal.show", ["id": .string(yes)]) == .proposal(id: yes) && AppCommand("flow.offer_save", [:]) == .offerSave)
    }

    @Test func 会話の結論を取り出して_その場所に置く() async throws {
        let d = try await Desk([.message(.text("温度だけで決まる。")), .message(.text("体積には関係しない。"))])
        _ = await d.ask("何で決まる", .block(rid: "r-ch01", bid: "x", uri: first)); _ = await d.ask("体積は？", .block(rid: "r-ch01", bid: "x", uri: first))
        d.mock.add(reply(["conclusion_smd": "飽和蒸気圧は温度だけで決まり、体積には関係しない。", "kind": "definition", "targets": [["uri": .string(first), "reason": "定義の文", "confidence": 0.9]], "open_question": nil]))
        guard case .done(let made, let xid, let cost) = await d.step("conclude.run", ["thread": "t1"]) else { Issue.record("取り出せない"); return }
        #expect(made?["target"] == .string(first) && made?["rid"] == "r-ch01" && xid != nil && (cost ?? 0) > 0)
        guard case .done(let placed, _, _) = await d.step("conclusion.place", ["thread": "t1", "mode": "provisional"]) else { Issue.record("置けない"); return }
        let oid = try #require(placed?["oid"]?.stringValue.flatMap(UUID.init(rsString:)))
        #expect(await eventually { d.session.state.object(oid)?.text("state") == "provisional" })
        // 同じ操作をもう一度呼んでも、増えない（運び方は、落ちた後に呼び直す）。
        _ = await d.step("conclusion.place", ["thread": "t1", "mode": "provisional"])
        #expect(d.session.state.objects.count { $0.kind == "concl" } == 1)
        guard case .failed = await d.step("conclusion.place", ["thread": "無い"]) else { Issue.record("無い会話の結論を置いた"); return }
        guard case .failed = await d.step("sheet.dance", [:]) else { Issue.record("無い操作ができた"); return }
    }

    @Test func つながらない間は仮に置き_後で作り直す() async throws {
        let d = try await Desk([.message(.text("温度だけで決まる。\nほかは関係しない。")), .message(.text("体積には関係しない。\n理由は…"))])
        _ = await d.ask("何で決まる", .region(rid: "r-ch01")); _ = await d.ask("体積は？", .region(rid: "r-ch01"))
        d.mock.add(offline())
        _ = await d.step("conclude.run", ["thread": "t1"])
        _ = await d.step("conclusion.place", ["thread": "t1", "mode": "provisional"])
        var concls: [SheetObject] { d.session.state.objects.filter { $0.kind == "concl" } }
        #expect(concls.map { $0.text("smd") } == ["体積には関係しない。"] && d.session.state.provisionalConclusions.count == 1)
        d.mock.add(reply(["conclusion_smd": "温度だけで決まる。", "kind": "definition", "targets": [], "open_question": nil]))
        await d.helper.catchUp()
        #expect(concls.map { $0.text("smd") } == ["温度だけで決まる。"] && d.session.state.provisionalConclusions.isEmpty)
        let count = d.mock.requests.count
        await d.helper.catchUp()
        #expect(d.mock.requests.count == count)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct 全体を見渡し_耳で聞く {
    private func node(_ nid: String, _ parent: String?, _ label: String, _ link: String? = nil) -> JSON {
        ["nid": .string(nid), "parent": parent.map(JSON.string) ?? nil, "label": .string(label), "link": link.map(JSON.string) ?? nil]
    }
    private func map(_ d: Desk) -> Mindmap? { d.session.state.objects.last { $0.kind == "mindmap" }.map { Mindmap($0.props) } }

    @Test func マインドマップは_手で直した所を残して作り直す() async throws {
        let d = try await Desk([reply(good())])
        try await d.adopt(await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01"))).editions)
        let b1 = try #require(d.document.composed.scene.region("r-ch01")?.blocks.first?.bid)
        d.mock.add(reply(["nodes": [node("n1", nil, "化学"), node("n2", "n1", "飽和蒸気圧", "r-ch01/b/\(b1)"), node("n3", "n1", "気体")]]))
        guard case .done(let made, _, _) = await d.step("mindmap.update", [:]) else { Issue.record("作れない"); return }
        // 清書した章は見出しと囲んだ語が、まだの章は本の見出しが材料になる。
        let sent = try #require(d.sent(d.mock.requests.count - 1).first)
        #expect(sent.contains("飽和蒸気圧") && sent.contains("液体") && sent.contains("r-ch02"))
        #expect(await eventually { d.document.composed.scene.region(RSID.headerRegion)?.objects.contains { $0.kind == "mindmap" } == true })
        let id = d.session.manifest.sheetID.rsString, oid = try #require(made?["oid"]?.stringValue.flatMap(UUID.init(rsString:)))
        #expect(map(d)?.node("n2")?.link == "rs://sheet/\(id)/r/r-ch01/b/\(b1)" && map(d)?.parent(of: "n2") == "n1")
        // 見出しのリージョンに、紙の幅に収まって出る。
        let placed = try #require(d.document.composed.scene.region(RSID.headerRegion)?.object(oid))
        #expect(placed.frame.x >= 20 && placed.frame.maxX <= 595 && placed.frame.height > 20)

        // 改名・追加・削除は、次に作り直しても残る。
        var mine = try #require(map(d))
        mine.rename("n2", "温度だけで決まる圧力"); let added = mine.add("沸点", under: "n2"); mine.remove("n3")
        d.document.set(oid, mine.changes)
        d.mock.add(reply(["nodes": [node("n1", nil, "化学"), node("n2", "n1", "別の名前"), node(added, "n2", "沸点"), node("n9", "n1", "実在気体")]]))
        guard case .done(let again) = await d.helper.updateMindmap() else { Issue.record("作り直せない"); return }
        #expect(again == oid && d.session.state.objects.count { $0.kind == "mindmap" } == 1)
        #expect(await eventually { map(d)?.node("n9") != nil })
        #expect(map(d)?.node("n2")?.label == "温度だけで決まる圧力" && map(d)?.node(added)?.isLocked == true && map(d)?.node("n3") == nil && map(d)?.removed == ["気体"])
        let asked = try JSON(parsing: #require(d.sent(d.mock.requests.count - 1).first))
        #expect(asked["fixed"]?.arrayValue?.count == 2 && asked["removed"] == ["気体"])
    }

    @Test func 音声解説は_章の印から聞けて_版が変わると古くなる() async throws {
        let d = try await Desk([reply(good())])
        guard case .failed(let why) = await d.helper.commentary("r-ch01") else { Issue.record("版の無い章に作れた"); return }
        #expect(why.contains("清書") && d.mock.requests.isEmpty)
        try await d.adopt(await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01"))).editions)
        let bids = try #require(d.document.composed.scene.region("r-ch01")?.blocks.map(\.bid))
        d.mock.add(reply(["segments": [["bid": .string(bids[0]), "text": "まず、限界の話です。"], ["bid": .string(bids[0]), "text": "温度だけで決まります。"], ["bid": .string(bids[1]), "text": "図を見てください。"]]]))
        guard case .done(let made) = await d.helper.commentary("r-ch01") else { Issue.record("作れない"); return }
        #expect(made.speech.map(\.pause) == [0.3, 0.6, 0.3])

        func put(_ sha: String) throws -> UUID {
            let table = CueTable(chapterID: "r-ch01", audio: "x.m4a", cues: [.init(key: .init(seq: 0, idx: 0), start: 0, end: 2), .init(key: .init(seq: 1, idx: 0), start: 2.3, end: 4), .init(key: .init(seq: 2, idx: 0), start: 4.6, end: 6)])
            d.session.append(made.ops(AssetInfo(sha256: sha, ext: "m4a", bytes: 1), table, rid: "r-ch01", state: d.session.state))
            return try #require(Commentary.all(in: d.session.state, "r-ch01").first).oid
        }
        _ = try put("aa")
        let oid = try put("bb")
        #expect(Commentary.all(in: d.session.state, "r-ch01").count == 1)  // 置き換わる
        let o = try #require(d.session.state.object(oid))
        #expect(Commentary.block(o, at: 0.1) == bids[0] && Commentary.block(o, at: 5) == bids[1])
        // チップは別に出さず、見出し帯の印を押して聞く。
        var region: ComposedRegion? { d.document.region("r-ch01") }
        #expect(region?.scene.object(oid) == nil && region?.hotspots.first { $0.oid == oid }?.spot.action == .play)
        #expect(!Commentary.isStale(o, now: d.session.state.region("r-ch01")?.currentEdition))

        d.mock.add(reply(good(["b1"])))
        try await d.adopt(await d.run(JobRequest(kind: .typeset, scope: .region("r-ch01"))).editions)
        #expect(Commentary.isStale(o, now: d.session.state.region("r-ch01")?.currentEdition))
        #expect(AppCommand("commentary.make", ["rid": "r-ch01"]) == .commentary(rid: "r-ch01"))
    }
}
