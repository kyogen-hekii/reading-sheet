import Foundation
import RKBible
import RKBooks
import RKSheet
import RKTypeset
import RSAppCore
import RSFormat
import RSLLM
import RSObjectsCore
import RSStore

/// 清書の材料（§6.7）を、本とシートから集める。
struct TypesetMaterial {
    let sheet: BookSheet
    let state: SheetState
    /// 本文。取り込んでいない本やメモなら nil
    let index: BookIndex?
    private let written: Set<UUID>

    init(sheet: BookSheet, state: SheetState, index: BookIndex?) {
        self.sheet = sheet; self.state = state; self.index = index
        // 手書きの付いたカード
        written = Set(state.strokes.compactMap { s in
            guard case .use(let a, _)? = state.effectiveAnchor(ofStroke: s.sid), case .object(let oid, _, _, _) = a.target else { return nil }
            return oid
        })
    }

    /// 清書できるリージョン（隠していないもの。シートの順）
    func regions(_ scope: JobScope) -> [(rid: String, section: String?)] {
        switch scope {
        case .sheet: state.regions.filter { $0.kind == "chapter" && !$0.isHidden }.map { ($0.rid, nil) }
        case .region(let rid): [(rid, nil)]
        case .section(let rid, let sid): [(rid, sid)]
        }
    }

    func input(_ rid: String, section: String? = nil, pattern: String? = nil) throws -> TypesetInput? {
        guard let region = state.region(rid) else { return nil }
        let bookID = sheet.bookID
        var out = TypesetInput(sheetID: sheet.sheetID.rsString, bookID: bookID, rid: rid, chapterID: region.chapterID, title: region.title,
                               lap: state.currentLap?.number ?? 1, lapKind: state.currentLap?.kind ?? "pass")
        out.pattern = pattern; out.section = section
        if let eid = region.currentEdition {
            // 今の版が届いていないのに組み直すと、手書きの行き先が分からなくなる。
            guard let edition = try? sheet.session.edition(eid) else { throw LLMError(.context, "今の版がまだ届いていません。同期が終わってから試してください") }
            let doc = try PrintDoc(json: edition.print)
            out.previous = try doc.unpinningFigures()
            if let section, !doc.sections.contains(where: { $0.sid == section }) { return nil }
            for (bid, set) in state.overrides(of: eid) { out.overrides[bid] = .object(set) }
            out.inkDensity = density(doc)
        }

        if let index, let id = region.chapterID {
            out.passages = index.paragraphs(inChapter: id).filter { ![.toc, .index].contains($0.kind) }.compactMap { b in
                let text = index.text(of: b)
                return text.isEmpty ? nil : .init(uri: SourceRef.block(book: bookID, key: b.key.description).description, text: text)
            }
            out.figures = index.book.figures.filter { $0.chapterID == id }.map {
                .init(uri: SourceRef.figure(book: bookID, id: $0.id).description, caption: $0.caption, internalText: $0.internalText, after: SourceRef.block(book: bookID, key: $0.anchor.description).description)
            }
        }
        for o in state.objects where state.effectiveAnchor(ofObject: o.oid)?.rid == rid {
            let oid = o.oid.rsString
            switch o.objectKind {
            case .pick:
                out.picks.append(.init(oid: oid, kind: o.text("pk"), text: o.text("text"), src: text(o, "src"), fig: text(o, "fig").map { SourceRef.figure(book: bookID, id: $0).description }, lap: o.lap))
            case .qa:
                guard o.text("vis") != "hidden", let card = RSLLM.AskCard(o) else { continue }
                let turns = card.turns.filter { $0.state == "done" && !$0.answer.isEmpty }
                guard !turns.isEmpty else { continue }
                out.talks.append(.init(
                    oid: oid, question: turns.map(\.question.text).joined(separator: "\n"), answer: turns.map(\.answer).joined(separator: "\n"),
                    targets: card.targets.map(\.ref), isLocked: o.prop("locked")?.boolValue ?? false, hasInk: written.contains(o.oid), lap: o.lap))
            case .concl where o.text("state") != "ghost":
                out.conclusions.append(.init(oid: oid, smd: o.text("smd"), kind: o.text("kind"), target: text(o, "target"), lap: o.lap))
            case .image, .text, .figure:
                out.items.append(.init(oid: oid, kind: o.kind, text: [o.text("smd"), o.text("text"), o.text("caption")].first { !$0.isEmpty } ?? ""))
            default: break
            }
        }
        return out
    }
    private func text(_ o: SheetObject, _ key: String) -> String? { let v = o.text(key); return v.isEmpty ? nil : v }

    /// 種類ごとの、ブロック 1 つあたりの書き込みの本数。
    private func density(_ doc: PrintDoc) -> [String: Double] {
        var count: [String: Int] = [:]
        for s in state.strokes where !s.tags.contains("akapen") {
            guard case .use(let a, let rid)? = state.effectiveAnchor(ofStroke: s.sid), rid == doc.rid else { continue }
            switch a.target {
            case .block(_, doc.eid, let bid, _, _, _), .text(_, doc.eid, let bid, _, _, _, _): count[bid, default: 0] += 1
            default: break
            }
        }
        guard !count.isEmpty else { return [:] }
        return Dictionary(grouping: doc.nodes, by: \.kind).mapValues { nodes in Double(nodes.reduce(0) { $0 + (count[$1.meta.bid] ?? 0) }) / Double(nodes.count) }.filter { $0.value > 0 }
    }

    // MARK: 版にする

    /// 検証を通った版を、`edition.json`（§4.9）と一緒にまとめる。
    static func edition(_ doc: PrintDoc, sheetID: UUID, lap: Int, lapKind: String, parent: String?, reason: EditionMeta.Reason, job: RSFormat.JSONValue, inputs: JSONObject, now: Date = Date()) throws -> Edition {
        var used: [(ref: PatternRef, sections: [String])] = []
        for s in doc.sections {
            guard let p = s.pattern else { continue }
            if let i = used.firstIndex(where: { $0.ref == p }) { used[i].sections.append(s.sid) } else { used.append((p, [s.sid])) }
        }
        let details: JSONObject = [
            "job": job,
            "patterns_used": .array(used.map { ["id": .string($0.ref.id), "rev": JSONValue($0.ref.rev), "sections": JSONValue(strings: $0.sections)] }),
            "inputs": .object(inputs),
            "engine": ["layout": "rk-layout/1"],
            "stats": ["chars": JSONValue(flatten(doc).blocks.reduce(0) { $0 + $1.smd.count }), "figures": JSONValue(doc.nodes.reduce(0) { $0 + $1.figs.count })],
        ]
        return Edition(
            meta: EditionMeta(eid: doc.eid, rid: doc.rid, sheetID: sheetID, createdAt: Timestamp.local(now), lap: lap, lapKind: lapKind, parent: parent, reason: reason, details: details),
            print: try doc.json())
    }
}

extension TypesetInput {
    /// `edition.json` の `inputs`
    var record: JSONObject {
        var out: JSONObject = [
            "picks": JSONValue(strings: picks.map(\.oid)), "qas": JSONValue(strings: talks.map(\.oid)), "concls": JSONValue(strings: conclusions.map(\.oid)),
            "prev": previous.map { .string($0.eid) } ?? .null,
        ]
        if let chapterID, !passages.isEmpty { out["book"] = .string(SourceRef.chapter(book: bookID, id: chapterID).description) }
        return out
    }
}
