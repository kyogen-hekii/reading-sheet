import Foundation
import RSFlow
import RSFormat
import Testing

private func library(_ patterns: FlowPattern...) -> FlowLibrary {
    var library = FlowLibrary.seeds
    for pattern in patterns { library.add(pattern) }
    return library
}
private func opened(_ library: FlowLibrary, _ bindings: FlowBinding...) async throws -> Stage {
    let stage = Stage(library: library)
    for binding in bindings { _ = await stage.sheet.write(FlowOp.bind(binding).body) }
    try await stage.runner.attach()
    return stage
}
/// `extra` に 1 つだけパターンを入れて開く。
private func opened(params: JSONObject = [:], _ steps: JSONValue...) async throws -> Stage {
    let pattern = try makePattern(params: params, steps)
    #expect(FlowValidate.check(pattern).filter { $0.severity == .error }.isEmpty)
    return try await opened(library(pattern), FlowBinding(slot: .extra, flow: pattern.id, scope: .book))
}

@Suite("差し込み")
struct PatchTests {
    private func checklist(_ sid: String) throws -> FlowStep {
        try FlowStep(json: makeStep(sid, on: "chapter.play.ended", [
            "actor": "user", "repeat": "per_chapter", "do": [["action": "checklist.show", "args": ["text": "拾いを 3 つ選んで残す"]]],
        ]))
    }

    @Test func その周回だけに効く() async throws {
        let s = try await opened(.seeds)
        try await s.listen(1)
        let run = await s.run(.lap).id
        let sid = try await s.runner.nextStepID(run: run)
        #expect(sid == "u-0001")
        try await s.runner.patch(run: run, [.insert(after: "L3", step: try checklist(sid)), .disable(sid: "L2")], via: .ui)
        #expect(try await s.runner.nextStepID(run: run) == "u-0002")
        // 過ぎた章末では発動しない
        await s.runner.settle()
        _ = await s.tools.take()
        try await s.listen(2)
        var calls = await s.tools.take()
        #expect(calls.contains(#"checklist.show {"text":"拾いを 3 つ選んで残す"}"#))
        #expect(!calls.contains { $0.hasPrefix("player.set") })

        try await s.listen(3)
        #expect(await s.chips().contains("この周回の運び方を残す"))
        try await s.press("2周目（詰め）を始める")
        _ = await s.tools.take()
        try await s.listen(1)
        calls = await s.tools.take()
        #expect(!calls.contains { $0.hasPrefix("checklist") })
        #expect(calls.contains { $0.hasPrefix("player.set") })
    }

    @Test func 不正なものは書かない() async throws {
        let s = try await opened(.seeds)
        let count = await s.sheet.log.count, run = await s.run(.lap).id
        await #expect(throws: FlowError.self) { try await s.runner.patch(run: run, [.disable(sid: "X")], via: .ui) }
        await #expect(throws: FlowError.unknownRun("fr-9")) { try await s.runner.patch(run: "fr-9", [.disable(sid: "L1")], via: .ui) }
        #expect(await s.sheet.log.count == count)
    }

    /// 「このチップを今後出さない」: 出ているチップも消える。取り消せば、次の実例から戻る。
    @Test func 止めたステップのチップは消える() async throws {
        let s = try await opened(.seeds)
        try await s.send("akapen.pending", ["rid": "r-ch01", "marks": 1])
        let run = await s.run(.typeset).id
        let patch = try await s.runner.patch(run: run, [.disable(sid: "T4")], via: .ui)
        #expect(await s.chips().isEmpty)
        #expect(await s.state("T4", "r-ch01@none") == .cancelled)
        try await s.send("akapen.pending", ["rid": "r-ch02", "marks": 1])
        #expect(await s.chips().isEmpty)
        try await s.runner.unpatch(run: run, patch)
        try await s.send("akapen.pending", ["rid": "r-ch02", "marks": 2])
        #expect(await s.chips() == ["赤ペンを反映"])
    }

    /// 待つ操作を持つユーザーのステップは、ユーザーがチェックするまで続き、周回が終われば期限切れになる。
    @Test func チェックリスト() async throws {
        let s = try await opened(.seeds)
        let run = await s.run(.lap).id
        try await s.runner.patch(run: run, [.insert(after: nil, step: try checklist("u-0001"))], via: .voice)
        await s.tools.answer("checklist.show", .queued, .queued)
        try await s.listen(1)
        try await s.listen(2)
        try await s.runner.finish(FlowInstanceID(run: run, sid: "u-0001", key: "ch01"), .done())
        await s.runner.settle()
        #expect(await s.state("u-0001", "ch01") == .done)
        #expect(await s.state("u-0001", "ch02") == .running)
        try await s.runner.startLap(kind: "deepen")
        await s.runner.settle()
        #expect(await s.state("u-0001", "ch02", lap: 1) == .expired)
    }
}

@Suite("割り当てと乗り換え")
struct SwitchTests {
    /// WS1 の L7 の文言だけを変えて L9 を無くし、`catch_up` のステップを足した版。
    private func revised(_ change: (inout FlowPattern) -> Void) -> FlowPattern {
        var pattern = FlowSeeds.patterns[0]
        pattern.rev = 2
        pattern.changelog.append(["rev": 2, "at": "2027-01-02T00:00:00+09:00", "by": "app", "reason": "試験"])
        change(&pattern)
        return pattern
    }

    @Test func 割り当てを変えると次の区切りで移る() async throws {
        var ws2 = FlowSeeds.patterns[1]
        ws2.status = .active
        let s = try await opened(library(ws2))
        try await s.listen(1)
        try await s.runner.bind(FlowBinding(slot: .lap, flow: ws2.id, scope: .lap(1)))
        #expect(await s.run(.lap).pattern.flow == FlowSeeds.patterns[0].id)
        #expect(await s.runner.pendingSwitches.count == 1)
        _ = await s.tools.take()
        try await s.send("chapter.play.started", Stage.chapter(2))
        try await s.send("chapter.play.near_end", Stage.chapter(2))
        #expect(await s.tools.take().contains(#"player.set {"after_chapter":"stop"}"#), "章の途中では変わらない")
        try await s.send("chapter.play.ended", Stage.chapter(2))
        #expect(await s.run(.lap).pattern == ws2.reference)
        #expect(await s.run(.lap).phase == "pass")
        #expect(await s.state("L4", "ch01") == .done, "終わったものは残る")
        _ = await s.tools.take()
        try await s.send("chapter.play.near_end", Stage.chapter(3))
        #expect(await s.tools.take().contains(#"player.set {"after_chapter":"continue"}"#))

        // 取り消すと、もとに戻る
        let bind = await s.runner.state.bindings[0].value.id
        try await s.runner.unbind(bind)
        try await s.send("app.foreground")
        #expect(await s.run(.lap).pattern == FlowSeeds.patterns[0].reference)
    }

    @Test func 費用のかかる操作が動いている間は前面に来ても移らない() async throws {
        var ws6 = FlowSeeds.patterns[5]
        ws6.status = .active
        let s = try await opened(library(ws6))
        await s.tools.answer("conclude.run", .queued)
        try await s.send("thread.closed", ["thread": "th-1", "turns": 3, "targets": 1])
        try await s.runner.bind(FlowBinding(slot: .landing, flow: ws6.id, scope: .book))
        try await s.send("app.foreground")
        #expect(await s.run(.landing).switches.isEmpty)
        // 実行中のものは古い定義のまま終え、続きのまだ始まっていないステップは新しい版に従う
        try await s.send("chapter.play.ended", Stage.chapter(1))
        #expect(await s.run(.landing).pattern == ws6.reference)
        try await s.runner.finish(FlowInstanceID(run: await s.run(.landing).id, sid: "D1", key: "th-1"), .done())
        await s.runner.settle()
        #expect(await s.tools.take().last == #"conclusion.place {"thread":"th-1","mode":"ghost"}"#)
    }

    @Test func 改訂は知らせるだけで黙って移らない() async throws {
        let s = try await opened(.seeds)
        try await s.listen(1)
        let next = revised { $0.params["after_chapter"] = "continue"; $0.steps.removeAll { $0.sid == "L9" } }
        try await s.runner.update(library: library(next), systemBindings: [])
        try await s.send("app.foreground")
        let run = await s.run(.lap)
        #expect(run.pattern.rev == 1)
        let notices = await s.runner.revisionNotices()
        #expect(notices.map(\.to) == [next.reference])
        #expect(notices.map(\.changes) == [2])
        // 次の周回からは新しい版
        try await s.runner.startLap(kind: "deepen")
        #expect(await s.run(.lap).pattern.rev == 2)
        #expect(await s.runner.revisionNotices().isEmpty)
    }

    /// §15.4.8 の表。
    @Test func 乗り換えの引き継ぎ() async throws {
        let s = try await opened(.seeds)
        for n in 1...3 { try await s.listen(n) }
        let run = await s.run(.typeset)
        await s.sheet.set { $0.regions["r-ch02"] = .init(phase: "first", materialSinceEdition: 7, edition: "e-1") }
        try await s.send("akapen.pending", ["rid": "r-ch01", "marks": 1])
        try await s.runner.dismiss(await s.runner.offers().first { $0.text == "赤ペンを反映" }!.id)

        var next = FlowSeeds.patterns[2]
        next.rev = 2
        next.changelog.append(["rev": 2, "at": "2027-01-02T00:00:00+09:00", "by": "app", "reason": "試験"])
        next.steps[0].offer?.text = "全章を清書"
        next.steps[1].sid = "T2b"
        next.steps[1].catchUp = true
        var quiet = next.steps[1]
        quiet.sid = "T7"
        quiet.catchUp = false
        next.steps.append(quiet)
        #expect(FlowValidate.check(next).isEmpty)
        try await s.runner.update(library: library(next), systemBindings: [])
        #expect(await s.chips().contains("初版を作る（全章）"))
        try await s.runner.switchTo(run: run.id, next.reference, mode: .now, cause: .revision)

        let chips = await s.chips()
        #expect(chips.contains("全章を清書"), "同じ sid のチップは新しい文言で作り直す")
        #expect(chips.filter { $0 == "清書" }.count == 1, "増えたステップのうち、catch_up のものだけを今の状態で判定する")
        #expect(await s.state("T2b", "r-ch02@e-1") == .offered)
        #expect(await s.state("T7", "r-ch02@e-1") == nil)
        #expect(!chips.contains("赤ペンを反映"), "閉じたものは、やり直さない")

        // 名前の変わったステップは、対応づければ同じものとして数える
        var renamed = next
        renamed.rev = 3
        renamed.changelog.append(["rev": 3, "at": "2027-01-03T00:00:00+09:00", "by": "app", "reason": "試験"])
        renamed.steps[1].sid = "T2c"
        try await s.runner.update(library: library(next, renamed), systemBindings: [])
        try await s.runner.switchTo(run: run.id, renamed.reference, mode: .now, cause: .revision, map: ["T2b": "T2c"])
        #expect(await s.chips().filter { $0 == "清書" }.count == 1)
        #expect(await s.state("T2c", "r-ch02@e-1") == nil)

        // 無くなったステップのチップは取り下げる
        var removed = renamed
        removed.rev = 4
        removed.changelog.append(["rev": 4, "at": "2027-01-04T00:00:00+09:00", "by": "app", "reason": "試験"])
        removed.steps.removeAll { $0.sid == "T2c" || $0.sid == "T1" }
        try await s.runner.update(library: library(next, renamed, removed), systemBindings: [])
        try await s.runner.switchTo(run: run.id, removed.reference, mode: .now, cause: .revision)
        #expect(await s.state("T1", "lap1") == .cancelled)
        #expect(await s.state("T2b", "r-ch02@e-1") == .cancelled)
    }

    /// 実行中のものは、始めたときの定義のまま終える。差し込みを取り消した後も同じ。
    @Test func 実行中のものは古い定義で終える() async throws {
        let next = revised { p in
            let i = p.steps.firstIndex { $0.sid == "L4" }!
            p.steps[i].doneOn = [FlowTrigger("app.background")]
        }
        let s = try await opened(.seeds)
        try await s.runner.update(library: library(next), systemBindings: [])
        try await s.send("chapter.play.started", Stage.chapter(1))
        try await s.runner.switchTo(run: await s.run(.lap).id, next.reference, mode: .now)
        try await s.send("app.background")
        #expect(await s.state("L4", "ch01") == .running)
        try await s.send("chapter.play.ended", Stage.chapter(1))
        #expect(await s.state("L4", "ch01") == .done)
        // 次の実例からは新しい定義
        try await s.send("chapter.play.started", Stage.chapter(2))
        try await s.send("chapter.play.ended", Stage.chapter(2))
        #expect(await s.state("L4", "ch02") == .running)
        try await s.send("app.background")
        #expect(await s.state("L4", "ch02") == .done)
    }

    @Test func 段が無ければ選んでもらう() async throws {
        let other = revised { p in
            p.phases = [.init(id: "first", lapKind: "pass")]
            p.steps = p.steps.map { var s = $0; if s.sid == "L2" { s.phase = "first" }; return s }
        }
        let s = try await opened(.seeds)
        try await s.runner.update(library: library(other), systemBindings: [])
        let id = await s.run(.lap).id
        try await s.runner.switchTo(run: id, other.reference, mode: .now)
        var current = await s.runner.current(.lap)!
        #expect(current.definition.needsPhase(current.run.phase))
        try await s.send("chapter.play.near_end", Stage.chapter(1))
        #expect(await s.tools.take().isEmpty, "段を指定したステップは、選ぶまで働かない")
        try await s.runner.choosePhase(run: id, "first")
        current = await s.runner.current(.lap)!
        #expect(!current.definition.needsPhase(current.run.phase))
        try await s.send("chapter.play.near_end", Stage.chapter(1))
        #expect(await s.tools.take().count == 2)
    }

    @Test func 差し込みは新しい版にも重なり_対象が無ければ無効になる() async throws {
        let s = try await opened(.seeds)
        let id = await s.run(.lap).id
        try await s.runner.patch(run: id, [.disable(sid: "L9"), .disable(sid: "L2")], via: .ui)
        let next = revised { $0.steps.removeAll { $0.sid == "L9" } }
        try await s.runner.update(library: library(next), systemBindings: [])
        try await s.runner.switchTo(run: id, next.reference, mode: .now)
        let definition = await s.runner.current(.lap)!.definition
        #expect(definition.step("L2")?.isEnabled == false)
        #expect(definition.inactive.count == 1)
    }

    /// 乗り換えた後に周回だけの選択を上書きするのは、新しく作った割り当てだけ。
    @Test func ユーザーの乗り換えは割り当てより優先する() async throws {
        var ws2 = FlowSeeds.patterns[1]
        ws2.status = .active
        let s = try await opened(library(ws2))
        try await s.runner.switchTo(run: await s.run(.lap).id, ws2.reference, mode: .now)
        try await s.send("app.foreground")
        try await s.send("chapter.play.ended", Stage.chapter(1))
        #expect(await s.run(.lap).pattern == ws2.reference)
        s.clock.advance(1000)
        try await s.runner.bind(FlowBinding(slot: .lap, flow: FlowSeeds.patterns[0].id, scope: .book))
        try await s.send("app.foreground")
        #expect(await s.run(.lap).pattern == FlowSeeds.patterns[0].reference)
    }

    @Test func そのほかの区分は同時に働く() async throws {
        let one = try makePattern(id: "wf-20270101-0001", [makeStep("A", on: "sheet.opened")])
        let two = try makePattern(id: "wf-20270101-0002", [makeStep("A", on: "sheet.opened", ["do": [["action": "notify.local", "args": ["text": "x"]]]])])
        let first = FlowBinding(slot: .extra, flow: one.id, scope: .book), second = FlowBinding(slot: .extra, flow: two.id, scope: .book)
        let s = try await opened(library(one, two), first, second)
        try await s.send("sheet.opened", ["sheet_id": "x"])
        #expect(await Set(s.tools.take()) == ["mic.arm", #"notify.local {"text":"x"}"#])
        try await s.runner.unbind(second.id)
        try await s.send("sheet.opened", ["sheet_id": "x"])
        #expect(await s.tools.take() == ["mic.arm"])
        let runs = await s.runner.state.runs.filter { $0.slot == .extra }
        #expect(runs.first { $0.binding == first.id }?.isActive == true)
        #expect(runs.first { $0.binding == second.id }?.ended == .abandoned)
    }
}

@Suite("実行")
struct RunnerTests {
    @Test func 失敗の扱い() async throws {
        func step(_ sid: String, _ then: String, retry: Int = 0) -> JSONValue {
            makeStep(sid, on: "sheet.opened", ["on_fail": ["retry": JSONValue(retry), "then": .string(then)], "do": [["action": "notify.local", "args": ["text": .string(sid)]]]])
        }
        let s = try await opened(step("skip", "skip"))
        await s.tools.answer("notify.local", .failed("x"))
        try await s.send("sheet.opened", ["sheet_id": "x"], id: "e1")
        #expect(await s.state("skip", "e1") == .skipped)
        #expect(await s.chips().isEmpty)

        let t = try await opened(step("hold", "hold", retry: 2))
        await t.tools.answer("notify.local", .failed("1"), .failed("2"), .failed("3"))
        try await t.send("sheet.opened", ["sheet_id": "x"], id: "e1")
        #expect(await t.tools.calls.map(\.context.attempt) == [0, 1, 2])
        #expect(await t.state("hold", "e1") == .failed)
        #expect(await t.chips().isEmpty)
        try await t.runner.retry(FlowInstanceID(run: await t.runner.current(.extra)!.run.id, sid: "hold", key: "e1"))
        try await t.press("失敗しました（再試行）")
        #expect(await t.state("hold", "e1#2") == .done)

        let u = try await opened(step("again", "hold", retry: 1))
        await u.tools.answer("notify.local", .failed("1"), .done(["ok": true]))
        try await u.send("sheet.opened", ["sheet_id": "x"], id: "e1")
        #expect(await u.state("again", "e1") == .done)
    }

    @Test func 操作は順に行い_待っている間は次へ進まない() async throws {
        let s = try await opened(makeStep(on: "sheet.opened", ["do": [
            ["action": "notify.local", "args": ["text": "1"]], ["action": "mic.arm", "args": [:]], ["action": "notify.local", "args": ["text": "3"]],
        ]]))
        await s.tools.answer("mic.arm", .queued)
        await s.tools.answer("notify.local", .done(["n": 1]), .done(["n": 3]))
        try await s.send("sheet.opened", ["sheet_id": "x"], id: "e1")
        #expect(await s.tools.calls.map(\.context.index) == [0, 1])
        try await s.runner.finish(FlowInstanceID(run: await s.runner.current(.extra)!.run.id, sid: "S1", key: "e1"), .done())
        await s.runner.settle()
        #expect(await s.tools.calls.map(\.context.index) == [0, 1, 2])
        #expect(await s.runner.current(.extra)!.run.instances["S1"]?["e1"]?.result == ["results": [["n": 1], ["n": 3]]])
    }

    @Test func 期限の過ぎたチップは消える() async throws {
        let s = try await opened(.seeds)
        for n in 1...3 { try await s.listen(n) }
        s.clock.advance(hours: 167)
        try await s.send("app.foreground")
        #expect(await s.chips().count == 3)
        s.clock.advance(hours: 2)
        try await s.send("app.foreground")
        #expect(await s.chips().isEmpty)
        #expect(await s.state("L7", "lap1") == .expired)
        await #expect(throws: FlowError.self) {
            try await s.runner.accept(FlowInstanceID(run: await s.run(.lap).id, sid: "L7", key: "lap1"))
        }
    }

    @Test func 最短の間隔() async throws {
        let s = try await opened(makeStep(on: "sheet.opened", ["cooldown_s": 60]))
        for _ in 0..<3 { try await s.send("sheet.opened", ["sheet_id": "x"]) }
        #expect(await s.tools.take() == ["mic.arm"])
        s.clock.advance(60_000)
        try await s.send("sheet.opened", ["sheet_id": "x"])
        #expect(await s.tools.take() == ["mic.arm"])
    }

    /// `step.ended` や自前の事象が輪になっていても止まる（§15.4.10）。
    @Test func 輪になっても止まる() async throws {
        func after(_ sid: String, _ previous: String) -> JSONValue {
            makeStep(sid, on: "step.ended", ["on": ["event": "step.ended", "where": ["sid": .string(previous)]]])
        }
        let s = try await opened(makeStep("S", on: "sheet.opened"), after("A", "S"), after("B", "A"), after("C", "B"))
        var pattern = await s.runner.current(.extra)!.definition.pattern
        pattern.steps[1].on = FlowTrigger("step.ended")
        let t = try await opened(library(pattern), FlowBinding(slot: .extra, flow: pattern.id, scope: .book))
        try await t.send("sheet.opened", ["sheet_id": "x"])
        #expect(await t.tools.take().count == 4)

        let u = try await opened(
            makeStep("S", on: "sheet.opened", ["do": [["action": "flow.emit", "args": ["name": "ping", "args": [:]]]]]),
            makeStep("E", on: "flow.signal", ["on": ["event": "flow.signal", "where": ["name": "ping"]], "do": [["action": "flow.emit", "args": ["name": "ping", "args": [:]]]]]))
        try await u.send("sheet.opened", ["sheet_id": "x"])
        #expect(await u.runner.current(.extra)!.run.allInstances.count == 2)

        // 周回が周回を始め続けるパターンは、深さで打ち切って知らせる
        let v = try await opened(makeStep("S", on: "lap.started", ["repeat": "per_lap", "do": [["action": "lap.start", "args": ["kind": "deepen"]]]]))
        try await v.runner.startLap(kind: "pass")
        await v.runner.settle()
        #expect(await v.sheet.facts().lap < 40)
        #expect(await !v.runner.problems.isEmpty)
    }

    /// 起動時に出し直すのは、終了の直前に終わったものだけ。とっくに済んだステップの続きが、後から動き出すことは無い。
    @Test func 起動のたびに過去の続きが動き出さない() async throws {
        let first = makeStep("A", on: "akapen.pending", ["repeat": "per_event"])
        func after(_ changes: JSONObject) -> JSONValue {
            var o: JSONObject = ["on": ["event": "step.ended", "where": ["sid": "A", "state": "done"]]]
            for member in changes.members { o[member.key] = member.value }
            return makeStep("B", on: "step.ended", o)
        }
        for next in [after(["repeat": "per_region_edition"]), after(["if": ["eq": ["$region.phase", "revised"]]])] {
            let pattern = try makePattern([first, next])
            let s = try await opened(library(pattern), FlowBinding(slot: .extra, flow: pattern.id, scope: .book))
            await s.sheet.set { $0.regions["r-ch01"] = .init(phase: "first", edition: "e-1") }
            try await s.send("akapen.pending", ["rid": "r-ch01", "marks": 1], id: "e1")
            try await s.send("akapen.pending", ["rid": "r-ch01", "marks": 2], id: "e2")
            try await s.listen(1)
            // 版が変わってから開き直す
            await s.sheet.set { $0.regions["r-ch01"] = .init(phase: "revised", edition: "e-2") }
            let t = await s.reopened(library: library(pattern))
            try await t.runner.attach()
            await t.runner.settle()
            #expect(await t.tools.take().isEmpty)
        }
    }

    /// 1 つの事象が、あるステップを終わらせ、別のステップを始めた直後に終了しても、終わった方の続きは動く。
    @Test func 終わりと始まりが重なった直後の終了() async throws {
        let pattern = try makePattern([
            makeStep("A", on: "sheet.opened", ["actor": "user", "do": nil, "confirm": "none", "done_on": [["event": "app.background"]]]),
            makeStep("B", on: "step.ended", ["on": ["event": "step.ended", "where": ["sid": "A", "state": "done"]], "do": [["action": "notify.local", "args": ["text": "B"]]]]),
            makeStep("C", on: "app.background", ["actor": "user", "do": nil, "confirm": "none"]),
        ])
        let s = try await opened(library(pattern), FlowBinding(slot: .extra, flow: pattern.id, scope: .book))
        try await s.send("sheet.opened", ["sheet_id": "x"])
        try await s.send("app.background")
        #expect(await s.tools.take().count == 1)
        let log = await s.sheet.log
        let cut = try #require(log.firstIndex { op in
            if case .step(let r)? = try? FlowOp(op) { r.id.sid == "B" } else { false }
        })
        let t = Stage(clock: s.clock, session: "20261230T100000-m2q8", log: Array(log.prefix(cut)), library: library(pattern))
        try await t.runner.attach()
        await t.runner.settle()
        #expect(await t.tools.take() == [#"notify.local {"text":"B"}"#])
    }

    @Test func 周回の始まりは新しい周回の実行だけで発動する() async throws {
        let s = try await opened(makeStep(on: "lap.started", ["repeat": "per_lap", "if": ["gte": ["$lap.n", 2]]]))
        for lap in 1...3 {
            try await s.runner.startLap(kind: "deepen")
            await s.runner.settle()
            #expect(await s.tools.take() == (lap == 1 ? [] : ["mic.arm"]), "\(lap) 周目")
        }
        #expect(await s.runner.state.runs.filter { $0.slot == .extra }.map(\.allInstances.count) == [0, 1, 1])
    }

    /// 聞いた章の数で真になったのでなければ、章末が起きたとは言えない。
    @Test func 前面の見直しは数が理由のときだけ() async throws {
        let condition: JSONValue = ["any": [["eq": ["$params.mode", "on"]], ["gte": ["$chapters.listened", "$chapters.total"]]]]
        let s = try await opened(params: ["mode": "on"], makeStep(on: "chapter.play.ended", ["repeat": "per_lap", "if": condition]))
        try await s.send("app.foreground")
        #expect(await s.tools.take().isEmpty)
        let t = try await opened(params: ["mode": "off"], makeStep(on: "chapter.play.ended", ["repeat": "per_lap", "if": condition]))
        await t.sheet.set { $0.chaptersListened = 3 }
        try await t.send("app.foreground")
        #expect(await t.tools.take().contains("mic.arm"))
    }

    @Test func 知らない操作のステップだけが止まる() async throws {
        let s = try await opened(makeStep("S1", on: "sheet.opened", ["do": [["action": "lamp.dim", "args": [:]]]]), makeStep("S2", on: "sheet.opened"))
        try await s.send("sheet.opened", ["sheet_id": "x"])
        #expect(await s.tools.take() == ["mic.arm"])
        #expect(await s.runner.current(.extra)!.definition.suspended["S1"] != nil)
    }

    /// 同時に流れてきた事象も、1 つずつ判定する。
    @Test func 同時の事象() async throws {
        let s = try await opened(.seeds)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { try await s.runner.handle(FlowEvent("thread.closed", ["thread": "th-1", "turns": 3, "targets": 1])) }
            }
            try await group.waitForAll()
        }
        await s.runner.settle()
        #expect(await s.tools.take().count == 2)
    }

    @Test func 事象の流れを聞き続ける() async throws {
        struct Source: FlowEventSource { let events: AsyncStream<FlowEvent> }
        let s = try await opened(.seeds)
        let (stream, continuation) = AsyncStream.makeStream(of: FlowEvent.self)
        let tasks = s.runner.listen(to: [Source(events: stream)])
        continuation.yield(FlowEvent("chapter.play.started", Stage.chapter(1)))
        continuation.finish()
        for task in tasks { await task.value }
        await s.runner.settle()
        #expect(await s.sheet.facts().lap == 1)
    }

    /// 判定は 50ms 以内（§15.7）。ステップ 200 件のパターンと、発動済みの実例 5,000 件で測る。
    @Test func 判定の速さ() async throws {
        let steps = (0..<200).map { makeStep("S\($0)", on: $0 < 100 ? "pick.added" : "ask.done", ["if": ["eq": ["$event.rid", "r-none"]]]) }
        let pattern = try makePattern(steps)
        var state = FlowState()
        var author = OpAuthor(clock: HLC(device: "ipad-3fa1c2d0"), session: "20261230T091203-k3x9")
        state.merge(author.op(FlowOp.start(.init(run: "fr-1-extra-aaaa", slot: .extra, pattern: pattern.reference, lap: 1, binding: "fb-1")).body, lap: 1))
        for i in 0..<5000 {
            let id = FlowInstanceID(run: "fr-1-extra-aaaa", sid: "S\(i % 200)", key: "e\(i)")
            state.merge(author.op(FlowOp.step(FlowStepRecord(id: id, state: .done, by: .app, start: FlowStart(event: "pick.added", args: [:]))).body, lap: 1))
        }
        let engine = FlowEngine(library: library(pattern)), run = try #require(state.run("fr-1-extra-aaaa"))
        let event = FlowEvent("pick.added", ["oid": "o", "rid": "r-ch01", "pk": "term"]), facts = FlowFacts(today: "2027-01-01")
        _ = engine.decide(run, event, facts: facts, now: 0)
        let clock = ContinuousClock()
        let time = clock.measure { for _ in 0..<10 { _ = engine.decide(state.run("fr-1-extra-aaaa")!, event, facts: facts, now: 0) } } / 10
        print("判定 1 回: \(time)")
        #if !DEBUG
        #expect(time < .milliseconds(50))
        #endif
    }
}
