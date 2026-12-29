import Foundation
import RKTypeset
import RSAppCore
import RSFlow
import RSFormat
import RSLLM
import RSObjectsCore
import RSStore

/// マインドマップと音声解説（§5.11）。
extension SheetAssistant {
    public enum Outcome<Made: Sendable>: Sendable {
        case done(Made)
        /// 予算に掛かる。確かめてから、もう一度頼む
        case needsConfirm(costUSD: Double)
        case failed(String)
    }
    private func outcome<Made: Sendable>(_ body: () async throws -> Made) async -> Outcome<Made> {
        do { return .done(try await body()) } catch let stop as BudgetStop where !stop.isDenied { return .needsConfirm(costUSD: stop.excess.estimateUSD ?? 0) } catch { return .failed(Assistant.describe(error)) }
    }

    // MARK: マインドマップ

    /// シートの見出しのマインドマップを作る。もうあれば、手で直したところを残して作り直す。
    public func updateMindmap(confirmed: Bool = false) async -> Outcome<UUID> {
        await outcome {
            let state = base.state
            guard state.region(RSID.headerRegion) != nil else { throw LLMError(.context, "このシートには、マインドマップを置く見出しがありません") }
            let old = state.objects.last { $0.objectKind == .mindmap && state.effectiveAnchor(ofObject: $0.oid)?.rid == RSID.headerRegion }
            let input = try mindmapInput(state, old.map { Mindmap($0.props) } ?? Mindmap())
            let (draft, exchange) = try await assistant.tools().client.mindmap(input, options: options(confirmed: confirmed))
            // 待っている間に手で直されていたら、直したほうを残す。
            let now = old.flatMap { base.state.object($0.oid) }, before = now.map { Mindmap($0.props) } ?? Mindmap(), oid = now?.oid ?? UUID()
            _ = try base.perform([ObjectFactory.mindmap(map(draft, before), gen: ["xid": .string(exchange.xid), "at": .string(Timestamp.local(Date()))], replacing: now, oid: oid)])
            return oid
        }
    }

    private func mindmapInput(_ state: SheetState, _ old: Mindmap) throws -> MindmapInput {
        let index = assistant.books.library.book(bookID)
        let chapters = state.regions.filter { $0.kind == "chapter" && !$0.isHidden }.map { region in
            var out = MindmapInput.Chapter(key: region.rid, title: region.title ?? "")
            for o in state.objects where o.objectKind == .pick && o.text("pk") == "term" && state.effectiveAnchor(ofObject: o.oid)?.rid == region.rid { out.terms.append(o.text("text")) }
            if let eid = region.currentEdition, let doc = try? PrintDoc(json: sheet.session.edition(eid).print) {
                for section in flatten(doc).grouped() {
                    // 節の見出しにはブロックの名前が無いので、最初のブロックに飛ぶ。
                    let gist = section.blocks.first { ["p", "lead", "callout"].contains($0.k) && !$0.smd.isEmpty }.map { SMDText($0.smd).quotable } ?? ""
                    if let first = section.blocks.first, let head = section.head, !head.isEmpty { out.headings.append(.init(key: "\(region.rid)/b/\(first.bid)", text: SMDText(head).quotable, gist: String(gist.prefix(80)))) }
                    for b in section.blocks {
                        if ["title", "h"].contains(b.k) { out.headings.append(.init(key: "\(region.rid)/b/\(b.bid)", text: SMDText(b.smd).quotable)) }
                        out.terms += Self.boxed(b.smd)
                    }
                }
            } else if let index, let id = region.chapterID {
                // まだ清書していない章は、本の見出しで代える。
                out.headings = index.paragraphs(inChapter: id).filter { $0.kind == .heading }.map { .init(key: region.rid, text: index.text(of: $0)) }
            }
            var seen: Set<String> = []
            out.terms = Array(out.terms.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(24))
            return out
        }
        guard chapters.contains(where: { !$0.headings.isEmpty || !$0.terms.isEmpty }) else { throw LLMError(.context, "マインドマップにする材料が、まだありません") }
        return MindmapInput(title: base.manifest.title, chapters: chapters, fixed: old.nodes.filter(\.isLocked).map { .init(nid: $0.nid, parent: old.parent(of: $0.nid), label: $0.label, link: $0.link) }, removed: old.removed)
    }
    /// 囲んだ語（`[[box:…]]`）。
    static func boxed(_ smd: String) -> [String] {
        smd.components(separatedBy: "[[box:").dropFirst().compactMap { part in part.range(of: "]]").map { SMDText(String(part[..<$0.lowerBound])).quotable } }
    }

    private func map(_ draft: MindmapDraft, _ old: Mindmap) -> Mindmap {
        let kept = Dictionary(old.nodes.filter(\.isLocked).map { ($0.nid, $0) }) { a, _ in a }, uri = "rs://sheet/\(sheetID)/r/"
        var out = Mindmap(removed: old.removed)
        for n in draft.nodes {
            out.nodes.append(kept[n.nid] ?? .init(nid: n.nid, label: n.label, link: n.link.map { $0.hasPrefix("rs://") ? $0 : uri + $0 }))
            if let p = n.parent { out.edges.append((p, n.nid)) }
        }
        // 待っている間に足されたもの
        let have = Set(out.nodes.map(\.nid)), root = draft.nodes.first { $0.parent == nil }?.nid
        for n in old.nodes where n.isLocked && !have.contains(n.nid) {
            out.nodes.append(n)
            if let p = old.parent(of: n.nid).flatMap({ have.contains($0) ? $0 : nil }) ?? root { out.edges.append((p, n.nid)) }
        }
        for label in old.removed { if let gone = out.nodes.first(where: { $0.label == label && !$0.isLocked }) { out.remove(gone.nid) } }
        return out
    }

    // MARK: 音声解説

    /// 章の音声解説の台本を書く。声にして、シートに置くのは画面の側（声は端末が作る）。
    public func commentary(_ rid: String, confirmed: Bool = false) async -> Outcome<Commentary> {
        await outcome {
            let state = base.state
            guard let region = state.region(rid), let eid = region.currentEdition else { throw LLMError(.context, "音声解説は、清書した章に作れます。先に清書してください") }
            guard let doc = try? PrintDoc(json: sheet.session.edition(eid).print) else { throw LLMError(.context, "今の版がまだ届いていません。同期が終わってから試してください") }
            let blocks = flatten(doc).grouped().flatMap { section -> [CommentaryInput.Block] in
                var out = section.blocks.compactMap { b -> CommentaryInput.Block? in
                    let text = ([b.smd] + b.attrs.filter { ["cond", "result", "cell", "tex", "label", "head"].contains($0.key) }.map(\.value)).filter { !$0.isEmpty }.joined(separator: " / ")
                    return text.isEmpty ? nil : .init(bid: b.bid, kind: b.k, text: text)
                }
                if let head = section.head, !out.isEmpty { out[0].text = "【\(head)】" + out[0].text }
                return out
            }
            guard !blocks.isEmpty else { throw LLMError(.context, "この章には、解説する本文がありません") }
            let (script, _) = try await assistant.tools().client.commentary(.init(title: region.title ?? "", lapKind: state.currentLap?.kind, blocks: blocks), options: options(confirmed: confirmed))
            return Commentary(eid: eid, segments: script.segments.map { .init(bid: $0.bid, text: $0.text) })
        }
    }
}

extension WireDoc {
    struct Group { var head: String?; var blocks: [WireBlock] }
    func grouped() -> [Group] { sections.map { s in Group(head: s.headText, blocks: blocks.filter { $0.sid == s.sid }) } }
}
