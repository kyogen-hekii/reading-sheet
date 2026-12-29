import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.JSONValue
import enum RSFormat.OpBody

/// 採用したときに、呼ぶ側がシートへ書くもの。
public struct AkapenAdoption: Sendable {
    /// 新しい版（`reason: akapen`）。`ed.adopt` と手書きの付け替えは RKTypeset・RKSheet が行う
    public var doc: PrintDoc
    /// 反映した赤ペンを隠す `ink.tag`。`ed.adopt` と同じ undo グループに入れる
    public var ops: [OpBody]
    public var caseID: String
    /// 保存した提案。1 件ごとに事象 `proposal.created`（`source: akapen`）を出す
    public var proposals: [Proposal]
    /// edition.json の `job`
    public var job: JSONValue
}

extension Bible {
    /// 赤ペンを解釈して、直した版のプレビューを作る（`RKBible.akapenJob`、操作 `akapen.run`）。シートもファイルも変えない。
    public func akapenJob(_ input: AkapenInput, client: LLMClient, options: LLMCallOptions) async throws -> AkapenPreview {
        guard !input.marks.isEmpty else { throw BibleError.invalid([Issue("akapen.empty", "赤ペンの印が無い")]) }
        let caseID = newID("cs"), prompt = BiblePrompt.prompt("akapen", client), past = pastFixes(for: input), known = Set(cases.map(\.id)).union([caseID])
        let collection = collection, marks = skills.marks, cases = cases
        let content: [LLMContent] = [
            .image(LLMImage(data: input.image, mime: "image/png", isReusable: false)), .text(try request(input, caseID: caseID, past: past).text),
        ]
        let job = LLMJob(
            role: "akapen", prompt: prompt.name, system: [LLMSystemText(prompt.text + "\n\n" + (try skills.akapenText), cache: .oneHour)], content: content, schema: AkapenWire.schema,
            summary: .init(target: ["rs://sheet/\(input.sheetID)/r/\(input.doc.rid)?e=\(input.doc.eid)"], q: input.voice))
        let (result, exchange) = try await client.run(job, options: options) { v -> (AkapenWire, [String]) in
            var wire: AkapenWire
            do { wire = try v.decode(AkapenWire.self) } catch { throw JobFailure(issues: ["形が違う: \(error)"]) }
            let problems = Self.problems(wire, input)
            if !problems.isEmpty { throw JobFailure(issues: problems) }
            // 提案は版の直しと別のもの。条件を満たさないだけなら、やり直させずに落とす
            var notes: [String] = []
            wire.proposals = wire.proposals.filter { d in
                guard let reason = Self.rejection(d, caseID: caseID, input: input, wire: wire, cases: cases, known: known, collection: collection, marks: marks) else { return true }
                notes.append("提案（\(d.target.rawValue) \(d.id)）を落とした: \(reason)")
                return false
            }
            return (wire, notes)
        }
        return AkapenPreview(caseID: caseID, input: input, wire: result.0, notes: result.1, exchange: exchange)
    }

    // MARK: 渡すもの

    /// これまでの直しのうち、この範囲の型かブロックの種類に関わるもの。種類ごとにケースを並べる。
    struct PastFix: Encodable, Equatable, Sendable {
        var pattern: String?
        var kind: String
        var `as`: AkapenFix
        var cases: [String]
    }

    func pastFixes(for input: AkapenInput) -> [PastFix] {
        let patterns = Set(input.doc.sections.compactMap(\.pattern?.id)), kinds = Set(input.doc.nodes.map(\.kind)).union(["h"])
        var out: [PastFix] = []
        for c in cases.sorted(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
            for f in c.fixes where f.as != .keep && (f.pattern.map { patterns.contains($0.id) } ?? false || kinds.contains(f.kind)) {
                if let i = out.firstIndex(where: { $0.pattern == f.pattern?.id && $0.kind == f.kind && $0.as == f.as }) {
                    if !out[i].cases.contains(c.id) { out[i].cases.append(c.id) }
                } else { out.append(PastFix(pattern: f.pattern?.id, kind: f.kind, as: f.as, cases: [c.id])) }
            }
        }
        return out
    }

    private func request(_ input: AkapenInput, caseID: String, past: [PastFix]) throws -> JSONValue {
        struct Mark: Encodable { var markId: String, mark: String?, bids: [String], text: String?, bbox: Rect }
        var seen = Set<String>()
        let patterns: [JSONValue] = try input.doc.sections.compactMap(\.pattern).filter { seen.insert($0.id).inserted }.compactMap { ref in
            // 提案は今の版に当てるので、当時の版ではなく今の版を見せる
            guard let e = collection.entry(ref.id) else { return nil }
            let p = e.pattern, w = e.skeleton.wire
            return [
                "id": .string(p.id), "name": .string(p.name), "description": .string(p.description), "signals": JSONValue(strings: p.when.signals),
                "lap_kinds": JSONValue(strings: p.when.lapKinds), "skeleton": try json(w.blocks), "repeat": try json(w.repeats),
            ]
        }
        return [
            "case_id": .string(caseID), "rid": .string(input.doc.rid), "lap": JSONValue(input.lap), "lap_kind": .string(input.lapKind), "print": try json(flatten(input.doc)),
            "marks": try json(input.marks.map { Mark(markId: $0.id, mark: $0.mark, bids: $0.bids, text: $0.text, bbox: $0.bbox) }),
            "patterns": .array(patterns), "past_fixes": try json(past), "voice": input.voice.map(JSONValue.string) ?? nil,
        ]
    }

    // MARK: 確かめる（§6.8）

    static func problems(_ w: AkapenWire, _ input: AkapenInput) -> [String] {
        var out: [String] = []
        let ids = input.marks.map(\.id), given = w.interpretations.map(\.markId)
        for id in ids where given.count(where: { $0 == id }) != 1 { out.append("印 \(id) の解釈は、ちょうど 1 つ要る") }
        for id in given where !ids.contains(id) { out.append("印 \(id) は渡していない") }
        for i in w.interpretations {
            if let t = i.target, input.place(t) == nil { out.append("印 \(i.markId) の target「\(t)」が今の版に無い") }
            if !(0...1).contains(i.confidence) { out.append("印 \(i.markId) の confidence は 0〜1 で書く") }
            if i.confidence < AkapenPreview.sureConfidence, i.question?.isEmpty ?? true { out.append("印 \(i.markId) は確度が低いので、question が要る") }
        }
        for (n, op) in w.patch.enumerated() {
            if op.markIds.isEmpty { out.append("patch[\(n)] に mark_ids が無い") }
            for id in op.markIds where !ids.contains(id) { out.append("patch[\(n)] の印 \(id) は渡していない") }
        }
        guard out.isEmpty else { return out }
        do { out += try AkapenPreview.apply(w.patch, to: input, eid: "check").1.filter { $0.severity == .error }.map(describe) } catch let e as JobFailure { out += e.issues } catch let e as UnflattenError {
            out += e.issues.map(describe)
        } catch { out.append("\(error)") }
        return out
    }
    private static func describe(_ i: Issue) -> String { (i.bid.map { "\($0): " } ?? "") + i.message }

    /// 提案を受けない理由。受けられるなら nil。
    static func rejection(
        _ d: ProposalDraft, caseID: String, input: AkapenInput, wire: AkapenWire, cases: [AkapenCase], known: Set<String>, collection: PatternCollection, marks: MarkDictionary
    ) -> String? {
        let evidence = Set(d.evidence)
        guard evidence.count >= 2 else { return "根拠のケースが 2 件に足りない" }
        if let unknown = evidence.subtracting(known).min() { return "根拠のケース \(unknown) が無い" }
        let texts = d.change.texts.filter { !$0.isEmpty }
        switch d.target {
        case .pattern:
            guard let e = collection.entry(d.id), e.pattern.status == .active else { return "その型は使われていない" }
            // どのケースにも、この型への直しがあること
            let touched = Set(cases.filter { c in c.fixes.contains { $0.pattern?.id == d.id } }.map(\.id))
            let isTouchedNow = wire.interpretations.contains { input.place($0.target)?.pattern?.id == d.id }
            guard evidence.allSatisfy({ $0 == caseID ? isTouchedNow : touched.contains($0) }) else { return "根拠のケースに、この型への直しが無いものがある" }
            guard [.name, .description, .signals, .lapKinds, .skeleton].contains(d.change.field) else { return "型の \(d.change.field.rawValue) は直せない" }
            do {
                guard try edit(d.change, on: e) != nil else { return "今の型と変わらない" }
            } catch let error as BibleError { return "\(error)" } catch { return "差分を当てられない（\(error)）" }
        case .skill:
            guard SkillName(rawValue: d.id) != nil, d.change.field == .rule, texts.count == 1 else { return "スキルへの提案の形が違う" }
        case .marks:
            guard marks.mark(d.id) != nil, d.change.field == .meaning, texts.count == 1 else { return "印の辞書への提案の形が違う" }
        }
        return nil
    }

    // MARK: 採用（§7.8 の手順 5）

    /// プレビューを採用する。ケースと提案を書き、型の統計を直す。シートに書く op を返す。
    /// - Parameters:
    ///   - eid: 新しい版の ID
    ///   - after: 直した版を描いた画像
    public func adopt(_ preview: AkapenPreview, eid: String, after: Data? = nil) async throws -> AkapenAdoption {
        let open = preview.questions.map(\.markId)
        guard open.isEmpty else { throw BibleError.unanswered(open) }
        let doc = try preview.document(eid: eid), input = preview.input, live = preview.interpretations.filter { !preview.isRejected($0.markId) }

        // 全部の印が外れた型への提案は、根拠が無くなったので出さない
        let kept = preview.proposals.filter { d in d.target != .pattern || !d.evidence.contains(preview.caseID) || live.contains { input.place($0.target)?.pattern?.id == d.id } }
        let at = timestamp
        let new = kept.map { d in
            Proposal(
                format: Proposal.formatID, id: newID("pp"), at: at, source: .akapen, target: d.target, targetId: d.id,
                baseRev: d.target == .pattern ? collection.entry(d.id)?.pattern.rev : nil, change: d.change, reason: d.reason, evidence: d.evidence, status: .open)
        }
        let fixes = live.compactMap { i in input.place(i.target).map { AkapenCase.Fix(markId: i.markId, as: i.as, kind: $0.kind, pattern: $0.pattern) } }
        let record = AkapenCase(
            format: AkapenCase.formatID, id: preview.caseID, at: at, sheetId: input.sheetID, bookId: input.bookID, rid: input.doc.rid, beforeEid: input.doc.eid, afterEid: eid,
            lap: input.lap, lapKind: input.lapKind, marks: input.marks, voice: input.voice, interpretations: preview.interpretations, answers: preview.answers, patch: preview.liveOps,
            fixes: fixes, proposals: new.map(\.id), xid: preview.exchange.xid)

        let folder = "\(BiblePath.cases)/\(record.id)"
        // 書いている途中で落ちて、もう一度採用しても二重に残らない
        func put(_ name: String, _ data: Data) async throws { try await files.update("\(folder)/\(name)") { _ in data } }
        try await put("before.png", input.image)
        if let after { try await put("after.png", after) }
        try await put("case.json", PatternJSON.encode(record))
        let isNew = !cases.contains { $0.id == record.id }
        cases.removeAll { $0.id == record.id }
        cases.append(record)
        for p in new { try await write(p, expected: nil) }

        if isNew {
            var counts: [(sid: String, pattern: PatternRef, count: Int)] = []
            for i in live {
                guard let place = input.place(i.target), let pattern = place.pattern else { continue }
                if let n = counts.firstIndex(where: { $0.sid == place.sid }) { counts[n].count += 1 } else { counts.append((place.sid, pattern, 1)) }
            }
            try await recordAkapen(record, counts)
        }

        // 反映した印を隠す。「いいえ」と答えた印は、直していないので残す
        let sids = input.marks.filter { !preview.isRejected($0.id) }.flatMap(\.sids).compactMap(UUID.init(rsString:))
        return AkapenAdoption(
            doc: doc, ops: sids.isEmpty ? [] : [.inkTag(sids: sids, add: ["akapen-done"], remove: ["akapen"], shape: nil)], caseID: record.id, proposals: new,
            job: [
                "xid": .string(preview.exchange.xid), "model": .string(preview.exchange.model), "prompt": .string(preview.exchange.prompt ?? "akapen"), "bible_rev": bibleRev,
            ])
    }
}
