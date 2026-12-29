import Foundation
import RSFlow
import RSFormat
import Testing

@Suite("初期在庫の自己検査")
struct SeedTests {
    @Test func 検証に通り_同じ中身で書き戻せる() throws {
        #expect(FlowSeeds.patterns.map(\.key) == (1...7).map { "WS\($0)" })
        #expect(FlowSeeds.patterns.map(\.id) == (1...7).map { "wf-20261229-000\($0)" })
        for (data, pattern) in zip(FlowSeeds.files, FlowSeeds.patterns) {
            #expect(FlowValidate.check(data).isEmpty, "\(pattern.key!): \(FlowValidate.check(data))")
            #expect(try pattern.json == JSONValue(parsing: data), "\(pattern.key!)")
        }
    }

    @Test func 既定と候補() {
        let active = FlowSeeds.patterns.filter { $0.status == .active }.map(\.key)
        #expect(active == ["WS1", "WS3", "WS5", "WS7"])
        #expect(FlowSlot.standard.map { FlowSeeds.standard(for: $0)?.key } == ["WS1", "WS3", "WS5", "WS7"])
        #expect(FlowSeeds.standard(for: .extra) == nil)
    }

    /// 候補は、もとのパターンとの決まった違いだけを持つ（§15.5）。
    @Test func 候補の違い() {
        func steps(_ n: Int) -> [String: FlowStep] { Dictionary(uniqueKeysWithValues: FlowSeeds.patterns[n - 1].steps.map { ($0.sid, $0) }) }
        func changed(_ a: Int, _ b: Int) -> Set<String> { Set(steps(a).filter { $0.value != steps(b)[$0.key] }.keys) }
        #expect(changed(1, 2) == ["L7"])
        #expect(changed(3, 4) == ["T1"])
        #expect(changed(5, 6) == ["D2"])
        #expect(FlowSeeds.patterns[3].params["first_batch"] == true)
        #expect(steps(4)["T1"]?.confirm == .auto)
        #expect(steps(6)["D2"]?.actions[0].args["mode"] == "ghost")
    }

    @Test func 提案のステップは出所で区別できる() {
        let proposals = FlowSeeds.patterns.flatMap { p in p.steps.filter { $0.origin["kind"] == "proposal" }.map { "\(p.key!).\($0.sid)" } }
        #expect(proposals == ["WS3.T2", "WS3.T4", "WS4.T1", "WS4.T2", "WS4.T4", "WS6.D2", "WS7.P4"])
        #expect(FlowSeeds.patterns.flatMap(\.steps).filter { $0.origin["kind"] == "proposal" }.allSatisfy { $0.origin["note"] != nil })
    }

    /// 語彙の書き出しは、設計書の表にある名前をすべて持つ。
    @Test func 語彙() throws {
        #expect(FlowVocab.events.count == 23)
        #expect(FlowVocab.actions.count == 25)
        let json = try JSONValue(parsing: FlowVocab.json.prettyPrinted())
        #expect(json["format"] == "rs-flow-vocab/1")
        #expect(json["conditions"]?["operators"] == ["all", "any", "not", "eq", "ne", "gte", "lte", "in"])
        #expect(Set(FlowVocab.actions.filter(\.isCostly).map(\.name)) == [
            "typeset.run", "akapen.run", "conclude.run", "mindmap.update", "commentary.make", "pattern.tidy",
        ])
    }
}
