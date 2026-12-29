import Foundation
import RSFlow
import RSFormat
import Testing

@Suite("パターンの保存")
struct StoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "rsflow-" + UUID().uuidString)

    private func store(_ device: String = "ipad-3fa1c2d0") -> FlowStore {
        FlowStore(
            files: DiskFlowFiles(root: root), author: OpAuthor(clock: HLC(device: device)),
            now: { Date(timeIntervalSince1970: 1_799_000_000) })
    }
    private func file(_ path: String) -> URL { root.appending(path: path) }
    private func text(_ path: String) throws -> String { try String(contentsOf: file(path), encoding: .utf8) }
    private func clean() { try? FileManager.default.removeItem(at: root) }

    @Test func 初回の登録() async throws {
        defer { clean() }
        let store = store()
        try await store.prepare()
        #expect(await store.patterns().map(\.key) == (1...7).map { "WS\($0)" })
        #expect(await store.patterns(.lap).count == 2)
        #expect(try JSONValue(parsing: Data(contentsOf: file("vocab.json"))) == FlowVocab.json)
        #expect(try text("INDEX.md").contains("| wf-20261229-0001 | WS1 螺旋読み（章ごとにノート） | 1 | active | seed |"))
        #expect(try text("CHANGELOG.md").contains("wf-20261229-0007"))
        #expect(try Data(contentsOf: file("patterns/wf-20261229-0001/revisions/1.json")) == FlowSeeds.files[0])

        // 2 回目は、ユーザーの変更を消さない
        var edited = await store.patterns(.lap)[0]
        edited.status = .paused
        try await store.save(edited, expectedHash: try await store.hash(of: edited.id), reason: "止める")
        try await self.store().prepare()
        #expect(try FlowPattern(json: JSONValue(parsing: Data(contentsOf: file("patterns/wf-20261229-0001/flow.json")))).status == .paused)
    }

    @Test func 改訂と衝突() async throws {
        defer { clean() }
        let a = store(), b = store("ipad-99999999")
        try await a.prepare()
        try await b.reload()
        var pattern = await a.patterns(.lap)[0]
        let hash = try await a.hash(of: pattern.id)
        pattern.params["after_chapter"] = "continue"
        let saved = try await a.save(pattern, expectedHash: hash, reason: "止まらない")
        #expect(saved.rev == 2)
        #expect(saved.changelog.count == 2)
        #expect(saved.changelog.last?["from"] == "manual")
        #expect(try text("CHANGELOG.md").contains("rev 2: 止まらない"))
        // 先に読んでいたもう 1 台の保存は、上書きにならない
        await #expect(throws: FlowError.conflict("patterns/\(pattern.id)/flow.json")) { try await b.save(pattern, expectedHash: hash, reason: "x") }
        #expect(try await a.reload().pattern(FlowReference(flow: pattern.id, rev: 1))?.params["after_chapter"] == "stop")
        #expect(try await b.reload().latest(pattern.id) == saved)

        pattern.steps.append(pattern.steps[0])
        await #expect(throws: FlowError.self) { try await a.save(pattern, expectedHash: try await a.hash(of: pattern.id), reason: "x") }
        #expect(try await a.reload().latest(pattern.id)?.rev == 2)
    }

    @Test func 不正なファイルは直前の版で続ける() async throws {
        defer { clean() }
        let store = store(), id = "wf-20261229-0003"
        try await store.prepare()
        let path = "patterns/\(id)/flow.json", good = try text(path)
        for bad in ["{\"format\":", good.replacingOccurrences(of: "akapen.pending", with: "akapen.waiting")] {
            try bad.write(to: file(path), atomically: true, encoding: .utf8)
            let library = try await store.reload()
            #expect(library.latest(id)?.rev == 1)
            #expect(library.issues[id]?.isEmpty == false)
            #expect(try await store.adoptManualEdits().isEmpty)
            #expect(try text(path) == bad, "ユーザーの書きかけは、そのまま残す")
        }
    }

    @Test func 手で直したものを新しい版にする() async throws {
        defer { clean() }
        let store = store(), id = "wf-20261229-0003"
        try await store.prepare()
        #expect(try await store.adoptManualEdits().isEmpty)
        let path = "patterns/\(id)/flow.json"
        try text(path).replacingOccurrences(of: "\"material_threshold\":5", with: "\"material_threshold\":8")
            .write(to: file(path), atomically: true, encoding: .utf8)
        #expect(try await store.adoptManualEdits().map(\.rev) == [2])
        let library = try await store.reload()
        #expect(library.latest(id)?.params["material_threshold"] == 8)
        #expect(library.pattern(FlowReference(flow: id, rev: 1))?.params["material_threshold"] == 5)
        #expect(try await store.adoptManualEdits().isEmpty)
    }

    /// 版の番号と履歴まで手で書いた場合も、書き換わらない写しを残す（動いている周回が指せるように）。
    @Test func 手で版を上げたものの写しを残す() async throws {
        defer { clean() }
        let store = store(), id = "wf-20261229-0003"
        try await store.prepare()
        var edited = try #require(await store.load(FlowReference(flow: id, rev: 1)))
        edited.rev = 2
        edited.changelog.append(["rev": 2, "at": "2027-01-02T00:00:00+09:00", "by": "user", "reason": "手で直す"])
        try edited.json.prettyPrinted().write(to: file("patterns/\(id)/flow.json"))
        #expect(try await store.adoptManualEdits() == [edited])
        #expect(try FlowPattern(json: JSONValue(parsing: Data(contentsOf: file("patterns/\(id)/revisions/2.json")))) == edited)
        #expect(try await store.adoptManualEdits().isEmpty)
    }

    @Test func 本に属さない割り当て() async throws {
        defer { clean() }
        let a = store(), b = store("ipad-99999999")
        let week = FlowBinding(slot: .lap, flow: "wf-20261229-0002", scope: .period(from: "2027-01-05", to: "2027-01-11"))
        let always = FlowBinding(slot: .typeset, flow: "wf-20261229-0004", scope: .always)
        try await a.bind(week)
        try await b.bind(always)
        #expect(try await Set(a.bindings().map(\.value.id)) == [week.id, always.id])
        try await b.unbind(week.id)
        #expect(try await a.bindings().map(\.value) == [always])
        await #expect(throws: FlowError.self) { try await a.bind(FlowBinding(slot: .lap, flow: "x", scope: .book)) }
    }

    // MARK: 運び方を残す

    private func practiced(_ store: FlowStore) async throws -> Stage {
        try await store.prepare()
        let s = Stage(library: await store.currentLibrary(), store: store)
        try await s.runner.attach()
        try await s.runner.patch(run: await s.run(.lap).id, [
            .insert(after: "L3", step: try FlowStep(json: makeStep("u-0001", on: "chapter.play.ended"))),
            .setParameter(name: "after_chapter", value: "continue"),
        ], reason: "試す", via: .ui)
        return s
    }

    @Test func 改訂として残す() async throws {
        defer { clean() }
        let store = store()
        let s = try await practiced(store)
        for n in 1...3 { try await s.listen(n) }
        try await s.press("この周回の運び方を残す")
        #expect(await s.tools.take().last == "flow.offer_save")

        let run = await s.run(.lap)
        let before = await s.runner.current(.lap)!.definition
        let reference = try await s.runner.save(run: run.id, as: .revision)
        #expect(reference == FlowReference(flow: run.pattern.flow, rev: 2))
        // 中身は同じなので、その場で移り、差し込みを片付ける
        let after = await s.runner.current(.lap)!
        #expect(after.run.pattern == reference)
        #expect(after.run.patches.isEmpty)
        #expect(after.definition.steps == before.steps)
        #expect(after.definition.parameters(phase: "pass") == before.parameters(phase: "pass"))
        #expect(after.definition.parameters(phase: "deepen")["after_chapter"] == "stop", "ほかの段の運びは変えない")
        #expect(await s.runner.state.saved.map(\.value) == [reference])
        let saved = try #require(await store.load(reference))
        #expect(saved.changelog.last?["from"]?["run"] == .string(run.id))
        #expect(saved.changelog.last?["from"]?["patches"]?.arrayValue?.count == 1)
        #expect(FlowValidate.check(saved).isEmpty)
        await #expect(throws: FlowError.self) { try await s.runner.save(run: run.id, as: .revision) }
    }

    @Test func 新しいパターンとして残す() async throws {
        defer { clean() }
        let store = store()
        let s = try await practiced(store)
        try await s.listen(1)
        let run = await s.run(.lap)
        let reference = try await s.runner.save(run: run.id, as: .new(name: "章末に絞る"))
        #expect(await s.run(.lap).pattern == run.pattern, "この周回はそのまま")
        let saved = try #require(await store.load(reference))
        #expect(saved.name == "章末に絞る" && saved.rev == 1 && saved.key == nil && saved.status == .active)
        #expect(saved.origin["kind"] == "practice")
        #expect(saved.origin["base"] == ["flow": .string(run.pattern.flow), "rev": 1])
        #expect(saved.origin["lap_kind"] == "pass")
        #expect(saved.steps.contains { $0.sid == "u-0001" })
        // 割り当てて使える
        try await s.runner.bind(FlowBinding(slot: .lap, flow: reference.flow, scope: .book))
        try await s.send("app.foreground")
        #expect(await s.run(.lap).pattern == reference)
    }
}
