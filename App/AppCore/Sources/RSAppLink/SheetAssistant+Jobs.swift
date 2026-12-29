import Foundation
import RKBible
import RKTypeset
import RSAppCore
import RSFlow
import RSFormat
import RSLLM
import RSStore

/// 採用か、やめるかを待っている版。どちらになったかを、型の成績に記録する。
enum WaitingEdition: Sendable {
    case typeset(TypesetResult)
    case akapen(AkapenPreview)
}

/// 清書・型の適用・赤ペン（§6.7・§7.7・§7.8）。
extension SheetAssistant: JobService {
    private typealias Out = AsyncStream<JobEvent>.Continuation

    private func material(_ state: SheetState) -> TypesetMaterial { TypesetMaterial(sheet: sheet, state: state, index: assistant.books.library.book(bookID)) }

    public func estimate(_ request: JobRequest, state: SheetState) async -> Double? {
        guard request.kind != .akapen, let tools = try? await assistant.tools() else { return nil }
        let count = material(state).regions(request.scope).count
        guard let one = try? await tools.client.roughEstimate("typeset", batch: request.batch) else { return nil }
        return one * Double(count)
    }

    public func run(_ request: JobRequest, state: SheetState, confirmed: Bool) -> AsyncStream<JobEvent> {
        let (stream, out) = AsyncStream.makeStream(of: JobEvent.self)
        let task = Task {
            do {
                switch request.kind {
                case .typeset, .pattern: try await typeset(request, state, confirmed: confirmed, out)
                case .akapen: try await akapen(request, state, confirmed: confirmed, out)
                }
            } catch let stop as BudgetStop where !stop.isDenied { out.yield(.needsConfirm(costUSD: stop.excess.estimateUSD ?? 0)) } catch {
                out.yield(.failed(Assistant.describe(error)))
            }
            out.finish()
        }
        out.onTermination = { _ in task.cancel() }
        return stream
    }

    // MARK: 清書

    private func typeset(_ request: JobRequest, _ state: SheetState, confirmed: Bool, _ out: Out) async throws {
        let tools = try await assistant.tools(), material = material(state)
        let inputs = try material.regions(request.scope).compactMap { try material.input($0.rid, section: $0.section, pattern: request.pattern) }.filter { !$0.isEmpty }
        guard !inputs.isEmpty else { return void(out.yield(.failed("清書する材料が、まだありません"))) }
        var options = options(confirmed: confirmed)

        if request.batch {
            var requests: [BatchJobs.Request] = []
            for input in inputs { requests.append(.init(sheetID: sheetID, rid: input.rid, job: try await tools.bible.typesetBatchJob(input, client: tools.client))) }
            _ = try await tools.batches.submit(requests, options: options)
            return void(out.yield(.sent))
        }
        if inputs.count > 1 {
            // 章ごとではなく、全部の合計で確かめる（§6.10）。
            var estimates: [Double?] = []
            for input in inputs { estimates.append(try await tools.bible.typesetEstimate(input, client: tools.client)) }
            options.scope = try await tools.client.budget.begin(estimates, scope: options.scope)
        }

        var editions: [Edition] = [], failures: [any Error] = []
        for (n, input) in inputs.enumerated() {
            out.yield(.progress(Double(n) / Double(inputs.count)))
            do {
                let eid = RSID.edition(region: input.rid)
                editions.append(try keep(try await tools.bible.typesetJob(input, eid: eid, client: tools.client, options: options), input))
            } catch {
                try Task.checkCancellation()
                guard inputs.count > 1 else { throw error }
                failures.append(error)
                // 1 つの章の中身のせいでなければ、残りの章でも同じことになる。
                if !(error is JobFailure), (error as? LLMError)?.kind != .refusal { break }
            }
        }
        try finish(editions, of: inputs.count, failures, out)
    }

    /// できた分だけを出す。1 つもできなければ、理由を投げる。
    private func finish(_ editions: [Edition], of count: Int, _ failures: [any Error], _ out: Out) throws {
        if editions.isEmpty, let first = failures.first { throw first }
        if let note = Self.note(editions.count, of: count, failures) { out.yield(.note(note)) }
        out.yield(.preview(editions))
    }
    private static func note(_ made: Int, of count: Int, _ failures: [any Error]) -> String? {
        guard made < count, let why = failures.first else { return nil }
        return "\(count) 章のうち \(count - made) 章は作れませんでした。\(Assistant.describe(why))"
    }

    private func keep(_ output: TypesetOutput, _ input: TypesetInput) throws -> Edition {
        let edition = try TypesetMaterial.edition(
            output.doc, sheetID: sheet.sheetID, lap: input.lap, lapKind: input.lapKind, parent: input.previous?.eid, reason: input.pattern == nil ? .typeset : .patternApply,
            job: output.job, inputs: input.record)
        let result = TypesetResult(output.doc, sheetID: input.sheetID, lap: input.lap, lapKind: input.lapKind, mode: input.pattern == nil ? .auto : .explicit, offered: output.offered)
        lock.withLock { waiting[output.doc.eid] = .typeset(result) }
        return edition
    }

    /// 半額のまとめ処理の結果を受け取る。前に出たときと、シートを開いたときに呼ぶ。
    public func collect(state: SheetState) async -> (editions: [Edition], note: String?) {
        guard let tools = try? await assistant.tools(), let records = try? await tools.batches.pending() else { return ([], nil) }
        let material = material(state)
        var editions: [Edition] = [], failures: [any Error] = [], count = 0
        for record in records where record.items.contains(where: { $0.sheetID == sheetID }) {
            guard let outputs = try? await tools.batches.collect(record, log: assistant.log(base)) else { continue }
            for o in outputs {
                guard o.item.sheetID == sheetID, let rid = o.item.rid else { continue }
                count += 1
                do {
                    guard let input = try material.input(rid) else { continue }
                    let made = try await tools.bible.typesetResult(try o.result.get(), input, eid: RSID.edition(region: rid), exchange: o.exchange, client: tools.client)
                    editions.append(try keep(made, input))
                } catch { failures.append(error) }
            }
        }
        return (editions, Self.note(editions.count, of: count, failures))
    }

    // MARK: 赤ペン

    private func akapen(_ request: JobRequest, _ state: SheetState, confirmed: Bool, _ out: Out) async throws {
        let tools = try await assistant.tools(), material = material(state)
        let pages = request.pages.filter { !$0.marks.isEmpty }
        guard !pages.isEmpty else { return void(out.yield(.failed("まだ反映していない赤ペンがありません"))) }
        var editions: [Edition] = [], failures: [any Error] = []
        for (n, page) in pages.enumerated() {
            out.yield(.progress(Double(n) / Double(pages.count)))
            do {
                guard let input = try material.input(page.rid), let doc = input.previous else { throw LLMError(.context, "版の無い章には、赤ペンを反映できません") }
                let preview = try await tools.bible.akapenJob(
                    AkapenInput(
                        doc: doc, marks: page.marks.map { m in .init(id: m.id, mark: nil, bids: m.bids, bbox: Rect(m.frame.x, m.frame.y, m.frame.width, m.frame.height), sids: m.sids.map(\.rsString)) },
                        image: page.image, sheetID: sheetID, bookID: bookID, lap: input.lap, lapKind: input.lapKind, refs: input.references),
                    client: tools.client, options: options(confirmed: confirmed))
                editions.append(try keep(try await settle(preview, out), page, input))
            } catch {
                try Task.checkCancellation()
                guard pages.count > 1 else { throw error }
                failures.append(error)
                if !(error is JobFailure), !(error is BibleError) { break }
            }
        }
        try finish(editions, of: pages.count, failures, out)
    }

    /// 自信の無い読み取りを、はい・いいえで確かめる。
    private func settle(_ preview: AkapenPreview, _ out: Out) async throws -> AkapenPreview {
        let questions = preview.questions
        guard !questions.isEmpty else { return preview }
        let (answers, reply) = AsyncStream.makeStream(of: [String: Bool].self)
        out.yield(.ask(questions.map { .init(id: $0.markId, text: $0.question ?? "この直しで合っていますか？") }) { reply.yield($0); reply.finish() })
        var preview = preview
        for await given in answers { for q in questions { preview.answer(q.markId, given[q.markId] ?? false) } }
        // 答えの前にやめた
        guard preview.questions.isEmpty else { throw LLMError(.cancelled, "やめました") }
        guard preview.interpretations.contains(where: { preview.answers[$0.markId] != false }) else { throw LLMError(.context, "直すところが残りませんでした") }
        return preview
    }

    private func keep(_ preview: AkapenPreview, _ page: AkapenPage, _ input: TypesetInput) throws -> Edition {
        let eid = RSID.edition(region: page.rid), doc = try preview.document(eid: eid), used = page.marks.filter { preview.answers[$0.id] != false }
        var inputs: JSONObject = ["prev": .string(preview.input.doc.eid)]
        inputs["marks"] = JSONValue(strings: used.flatMap(\.sids).map(\.rsString))
        let job: RSFormat.JSONValue = ["xid": .string(preview.exchange.xid), "model": .string(preview.exchange.model), "prompt": .string(preview.exchange.prompt ?? "akapen")]
        let edition = try TypesetMaterial.edition(doc, sheetID: sheet.sheetID, lap: input.lap, lapKind: input.lapKind, parent: preview.input.doc.eid, reason: .akapen, job: job, inputs: inputs)
        lock.withLock { waiting[eid] = .akapen(preview) }
        return edition
    }

    // MARK: 採用の記録

    public func finished(_ edition: Edition, adopted: Bool) async {
        guard let waiting = lock.withLock({ waiting.removeValue(forKey: edition.meta.eid) }), let bible = try? await assistant.tools().bible else { return }
        switch waiting {
        case .typeset(var result):
            for i in result.uses.indices { result.uses[i].isAdopted = adopted }
            try? await bible.record(result)
        case .akapen(let preview):
            // 採用した直しだけを、ケースとして残す。
            guard adopted, let done = try? await bible.adopt(preview, eid: edition.meta.eid) else { return }
            for p in done.proposals { emit(Self.created(p)) }
        }
    }
    static func created(_ p: Proposal) -> FlowEvent {
        FlowEvent("proposal.created", ["proposal_id": .string(p.id), "source": .string(p.source.rawValue), "target": .string(p.target.rawValue), "id": .string(p.targetId)])
    }
}

/// `yield` の結果は使わない。
private func void<T>(_ value: T) {}
