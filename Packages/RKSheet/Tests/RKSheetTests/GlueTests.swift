import Foundation
import RSFlow
import RSFormat
import RSStore
import Testing

@testable import RKSheet

private actor Tools: FlowActionHandler {
    private var calls: [String] = []
    func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) -> ActionResult {
        calls.append(action)
        return .done()
    }
    func take() -> [String] { defer { calls = [] }; return calls }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

/// 運び方（RSFlow）を、本物の保存と本物のシートの上で動かす。
@Suite("運び方とのつなぎ") struct GlueTests {
    private let room: Room, sheet: BookSheet, runner: FlowRunner, pump: SignalPump
    private let tools = Tools(), listened = Counter()

    init() async throws {
        room = try Room()
        sheet = try room.open()
        (runner, pump) = Self.connect(room, sheet, tools, listened)
        try await runner.attach()
    }
    private static func connect(_ room: Room, _ sheet: BookSheet, _ tools: Tools, _ listened: Counter) -> (FlowRunner, SignalPump) {
        let clock = room.clock
        let runner = FlowRunner(
            sheet: BookFlowSheet(sheet: sheet, listened: { listened.value }, today: { "2026-12-30" }), handler: tools, now: { clock.ms })
        return (runner, SignalPump(sheet, runner))
    }
    private func send(_ name: String, _ args: JSONObject) async throws {
        room.clock.advance(second)
        try await runner.handle(FlowEvent(name, args))
        await runner.settle()
    }
    private func listen(_ n: Int) async throws {
        let id = "ch0\(n)", isLast = n == 3
        let args: JSONObject = [
            "chapter_id": .string(id), "rid": .string("r-" + id), "index": JSONValue(n), "is_last": .bool(isLast),
            "next_chapter_id": isLast ? .null : .string("ch0\(n + 1)"), "next_rid": isLast ? .null : .string("r-ch0\(n + 1)"),
        ]
        for name in ["chapter.play.started", "chapter.play.near_end"] { try await send(name, args) }
        listened.value = n
        try await send("chapter.play.ended", args)
    }
    private func chips() async -> [String] { await runner.offers().map(\.text) }
    private func press(_ text: String) async throws {
        let offer = try #require(await runner.offers().first { $0.text == text })
        room.clock.advance(second)
        try await runner.accept(offer.id)
        await runner.settle()
    }

    /// WS1: 聞き始めで 1 周目が始まり、最後の章で次の周回を勧め、第 1 章に戻ると 3 周目を勧める。
    @Test func 周回が進みシートの状態に残る() async throws {
        #expect(sheet.facts().lap == 0)
        for n in 1...3 { try await listen(n) }
        #expect(sheet.facts().lap == 1)
        #expect(await Set(chips()).isSuperset(of: ["2周目（詰め）を始める", "初版を作る（全章）"]))
        try await press("2周目（詰め）を始める")
        #expect(sheet.session.state.currentLap?.kind == "deepen")
        try await pump.enter("r-ch03")
        try await pump.enter("r-header")
        try await pump.enter("r-ch01")
        try await press("3周目（再収穫）を始める")
        #expect(sheet.facts().lapKind == "reharvest")
        // 運び方の op は自動のもので、undo では消えない
        #expect(try sheet.session.undo().isEmpty)
        #expect(sheet.facts().lap == 3)
    }

    /// WS3: 初版の後に拾いと問答が 5 つ増えたら、清書を勧める。
    @Test func 版の後に材料が増えると清書を勧める() async throws {
        try await listen(1)
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1", src: [at("11-1")])])
        for n in 0..<4 {
            room.clock.advance(second)
            try sheet.pick(PickDraft(.term, source: at("11-\(n)"), text: "語\(n)"), in: "r-ch01")
        }
        #expect(try await pump.pump() == Array(repeating: "pick.added", count: 4) + ["region.material.changed"])
        #expect(await chips().isEmpty)
        room.clock.advance(second)
        try sheet.ask([at("11-1")])
        #expect(try await pump.pump() == ["region.material.changed"])
        #expect(await chips() == ["清書"])
        // 清書すれば数え直しになり、勧めは消える
        room.clock.advance(second)
        try sheet.typeset("e-2", at: room.clock.ms, [block("b1")])
        try await pump.pump()
        #expect(await chips().isEmpty)
    }

    /// WS5: 2 往復のスレッドが区切れると、結論をまとめて仮に置く。
    @Test func スレッドが区切れると結論を頼む() async throws {
        var threads = ThreadTracker()
        let targets = [at("11-1")], clock = room.clock
        let thread = threads.ask(card: UUID(), targets: targets, rid: "r-ch01", at: clock.ms).thread
        for question in ["これ何", "なぜ"] {
            try sheet.ask(targets, question, thread: thread)
            threads.answered(thread: thread, at: clock.ms)
            clock.advance(second)
        }
        _ = await tools.take()
        clock.advance(90 * second)
        let closed = try #require(threads.tick(at: clock.ms).first)
        let facts = try #require(sheet.facts().threads[thread])
        #expect(facts == .init(turns: 2, targets: 1))
        try await runner.handle(FlowEvent(.threadClosed(thread: thread, rid: closed.rid, turns: facts.turns, targets: facts.targets)))
        await runner.settle()
        #expect(await tools.take() == ["conclude.run", "conclusion.place"])
    }

    /// 端末のジャーナルと Vault を通しても、同じ所から続く。
    @Test func アプリを起動し直しても運び方が続く() async throws {
        try await listen(1)
        try await listen(2)
        let before = await runner.state.runs.map(\.id)
        try room.store.close(sheet.session)
        try room.relaunch()
        let again = BookSheet(try room.store.openSheet(sheet.session.ref))
        let (runner, _) = Self.connect(room, again, tools, listened)
        try await runner.attach()
        #expect(await runner.state.runs.map(\.id) == before)
        #expect(again.facts() == sheet.facts())
        #expect(again.facts().lap == 1)
    }

    /// 運び方のパターンを、ファイル協調つきの置き場（RSStore）に置く。
    @Test func パターンをVaultに置き衝突を伝える() async throws {
        let files = VaultFlowFiles(files: try room.store.system()), clock = room.clock
        let author = OpAuthor(clock: HLC(device: "ipad-3fa1c2d0", now: { clock.ms }), session: "20261230T091203-k3x9")
        let store = FlowStore(files: files, author: author)
        try await store.prepare()
        #expect(await store.patterns().count == 7)
        room.scheduler.settle()
        let folder = room.vault.appending(path: "_system/flows/patterns/wf-20261229-0001")
        #expect(try Data(contentsOf: folder.appending(path: "flow.json")) == FlowSeeds.files[0])
        try await store.bind(FlowBinding(slot: .lap, flow: "wf-20261229-0002", scope: .always))
        room.scheduler.settle()
        #expect(try await store.bindings().count == 1)
        // ほかの書き手が変えていたら、上書きせずに知らせる
        let hash = try await store.hash(of: "wf-20261229-0001")
        try Data("{}".utf8).write(to: folder.appending(path: "flow.json"))
        await #expect(throws: FlowError.conflict("patterns/wf-20261229-0001/flow.json")) {
            var edited = await store.patterns(.lap)[0]
            edited.status = .paused
            try await store.save(edited, expectedHash: hash, reason: "止める")
        }
    }
}
