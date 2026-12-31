import Foundation
import RSFormat

/// 取り込んだ本 1 冊を引くための索引（§3.4）。`seq-idx` でブロック、`fig_id` で図、章でその範囲を引く。
public struct BookIndex: Sendable {
    /// 配送フォルダ。音声とページの画像はここから読む（取り込みで複製しない）
    public let directory: URL
    /// 図の写しのフォルダ。取り込み済みなら端末内キャッシュ、検証中の仮の索引なら配送フォルダ
    public let figureDirectory: URL
    public let manifest: DeliveryManifest
    public let book: BookManifest
    /// 本文の順。ページをまたいだ続きの部分も含む
    public let blocks: [Block]
    /// ページをまたぐ段落の代表だけを並べたもの
    public let paragraphs: [Block]

    private let positions: [BlockKey: Int]
    /// 続きの部分 → 代表
    private let heads: [BlockKey: BlockKey]
    private let paragraphPositions: [BlockKey: Int]
    private let figures: [String: BookManifest.Figure]
    private let chapters: [String: BookManifest.Chapter]

    init(directory: URL, figureDirectory: URL? = nil, manifest: DeliveryManifest, book: BookManifest, blocks: [Block]) {
        self.directory = directory
        self.figureDirectory = figureDirectory ?? directory
        self.manifest = manifest
        self.book = book
        let sorted = blocks.sorted { $0.key < $1.key }
        self.blocks = sorted
        positions = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1.key, $0) })
        let heads = Dictionary(uniqueKeysWithValues: sorted.flatMap { b in b.continuation.map { ($0, b.key) } })
        self.heads = heads
        let paragraphs = sorted.filter { heads[$0.key] == nil }
        self.paragraphs = paragraphs
        paragraphPositions = Dictionary(uniqueKeysWithValues: paragraphs.enumerated().map { ($1.key, $0) })
        figures = Dictionary(uniqueKeysWithValues: book.figures.map { ($0.id, $0) })
        chapters = Dictionary(uniqueKeysWithValues: book.chapters.map { ($0.id, $0) })
    }

    public var bookID: String { book.bookID }
    public func figure(_ id: String) -> BookManifest.Figure? { figures[id] }
    public func chapter(_ id: String) -> BookManifest.Chapter? { chapters[id] }

    /// 段落の代表のブロック。続きの部分のキーで引いても代表を返す（§8.3）。
    public func paragraph(_ key: BlockKey) -> Block? { positions[heads[key] ?? key].map { blocks[$0] } }

    /// ページをまたぐ段落をつないだ本文。間には何も入れない（§6.8 の原文の一致と同じ）。
    public func text(of block: Block) -> String {
        block.continuation.reduce(block.text) { $0 + (positions[$1].map { blocks[$0].text } ?? "") }
    }

    public func paragraphs(inChapter id: String) -> [Block] { paragraphs.filter { $0.chapterID == id } }

    /// 前後の段落（問いの文脈 T1。§6.4）。
    public func neighbors(of key: BlockKey, count: Int = 3) -> (before: [Block], after: [Block]) {
        guard let i = paragraphPositions[heads[key] ?? key] else { return ([], []) }
        return (Array(paragraphs[max(0, i - count)..<i]), Array(paragraphs[(i + 1)..<min(paragraphs.count, i + 1 + count)]))
    }

    /// kocr の音声の時刻対応。無いか読めなければ nil（端末内 TTS を使う。§8.4）。
    public func timing(ofChapter id: String) -> ChapterTiming? {
        guard let chapter = chapters[id], let file = chapter.timing, let data = try? Data(contentsOf: directory.appending(path: file)),
            let json = try? JSONValue(parsing: data), let timing = try? ChapterTiming(json: json), timing.chapterID == id, timing.audio == chapter.audio
        else { return nil }
        return timing
    }
}

// MARK: - 出典の解決

/// `kocr://` を解決した中身（§3.4）。
public struct Source: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case block(Block.Kind)
        case figure, chapter, page
    }
    public struct Location: Equatable, Sendable {
        public var seq: Int
        public var idx: Int?
        /// ノンブル
        public var printedPage: String?
    }
    /// 正規の URI。続きの部分で引いたときは、代表のブロックの URI になる
    public var uri: KocrURI
    public var kind: Kind
    /// 本文（ルビ付き。原文の一致はこれと比べる）。図ではキャプション
    public var text: String?
    /// 図の中の文字
    public var internalText: String?
    public var imageURL: URL?
    public var chapterID: String?
    public var loc: Location

    /// ルビを外した、表示用の文
    public var displayText: String? { text.map { RubyText($0).display } }
}

public enum ResolveError: Error, Equatable, Sendable {
    /// `kocr://<book_id>/(b|fig|ch|p)/…` の形ではない
    case malformed(String)
    case bookNotImported(String)
    /// 本にはあったはずのものが無い。再配送で消えたときもこれになる。参照しているものは消さず、印を付ける（§8.7）
    case notFound(KocrURI)
}

extension BookIndex {
    public func resolve(_ uri: KocrURI) throws(ResolveError) -> Source {
        guard uri.bookID == bookID else { throw .bookNotImported(uri.bookID) }
        switch uri.target {
        case .block(let key):
            guard let block = paragraph(key) else { throw .notFound(uri) }
            let figure = block.figureID.flatMap(figure)
            return Source(
                uri: KocrURI(bookID: bookID, .block(block.key)), kind: .block(block.kind), text: text(of: block),
                internalText: figure?.internalText, imageURL: figure.map { figureDirectory.appending(path: $0.file) }, chapterID: block.chapterID,
                loc: .init(seq: block.key.seq, idx: block.key.idx, printedPage: block.printedPage))
        case .figure(let id):
            guard let figure = figure(id) else { throw .notFound(uri) }
            return Source(
                uri: uri, kind: .figure, text: figure.caption, internalText: figure.internalText,
                imageURL: figureDirectory.appending(path: figure.file), chapterID: figure.chapterID,
                loc: .init(seq: figure.seq, printedPage: printedPage(figure.seq)))
        case .chapter(let id):
            guard let chapter = chapter(id) else { throw .notFound(uri) }
            return Source(
                uri: uri, kind: .chapter, text: paragraphs(inChapter: id).map(text(of:)).joined(separator: "\n"), chapterID: id,
                loc: .init(seq: chapter.pages.lowerBound, printedPage: printedPage(chapter.pages.lowerBound)))
        case .page(let seq):
            let onPage = blocks.filter { $0.key.seq == seq }
            let image = manifest.files.first { f in
                // `pages/<seq>.webp`。桁をそろえて 0 を足した名前（`pages/0041.webp`）も受ける。
                let name = f.path.dropFirst("pages/".count)
                return f.path.hasPrefix("pages/") && Int(name.prefix { $0 != "." }) == seq
            }
            guard image != nil || !onPage.isEmpty else { throw .notFound(uri) }
            return Source(
                uri: uri, kind: .page, text: onPage.isEmpty ? nil : onPage.map(\.text).joined(separator: "\n"),
                imageURL: image.map { directory.appending(path: $0.path) }, chapterID: onPage.first?.chapterID,
                loc: .init(seq: seq, printedPage: printedPage(seq)))
        }
    }

    private func printedPage(_ seq: Int) -> String? { blocks.first { $0.key.seq == seq && $0.printedPage != nil }?.printedPage }
}

// MARK: - 再配送の差

/// 前に取り込んだ版との違い（§8.7）。
///
/// 目録の `changes` は 1 つ前の版との差なので、版を飛ばして届くと足りない。手元の版と実際に比べて求める。
public struct BookChanges: Equatable, Sendable {
    public struct Keys<Key: Hashable & Sendable>: Equatable, Sendable {
        public var added: [Key] = []
        public var modified: [Key] = []
        public var removed: [Key] = []
        public var count: Int { added.count + modified.count + removed.count }
    }
    /// 段落の代表のキー。続きの部分だけが変わったときも、代表が `modified` に入る
    public var blocks = Keys<BlockKey>()
    public var figures = Keys<String>()

    public init(from old: BookIndex, to new: BookIndex) {
        for block in old.paragraphs {
            guard let now = new.paragraph(block.key) else { blocks.removed.append(block.key); continue }
            if old.text(of: block) != new.text(of: now) || block.kind != now.kind { blocks.modified.append(block.key) }
        }
        let known = Set(old.blocks.map(\.key))
        blocks.added = new.paragraphs.map(\.key).filter { !known.contains($0) }

        for figure in old.book.figures {
            guard let now = new.figure(figure.id) else { figures.removed.append(figure.id); continue }
            if figure != now || old.manifest.file(figure.file)?.sha256 != new.manifest.file(now.file)?.sha256 { figures.modified.append(figure.id) }
        }
        figures.added = new.book.figures.map(\.id).filter { old.figure($0) == nil }
    }

    /// 参照しているものが変わったか（版のブロックに印を付けるため）。`nil` は、変わっていない。
    public func effect(on uri: KocrURI, in new: BookIndex) -> Effect? {
        switch uri.target {
        case .block(let key):
            if blocks.removed.contains(key) { return .removed }
            return blocks.modified.contains(new.paragraph(key)?.key ?? key) || blocks.modified.contains(key) ? .modified : nil
        case .figure(let id): return figures.removed.contains(id) ? .removed : figures.modified.contains(id) ? .modified : nil
        case .chapter, .page: return nil
        }
    }
    public enum Effect: Sendable { case modified, removed }
}
