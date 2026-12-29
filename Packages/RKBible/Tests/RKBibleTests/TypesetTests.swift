import Foundation
import RKTypeset
import RSLLM
import RSLLMTestSupport
import Testing
import enum RSFormat.JSONValue
@testable import RKBible

private func block(_ bid: String, _ k: String, _ smd: String = "", sid: String = "s1", parent: String? = nil, slot: String? = nil, _ attrs: KeyValuePairs<String, String> = [:], src: [String] = [], lineage: [String] = []) -> JSONValue {
    [
        "bid": .string(bid), "sid": .string(sid), "parent": parent.map(JSONValue.string) ?? nil, "slot": slot.map(JSONValue.string) ?? nil, "k": .string(k), "smd": .string(smd),
        "attrs": .array(attrs.map { ["key": .string($0.key), "value": .string($0.value)] }), "src": JSONValue(strings: src), "lineage": JSONValue(strings: lineage),
    ]
}
private func section(_ sid: String, _ pattern: String? = nil, head: String? = nil) -> JSONValue {
    ["sid": .string(sid), "pattern_ref": pattern.map(JSONValue.string) ?? nil, "head_num": head == nil ? nil : "1", "head_num_style": head == nil ? nil : "boxed", "head_text": head.map(JSONValue.string) ?? nil]
}
private func print(_ sections: [JSONValue], _ blocks: [JSONValue], unused: [String] = []) -> JSONValue {
    ["format": "rs-print-wire/1", "sections": .array(sections), "blocks": .array(blocks), "unused": JSONValue(strings: unused)]
}
private func reply(_ v: JSONValue) -> MockTransport.Reply { .message(.text(String(decoding: try! v.serialized(), as: UTF8.self))) }

private func material() -> TypesetInput {
    var i = TypesetInput(sheetID: "6b0e", bookID: "b0042", rid: "r-ch03", chapterID: "ch03", title: "気体", lap: 2, lapKind: "deepen")
    i.passages = [.init(uri: "kocr://b0042/b/1-0", text: "｜圧力《あつりょく》には限界がある。それを飽和蒸気圧と言う。")]
    i.figures = [.init(uri: "kocr://b0042/fig/f1", caption: "容器", internalText: "", after: "kocr://b0042/b/1-0")]
    i.picks = [.init(oid: "p1", kind: "term", text: "飽和蒸気圧", src: "kocr://b0042/b/1-0", fig: nil, lap: 1), .init(oid: "p2", kind: "term", text: "容器", src: nil, fig: nil, lap: 1)]
    i.talks = [.init(oid: "q1", question: "なぜ限界があるの", answer: "液体に戻るから", targets: ["kocr://b0042/b/1-0"], isLocked: true, hasInk: false, lap: 1)]
    return i
}
private let good = print([section("s1", c06, head: "蒸気圧")], [
    block("b1", "p", "[[box:｜圧力《あつりょく》]]には限界がある。", ["quote": "true"], src: ["kocr://b0042/b/1-0"], lineage: ["pick:p1"]),
    block("b2", "keep", "", ["ref": "obj:q1"]),
    block("b3", "fig", "容器", ["ref": "kocr://b0042/fig/f1", "size": "S", "side": "right", "wrap": "true"]),
])

@Suite("清書")
struct TypesetTests {
    @Test func 材料から版ができる() async throws {
        let bible = try await makeBible(MemoryFiles()), t = MockTransport([reply(good)])
        let out = try await bible.typesetJob(material(), eid: "e-1", client: .mock(t), options: LLMCallOptions())
        #expect(out.doc.eid == "e-1" && out.doc.rid == "r-ch03" && out.doc.sections[0].pattern == PatternRef(id: c06, rev: 1))
        #expect(out.doc.unused == ["pick:p2"])  // 使わなかった拾いは、書き漏らしても拾い帯に残る
        #expect(out.offered.contains(PatternRef(id: c06, rev: 1)) && out.job["prompt"] == "typeset@1" && out.job["bible_rev"]?["skills"]?["kumihan"] != nil)

        // 規則と型の一覧はキャッシュする側に、材料は中身に
        let system = try #require(t.body(0)["system"]?.arrayValue?[0])
        #expect(system["cache_control"] != nil && system["text"]?.stringValue?.contains("# 組版（kumihan）") == true && system["text"]?.stringValue?.contains(c06) == true)
        let sent = try JSONValue(parsing: try #require(t.body(0)["messages"]?.arrayValue?[0]["content"]?.arrayValue?.last?["text"]?.stringValue))
        #expect(sent["must_keep"] == ["obj:q1"] && sent["print"]?.isNull == true && sent["passages"]?.arrayValue?.count == 1 && sent["lap_kind"] == "deepen")
    }

    @Test func 固定した問答を落とした版は_直させる() async throws {
        let bible = try await makeBible(MemoryFiles())
        let bad = print([section("s1")], [block("b1", "p", "圧力に限界がある。", ["quote": "true"], src: ["kocr://b0042/b/1-0"])])
        let t = MockTransport([reply(bad), reply(good)])
        let out = try await bible.typesetJob(material(), eid: "e-1", client: .mock(t), options: LLMCallOptions())
        #expect(out.doc.nodes.count == 3 && t.requests.count == 2)
        let retry = try #require(t.body(1)["messages"]?.arrayValue?.last?["content"]?.arrayValue?.last?["text"]?.stringValue)
        #expect(retry.contains("obj:q1") && retry.contains("引用が本文と一致しない"))
        await #expect(throws: JobFailure.self) { try await bible.typesetJob(material(), eid: "e-1", client: .mock(MockTransport([reply(bad), reply(bad)])), options: LLMCallOptions()) }
    }

    @Test func 節だけを組み直すと_ほかの節は変わらない() async throws {
        let bible = try await makeBible(MemoryFiles())
        var input = material()
        input.previous = sampleDoc(); input.section = "s2"; input.talks[0].isLocked = false
        let new = print([section("s2", head: "まとめ")], [block("b20", "p", "{{v:ここが山場}}", sid: "s2", lineage: ["b7", "qa:q1"])])
        let out = try await bible.typesetJob(input, eid: "e-2", client: .mock(MockTransport([reply(new)])), options: LLMCallOptions())
        #expect(out.doc.sections.map(\.sid) == ["s1", "s2"] && out.doc.sections[0].pattern == sampleDoc().sections[0].pattern)
        #expect(out.doc.sections[0].blocks.dropFirst() == sampleDoc().sections[0].blocks.dropFirst() && out.doc.sections[1].blocks.map(\.bid) == ["b20"])
        // ほかの節まで返したら、直させる
        let t = MockTransport([reply(good), reply(new)])
        _ = try await bible.typesetJob(input, eid: "e-2", client: .mock(t), options: LLMCallOptions())
        #expect(t.requests.count == 2)
    }

    @Test func 当てた型は必ず使う() async throws {
        let bible = try await makeBible(MemoryFiles()), other = "pt-20261229-0c07"
        var input = material()
        input.pattern = other
        var ok = good.objectValue!
        ok["sections"] = [section("s1", other)]
        let t = MockTransport([reply(good), reply(.object(ok))])
        let out = try await bible.typesetJob(input, eid: "e-1", client: .mock(t), options: LLMCallOptions())
        #expect(out.doc.sections[0].pattern?.id == other && t.requests.count == 2)
        input.pattern = "pt-none"
        await #expect(throws: BibleError.unknownPattern("pt-none")) { try await bible.typesetJob(input, eid: "e-1", client: .mock(t), options: LLMCallOptions()) }
    }

    @Test func 見込みは送らずに出る() async throws {
        let bible = try await makeBible(MemoryFiles()), t = MockTransport()
        let usd = try #require(try await bible.typesetEstimate(material(), client: .mock(t)))
        #expect(usd > 0 && t.requests.isEmpty)
    }
}
