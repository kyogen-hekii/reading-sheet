import Foundation
import RSFlow
import RSFormat
import Testing

@Suite("実行状態の再生")
struct StateTests {
    private func author(_ device: String, _ clock: TestClock) -> OpAuthor {
        OpAuthor(clock: HLC(device: device, now: { clock.ms }), session: "20261230T091203-k3x9")
    }

    /// op は、書いて読み直しても同じ。
    @Test func 往復() throws {
        var author = author("ipad-3fa1c2d0", TestClock())
        let id = FlowInstanceID(run: "fr-1-lap-k3x9", sid: "L1", key: "r-ch03@e-1")
        let ops: [FlowOp] = [
            .bind(FlowBinding(slot: .lap, flow: "wf-20261229-0002", scope: .period(from: "2027-01-05", to: "2027-01-11"), note: "試す")),
            .bind(FlowBinding(slot: .typeset, flow: "wf-20261229-0004", rev: .fixed(3), scope: .lap(2))),
            .bind(FlowBinding(slot: .extra, flow: "wf-20261229-0004", scope: .always)), .bind(FlowBinding(slot: .extra, flow: "w", scope: .book)),
            .unbind("fb-1"), .start(.init(run: "fr-1-lap-k3x9", slot: .lap, pattern: FlowReference(flow: "w", rev: 1), lap: 1, binding: "seed")),
            .phase(run: "fr-1-lap-k3x9", phase: "pass"),
            .step(FlowStepRecord(
                id: id, state: .running, by: .user, result: ["queued": true], xid: "x", costUSD: 0.5,
                start: FlowStart(event: "lap.ended", args: ["lap": 1]), pending: [FlowStep.Action("mic.arm"), FlowStep.Action("lap.start", ["kind": "deepen"])])),
            .step(FlowStepRecord(id: id, state: .done, by: .app)),
            .patch(run: "fr-1-lap-k3x9", FlowPatch(id: "fp-1", edits: [
                .insert(after: nil, step: FlowSeeds.patterns[0].steps[0]), .insert(after: "L1", step: FlowSeeds.patterns[2].steps[0]),
                .set(sid: "L1", path: "title", value: "x"), .setParameter(name: "after_chapter", value: "stop"), .disable(sid: "L1"),
                .enable(sid: "L1"), .move(sid: "L1", after: "L2"), .move(sid: "L1", after: nil),
            ], reason: "理由", via: .notectl)),
            .unpatch(run: "fr-1-lap-k3x9", patch: "fp-1"),
            .switchPattern(run: "fr-1-lap-k3x9", FlowSwitch(to: FlowReference(flow: "w", rev: 2), mode: .now, cause: .revision, map: ["a": "b"])),
            .end(run: "fr-1-lap-k3x9", .nextLap), .saved(run: "fr-1-lap-k3x9", FlowReference(flow: "w", rev: 2), isRevision: true, patches: ["fp-1"]),
        ]
        for op in ops {
            let line = try author.op(op.body, lap: 1).line()
            #expect(try FlowOp(Op(line: line)) == op)
        }
    }

    @Test func 設計書の割り当ての例() throws {
        let line = """
            {"v":1,"id":"ipad-3fa1c2d0.20270105T081500-m2q8.3","hlc":"2027-01-04T23:15:02.118Z~0000~ipad-3fa1c2d0","grp":"ipad-3fa1c2d0.20270105T081500-m2q8.g3","op":"flow.bind","bind_id":"fb-20270105-0003","slot":"lap","flow":"wf-20261229-0002","rev":"latest","scope":{"kind":"period","from":"2027-01-05","to":"2027-01-11"},"note":"今週は通し聞きで試す"}
            """
        #expect(try FlowOp(Op(line: Data(line.utf8))) == .bind(FlowBinding(
            id: "fb-20270105-0003", slot: .lap, flow: "wf-20261229-0002", scope: .period(from: "2027-01-05", to: "2027-01-11"), note: "今週は通し聞きで試す")))
    }

    /// 2 台の端末が勝手に書いた op を、どの順に・何度取り込んでも同じ状態になる。
    @Test(arguments: 0..<20) func 順番によらない(_ seed: UInt64) throws {
        var random = SeededRandom(seed)
        let clock = TestClock()
        var authors = [author("ipad-3fa1c2d0", clock), author("ipad-99999999", clock)]
        let runs = ["fr-1-lap-aaaa", "fr-1-typeset-bbbb"]
        var ops: [Op] = []
        for i in 0..<120 {
            clock.advance(Int64.random(in: 0...3, using: &random))
            let run = runs.randomElement(using: &random)!, n = Int.random(in: 0..<3, using: &random)
            let op: FlowOp = switch Int.random(in: 0..<12, using: &random) {
            case 0: .start(.init(run: run, slot: .lap, pattern: FlowReference(flow: "w\(n)", rev: 1), lap: 1, binding: "seed"))
            case 1: .phase(run: run, phase: "p\(n)")
            case 2: .patch(run: run, FlowPatch(id: "fp-\(i)", edits: [.disable(sid: "S\(n)")], via: .ui))
            case 3: .unpatch(run: run, patch: "fp-\(Int.random(in: 0..<120, using: &random))")
            case 4: .switchPattern(run: run, FlowSwitch(to: FlowReference(flow: "w\(n)", rev: 2), mode: .now, cause: .user))
            case 5: n == 0 ? .end(run: run, .abandoned) : .bind(FlowBinding(id: "fb-\(n)", slot: .lap, flow: "w\(i)", scope: .book))
            case 6: n == 0 ? .unbind("fb-\(i % 3)") : .saved(run: run, FlowReference(flow: "w", rev: i), isRevision: false, patches: [])
            default: .step(FlowStepRecord(
                id: FlowInstanceID(run: run, sid: "S\(n)", key: "k"), state: FlowStepState.allCases.randomElement(using: &random)!, by: .app,
                result: ["i": JSONValue(i)], start: Bool.random(using: &random) ? FlowStart(event: "e", args: ["i": JSONValue(i)]) : nil))
            }
            ops.append(authors[Int.random(in: 0...1, using: &random)].op(op.body, lap: 1))
        }
        let expected = FlowState(ops: ops)
        #expect(expected.issues.isEmpty)
        for _ in 0..<5 {
            #expect(FlowState(ops: ops.shuffled(using: &random)) == expected)
            #expect(FlowState(ops: (ops + ops.prefix(40)).shuffled(using: &random)) == expected)
        }
    }

    @Test func 終わりの状態から戻らない() {
        let clock = TestClock(), id = FlowInstanceID(run: "fr-1-lap-aaaa", sid: "S", key: "k")
        var author = author("ipad-3fa1c2d0", clock)
        func state(_ list: FlowStepState...) -> FlowStepState? {
            var state = FlowState()
            for next in list {
                clock.advance(10)
                state.merge(author.op(FlowOp.step(FlowStepRecord(id: id, state: next, by: .app)).body))
            }
            return state.instance(id)?.state
        }
        #expect(state(.offered, .running, .done, .offered) == .done)
        #expect(state(.offered, .dismissed, .running) == .dismissed)
        #expect(state(.running, .offered) == .running)
        // 片方の端末で閉じ、もう片方で実行し終えていたら、行われた方を採る
        #expect(state(.offered, .dismissed, .running, .done) == .done)
    }

    /// 実行の記録は undo の対象にならない。差し込みや割り当ては戻せる。
    @Test func undoとの関係() async throws {
        let s = Stage()
        try await s.runner.attach()
        let run = await s.run(.landing).id
        try await s.send("thread.closed", ["thread": "th-1", "turns": 3, "targets": 1])
        try await s.runner.patch(run: run, [.disable(sid: "D2")], via: .ui)
        for op in await s.sheet.log {
            let name = op.body.name
            guard name == "flow.step" || name == "flow.run.patch", let group = op.grp else { continue }
            _ = await s.sheet.write(.undo(grp: group))
        }
        try await s.runner.reload()
        #expect(await s.state("D2", "th-1") == .done)
        #expect(await s.run(.landing).patches.isEmpty)
        _ = await s.tools.take()
        try await s.send("thread.closed", ["thread": "th-1", "turns": 5, "targets": 1])
        #expect(await s.tools.take().isEmpty)
    }
}

@Suite("割り当ての解決")
struct ResolverTests {
    private var library: FlowLibrary {
        var library = FlowLibrary.seeds
        for (n, status) in [(1, FlowPattern.Status.active), (2, .active), (3, .active), (4, .paused)] {
            var p = FlowSeeds.patterns[0]
            p.id = "wf-20270101-000\(n)"
            p.status = status
            library.add(p)
        }
        var next = FlowSeeds.patterns[0]
        next.id = "wf-20270101-0001"
        next.rev = 2
        library.add(next)
        var future = next
        future.id = "wf-20270101-0005"
        future.vocab = "rs-flow-vocab/9"
        library.add(future)
        return library
    }
    private func resolve(_ bindings: [(Int, FlowBinding.Scope)], rev: FlowBinding.Revision = .latest, lap: Int = 2, today: String = "2027-01-07") -> String? {
        let list = bindings.enumerated().map { i, b in
            FlowRun.Stamped(
                stamp: Stamp(hlc: HLCTime(wallMS: Int64(i), counter: 0, device: "ipad-3fa1c2d0"), opID: "\(i)"),
                value: FlowBinding(id: "fb-\(i)", slot: .lap, flow: "wf-20270101-000\(b.0)", rev: rev, scope: b.1))
        }
        let r = FlowResolver(sheet: list.filter { $0.value.belongsToSheet }, system: list.filter { !$0.value.belongsToSheet }, library: library)
            .resolve(slot: .lap, lap: lap, today: today)
        return r.map { "\($0.pattern.flow.suffix(4))/\($0.pattern.rev) \($0.binding)" }
    }

    @Test func 範囲の順序() {
        let week = FlowBinding.Scope.period(from: "2027-01-05", to: "2027-01-11")
        let all: [(Int, FlowBinding.Scope)] = [(1, .lap(2)), (2, .book), (3, week), (1, .always)]
        #expect(resolve(all) == "0001/2 fb-0")
        #expect(resolve(all, lap: 3) == "0002/1 fb-1")
        #expect(resolve(Array(all.dropFirst(2))) == "0003/1 fb-0")
        #expect(resolve(Array(all.dropFirst(2)), today: "2027-01-12") == "0001/2 fb-1")
        #expect(resolve(Array(all.dropFirst(2)), today: "2027-01-05") == "0003/1 fb-0")
        #expect(resolve(Array(all.dropFirst(2)), today: "2027-01-11") == "0003/1 fb-0")
        #expect(resolve([]) == "0001/1 seed")
    }
    @Test func 重なった期間は新しいもの() {
        #expect(resolve([(1, .period(from: "2027-01-01", to: "2027-01-31")), (3, .period(from: "2027-01-07", to: "2027-01-07"))]) == "0003/1 fb-1")
    }
    @Test func 版の指定() { #expect(resolve([(1, .book)], rev: .fixed(1)) == "0001/1 fb-0") }
    @Test func 使えないものは飛ばす() {
        #expect(resolve([(2, .always), (4, .book)]) == "0002/1 fb-0")
        #expect(resolve([(2, .always), (9, .book)]) == "0002/1 fb-0")
        // 知らない大版の語彙なら、その区分は初期在庫の既定で運ぶ
        #expect(resolve([(2, .always), (5, .book)]) == "0001/1 seed")
    }
}
