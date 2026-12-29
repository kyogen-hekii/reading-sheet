import Foundation
import RSFlow
import RSFormat
import Testing

@Suite("条件式")
struct ConditionTests {
    private func judge(_ json: JSONValue, _ scope: FlowScope) throws -> Bool? { try FlowCondition(json: json).judge(scope) }

    @Test func 演算子() throws {
        let scope = FlowScope(event: ["n": 3, "s": "a", "none": nil], params: ["limit": 3], variables: ["today": "2027-01-05"])
        let cases: [(JSONValue, Bool)] = [
            (["eq": ["$event.n", 3.0]], true), (["ne": ["$event.n", 3]], false),
            (["gte": ["$event.n", "$params.limit"]], true), (["lte": ["$event.n", 2]], false),
            (["in": ["$event.s", ["a", "b"]]], true), (["in": ["$event.s", ["b"]]], false),
            (["ne": ["$event.none", nil]], false), (["eq": ["$event.missing", nil]], true),
            (["gte": ["$today", "2027-01-04"]], true),
            // 比べられないものは、成り立たない
            (["gte": ["$event.none", 0]], false), (["gte": ["$event.s", 0]], false),
            (["all": []], true), (["any": []], false),
            (["all": [["eq": ["$event.n", 3]], ["eq": ["$event.s", "b"]]]], false),
            (["any": [["eq": ["$event.n", 4]], ["not": ["eq": ["$event.s", "b"]]]]], true),
        ]
        for (json, expected) in cases {
            #expect(try judge(json, scope) == expected, "\(json)")
            #expect(try FlowCondition(json: json).json == json)
        }
    }

    @Test func 材料が足りないときは決まらない() throws {
        var scope = FlowScope(event: ["rid": "r-ch01"], variables: ["chapters.listened": 3, "chapters.total": 3])
        scope.isPartial = true
        let last: JSONValue = ["any": [["gte": ["$chapters.listened", "$chapters.total"]], ["eq": ["$event.is_last", true]]]]
        #expect(try judge(last, scope) == true)
        scope.hidden = ["chapters.listened"]
        #expect(try judge(last, scope) == nil)
        #expect(try judge(["ne": ["$event.next_chapter_id", nil]], scope) == nil)
        #expect(try judge(["not": ["eq": ["$event.is_last", true]]], scope) == nil)
        #expect(try judge(["all": [["eq": ["$event.is_last", true]], ["eq": ["$event.rid", "r-ch02"]]]], scope) == false)
    }

    @Test func 形の違う式は読めない() {
        for json: JSONValue in [["eq": [1]], ["eq": [1, 2], "ne": [1, 2]], ["run": ["x", "y"]], "eval()", ["all": ["eq": [1, 2]]]] {
            #expect(throws: FieldError.self) { try FlowCondition(json: json) }
        }
    }
}

@Suite("パターンの検証")
struct ValidateTests {
    struct Bad: Sendable, CustomTestStringConvertible {
        var name: String
        var path: String
        var step: JSONValue
        var testDescription: String { name }
    }

    static let bad: [Bad] = [
        Bad(name: "語彙に無い事象", path: "steps[0].on.event", step: makeStep(on: "chapter.play.finished")),
        Bad(name: "事象に無い引数", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["eq": ["$event.rid", "r-ch01"]]])),
        Bad(name: "語彙に無い変数", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["eq": ["$lap.count", 1]]])),
        Bad(name: "既定値の無い引数", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["eq": ["$params.x", 1]]])),
        Bad(name: "知らない演算子", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["gt": ["$lap.n", 1]]])),
        Bad(name: "列挙に無い値との比較", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["eq": ["$lap.kind", "first"]]])),
        Bad(name: "型の違う比較", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["gte": ["$lap.kind", 2]]])),
        Bad(name: "リージョンの決まらない変数", path: "steps[0].if", step: makeStep(on: "lap.ended", ["if": ["eq": ["$region.phase", "first"]]])),
        Bad(
            name: "操作の引数が足りない", path: "steps[0].do[0].args.rid",
            step: makeStep(on: "chapter.play.ended", ["do": [["action": "sheet.focus", "args": ["at": "end"]]]])),
        Bad(
            name: "操作に無い引数", path: "steps[0].do[0].args.speed",
            step: makeStep(on: "chapter.play.ended", ["do": [["action": "mic.arm", "args": ["speed": 1]]]])),
        Bad(
            name: "引数の型", path: "steps[0].do[0].args.chapter",
            step: makeStep(on: "chapter.play.ended", ["do": [["action": "tray.show", "args": ["chapter": "$event.index"]]]])),
        Bad(
            name: "引数の既定値が合わない", path: "steps[0].do[0].args.after_chapter",
            step: makeStep(on: "chapter.play.ended", ["do": [["action": "player.set", "args": ["after_chapter": "$params.mode"]]]])),
        Bad(
            name: "清書の範囲", path: "steps[0].do[0].args.scope",
            step: makeStep(on: "lap.ended", [
                "actor": "llm", "do": [["action": "typeset.run", "args": ["scope": ["kind": "region"], "batch": false]]],
            ])),
        Bad(
            name: "無いステップの後", path: "steps[0].on.where.sid",
            step: makeStep(on: "step.ended", ["on": ["event": "step.ended", "where": ["sid": "X9", "state": "done"]]])),
        Bad(
            name: "知らない終わり方", path: "steps[0].on.where.state",
            step: makeStep(on: "step.ended", ["on": ["event": "step.ended", "where": ["sid": "S1", "state": "finished"]]])),
        Bad(
            name: "始まる前の $start", path: "steps[0].on.where.rid",
            step: makeStep(on: "region.entered", ["on": ["event": "region.entered", "where": ["rid": "$start.rid"]]])),
        Bad(name: "段の参照", path: "steps[0].phase", step: makeStep(on: "lap.ended", ["phase": "deepen"])),
        Bad(name: "単位の材料が無い", path: "steps[0].repeat", step: makeStep(on: "lap.ended", ["repeat": "per_chapter"])),
        Bad(name: "チップの文言が無い", path: "steps[0].offer", step: makeStep(on: "lap.ended", ["confirm": "chip"])),
        Bad(name: "記録だけのステップの操作", path: "steps[0].confirm", step: makeStep(on: "lap.ended", ["confirm": "none", "actor": "user"])),
        Bad(name: "操作の無いアプリのステップ", path: "steps[0].do", step: makeStep(on: "lap.ended", ["do": nil])),
        Bad(name: "担い手と費用", path: "steps[0].actor", step: makeStep(on: "lap.ended", ["do": [["action": "mindmap.update", "args": [:]]]])),
        Bad(
            name: "選択肢の引数", path: "steps[0].offer.options[0].args.fast",
            step: makeStep(on: "lap.ended", [
                "confirm": "chip", "offer": ["text": "x", "place": "toast", "options": [["text": "速く", "args": ["fast": true]]]],
            ])),
        Bad(
            name: "完了の事象の引数", path: "steps[0].done_on[0].where.chapter_id",
            step: makeStep(on: "chapter.play.started", [
                "actor": "user", "do": nil, "confirm": "none",
                "done_on": [["event": "lap.started", "where": ["chapter_id": "$start.chapter_id"]]],
            ])),
        Bad(name: "形の誤り", path: "steps[0].repeat", step: makeStep(on: "lap.ended", ["repeat": "always"])),
    ]

    @Test(arguments: bad) func 誤りを見つける(_ bad: Bad) {
        let issues = FlowValidate.check(patternJSON(params: ["mode": "pause"], [bad.step]))
        #expect(issues.contains { $0.severity == .error && $0.path.hasPrefix(bad.path) }, "\(issues)")
    }

    @Test func 正しいステップは通る() {
        #expect(FlowValidate.check(patternJSON([makeStep(on: "lap.ended")])).isEmpty)
    }

    @Test func パターン全体の誤り() throws {
        let step = makeStep(on: "lap.ended")
        #expect(FlowValidate.check(patternJSON([step, step])).contains { $0.path == "steps[1].sid" })
        #expect(FlowValidate.check(patternJSON((0..<200).map { makeStep("S\($0)", on: "lap.ended") })).isEmpty)
        #expect(!FlowValidate.check(patternJSON((0..<201).map { makeStep("S\($0)", on: "lap.ended") })).isEmpty)

        var phases = patternJSON(slot: .lap, params: ["after_chapter": "stop"], [step]).objectValue!
        phases["phases"] = [["id": "a", "lap_kind": "pass", "params": ["after_chapter": 3]], ["id": "a", "lap_kind": "pass", "params": ["x": 1]]]
        let paths = FlowValidate.check(.object(phases)).map(\.path)
        #expect(paths.contains("phases[0].params.after_chapter"))
        #expect(paths.contains("phases[1].params.x"))
        #expect(paths.contains("phases[1].id"))
        #expect(paths.contains("phases[1].lap_kind"))
        phases["slot"] = "typeset"
        #expect(FlowValidate.check(.object(phases)).contains { $0.path == "phases" })

        #expect(!FlowValidate.check(Data("{\"format\":".utf8)).isEmpty)
    }

    /// 続きのステップは、前のステップを始めた事象の引数を使える（F-14）。
    @Test func 終わった後の続きは引数を引き継ぐ() {
        let first = makeStep("A", on: "thread.closed", ["repeat": "per_thread"])
        func next(_ variable: String) -> JSONValue {
            makeStep("B", on: "step.ended", [
                "on": ["event": "step.ended", "where": ["sid": "A", "state": "done"]], "repeat": "per_thread",
                "do": [["action": "conclusion.place", "args": ["thread": .string(variable), "mode": "ghost"]]],
            ])
        }
        #expect(FlowValidate.check(patternJSON([first, next("$event.thread")])).isEmpty)
        #expect(!FlowValidate.check(patternJSON([first, next("$event.chapter_id")])).isEmpty)
        // 2 つ先まで引き継ぐ
        let third = makeStep("C", on: "step.ended", [
            "on": ["event": "step.ended", "where": ["sid": "B"]], "repeat": "per_thread", "if": ["gte": ["$event.turns", 2]],
        ])
        #expect(FlowValidate.check(patternJSON([first, next("$event.thread"), third])).isEmpty)
    }

    @Test func 知らない操作はそのステップだけを止める() throws {
        let unknown = makeStep("S1", on: "lap.ended", ["do": [["action": "lamp.dim", "args": ["level": 3]]]])
        let pattern = try makePattern([unknown, makeStep("S2", on: "lap.ended")])
        let issues = FlowValidate.check(pattern)
        #expect(issues.map(\.severity) == [.warning])
        #expect(Set(FlowValidate.suspendedSteps(of: pattern).keys) == ["S1"])
    }

    @Test func 知らない大版の語彙は読み取り専用() throws {
        var json = patternJSON([makeStep(on: "new.event")]).objectValue!
        json["requires"] = ["vocab": "rs-flow-vocab/2"]
        #expect(FlowValidate.check(.object(json)).map(\.severity) == [.warning])
        #expect(!FlowLibrary.isUsable(try FlowPattern(json: .object(json))))
    }

    @Test func 知らない項目を残して書き戻す() throws {
        var json = patternJSON([makeStep(on: "lap.ended", ["color": "blue"])]).objectValue!
        json["icon"] = ["name": "ear"]
        #expect(try FlowPattern(json: .object(json)).json["icon"] == ["name": "ear"])
        #expect(try FlowPattern(json: .object(json)).steps[0].json["color"] == "blue")
    }
}

@Suite("差し込みの検証")
struct EditTests {
    private let base = FlowSeeds.patterns[0]
    private func check(_ edits: FlowEdit...) -> [RSFormat.Issue] { FlowValidate.check(edits, on: base) }
    private func step(_ sid: String, _ changes: JSONObject = [:]) throws -> FlowStep {
        try FlowStep(json: makeStep(sid, on: "chapter.play.ended", changes))
    }

    @Test func 通るもの() throws {
        #expect(check(.insert(after: "L3", step: try step("u-0007")), .setParameter(name: "after_chapter", value: "continue")).isEmpty)
        #expect(check(.set(sid: "L7", path: "offer.text", value: "次へ"), .disable(sid: "L9"), .move(sid: "L7", after: "L1")).isEmpty)
        #expect(check(.set(sid: "L7", path: "confirm", value: "auto")).isEmpty)
    }

    @Test func 通らないもの() throws {
        #expect(!check().isEmpty)
        #expect(!check(.insert(after: "L3", step: try step("X1"))).isEmpty)
        #expect(!check(.insert(after: "L3", step: try step("u-0001")), .insert(after: nil, step: try step("u-0001"))).isEmpty)
        #expect(!check(.insert(after: "L3", step: try step("u-0001", ["do": [["action": "tray.show", "args": [:]]]]))).isEmpty)
        #expect(!check(.disable(sid: "L99")).isEmpty)
        #expect(!check(.setParameter(name: "speed", value: 2)).isEmpty)
        #expect(!check(.setParameter(name: "after_chapter", value: "pause")).isEmpty)
        #expect(!check(.setParameter(name: "after_chapter", value: 1)).isEmpty)
        #expect(!check(.set(sid: "L7", path: "sid", value: "L70")).isEmpty)
        #expect(!check(.set(sid: "L7", path: "on.event", value: "lap.finished")).isEmpty)
        #expect(!check(.set(sid: "L7", path: "title.x", value: 1)).isEmpty)
        #expect(!check(.move(sid: "L7", after: "L7")).isEmpty)
    }

    /// 設計書 §15.4.7 の例がそのまま読めて、同じ中身で書き戻せる。
    @Test func 設計書の例() throws {
        let line = """
            {"v":1,"id":"ipad-3fa1c2d0.20270103T201100-p7c2.41","hlc":"2027-01-03T11:12:40.502Z~0000~ipad-3fa1c2d0","grp":"ipad-3fa1c2d0.20270103T201100-p7c2.g12","lap":2,"op":"flow.run.patch","run":"fr-2-lap-k3x9","patch_id":"fp-20270103-0007","edits":[{"edit":"insert","after":"L3","step":{"sid":"u-0007","title":"章末に拾いを 3 つ選んで残す","actor":"user","on":{"event":"chapter.play.ended"},"do":[{"action":"checklist.show","args":{"text":"拾いを 3 つ選んで残す"}}],"confirm":"auto","repeat":"per_chapter","origin":{"kind":"practice","refs":["fp-20270103-0007"]}}},{"edit":"set","path":"params.after_chapter","value":"stop"}],"reason":"詰めの周回では、章末に拾いを絞りたい","via":"voice"}
            """
        let op = try Op(line: Data(line.utf8))
        guard case .patch(let run, let patch)? = try FlowOp(op) else { Testing.Issue.record("差し込みとして読めない"); return }
        #expect(run == "fr-2-lap-k3x9")
        #expect(FlowValidate.check(patch.edits, on: base).isEmpty)
        #expect(FlowOp.patch(run: run, patch).body == op.body)
    }

    @Test func 差し込みを重ねる() throws {
        let patch = FlowPatch(id: "fp-1", edits: [
            .insert(after: "L1", step: try step("u-0001")), .insert(after: nil, step: try step("u-0002")), .insert(after: "L99", step: try step("u-0003")),
            .disable(sid: "L2"), .setParameter(name: "after_chapter", value: "continue"), .disable(sid: "X"),
        ], via: .ui)
        let definition = FlowDefinition(base, patches: [patch])
        #expect(definition.steps.map(\.sid).prefix(3) == ["u-0002", "L1", "u-0001"])
        #expect(definition.steps.last?.sid == "u-0003")
        #expect(definition.step("L2")?.isEnabled == false)
        #expect(definition.parameters(phase: "pass")["after_chapter"] == "continue")
        // 対象の無い編集だけが無効になる
        #expect(definition.inactive.count == 1)
    }

    @Test func 不正な差し込みは丸ごと採用しない() throws {
        let bad = FlowPatch(id: "fp-1", edits: [.disable(sid: "L2"), .set(sid: "L7", path: "on.event", value: "nothing")], via: .notectl)
        let good = FlowPatch(id: "fp-2", edits: [.disable(sid: "L9")], via: .notectl)
        let definition = FlowDefinition(base, patches: [bad, good])
        #expect(definition.step("L2")?.isEnabled == true)
        #expect(definition.step("L9")?.isEnabled == false)
        #expect(definition.inactive.allSatisfy { $0.path.hasPrefix("fp-1") } && !definition.inactive.isEmpty)
    }

    /// 引数の効く順は、差し込み → 段 → パターン。
    @Test func 引数の優先順位() {
        let ws2 = FlowSeeds.patterns[1]
        let plain = FlowDefinition(ws2)
        #expect(plain.parameters(phase: "pass")["after_chapter"] == "continue")
        #expect(plain.parameters(phase: "deepen")["after_chapter"] == "stop")
        let patched = FlowDefinition(ws2, patches: [FlowPatch(edits: [.setParameter(name: "after_chapter", value: "stop")], via: .ui)])
        #expect(patched.parameters(phase: "pass")["after_chapter"] == "stop")
    }
}
