import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.JSONValue

/// 清書 1 回の材料（§6.7 の `typeset`）。リージョン 1 つ分。集めるのは、本とシートを知っているアプリの側。
public struct TypesetInput: Sendable {
    public struct Passage: Codable, Equatable, Sendable {
        public var uri: String, text: String
        public init(uri: String, text: String) { self.uri = uri; self.text = text }
    }
    public struct Figure: Codable, Equatable, Sendable {
        public var uri: String, caption: String, internalText: String, after: String?
        public init(uri: String, caption: String, internalText: String, after: String?) { self.uri = uri; self.caption = caption; self.internalText = internalText; self.after = after }
    }
    /// 拾い。`oid` は小文字の UUID
    public struct Pick: Equatable, Sendable {
        public var oid: String, kind: String, text: String, src: String?, fig: String?, lap: Int?
        public init(oid: String, kind: String, text: String, src: String?, fig: String?, lap: Int?) { self.oid = oid; self.kind = kind; self.text = text; self.src = src; self.fig = fig; self.lap = lap }
    }
    public struct Talk: Equatable, Sendable {
        public var oid: String, question: String, answer: String, targets: [String], isLocked: Bool, hasInk: Bool, lap: Int?
        public init(oid: String, question: String, answer: String, targets: [String], isLocked: Bool, hasInk: Bool, lap: Int?) {
            self.oid = oid; self.question = question; self.answer = answer; self.targets = targets; self.isLocked = isLocked; self.hasInk = hasInk; self.lap = lap
        }
    }
    public struct Conclusion: Equatable, Sendable {
        public var oid: String, smd: String, kind: String, target: String?, lap: Int?
        public init(oid: String, smd: String, kind: String, target: String?, lap: Int?) { self.oid = oid; self.smd = smd; self.kind = kind; self.target = target; self.lap = lap }
    }
    /// 貼った写真、書いたテキストなど
    public struct Item: Equatable, Sendable {
        public var oid: String, kind: String, text: String
        public init(oid: String, kind: String, text: String) { self.oid = oid; self.kind = kind; self.text = text }
    }

    public var sheetID: String, bookID: String, rid: String, chapterID: String?, title: String?
    public var lap: Int, lapKind: String
    public var bookTypes: [String] = []
    public var passages: [Passage] = [], figures: [Figure] = []
    public var picks: [Pick] = [], talks: [Talk] = [], conclusions: [Conclusion] = [], items: [Item] = []
    public var handwriting: [String] = []
    /// 今の版。初版なら nil
    public var previous: PrintDoc?
    public var overrides: [String: JSONValue] = [:]
    /// ブロックの種類 → 1 つあたりの書き込みの本数
    public var inkDensity: [String: Double] = [:]
    /// この節だけを組み直す
    public var section: String?
    /// 必ず使う型
    public var pattern: String?
    public var instruction: String?

    public init(sheetID: String, bookID: String, rid: String, chapterID: String?, title: String?, lap: Int, lapKind: String) {
        self.sheetID = sheetID; self.bookID = bookID; self.rid = rid; self.chapterID = chapterID; self.title = title; self.lap = lap; self.lapKind = lapKind
    }

    /// 固定された問答、手書きの付いた問答、会話の結論（§6.8）。
    var mustKeep: Set<String> { Set(talks.filter { $0.isLocked || $0.hasInk }.map(\.oid) + conclusions.map(\.oid)) }
    /// 材料が何も無ければ、組みようが無い。
    public var isEmpty: Bool { passages.isEmpty && picks.isEmpty && talks.isEmpty && conclusions.isEmpty && items.isEmpty && previous == nil }

    /// 赤ペンの直しを確かめるときの参照（使ってよい本文・図・オブジェクトと、落としてはいけないもの）
    public var references: ValidationRefs { refs([:]) }
    func refs(_ patterns: [String: Int]) -> ValidationRefs {
        ValidationRefs(
            bookText: Dictionary(passages.map { ($0.uri, $0.text) }, uniquingKeysWith: { a, _ in a }), bookURIs: Set(figures.map(\.uri)),
            objects: Set(talks.map(\.oid) + conclusions.map(\.oid) + items.map(\.oid)), picks: Set(picks.map(\.oid)), patterns: patterns,
            previousBids: Set(previous?.nodes.map(\.meta.bid) ?? []), mustKeep: mustKeep)
    }

    /// 前の版にもうある参照は、材料に入っていなくても通す（ほかの章の図や、前の周回の拾いなど）。
    func allowPrevious(_ refs: inout ValidationRefs) {
        guard let previous else { return }
        for b in flatten(previous).blocks {
            for r in b.src + b.lineage + b.attrs.filter({ ["fig", "ref", "to"].contains($0.key) }).map(\.value) {
                if r.hasPrefix("kocr://") { if refs.bookText[r] == nil { refs.bookURIs.insert(r) } } else if !r.hasPrefix("pick:"), !r.hasPrefix("rs://"), let c = r.firstIndex(of: ":") {
                    refs.objects.insert(String(r[r.index(after: c)...]))
                }
            }
        }
    }

    func json(mustUse: PatternCollection.Entry?) throws -> JSONValue {
        func text(_ v: String?) -> JSONValue { v.map(JSONValue.string) ?? .null }
        func number(_ v: Int?) -> JSONValue { v.map { JSONValue($0) } ?? .null }
        return [
            "scope": section == nil ? "region" : "section", "section": text(section), "rid": .string(rid), "title": text(title), "lap": JSONValue(lap), "lap_kind": .string(lapKind),
            "passages": try RKBible.json(passages), "figures": try RKBible.json(figures),
            "picks": .array(picks.map { ["lineage": .string("pick:" + $0.oid), "pk": .string($0.kind), "text": .string($0.text), "src": text($0.src), "fig": text($0.fig), "lap": number($0.lap)] }),
            "talks": .array(talks.map {
                ["lineage": .string("qa:" + $0.oid), "keep_as": .string("obj:" + $0.oid), "q": .string($0.question), "a": .string($0.answer), "targets": JSONValue(strings: $0.targets),
                 "locked": .bool($0.isLocked), "has_ink": .bool($0.hasInk), "lap": number($0.lap)]
            }),
            "conclusions": .array(conclusions.map {
                ["lineage": .string("concl:" + $0.oid), "keep_as": .string("obj:" + $0.oid), "text": .string($0.smd), "kind": .string($0.kind), "target": text($0.target), "lap": number($0.lap)]
            }),
            "items": .array(items.map { ["keep_as": .string("obj:" + $0.oid), "kind": .string($0.kind), "text": .string($0.text)] }),
            "handwriting": JSONValue(strings: handwriting), "print": try previous.map { try RKBible.json(flatten($0)) } ?? .null,
            "overrides": .object(.init(overrides.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })),
            "ink_density": .object(.init(inkDensity.sorted { $0.key < $1.key }.map { ($0.key, .double(($0.value * 10).rounded() / 10)) })),
            "must_keep": JSONValue(strings: mustKeep.sorted().map { "obj:" + $0 }),
            "must_use_pattern": try mustUse.map { ["id": .string($0.pattern.id), "skeleton": try RKBible.json($0.skeleton.wire.blocks)] } ?? .null,
            "instruction": text(instruction),
        ]
    }
}

public struct TypesetOutput: Sendable {
    /// 検証を通った版
    public var doc: PrintDoc
    /// 渡した型。採用の結果と一緒に `Bible.record` へ渡す
    public var offered: [PatternRef]
    public var exchange: Exchange
    /// 採用の妨げにはならない指摘
    public var warnings: [Issue]
    /// edition.json の `job`
    public var job: JSONValue
}

private enum PrintWire {
    static let schema = WireSchema.object([
        "format": WireSchema.choice([WireDoc.format]),
        "sections": WireSchema.array(WireSchema.object([
            "sid": WireSchema.string, "pattern_ref": WireSchema.nullableString, "head_num": WireSchema.nullableString, "head_num_style": WireSchema.nullableString, "head_text": WireSchema.nullableString,
        ])),
        "blocks": WireSchema.array(WireSchema.block), "unused": WireSchema.array(WireSchema.string),
    ])
}

extension Bible {
    /// 清書の依頼。見込みを出すときにも、同じものを使う。
    private func request(_ input: TypesetInput, _ client: LLMClient) async throws -> (job: LLMJob, catalog: PatternCatalog) {
        let must = try input.pattern.map { id in
            guard let e = collection.entry(id), e.pattern.status == .active else { throw BibleError.unknownPattern(id) }
            return e
        }
        var catalog = try catalog(CatalogContext(scope: input.section == nil ? .region : .section, bookTypes: input.bookTypes, lapKind: input.lapKind))
        // ユーザーが当てた型は、適用の条件に合わなくても渡す。
        if let must, !catalog.patterns.contains(where: { $0.id == must.pattern.id }) {
            catalog = PatternCatalog(patterns: [must.pattern] + catalog.patterns, text: try must.summary.text + "\n" + catalog.text)
        }
        let prompt = BiblePrompt.prompt("typeset", client)
        var content: [LLMContent] = []
        for (id, image) in try await examples(catalog) { content += [.text("型 \(id) の見本"), .image(image)] }
        content.append(.text(try input.json(mustUse: must).text))
        // 変わりにくいもの（規則と型の一覧）だけをシステムに置く。続けて何章も組むとき、2 章目からはキャッシュが効く。
        let system = prompt.text + "\n\n" + skills.kumihan.text + "\n\n# 使える型\n\n" + (catalog.patterns.isEmpty ? "まだ無い。`pattern_ref` は、いつも null にする。" : catalog.text)
        let job = LLMJob(
            role: "typeset", prompt: prompt.name, system: [LLMSystemText(system, cache: .oneHour)], content: content, schema: PrintWire.schema,
            summary: .init(target: ["rs://sheet/\(input.sheetID)/r/\(input.rid)"], ctx: input.passages.isEmpty ? [] : ["kocr://\(input.bookID)/ch/\(input.chapterID ?? "")"], q: input.instruction))
        return (job, catalog)
    }

    /// 見込みの費用（USD）。単価の分からないモデルなら nil。
    public func typesetEstimate(_ input: TypesetInput, client: LLMClient) async throws -> Double? {
        let job = try await request(input, client).job, config = try client.settings.router.config(job.role)
        return try await client.estimate(LLMRequest(config, system: job.system, messages: [LLMMessage(.user, job.content)], outputSchema: job.schema)).usd
    }

    /// リージョン 1 つを清書する（操作 `typeset.run`）。シートもファイルも変えない。
    /// - Parameter eid: 新しい版の ID
    public func typesetJob(_ input: TypesetInput, eid: String, client: LLMClient, options: LLMCallOptions) async throws -> TypesetOutput {
        let (job, catalog) = try await request(input, client)
        let revs = catalog.revs
        let (result, exchange) = try await client.run(job, options: options) { try Self.read($0, input, eid: eid, revs: revs) }
        return output(result, catalog, exchange)
    }
    private func output(_ result: (PrintDoc, [Issue]), _ catalog: PatternCatalog, _ exchange: Exchange) -> TypesetOutput {
        TypesetOutput(doc: result.0, offered: catalog.refs, exchange: exchange, warnings: result.1, job: [
            "xid": .string(exchange.xid), "model": .string(exchange.model), "prompt": .string(exchange.prompt ?? "typeset"), "bible_rev": bibleRev,
        ])
    }

    /// 半額のまとめ処理（`BatchJobs`）に渡す依頼。
    public func typesetBatchJob(_ input: TypesetInput, client: LLMClient) async throws -> LLMJob { try await request(input, client).job }
    /// まとめ処理の結果を読む。送ってから型や材料が変わっていてもよいように、今のシートの材料で確かめる。
    public func typesetResult(_ value: JSONValue, _ input: TypesetInput, eid: String, exchange: Exchange, client: LLMClient) async throws -> TypesetOutput {
        let catalog = try await request(input, client).catalog
        return output(try Self.read(value, input, eid: eid, revs: catalog.revs), catalog, exchange)
    }

    /// 出力を読んで確かめる（§6.8）。
    static func read(_ v: JSONValue, _ input: TypesetInput, eid: String, revs: [String: Int]) throws -> (PrintDoc, [Issue]) {
        var wire: WireDoc
        // 型の側の決まり（snake_case の読み替え）ではなく、wire の決まりで読む。
        do { wire = try RSJSON.decode(WireDoc.self, v.serialized()) } catch { throw JobFailure(issues: ["形が違う: \((error as? Issue)?.message ?? "\(error)")"]) }
        var allowed = revs
        if let sid = input.section, let old = input.previous {
            wire = try splice(wire, section: sid, into: old)
            // 組み直さない節の型は、一覧から外れていても残す。
            for s in old.sections where s.sid != sid { if let p = s.pattern, allowed[p.id] == nil { allowed[p.id] = p.rev } }
        }
        if let must = input.pattern, !wire.sections.contains(where: { $0.patternRef == must }) { throw JobFailure(issues: ["must_use_pattern の型 \(must) を、どの節でも使っていない"]) }
        // 使わなかった拾いは系譜から決まるので、書き漏らしではやり直させない。
        let used = Set(wire.blocks.flatMap(\.lineage))
        wire.unused = input.picks.map { "pick:" + $0.oid }.filter { !used.contains($0) }

        var refs = input.refs(allowed)
        input.allowPrevious(&refs)
        for p in used where p.hasPrefix("pick:") && (input.previous.map { flatten($0).blocks.contains { $0.lineage.contains(p) } } ?? false) { refs.picks.insert(String(p.dropFirst(5))) }
        var doc: PrintDoc
        do { doc = try unflatten(wire, eid: eid, rid: input.rid, chapterID: input.chapterID, patternRevs: allowed) } catch let e as UnflattenError { throw JobFailure(issues: e.issues.map(describe)) }
        guard doc.sections.contains(where: { !$0.blocks.isEmpty }) else { throw JobFailure(issues: ["ブロックが 1 つも無い"]) }
        let found = validate(doc, refs: refs), errors = found.filter { $0.severity == .error }
        // 組み直さない節に前からあった問題は、この清書のせいではない。
        let known = input.section == nil ? [] : input.previous.map { Set(validate($0, refs: refs).map(describe)) } ?? []
        let new = errors.map(describe).filter { !known.contains($0) }
        if !new.isEmpty { throw JobFailure(issues: Array(new.prefix(40))) }
        if let sid = input.section, let old = input.previous {
            for i in doc.sections.indices where doc.sections[i].sid != sid { doc.sections[i].pattern = old.sections.first { $0.sid == doc.sections[i].sid }?.pattern }
        }
        return (doc, found.filter { $0.severity != .error })
    }

    /// 組み直した節だけを、今の版に入れ替える。
    private static func splice(_ new: WireDoc, section sid: String, into old: PrintDoc) throws -> WireDoc {
        guard new.sections.map(\.sid) == [sid] else { throw JobFailure(issues: ["節 \(sid) だけを、同じ sid で返す"]) }
        var out = flatten(old)
        guard let at = out.sections.firstIndex(where: { $0.sid == sid }) else { throw JobFailure(issues: ["節 \(sid) が今の版に無い"]) }
        // 系譜の bid は「1 つ前の版」を指す。残す節の分は、同じ bid が対応になるので落とす。
        for i in out.blocks.indices { out.blocks[i].lineage.removeAll { !$0.contains(":") } }
        out.sections[at] = new.sections[0]
        let place = out.blocks.firstIndex { $0.sid == sid } ?? out.blocks.firstIndex { b in out.sections[(at + 1)...].contains { $0.sid == b.sid } } ?? out.blocks.count
        out.blocks.removeAll { $0.sid == sid }
        out.blocks.insert(contentsOf: new.blocks.map { b in var b = b; b.sid = sid; return b }, at: min(place, out.blocks.count))
        return out
    }
}
