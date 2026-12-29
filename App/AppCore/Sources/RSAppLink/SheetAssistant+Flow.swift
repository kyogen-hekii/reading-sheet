import Foundation
import RKBible
import RKSheet
import RSAppCore
import RSFlow
import RSFormat
import RSLLM
import RSStore

/// 運び方（§15.7）から頼まれる仕事のうち、Claude と型コレクションの側のもの。画面の仕事は `FlowHost` が受け持つ。
extension SheetAssistant: FlowActionHandler {
    public func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) async -> ActionResult {
        do {
            switch action {
            case "conclude.run":
                guard let thread = args["thread"]?.stringValue else { return .failed("スレッドが指定されていません") }
                return try await conclude(thread)
            case "conclusion.place":
                guard let thread = args["thread"]?.stringValue else { return .failed("スレッドが指定されていません") }
                return try place(thread, .init(rawValue: args["mode"]?.stringValue ?? "") ?? .provisional)
            case "pattern.tidy":
                guard let id = args["pattern_id"]?.stringValue else { return .failed("型が指定されていません") }
                let tools = try await assistant.tools()
                do { try await tools.bible.tidy(id, client: tools.client, options: options(confirmed: false)) } catch where Self.canWait(error) {
                    // 型は、仮の名前のままで使える。残りは、つながったときに片付ける（`catchUp`）。
                    return .done(["pending": true])
                }
                return .done(["pattern_id": .string(id)])
            case "pattern.review":
                let made = try await assistant.tools().bible.review()
                for p in made { emit(Self.created(p)) }
                return .done(["proposals": JSONValue(strings: made.map(\.id))])
            case "mindmap.update":
                switch await updateMindmap() {
                case .done(let oid): return .done(["oid": .string(oid.rsString)])
                case .needsConfirm(let usd): return .failed(String(format: "見込みが $%.2f で、予算を超えます。⋯ の「マインドマップを更新」から、確かめて作れます", usd))
                case .failed(let why): return .failed(why)
                }
            default: return .failed("この操作は、まだ使えません（\(action)）")
            }
        } catch { return .failed(Assistant.describe(error)) }
    }

    /// 後でやり直せる失敗か（通信・混雑・キー・予算）。
    private static func canWait(_ error: any Error) -> Bool {
        if error is BudgetStop { return true }
        switch (error as? LLMError)?.kind {
        case .offline, .connection, .stalled, .server, .overloaded, .rateLimited, .missingKey, .authentication, .billing, .spendLimit, .permission: return true
        default: return false
        }
    }

    // MARK: 会話の結論（§15.3.3）

    private func builder(_ thread: String) throws -> (AskContextBuilder, ConcludeInput) {
        let state = base.state, objects = state.objects.filter { $0.kind == "qa" && $0.props["thread"]?.stringValue == thread }, cards = objects.compactMap(RSLLM.AskCard.init)
        guard let last = objects.last, let rid = state.effectiveAnchor(ofObject: last.oid)?.rid else { throw LLMError(.context, "この会話のカードが見つかりません") }
        let builder = AskContextBuilder(sheet: sheet, book: book(state), region: rid)
        let turns = cards.flatMap(\.turns).filter { $0.state == "done" && !$0.answer.isEmpty }.map { ($0.question.text, $0.answer) }
        guard !turns.isEmpty else { throw LLMError(.context, "この会話には、まだ答えがありません") }
        var targets: [AskTarget] = []
        for t in cards.flatMap(\.targets) where !targets.contains(t) { targets.append(t) }
        return (builder, ConcludeInput(
            turns: turns, targets: targets, candidates: builder.conclusionCandidates(thread: thread).map { .init(uri: $0.ref.description, kind: $0.kind, text: $0.text) }, lapKind: state.currentLap?.kind))
    }

    /// 結論を取り出す。結果は `flow.step` に残るので、落ちた後でも置き直せる。
    private func conclude(_ thread: String) async throws -> ActionResult {
        let (builder, input) = try builder(thread)
        func result(_ smd: String, _ kind: String, _ target: String?, _ confidence: Double?, _ xid: String?) -> JSONObject {
            var out: JSONObject = ["thread": .string(thread), "smd": .string(smd), "kind": .string(kind)]
            out.put("target", target.map(JSONValue.string)); out.put("conf", confidence.map(JSONValue.double)); out.put("xid", xid.map(JSONValue.string))
            if let target { out.put("rid", builder.conclusionCandidates(thread: thread).first { $0.ref.description == target }?.rid.map(JSONValue.string)) }
            lock.withLock { conclusions[thread] = out }
            return out
        }
        // 1 往復なら、答えの 1 行目がもう結論になっている（`ask@1` の書式）。作り直しは要らないので、`xid` の所に目印を入れておく。
        if !Conclusion.isNeeded(turns: input.turns.count, targets: input.targets.count) {
            return .done(result(Conclusion.provisional(input) ?? "", "definition", input.targets.first?.ref, input.targets.isEmpty ? nil : 1, "local"))
        }
        do {
            let (value, exchange) = try await assistant.tools().client.conclude(input, options: options(confirmed: false))
            return .done(result(value.smd, value.kind, value.targets.first?.uri, value.targets.first?.confidence, exchange.xid), xid: exchange.xid, costUSD: exchange.costUSD)
        } catch where Self.canWait(error) {
            // 答えの 1 行目を仮に置く。`xid` が無いので、つながったときに作り直す。
            guard let text = Conclusion.provisional(input) else { throw error }
            return .done(result(text, "definition", nil, nil, nil))
        }
    }

    private func place(_ thread: String, _ mode: ConclusionDraft.Mode) throws -> ActionResult {
        guard let made = lock.withLock({ conclusions[thread] }) ?? recorded(thread), let smd = made["smd"]?.stringValue, !smd.isEmpty else { return .failed("置く結論がありません") }
        let (builder, _) = try builder(thread)
        let oid = try sheet.placeConclusion(
            ConclusionDraft(
                thread: thread, smd: smd, kind: made["kind"]?.stringValue.flatMap(ConclusionDraft.Kind.init) ?? .definition, mode: mode, target: made["target"]?.stringValue.map { SourceRef($0) },
                rid: made["rid"]?.stringValue, confidence: made["conf"]?.doubleValue, xid: made["xid"]?.stringValue),
            in: builder.region)
        return .done(["oid": .string(oid.rsString)])
    }
    /// 前の起動で取り出した結論（運び方の記録の中）。
    private func recorded(_ thread: String) -> JSONObject? {
        for op in base.withState(\.flowOps).reversed() {
            guard case .flow(_, let payload) = op.body, let result = payload["result"]?.objectValue, result["thread"]?.stringValue == thread, result["smd"] != nil else { continue }
            return result
        }
        return nil
    }

    // MARK: 後回しにした仕事（§15.9）

    /// つながったときに、仮に置いた結論と、整えていない型の名前を片付ける。
    /// - Returns: 型が変わったか
    @discardableResult public func catchUp() async -> Bool {
        let state = base.state
        for oid in state.provisionalConclusions {
            guard let thread = state.object(oid)?.props["thread"]?.stringValue, case .done(let made, _, _)? = try? await conclude(thread), made?["xid"] != nil else { continue }
            _ = try? place(thread, .provisional)
        }
        return await assistant.tidyPending()
    }
}
