import Foundation
import RSFlow
import RSFormat

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64
    init(_ ms: Int64 = 1_767_000_000_000) { value = ms }
    var ms: Int64 { lock.withLock { value } }
    func advance(_ ms: Int64) { lock.withLock { value += ms } }
    func advance(hours: Double) { advance(Int64(hours * 3_600_000)) }
}

/// 試験用のシート。op は RSFormat の本物の状態に入れ、1 行の JSON に直してから読み直す。
actor FakeSheet: FlowSheet {
    nonisolated let sheetID = "5546a631-49d9-5c5e-b9e1-7a3b5eb6e2d5"
    nonisolated let bookID = "b0042"
    nonisolated let bookTitle = "試験の本"
    nonisolated let device: String
    private(set) var log: [Op] = []
    private var state = SheetState()
    private var author: OpAuthor
    private var base: FlowFacts

    init(device: String = "ipad-3fa1c2d0", clock: TestClock, session: String = "20261230T091203-k3x9", log: [Op] = [], facts: FlowFacts) {
        self.device = device
        author = OpAuthor(clock: HLC(device: device, now: { clock.ms }), session: session)
        base = facts
        self.log = log
        state = Replay.apply(state, log)
        for op in log { author.clock.observe(op.hlc) }
    }

    /// ほかの端末の op を取り込む。
    func receive(_ ops: [Op]) {
        for op in ops where !log.contains(where: { $0.id == op.id }) {
            log.append(op)
            state.merge(op)
            author.clock.observe(op.hlc)
        }
    }

    func flowOps() -> [Op] { state.flowOps }
    func append(_ drafts: [FlowDraft]) throws -> [Op] {
        let group = author.beginAutomaticGroup()
        var out: [Op] = []
        for draft in drafts {
            let op = try Op(line: author.op(draft.body, grp: group, lap: draft.lap).line())
            out.append(op)
            log.append(op)
            state.merge(op)
        }
        return out
    }
    func write(_ body: OpBody) -> Op {
        let op = author.op(body, grp: author.beginGroup())
        log.append(op)
        state.merge(op)
        return op
    }
    func facts() -> FlowFacts {
        var out = base
        out.lap = state.currentLap?.number ?? 0
        out.lapKind = state.currentLap?.kind
        return out
    }
    func set(_ change: @Sendable (inout FlowFacts) -> Void) { change(&base) }
}

/// 呼ばれた操作を記録し、決めた結果を返す。
actor FakeTools: FlowActionHandler {
    struct Call: Equatable, Sendable {
        var action: String
        var args: JSONObject
        var context: FlowActionContext
    }
    private(set) var calls: [Call] = []
    private var results: [String: [ActionResult]] = [:]

    /// 次からの結果。尽きたら `.done()`
    func answer(_ action: String, _ list: ActionResult...) { results[action] = list }

    func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) -> ActionResult {
        calls.append(Call(action: action, args: args, context: context))
        guard var list = results[action], !list.isEmpty else { return .done() }
        let next = list.removeFirst()
        results[action] = list
        return next
    }
    /// `名前 引数` の形（前回の `take` の後の分）
    func take() -> [String] {
        defer { calls = [] }
        return calls.map { call in
            let args = (try? JSONValue.object(call.args).serialized()).map { String(decoding: $0, as: UTF8.self) } ?? "?"
            return call.args.isEmpty ? call.action : "\(call.action) \(args)"
        }
    }
}

/// 3 章の本を 1 冊開いた状態。
struct Stage: Sendable {
    let clock: TestClock
    let sheet: FakeSheet
    let tools = FakeTools()
    let runner: FlowRunner
    static let chapters = 3

    init(
        clock: TestClock = TestClock(), device: String = "ipad-3fa1c2d0", session: String = "20261230T091203-k3x9", log: [Op] = [],
        library: FlowLibrary = .seeds, system: [FlowRun.Stamped<FlowBinding>] = [], store: FlowStore? = nil, facts: FlowFacts? = nil
    ) {
        var start = facts ?? FlowFacts(today: "2026-12-30")
        start.chaptersTotal = Self.chapters
        self.clock = clock
        sheet = FakeSheet(device: device, clock: clock, session: session, log: log, facts: start)
        runner = FlowRunner(sheet: sheet, handler: tools, library: library, systemBindings: system, store: store, now: { clock.ms })
    }

    /// 同じログから開き直す（アプリの再起動）。
    func reopened(session: String = "20261230T100000-m2q8", library: FlowLibrary = .seeds, store: FlowStore? = nil) async -> Stage {
        var facts = await sheet.facts()
        facts.chaptersTotal = Self.chapters
        return Stage(clock: clock, session: session, log: await sheet.log, library: library, store: store, facts: facts)
    }

    static func chapter(_ n: Int, of total: Int = chapters) -> JSONObject {
        let id = String(format: "ch%02d", n), next = String(format: "ch%02d", n + 1)
        return [
            "chapter_id": .string(id), "rid": .string("r-" + id), "index": JSONValue(n), "is_last": .bool(n == total),
            "next_chapter_id": n == total ? .null : .string(next), "next_rid": n == total ? .null : .string("r-" + next),
        ]
    }

    func send(_ name: String, _ args: JSONObject = [:], id: String? = nil) async throws {
        clock.advance(1000)
        try await runner.handle(FlowEvent(name, args, id: id))
        await runner.settle()
    }
    /// 章を聞き始めてから聞き終えるまで。
    func listen(_ n: Int) async throws {
        try await send("chapter.play.started", Self.chapter(n))
        try await send("chapter.play.near_end", Self.chapter(n))
        await sheet.set { $0.chaptersListened = max($0.chaptersListened, n) }
        try await send("chapter.play.ended", Self.chapter(n))
    }
    func chips() async -> [String] { await runner.offers().map(\.text) }
    func press(_ text: String, option: Int? = nil) async throws {
        guard let offer = await runner.offers().first(where: { $0.text == text }) else { throw Missing(text: text) }
        clock.advance(1000)
        try await runner.accept(offer.id, option: option)
        await runner.settle()
    }
    struct Missing: Error { var text: String }

    func state(_ sid: String, _ key: String, lap: Int? = nil) async -> FlowStepState? {
        let runs = await runner.state.runs.filter { lap == nil || $0.lap == lap }
        return runs.compactMap { $0.instances[sid]?[key]?.state }.last
    }
    func run(_ slot: FlowSlot) async -> FlowRun { await runner.current(slot)!.run }
}

/// 再現できる乱数（SplitMix64）。
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
