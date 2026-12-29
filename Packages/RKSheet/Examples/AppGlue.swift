// RKSheet・RSStore を、RSLLM と RKBooks につなぐ見本。アプリ（RSApp）に同じものを置く。
//
// このパッケージは RSLLM と RKBooks に依存しないので、どのターゲットにも入れていない（ビルドされない）。
// 2026-12-29 に、レーンF（080376d）とレーンG（d5158ea）の写しと一緒にビルドして動かした。RSFlow との見本は Tests/RKSheetTests/Glue.swift。

import Foundation
import RKBooks
import RKSheet
import RSFormat
import RSLLM
import RSSearch
import RSStore

/// `BookSource` ← RKBooks・RSSearch
struct LibraryBook: BookSource {
    let index: BookIndex, library: BookLibrary
    var outline: BookOutline { BookOutline(bookID: index.bookID, title: index.book.title, chapters: index.book.chapters.map { .init(id: $0.id, title: $0.title) }) }

    private func uri(_ key: BlockKey) -> SourceRef { .block(book: index.bookID, key: key.description) }
    private func passage(_ b: Block) -> BookPassage { BookPassage(uri(b.key), RubyText(index.text(of: b)).display) }
    private func key(_ ref: SourceRef) -> BlockKey? {
        guard case .block(index.bookID, let key) = ref else { return nil }
        return BlockKey(key)
    }
    private func figure(_ f: BookManifest.Figure) -> BookFigure {
        BookFigure(.figure(book: index.bookID, id: f.id), caption: f.caption, internalText: f.internalText, place: uri(f.anchor), image: index.directory.appending(path: f.file))
    }
    func passage(_ ref: SourceRef) -> BookPassage? { key(ref).flatMap(index.paragraph).map(passage) }
    func neighbors(of ref: SourceRef, count: Int) -> (before: [BookPassage], after: [BookPassage]) {
        guard let key = key(ref) else { return ([], []) }
        let found = index.neighbors(of: key, count: count)
        return (found.before.map(passage), found.after.map(passage))
    }
    func figure(_ ref: SourceRef) -> BookFigure? {
        guard case .figure(index.bookID, let id) = ref else { return nil }
        return index.figure(id).map(figure)
    }
    func passages(inChapter id: String) -> [BookPassage] { index.paragraphs(inChapter: id).map(passage) }
    func figures(inChapter id: String) -> [BookFigure] { index.book.figures.filter { $0.chapterID == id }.map(figure) }
    func chapterID(of ref: SourceRef) -> String? {
        if case .figure(index.bookID, let id) = ref { return index.figure(id)?.chapterID }
        return key(ref).flatMap(index.paragraph)?.chapterID
    }
    func search(_ query: String, chapter: String?, limit: Int) throws -> [BookPassage] {
        try library.searchBook(index.bookID, query, chapter: chapter, limit: limit).map { BookPassage(SourceRef($0.document.uri), $0.document.text) }
    }
}

/// `RSLLM.ContextProvider` ← `AskContextBuilder`。問い 1 つごとに作る
struct SheetContextProvider: ContextProvider {
    let builder: AskContextBuilder
    /// 録音中の印（①②）
    var marks: [String: [ContextTarget.Mark]] = [:]
    var tools: [LLMTool] { [.searchBook, .getBlocks, .getFigure] }

    func context(target: [AskTarget], question: AskQuestion, depth: AskDepth) async throws -> AskContext {
        let targets = target.map { ContextTarget(SourceRef($0.ref), marks: marks[$0.ref] ?? []) }
        let c = builder.context(for: targets, wholeBook: depth == .wholeBook)
        return AskContext(card: c.card, pack: c.pack, detail: c.detail, images: try c.images.map(image), ctx: c.scope, tiers: c.tiers.map(\.rawValue))
    }
    func runTool(_ name: String, _ input: JSONValue) async throws -> [LLMContent] {
        let out = try builder.runTool(name, input)
        return [.text(String(decoding: try out.json.serialized(), as: UTF8.self))] + (try out.image.map { [.image(try image($0))] } ?? [])
    }
    private func image(_ url: URL) throws -> LLMImage {
        LLMImage(data: try Data(contentsOf: url), mime: url.pathExtension == "png" ? "image/png" : "image/jpeg", isReusable: true)
    }
}

/// `RSLLM.AskSheet` ← `SheetSession`。`AskLoop` は `thread` を書かないので、カードを作る op に足す
struct SessionAskSheet: AskSheet {
    let session: SheetSession
    /// `ThreadTracker.ask` が決めた値
    let thread: String
    func beginGroup(automatic: Bool) async -> String { session.beginGroup(automatic: automatic) }
    func append(_ ops: [OpBody], group: String, lap: Int?) async throws {
        let ops = ops.map { op -> OpBody in
            guard case .objAdd(var add) = op, add.kind == "qa" else { return op }
            add.props["thread"] = .string(thread)
            return .objAdd(add)
        }
        try session.perform(ops, .existing(group), lap: lap)
    }
}

extension AskPlacement {
    init(_ p: CardPlacement) {
        self.init(rid: p.rid, anchor: p.anchor, size: p.size, z: p.z, lap: p.lap, insertion: p.insertion.map { .init(eid: $0.eid, after: $0.after) })
    }
}

/// `RSLLM.SystemFiles` ← `SystemFileStore`。RSLLM のパスは Vault の根から、こちらは `_system/` から
struct VaultSystemFiles: SystemFiles {
    let files: SystemFileStore
    private func path(_ path: String) throws -> String {
        guard path.hasPrefix("_system/") else { throw SystemFileError.unsafePath(path) }
        return String(path.dropFirst("_system/".count))
    }
    func read(_ path: String) async throws -> Data? { try files.read(self.path(path)) }
    func write(_ path: String, _ data: Data, expectedHash: String?) async throws {
        do { try files.write(self.path(path), data, expectedHash: expectedHash) } catch StoreError.conflict { throw SystemFileError.conflict(path) }
    }
    func append(_ path: String, _ data: Data) async throws { try files.append(self.path(path), data) }
    func list(_ path: String) async throws -> [String] { try files.list(self.path(path)) }
}

extension ConcludeInput {
    init(thread: String, _ builder: AskContextBuilder) {
        let state = builder.sheet.session.state, cards = state.objects.filter { $0.props["thread"]?.stringValue == thread }.compactMap(AskCard.init)
        self.init(
            turns: cards.flatMap(\.turns).map { ($0.question.text, $0.answer) }, targets: cards.flatMap(\.targets),
            candidates: builder.conclusionCandidates(thread: thread).map { .init(uri: $0.ref.description, kind: $0.kind, text: $0.text) },
            lapKind: state.currentLap?.kind)
    }
}
