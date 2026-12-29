import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

@Suite("マインドマップと音声解説")
struct ExtrasTests {
    private let input = MindmapInput(
        title: "化学", chapters: [.init(key: "r-ch01", title: "蒸気圧", headings: [.init(key: "r-ch01/b/b1", text: "飽和蒸気圧", gist: "温度だけで決まる")], terms: ["沸点"])],
        fixed: [.init(nid: "k1", parent: "n2", label: "自分の言葉", link: "rs://x")], removed: ["気体定数"])
    private func node(_ nid: String, _ parent: String?, _ label: String, _ link: String? = nil) -> JSONValue { MindmapDraft.Node(nid: nid, parent: parent, label: label, link: link).json }
    private func issues(_ nodes: [JSONValue]) -> String {
        do { _ = try MindmapDraft.read(["nodes": .array(nodes)], input); return "" } catch { return (error as? JobFailure)?.issues.joined(separator: "\n") ?? "?" }
    }

    @Test func 手で直したノードは_文も飛び先も変わらない() throws {
        let good = [node("n1", nil, "化学"), node("n2", "n1", "蒸気圧", "r-ch01"), node("k1", "n2", "書き換えた", nil), node("n3", "n2", "沸点", "知らない所")]
        let made = try MindmapDraft.read(["nodes": .array(good)], input)
        #expect(made.nodes.map(\.label) == ["化学", "蒸気圧", "自分の言葉", "沸点"] && made.nodes.map(\.link) == [nil, "r-ch01", "rs://x", nil])
    }
    @Test func 木になっていなければ_どこが悪いかを言う() {
        let keep = node("k1", "n1", "自分の言葉")
        #expect(issues([node("n1", nil, "化学")]).contains("k1"))
        #expect(issues([node("n1", nil, "化学"), keep, node("n2", nil, "蒸気圧")]).contains("2 個"))
        #expect(issues([node("n1", nil, "化学"), keep, node("n2", "無い", "蒸気圧")]).contains("親「無い」"))
        #expect(issues([node("n1", nil, "化学"), keep, node("a", "b", "あ"), node("b", "a", "い")]).contains("輪"))
        #expect(issues([node("n1", nil, "化学"), keep, node("n1", "n1", "蒸気圧")]).contains("2 つ"))
        #expect(issues([node("n1", nil, "化学"), keep, node("n2", "n1", "気体定数")]).contains("消した語"))
        #expect(issues([]).contains("空"))
    }
    @Test func 決まりに合わなければ_1_回だけ直させる() async throws {
        let bad = MockTransport.Reply.message(.text(#"{"nodes":[{"nid":"n1","parent":null,"label":"化学","link":null}]}"#))
        let good = MockTransport.Reply.message(.text(#"{"nodes":[{"nid":"n1","parent":null,"label":"化学","link":null},{"nid":"k1","parent":"n1","label":"自分の言葉","link":null}]}"#))
        let t = MockTransport([bad, good])
        let (made, exchange) = try await LLMClient.mock(t).mindmap(input, options: LLMCallOptions())
        #expect(made.nodes.count == 2 && exchange.prompt == "mindmap@1" && exchange.role == "mindmap" && t.requests.count == 2)
    }

    @Test func 台本はブロックの順で_長すぎない() async throws {
        let input = CommentaryInput(title: "蒸気圧", lapKind: "deepen", blocks: [.init(bid: "b1", kind: "p", text: "限界がある。"), .init(bid: "b2", kind: "fig", text: "容器の様子")])
        func read(_ s: [(String, String)]) throws -> CommentaryScript { try .read(["segments": .array(s.map { ["bid": .string($0.0), "text": .string($0.1)] })], input) }
        #expect(try read([("b1", "まず、限界の話です。"), ("b1", "…"), ("b2", "図を見てください。")]).segments.map(\.bid) == ["b1", "b2"])
        #expect(throws: JobFailure.self) { try read([("b2", "図です"), ("b1", "戻ります")]) }
        #expect(throws: JobFailure.self) { try read([("b9", "無い所")]) }
        #expect(throws: JobFailure.self) { try read([("b1", String(repeating: "あ", count: 900))]) }
        #expect(throws: JobFailure.self) { try read([]) }
        #expect(input.length == 400)
        let t = MockTransport([.message(.text(#"{"segments":[{"bid":"b1","text":"限界の話です。"}]}"#))])
        let (made, exchange) = try await LLMClient.mock(t).commentary(input, options: LLMCallOptions())
        #expect(made.segments.count == 1 && exchange.prompt == "commentary@1")
    }
}
