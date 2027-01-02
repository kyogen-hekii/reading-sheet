import Foundation
import RKBooks
import RKTypeset
import RSAppCore
import RSFormat
import RSObjectsCore
import RSStore

/// 取り込んだ原文から作る初版（Issue #9）。
///
/// LLM を通さず、章ごとに同じ入力から同じ版を作る。`eid` は print.json 全体の内容アドレスなので、
/// 2 つの端末が同じ配送を取り込んでも同じ版になる。
public enum OriginalEditions {
    /// 章のリージョンに初版が無ければ作って採用する。返り値は採用した数。
    @discardableResult
    public static func ensure(book: BookIndex, session: RSStore.SheetSession) throws -> Int {
        var made = 0
        for chapter in book.book.chapters {
            let rid = RSID.region(chapterID: chapter.id)
            guard let region = session.state.region(rid), region.currentEdition == nil else { continue }
            var ops: [OpBody] = [], figureSHA256: [String: String] = [:]
            for figure in book.book.figures where figure.chapterID == chapter.id {
                guard let asset = try copy(figure, book: book, session: session) else { continue }
                figureSHA256[figure.id] = asset.sha256
                if !session.state.assets.contains(where: { $0.src == asset.source && $0.sha256 == asset.sha256 }) { ops.append(asset.op) }
            }
            let edition = try self.edition(book: book, chapter: chapter, rid: rid, sheetID: session.manifest.sheetID, figureSHA256: figureSHA256)
            try session.writeEdition(edition)
            ops.append(.edAdopt(rid: rid, eid: edition.meta.eid, prev: region.currentEdition))
            try session.perform(ops, .automatic)
            made += 1
        }
        return made
    }

    /// 図の実体をシートへ写す。本の取り出しや差し替えをしても、初版の図はそのまま開ける。
    private static func copy(_ figure: BookManifest.Figure, book: BookIndex, session: RSStore.SheetSession) throws -> AssetInfo? {
        let file = book.figureDirectory.appending(path: figure.file)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let ext = file.pathExtension.lowercased()
        let sha = try session.writeAsset(data, ext: ext)
        let mime = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp"][ext]
        return AssetInfo(
            sha256: sha, ext: ext, bytes: data.count, mime: mime, source: KocrURI(bookID: book.bookID, .figure(figure.id)).description,
            pixelWidth: Double(figure.width), pixelHeight: Double(figure.height))
    }

    public static func edition(book: BookIndex, chapter: BookManifest.Chapter, rid: String, sheetID: UUID, figureSHA256: [String: String] = [:]) throws -> Edition {
        var doc = PrintDoc(eid: "", rid: rid, chapterID: chapter.id, sections: sections(book: book, chapter: chapter, figureSHA256: figureSHA256))
        let eid = "\(EditionMeta.originalIDPrefix)\(chapter.id)-\(Digest.sha256Hex(try RSJSON.encode(doc)).prefix(16))"
        doc.eid = eid
        let meta = EditionMeta(
            eid: eid, rid: rid, sheetID: sheetID, createdAt: book.manifest.generatedAt,
            lap: nil, lapKind: nil, parent: nil, reason: .original,
            details: [
                "engine": ["name": "original", "version": "original/1"],
                "inputs": ["delivery_version": .int(Int64(book.manifest.version)), "generated_at": .string(book.manifest.generatedAt)],
            ])
        return Edition(meta: meta, print: try doc.json())
    }

    private static func sections(book: BookIndex, chapter: BookManifest.Chapter, figureSHA256: [String: String]) -> [Section] {
        var counter = 0
        func bid() -> String {
            counter += 1
            return "b\(counter)"
        }
        var sections: [Section] = [], blocks: [RKTypeset.Block] = [], head: Head?, section = 0
        func finish() {
            guard head != nil || !blocks.isEmpty else { return }
            section += 1
            sections.append(Section(sid: "s\(section)", head: head, blocks: blocks))
            head = nil; blocks = []
        }

        let figures = book.book.figures.filter { $0.chapterID == chapter.id }.sorted { ($0.seq, $0.order, $0.id) < ($1.seq, $1.order, $1.id) }
        var emitted = Set<String>()
        func anchoredFigures(after key: BlockKey) -> [BookManifest.Figure] {
            figures.filter { !emitted.contains($0.id) && book.paragraph($0.anchor)?.key == key }
        }

        for source in book.paragraphs(inChapter: chapter.id) {
            let text = book.text(of: source)
            if source.kind == .heading, source.level == 1, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finish()
                head = Head(text: text)
            } else if let block = printBlock(source, text: text, book: book, figureSHA256: figureSHA256, bid: &counter) {
                blocks.append(block)
                if source.kind == .figure, let id = source.figureID { emitted.insert(id) }
            }
            for figure in anchoredFigures(after: source.key) {
                emitted.insert(figure.id)
                blocks.append(figureBlock(figure, caption: figure.caption, book: book, figureSHA256: figureSHA256, bid: bid()))
            }
        }
        finish()
        return sections.isEmpty ? [Section(sid: "s1", blocks: [])] : sections
    }

    private static func printBlock(_ source: RKBooks.Block, text: String, book: BookIndex, figureSHA256: [String: String], bid counter: inout Int) -> RKTypeset.Block? {
        func bid() -> String {
            counter += 1
            return "b\(counter)"
        }
        func meta(_ id: String, quote: Bool = true) -> Meta {
            Meta(id, src: [KocrURI(bookID: book.bookID, .block(source.key)).description], quote: quote)
        }
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch source.kind {
        case .heading:
            guard !empty else { return nil }
            return RKTypeset.Block(meta(bid(), quote: false), .h(Head(text: text)))
        case .paragraph, .table, .code, .note, .toc, .index, .remark:
            guard !empty else { return nil }
            return RKTypeset.Block(meta(bid()), .p(smd: text))
        case .list:
            let items = text.split(separator: "\n", omittingEmptySubsequences: true).map { String($0) }.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard !items.isEmpty else { return nil }
            let parent = bid()
            return RKTypeset.Block(meta(parent, quote: false), .list(items.map { ListItem(meta(bid()), smd: $0) }))
        case .math:
            guard !empty else { return nil }
            var tex = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if tex.hasPrefix("$"), tex.hasSuffix("$"), tex.count > 1 { tex = String(tex.dropFirst().dropLast()) }
            return RKTypeset.Block(meta(bid(), quote: false), .formula(tex: tex, boxed: false, label: nil))
        case .figure:
            guard let id = source.figureID else {
                guard !empty else { return nil }
                return RKTypeset.Block(meta(bid()), .p(smd: text))
            }
            let figure = book.figure(id)
            return figureBlock(id: id, caption: figure?.caption.isEmpty == false ? figure?.caption ?? text : text, book: book, figureSHA256: figureSHA256, bid: bid(), source: source)
        }
    }

    private static func figureBlock(_ figure: BookManifest.Figure, caption: String, book: BookIndex, figureSHA256: [String: String], bid: String) -> RKTypeset.Block {
        figureBlock(id: figure.id, caption: caption, book: book, figureSHA256: figureSHA256, bid: bid, source: nil)
    }

    private static func figureBlock(id: String, caption: String, book: BookIndex, figureSHA256: [String: String], bid: String, source: RKBooks.Block?) -> RKTypeset.Block {
        let uri = KocrURI(bookID: book.bookID, .figure(id)).description
        let ref = figureSHA256[id].map { FigureRef.pin(uri, sha256: $0) } ?? uri
        let meta = Meta(bid, src: source.map { [KocrURI(bookID: book.bookID, .block($0.key)).description] } ?? [uri], quote: false)
        return RKTypeset.Block(meta, .fig(Fig(ref: ref, size: .M, caption: caption)))
    }
}
