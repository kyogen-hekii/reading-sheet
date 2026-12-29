import Foundation
import RSFlow
import RSFormat
import Testing

/// 初期在庫に事象の列を流し、期待したステップが期待した引数で動くことを確かめる（§15.4.10）。
@Suite("筋書き")
struct ScenarioTests {
    private func binding(_ slot: FlowSlot, _ number: Int, _ scope: FlowBinding.Scope = .book) -> FlowBinding {
        FlowBinding(slot: slot, flow: "wf-20261229-000\(number)", scope: scope)
    }
    /// 候補を有効にした一覧。
    private var enabled: FlowLibrary {
        var library = FlowLibrary.seeds
        for var pattern in FlowSeeds.patterns { pattern.status = .active; library.add(pattern) }
        return library
    }
    private func opened(_ bindings: FlowBinding...) async throws -> Stage {
        let stage = Stage(library: enabled)
        for binding in bindings { _ = await stage.sheet.write(FlowOp.bind(binding).body) }
        try await stage.runner.attach()
        return stage
    }

    @Test func WS1_一周目() async throws {
        let s = try await opened()
        #expect(await s.runner.state.runs.map(\.slot) == [.lap, .typeset, .landing, .promotion])
        #expect(await s.sheet.facts().lap == 0)

        try await s.send("chapter.play.started", Stage.chapter(1))
        #expect(await s.sheet.facts().lap == 1)
        #expect(await s.sheet.facts().lapKind == "pass")
        #expect(await s.tools.take() == [#"player.preload {"chapter":"ch02"}"#])
        #expect(await s.state("L4", "ch01") == .running)

        try await s.send("chapter.play.near_end", Stage.chapter(1))
        #expect(await s.tools.take() == [#"player.set {"after_chapter":"stop"}"#, #"sheet.prefetch {"rid":"r-ch01"}"#])

        await s.sheet.set { $0.chaptersListened = 1 }
        try await s.send("chapter.play.ended", Stage.chapter(1))
        #expect(await s.tools.take() == [
            #"panel.set {"height":"collapsed"}"#, #"sheet.focus {"rid":"r-ch01","at":"pick_strip"}"#, #"tray.show {"chapter":"ch01"}"#, "mic.arm",
        ])
        #expect(await s.state("L4", "ch01") == .done)
        #expect(await s.state("L5", "ch01") == .running)
        #expect(await s.chips().isEmpty)

        // 次の章を聞き始めると、前の章の「書く」が終わる
        try await s.listen(2)
        #expect(await s.state("L5", "ch01") == .done)
        #expect(await s.state("L5", "ch02") == .running)
        #expect(await s.runner.state.runs.count == 4)
    }

    @Test func WS1_最後の章から次の周回へ() async throws {
        let s = try await opened()
        for n in 1...2 { try await s.listen(n) }
        _ = await s.tools.take()
        try await s.listen(3)
        let calls = await s.tools.take()
        // 次の章が無いので、先に作る音声は無い
        #expect(!calls.contains { $0.hasPrefix("player.preload") })
        #expect(calls.contains(#"pattern.review {"lap":1}"#))
        #expect(await s.state("L6", "lap1") == .done)
        // 書くステップは、聞き終わりと同時の lap.ended では終わらない（§15.5）
        #expect(await s.state("L5", "ch03") == .running)
        #expect(await Set(s.chips()) == ["2周目（詰め）を始める", "初版を作る（全章）", "この周回のふりかえり"])
        // 見えるのは初版の提案から。周回を先に進めると、押していないチップは消える（§15.6）
        #expect(await s.chips() == ["初版を作る（全章）", "2周目（詰め）を始める", "この周回のふりかえり"])
        #expect(await FlowRunner.visible(s.runner.offers()).map(\.text) == ["初版を作る（全章）"])

        try await s.press("2周目（詰め）を始める")
        #expect(await s.state("T1", "lap1", lap: 1) == .expired)
        #expect(await s.sheet.facts().lap == 2)
        #expect(await s.sheet.facts().lapKind == "deepen")
        #expect(await s.state("L5", "ch03") == .done)
        #expect(await s.state("L7", "lap1") == .done)
        let runs = await s.runner.state.runs
        #expect(runs.filter { $0.lap == 1 }.allSatisfy { $0.ended == .nextLap })
        #expect(runs.filter { $0.lap == 2 }.count == 4)
        #expect(await s.run(.lap).phase == "deepen")
        #expect(await s.chips() == ["マインドマップを更新"])

        // 詰めの周回で、後ろの章から第 1 章に戻る
        try await s.send("region.entered", ["rid": "r-ch02", "index": 2, "from_index": 3])
        try await s.send("region.entered", ["rid": "r-ch01", "index": 1, "from_index": nil])
        #expect(await !s.chips().contains("3周目（再収穫）を始める"))
        try await s.send("region.entered", ["rid": "r-ch01", "index": 1, "from_index": 2])
        try await s.press("3周目（再収穫）を始める")
        #expect(await s.sheet.facts().lapKind == "reharvest")
        #expect(await Set(s.chips()) == ["マインドマップを更新", "全体を清書"])
    }

    /// 1 周目が全部終わっているのに is_last が偽（章を飛ばして戻った）でも、数で周回を終える。
    @Test func WS1_順番を変えて聞く() async throws {
        let s = try await opened()
        try await s.listen(3)
        #expect(await s.state("L6", "lap1") == .done, "最後の章を聞き終えたら終わる")
        let t = try await opened()
        try await t.listen(1)
        await t.sheet.set { $0.chaptersListened = 3 }
        try await t.send("chapter.play.ended", Stage.chapter(2))
        #expect(await t.state("L6", "lap1") == .done)
    }

    @Test func WS2_通し聞き() async throws {
        let s = try await opened(binding(.lap, 2))
        try await s.listen(1)
        var calls = await s.tools.take()
        #expect(calls.contains(#"player.set {"after_chapter":"continue"}"#))
        #expect(!calls.contains { $0.hasPrefix("panel.set") })
        try await s.listen(2)
        try await s.listen(3)
        calls = await s.tools.take()
        #expect(calls.filter { $0.hasPrefix("sheet.focus") } == [#"sheet.focus {"rid":"r-ch03","at":"pick_strip"}"#])
        try await s.press("ノートを作り始める（2周目）")
        _ = await s.tools.take()
        // 詰めの段からは章ごとに止まる
        try await s.listen(1)
        #expect(await s.tools.take().contains(#"player.set {"after_chapter":"stop"}"#))
    }

    @Test func WS3_初版の提案と採用() async throws {
        let s = try await opened()
        for n in 1...3 { try await s.listen(n) }
        _ = await s.tools.take()
        await s.tools.answer("typeset.run", .done(["job": "j1"], xid: "x-1", costUSD: 1.25))
        let offer = await s.runner.offers().first { $0.text == "初版を作る（全章）" }
        #expect(offer?.isCostly == true)
        #expect(offer?.options == ["急がない（半額）"])
        try await s.press("初版を作る（全章）", option: 0)
        #expect(await s.tools.take() == [#"typeset.run {"scope":{"kind":"sheet"},"batch":true}"#])
        let instance = await s.run(.typeset).instances["T1"]?["lap1"]
        #expect(instance?.state == .done)
        #expect(instance?.xid == "x-1")
        #expect(instance?.costUSD == 1.25)

        let job: JSONObject = ["job": "j1", "rid": "r-ch01", "eid": "e-1", "first": true, "reason": "typeset"]
        try await s.send("job.preview.ready", job)
        try await s.send("job.preview.ready", job)
        #expect(await s.chips().filter { $0 == "プレビューを見る" }.count == 1)
        try await s.press("プレビューを見る")
        #expect(await s.tools.take() == [#"typeset.open_preview {"job":"j1"}"#])
    }

    /// 初版の提案を押すか閉じると、周回を進めるチップが見える。初版ができていれば、次の周回の終わりには出さない。
    @Test func WS3_初版の提案を周回のチップより先に見せる() async throws {
        for accepts in [true, false] {
            let s = try await opened()
            for n in 1...3 { try await s.listen(n) }
            let first = try #require(await FlowRunner.visible(s.runner.offers()).first)
            #expect(first.text == "初版を作る（全章）")
            if accepts { try await s.press(first.text) } else { try await s.runner.dismiss(first.id) }
            #expect(await FlowRunner.visible(s.runner.offers()).map(\.text) == ["2周目（詰め）を始める"])
            #expect(await s.tools.take().contains(#"typeset.run {"scope":{"kind":"sheet"},"batch":false}"#) == accepts)

            await s.sheet.set { $0.sheetPhase = "first_complete" }
            try await s.press("2周目（詰め）を始める")
            for n in 1...3 { try await s.listen(n) }
            #expect(await s.state("L6", "lap2") == .done)
            #expect(await !s.chips().contains("初版を作る（全章）"))
        }
    }

    /// 頼んだ初版が失敗したときの「再試行」も、周回を進めるチップに隠れない。
    @Test func WS3_初版の再試行も先に見せる() async throws {
        let s = try await opened()
        for n in 1...3 { try await s.listen(n) }
        await s.tools.answer("typeset.run", .failed("検証の不合格"))
        try await s.press("初版を作る（全章）")
        #expect(await FlowRunner.visible(s.runner.offers()).map(\.isRetry) == [true])
    }

    /// 一覧から先に 2 周目を始めても、初版の無いまま 2 周目が終わったら、もう一度提案する（決定 2026-12-29）。
    @Test func WS3_初版の無いまま2周目を終えたらまた提案する() async throws {
        let s = try await opened()
        for n in 1...3 { try await s.listen(n) }
        try await s.press("2周目（詰め）を始める")
        #expect(await !s.chips().contains("初版を作る（全章）"))
        for n in 1...3 { try await s.listen(n) }
        #expect(await s.state("T1", "lap2", lap: 2) == .offered)
        #expect(await s.chips().filter { $0 == "初版を作る（全章）" }.count == 1)
        _ = await s.tools.take()
        try await s.press("初版を作る（全章）")
        #expect(await s.tools.take() == [#"typeset.run {"scope":{"kind":"sheet"},"batch":false}"#])

        // 再収穫では、始めに「全体を清書」（T3）を出すので重ねない
        try await s.send("region.entered", ["rid": "r-ch01", "index": 1, "from_index": 2])
        try await s.press("3周目（再収穫）を始める")
        #expect(await s.chips().contains("全体を清書"))
        for n in 1...3 { try await s.listen(n) }
        #expect(await s.state("L6", "lap3") == .done)
        #expect(await !s.chips().contains("初版を作る（全章）"))
    }

    @Test func WS3_材料が増えたら版ごとに1回だけ提案する() async throws {
        let s = try await opened()
        try await s.listen(1)
        let changed: JSONObject = ["rid": "r-ch01", "picks": 3, "qas": 1, "concls": 1]
        func region(_ phase: String, _ count: Int, _ edition: String?) async {
            await s.sheet.set { $0.regions["r-ch01"] = .init(phase: phase, materialSinceEdition: count, edition: edition) }
        }
        await region("material", 9, nil)
        try await s.send("region.material.changed", changed)
        #expect(await s.chips().isEmpty, "版が無いうちは提案しない")
        await region("first", 4, "e-1")
        try await s.send("region.material.changed", changed)
        #expect(await s.chips().isEmpty)
        await region("first", 5, "e-1")
        try await s.send("region.material.changed", changed)
        #expect(await s.runner.offers().map(\.region) == ["r-ch01"])

        // 閉じたら、同じ版では二度と出さない
        try await s.runner.dismiss(await s.runner.offers()[0].id)
        await region("first", 8, "e-1")
        try await s.send("region.material.changed", changed)
        #expect(await s.chips().isEmpty)
        // 新しい版では、また数え直す
        await region("revised", 5, "e-2")
        try await s.send("region.material.changed", changed)
        #expect(await s.chips() == ["清書"])
        // 条件が成り立たなくなったら消える
        await region("revised", 0, "e-3")
        try await s.send("region.entered", ["rid": "r-ch02", "index": 2, "from_index": 1])
        #expect(await s.chips().isEmpty)
        #expect(await s.state("T2", "r-ch01@e-2") == .expired)
    }

    @Test func WS3_赤ペンと自動の採用() async throws {
        let s = try await opened()
        try await s.send("akapen.pending", ["rid": "r-ch01", "marks": 3])
        try await s.press("赤ペンを反映")
        #expect(await s.tools.take() == [#"akapen.run {"rid":"r-ch01"}"#])

        try await s.runner.patch(run: await s.run(.typeset).id, [.setParameter(name: "adopt", value: "auto")], via: .ui)
        try await s.send("job.preview.ready", ["job": "j2", "rid": "r-ch01", "eid": "e-2", "first": false, "reason": "akapen"])
        #expect(await s.tools.take() == [#"typeset.adopt {"job":"j2"}"#])
        #expect(await s.chips().isEmpty)
    }

    @Test func WS4_初版だけ自動() async throws {
        let s = try await opened(binding(.typeset, 4))
        for n in 1...3 { try await s.listen(n) }
        #expect(await s.tools.take().contains(#"typeset.run {"scope":{"kind":"sheet"},"batch":true}"#))
        #expect(await !s.chips().contains("初版を作る（全章）"))

        // 自動で頼むのは 1 周目の終わりだけ。採用を待っている間に 2 周目が終わっても、もう一度は頼まない
        try await s.press("2周目（詰め）を始める")
        _ = await s.tools.take()
        for n in 1...3 { try await s.listen(n) }
        #expect(await s.state("L6", "lap2") == .done)
        #expect(await !s.tools.take().contains { $0.hasPrefix("typeset.run") })
    }

    private func closed(_ thread: String, turns: Int, targets: Int = 1) -> JSONObject {
        ["thread": .string(thread), "turns": JSONValue(turns), "targets": JSONValue(targets)]
    }

    @Test func WS5_結論の仮置き() async throws {
        let s = try await opened()
        try await s.send("thread.closed", closed("th-1", turns: 1))
        #expect(await s.tools.take().isEmpty, "1 往復のスレッドは LLM を呼ばない")
        try await s.send("thread.closed", closed("th-2", turns: 1, targets: 2))
        try await s.send("thread.closed", closed("th-3", turns: 2))
        try await s.send("thread.closed", closed("th-3", turns: 4))
        #expect(await s.tools.take() == ["th-2", "th-3"].flatMap { id in
            [#"conclude.run {"thread":"\#(id)"}"#, #"conclusion.place {"thread":"\#(id)","mode":"provisional"}"#]
        })
    }

    @Test func WS5_オフラインから戻る() async throws {
        let s = try await opened()
        await s.tools.answer("conclude.run", .queued)
        try await s.send("thread.closed", closed("th-1", turns: 3))
        #expect(await s.tools.take() == [#"conclude.run {"thread":"th-1"}"#])
        #expect(await s.state("D1", "th-1") == .running)
        let id = await s.run(.landing).instances["D1"]!["th-1"]!
        #expect(id.result?["queued"] == true)

        // `online` は運び方の側では再送に使わない（§15.9）
        try await s.send("online")
        #expect(await s.tools.take().isEmpty)
        try await s.runner.finish(id.id, .done(["conclusion_smd": "定義は 3 つ"], xid: "x-9", costUSD: 0.07))
        await s.runner.settle()
        #expect(await s.tools.take() == [#"conclusion.place {"thread":"th-1","mode":"provisional"}"#])
        #expect(await s.run(.landing).instances["D1"]?["th-1"]?.result?["conclusion_smd"] == "定義は 3 つ")
    }

    /// 前の周回で頼んだ結論が、周回の変わった後に届いても、最後まで置かれる。
    @Test func WS5_周回をまたいで届く() async throws {
        let s = try await opened()
        for n in 1...3 { try await s.listen(n) }
        await s.tools.answer("conclude.run", .queued)
        try await s.send("thread.closed", closed("th-1", turns: 3))
        try await s.press("2周目（詰め）を始める")
        _ = await s.tools.take()
        #expect(await s.state("D1", "th-1") == .running)
        try await s.runner.finish(FlowInstanceID(run: await s.runner.state.runs.first { $0.slot == .landing }!.id, sid: "D1", key: "th-1"), .done())
        await s.runner.settle()
        #expect(await s.tools.take() == [#"conclusion.place {"thread":"th-1","mode":"provisional"}"#])
    }

    @Test func WS5_失敗したら再試行のチップ() async throws {
        let s = try await opened()
        await s.tools.answer("conclude.run", .failed("検証の不合格"), .done())
        try await s.send("thread.closed", closed("th-1", turns: 3))
        #expect(await s.tools.take().count == 1)
        #expect(await s.state("D1", "th-1") == .failed)
        #expect(await s.runner.offers().map(\.isRetry) == [true])
        try await s.press("失敗しました（再試行）")
        // やり直しが済めば、続きも同じスレッドで動く
        #expect(await s.tools.calls.map(\.context.id.key) == ["th-1#2", "th-1"])
        #expect(await s.tools.take() == [#"conclude.run {"thread":"th-1"}"#, #"conclusion.place {"thread":"th-1","mode":"provisional"}"#])
        #expect(await s.state("D1", "th-1") == .failed, "終わりの状態からは戻らない")
        #expect(await s.state("D1", "th-1#2") == .done)
    }

    @Test func WS6_確かめてから置く() async throws {
        let s = try await opened(binding(.landing, 6))
        try await s.send("thread.closed", closed("th-1", turns: 2))
        #expect(await s.tools.take().last == #"conclusion.place {"thread":"th-1","mode":"ghost"}"#)
    }

    @Test func WS7_指名と改訂案() async throws {
        let s = try await opened()
        try await s.send("pattern.nominated", ["pattern_id": "pt-1", "tidy_pending": false])
        #expect(await s.state("P1", "pt-1") == .done)
        #expect(await s.tools.take().isEmpty)
        try await s.send("pattern.nominated", ["pattern_id": "pt-2", "tidy_pending": true])
        #expect(await s.tools.take() == [#"pattern.tidy {"pattern_id":"pt-2"}"#])

        try await s.send("proposal.created", ["proposal_id": "p-1", "source": "akapen"])
        try await s.send("proposal.created", ["proposal_id": "p-2", "source": "adoption"])
        try await s.send("proposal.created", ["proposal_id": "p-3", "source": "adoption"])
        let offers = await s.runner.offers()
        #expect(offers.map(\.text) == ["型の改訂案", "型の条件の見直し", "型の条件の見直し"])
        // 見えるのは、置き場所ごとに 1 つまで
        #expect(FlowRunner.visible(offers).map(\.id.key) == ["p-1", "p-2"])
        try await s.press("型の改訂案")
        #expect(await s.tools.take() == [#"proposal.show {"id":"p-1"}"#])
    }

    // MARK: 途中の終了

    /// 実行中のまま終了しても、同じ鍵・同じ引数で呼び直し、続きが動く。
    @Test func 途中で終了したら同じ鍵で続ける() async throws {
        let s = try await opened()
        await s.tools.answer("conclude.run", .queued)
        try await s.send("thread.closed", closed("th-1", turns: 3))
        let before = await s.tools.calls

        let t = await s.reopened()
        try await t.runner.attach()
        await t.runner.settle()
        #expect(await t.tools.calls.first == before.first)
        #expect(await t.tools.take() == [#"conclude.run {"thread":"th-1"}"#, #"conclusion.place {"thread":"th-1","mode":"provisional"}"#])

        // もう一度開いても、済んだものは動かない
        let u = await t.reopened(session: "20261230T110000-zzzz")
        try await u.runner.attach()
        await u.runner.settle()
        #expect(await u.tools.take().isEmpty)
        #expect(await u.runner.state.runs.count == 4)
    }

    /// ログのどこで終了しても、開き直して続ければ、同じ結果になる。
    @Test(arguments: [0, 1]) func どこで終了しても同じところに着く(_ which: Int) async throws {
        let s = try await opened()
        if which == 0 {
            for n in 1...3 { try await s.listen(n) }
            try await s.press("2周目（詰め）を始める")
        } else {
            try await s.send("thread.closed", closed("th-1", turns: 3))
        }
        let full = await s.sheet.log
        // 最後の行為（チップを押した・スレッドが区切れた）の後の、すべての切れ目
        let start = try #require(full.firstIndex { op in
            guard case .step(let record)? = try? FlowOp(op) else { return false }
            return record.id.sid == (which == 0 ? "L7" : "D1") && record.state == .running
        })
        for cut in (start + 1)...full.count {
            let t = Stage(clock: s.clock, session: "20261230T100000-m2q8", log: Array(full.prefix(cut)), facts: await s.sheet.facts())
            try await t.runner.attach()
            await t.runner.settle()
            if which == 0 {
                let facts = await t.sheet.facts()
                #expect(facts.lap == 2 && facts.lapKind == "deepen", "切れ目 \(cut)")
                #expect(await t.sheet.log.filter { $0.body.name == "lap.start" }.count == 2, "切れ目 \(cut)")
                let runs = await t.runner.state.runs
                #expect(runs.filter(\.isActive).allSatisfy { $0.lap == 2 }, "切れ目 \(cut)")
                #expect(runs.count == 8, "切れ目 \(cut)")
                #expect(await t.state("L5", "ch03", lap: 1) == .done, "切れ目 \(cut)")
                #expect(await t.chips() == ["マインドマップを更新"], "切れ目 \(cut)")
            } else {
                #expect(await t.state("D2", "th-1") == .done, "切れ目 \(cut)")
            }
        }
    }
    /// 終了していた間に最後の章が終わっていたら、前面に来たときに、聞いた章の数から周回を終える。
    @Test func 取りこぼした事象を前面で補う() async throws {
        let s = try await opened()
        try await s.listen(1)
        try await s.send("app.foreground")
        #expect(await s.state("L6", "lap1") == nil)
        #expect(await s.chips().isEmpty, "起きていない事象のチップは出さない")
        #expect(await s.sheet.facts().lap == 1)

        await s.sheet.set {
            $0.chaptersListened = 3
            $0.regions["r-ch01"] = .init(phase: "first", materialSinceEdition: 6, edition: "e-1")
        }
        _ = await s.tools.take()
        try await s.send("app.foreground")
        #expect(await s.state("L6", "lap1") == .done)
        #expect(await Set(s.chips()) == ["2周目（詰め）を始める", "初版を作る（全章）", "この周回のふりかえり", "清書"])
        // 章末の画面の操作のように、過ぎた事象に頼るものは作り直さない
        #expect(await !s.tools.take().contains { $0.hasPrefix("sheet.focus") })
        try await s.press("清書")
        #expect(await s.tools.take() == [#"typeset.run {"scope":{"kind":"region","rid":"r-ch01"},"batch":false}"#])
    }

    // MARK: 2 台の端末

    @Test func 同じ事象が重なっても1回だけ() async throws {
        let s = try await opened()
        try await s.send("chapter.play.started", Stage.chapter(1))
        try await s.send("chapter.play.ended", Stage.chapter(1))
        let count = await s.sheet.log.count
        try await s.send("chapter.play.started", Stage.chapter(1))
        try await s.send("chapter.play.ended", Stage.chapter(1))
        #expect(await s.sheet.log.count == count, "余分な記録も書かない")
        #expect(await s.tools.take().filter { $0 == "mic.arm" || $0.hasPrefix("player.preload") }.count == 2)
    }

    @Test func 端末が分かれても実行は同じになる() async throws {
        let a = try await opened()
        try await a.listen(1)
        let b = Stage(clock: a.clock, device: "ipad-99999999", session: "20261230T120000-bbbb")
        try await b.runner.attach()
        #expect(await b.runner.state.runs.map(\.id) == a.runner.state.runs.map(\.id))

        await b.sheet.receive(await a.sheet.log)
        try await b.runner.reload()
        try await b.send("chapter.play.ended", Stage.chapter(1))
        #expect(await b.tools.take().isEmpty, "もう 1 台で済んだ章末は、二重に動かない")
        await a.sheet.receive(await b.sheet.log)
        try await a.runner.reload()
        #expect(await a.runner.state == b.runner.state)
    }

    @Test func 頼んだ端末だけが操作を続ける() async throws {
        let a = try await opened()
        await a.tools.answer("conclude.run", .queued)
        try await a.send("thread.closed", closed("th-1", turns: 3))
        let b = Stage(clock: a.clock, device: "ipad-99999999", session: "20261230T120000-bbbb", log: await a.sheet.log)
        try await b.runner.attach()
        await b.runner.settle()
        #expect(await b.tools.take().isEmpty)
        #expect(await b.state("D1", "th-1") == .running)
    }
}
