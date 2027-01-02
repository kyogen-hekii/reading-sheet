import Foundation
import RKBooks
import RKSheet
import RSAppCore
import RSFormat
import RSSearch
import RSSpeechCore
import RSStore

/// 本の配送ルート。ノートの Vault とは別に、Files で選んだ SMB 共有のフォルダを指す。
public enum BookDeliveryRoot: Equatable, Sendable {
    /// まだ選んでいない
    case unselected
    /// 選んだ共有。ブックマークから解決できた URL
    case external(URL)
    /// 選んであるが、ブックマークを解決できない
    case unreachable
}

/// 届いた本の棚（§8）。配送を検証して取り込み、本ごとのシートを用意する。画面には `RSAppCore.BookSource` として渡す。
public final class BookShelf: RSAppCore.BookSource, @unchecked Sendable {
    let store: Store
    private let cache: URL
    private let deliveryRoot: @Sendable () -> BookDeliveryRoot
    /// 本とシートの全文索引。消えても作り直せる
    public let index: SearchIndex
    /// 取り込みは 1 つずつ。起動したときと走査とで、同じ本を同時に取り込まない
    private let importing = NSLock()
    private let lock = NSLock()
    private var opened: (books: URL, library: BookLibrary)?
    private var problems: [String: DeliveryReport] = [:]
    private var scanUnreachable = false
    /// 初版を一度でも確認した本。生成は内容アドレスなので、2 回目以降は開き直さない
    private var originalChecked: Set<String> = []

    public convenience init(_ storage: Storage) throws {
        try self.init(storage, deliveryRoot: { .unselected })
    }

    public init(_ storage: Storage, deliveryRoot: @escaping @Sendable () -> BookDeliveryRoot) throws {
        store = storage.store
        self.deliveryRoot = deliveryRoot
        cache = storage.store.home.cache
        index = try (try? SearchIndex(at: cache.appending(path: "search.sqlite"))) ?? SearchIndex(at: nil)
    }

    /// いまの配送ルート。共有に届かない間も、取り込んだ本文と図は読める（音声とページ画像は読めない）。
    public var library: BookLibrary {
        let books: URL
        switch deliveryRoot() {
        case .external(let url): books = url
        case .unselected, .unreachable: books = cache.appending(path: "unreachable")
        }
        return lock.withLock {
            if let opened, opened.books == books { return opened.library }
            let made = BookLibrary(books: books, cache: cache.appending(path: "books"), search: index)
            opened = (books, made)
            return made
        }
    }

    /// 直近の走査で配送ルートに届かなかったか。未選択は false として、画面では別に案内する。
    public var isDeliveryUnreachable: Bool { lock.withLock { scanUnreachable } }

    private func scan(_ library: BookLibrary) -> BookLibrary.ScanResult {
        let result = library.scan()
        lock.withLock { scanUnreachable = result.isUnreachable && deliveryRoot() != .unselected }
        return result
    }

    // MARK: 取り込む

    /// 揃っている新しい本を取り込み、シートを作る。何度呼んでもよい。ファイルを読むので裏で呼ぶ。
    /// - Returns: 新しく読めるようになった本
    @discardableResult public func takeDeliveries(_ changes: ChangeSet = ChangeSet()) -> [String] {
        importing.lock()
        defer { importing.unlock() }
        let library = library
        var taken: [String] = []
        for scanned in scan(library).deliveries {
            let id = scanned.bookID
            switch scanned.state {
            case .new:
                do {
                    try prepareSheet(try library.importBook(id))
                    taken.append(id)
                } catch BookLibrary.ImportError.notAcceptable(let report) { note(report, id) } catch {}
            case .invalid(let report): note(report, id)
            default: note(nil, id)
            }
        }
        // この版より前に取り込んだ本にも、欠けている初版を足す。取り込み直しと同じ生成なので、済んでいれば何も変わらない。
        for book in library.importedBooks() where !originalChecked.contains(book.bookID) {
            if (try? prepareSheet(book)) != nil { originalChecked.insert(book.bookID) }
        }
        // 取り込み終えたものだけを、走査に「済んだ」と教える。更新は、ユーザーが入れ替えるまで残す（§8.7）。
        for notice in changes.newDeliveries + changes.updatedDeliveries where !notice.isReceiving {
            if case .current = library.state(of: notice.bookID), library.book(notice.bookID)?.manifest.version == notice.version { try? store.acknowledge(notice) }
        }
        return taken
    }
    private func note(_ report: DeliveryReport?, _ id: String) { lock.withLock { problems[id] = report } }

    /// 届いている新しい版に入れ替える（§8.7）。
    public func update(_ bookID: String) async throws {
        try await Task.detached { [self] in
            try importing.withLock { try prepareSheet(try library.importBook(bookID)) }
        }.value
    }

    private func prepareSheet(_ book: BookIndex) throws {
        let ref = try store.ensureSheet(bookID: book.bookID, title: book.book.title), session = try store.openSheet(ref)
        let made = Result {
            try BookSheet(session).prepareRegions(LibraryBook(index: book, library: library).outline)
            return try OriginalEditions.ensure(book: book, session: session)
        }
        try store.close(session)
        _ = try made.get()
    }

    /// 索引が消えていたら作り直す。起動した後に裏で呼ぶ。
    public func refreshIndex() { try? library.refreshIndex() }

    // MARK: 画面へ

    public func shelf() async -> [ShelfBook] {
        await Task.detached { [self] in
            let library = library
            var rows: [String: ShelfBook] = [:]
            for scanned in scan(library).deliveries {
                let id = scanned.bookID, state = scanned.state
                let arrival: ShelfBook.Arrival
                switch state {
                case .new, .receiving: arrival = library.book(id) == nil ? .receiving : .ready
                case .current: arrival = .ready
                case .update(_, let changes): arrival = .update(changes: changes.blocks.count + changes.figures.count)
                case .invalid(let report): arrival = library.book(id) == nil ? .broken(report.problems.first { $0.severity == .error }?.message ?? "中身が目録と合いません") : .ready
                }
                let known = library.book(id)
                let title = known?.book.title ?? (try? JSONValue(parsing: Data(contentsOf: library.books.appending(path: id).appending(path: "book.json"))))?["title"]?.stringValue ?? id
                let made = known?.manifest.generatedAt ?? ""
                rows[id] = ShelfBook(id: id, title: title, arrival: arrival, arrivedAt: Timestamp.parse(made).map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? .distantPast)
            }
            // 共有が空・消えていても、取り込み済みの本は棚に残す。
            for book in library.importedBooks() where rows[book.bookID] == nil {
                rows[book.bookID] = ShelfBook(
                    id: book.bookID, title: book.book.title, arrival: .ready,
                    arrivedAt: Timestamp.parse(book.manifest.generatedAt).map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? .distantPast)
            }
            return rows.values.sorted { ($0.arrivedAt, $1.id) > ($1.arrivedAt, $0.id) }
        }.value
    }

    public func chapters(of bookID: String) async -> [BookChapter] {
        await Task.detached { [self] in library.book(bookID)?.book.chapters.map { BookChapter(id: $0.id, title: $0.title) } ?? [] }.value
    }

    public func content(of bookID: String, chapter id: String) async -> BookChapterContent? {
        await Task.detached { [self] () -> BookChapterContent? in
            guard let book = library.book(bookID), let chapter = book.chapter(id) else { return nil }
            func key(_ k: BlockKey) -> SpeechSegment.Key { .init(seq: k.seq, idx: k.idx) }
            func file(_ path: String?) -> URL? { path.map { book.directory.appending(path: $0) }.flatMap { Files.exists($0) ? $0 : nil } }
            return BookChapterContent(
                blocks: book.paragraphs(inChapter: id).map { SpeechBlock(key: key($0.key), type: Self.speech($0.kind), text: book.text(of: $0)) },
                figures: book.book.figures.filter { $0.chapterID == id }.map {
                    RSAppCore.BookFigure(id: $0.id, uri: KocrURI(bookID: bookID, .figure($0.id)).description, caption: RubyText($0.caption).display,
                                         image: book.figureDirectory.appending(path: $0.file), sha256: book.manifest.file($0.file)?.sha256, key: key($0.anchor))
                },
                audio: file(chapter.audio), timing: file(chapter.timing))
        }.value
    }

    /// kocr のブロックの種類（§8.3）を、読み上げと本文の画面が使う名前にする。
    static func speech(_ kind: Block.Kind) -> String {
        switch kind {
        case .heading: "heading"
        case .paragraph, .list, .remark: "paragraph"
        case .figure: "figure"
        case .math: "formula"
        case .table, .code, .note, .toc, .index: kind.rawValue
        }
    }

    // MARK: 問いの文脈へ

    /// 問いと清書の文脈に使う本。取り込んでいなければ、中身の無い本（メモのシートなど）。
    public func source(_ bookID: String, title: String, state: SheetState) -> any RKSheet.BookSource {
        guard let book = library.book(bookID) else {
            return NoBook(outline: BookOutline(bookID: bookID, title: title, chapters: state.regions.compactMap { r in r.chapterID.map { .init(id: $0, title: r.title ?? "") } }))
        }
        return LibraryBook(index: book, library: library)
    }
}

/// `RKSheet.BookSource` ← RKBooks・RSSearch
struct LibraryBook: RKSheet.BookSource {
    let index: BookIndex, library: BookLibrary
    var outline: BookOutline { BookOutline(bookID: index.bookID, title: index.book.title, chapters: index.book.chapters.map { .init(id: $0.id, title: $0.title) }) }

    private func uri(_ key: BlockKey) -> SourceRef { .block(book: index.bookID, key: key.description) }
    private func passage(_ b: Block) -> BookPassage { BookPassage(uri(b.key), RubyText(index.text(of: b)).display) }
    private func key(_ ref: SourceRef) -> BlockKey? {
        guard case .block(index.bookID, let key) = ref else { return nil }
        return BlockKey(key)
    }
    private func figure(_ f: BookManifest.Figure) -> RKSheet.BookFigure {
        RKSheet.BookFigure(.figure(book: index.bookID, id: f.id), caption: f.caption, internalText: f.internalText, place: uri(f.anchor), image: index.figureDirectory.appending(path: f.file))
    }
    func passage(_ ref: SourceRef) -> BookPassage? { key(ref).flatMap(index.paragraph).map(passage) }
    func neighbors(of ref: SourceRef, count: Int) -> (before: [BookPassage], after: [BookPassage]) {
        guard let key = key(ref) else { return ([], []) }
        let found = index.neighbors(of: key, count: count)
        return (found.before.map(passage), found.after.map(passage))
    }
    func figure(_ ref: SourceRef) -> RKSheet.BookFigure? {
        guard case .figure(index.bookID, let id) = ref else { return nil }
        return index.figure(id).map(figure)
    }
    func passages(inChapter id: String) -> [BookPassage] { index.paragraphs(inChapter: id).map(passage) }
    func figures(inChapter id: String) -> [RKSheet.BookFigure] { index.book.figures.filter { $0.chapterID == id }.map(figure) }
    func chapterID(of ref: SourceRef) -> String? {
        if case .figure(index.bookID, let id) = ref { return index.figure(id)?.chapterID }
        return key(ref).flatMap(index.paragraph)?.chapterID
    }
    func search(_ query: String, chapter: String?, limit: Int) throws -> [BookPassage] {
        try library.searchBook(index.bookID, query, chapter: chapter, limit: limit).map { BookPassage(SourceRef($0.document.uri), $0.document.text) }
    }
}

/// 本の無いシート（メモ、まだ届いていない本）。
struct NoBook: RKSheet.BookSource {
    var outline: BookOutline
    func passage(_ ref: SourceRef) -> BookPassage? { nil }
    func neighbors(of ref: SourceRef, count: Int) -> (before: [BookPassage], after: [BookPassage]) { ([], []) }
    func figure(_ ref: SourceRef) -> RKSheet.BookFigure? { nil }
    func passages(inChapter id: String) -> [BookPassage] { [] }
    func figures(inChapter id: String) -> [RKSheet.BookFigure] { [] }
    func chapterID(of ref: SourceRef) -> String? { nil }
    func search(_ query: String, chapter: String?, limit: Int) throws -> [BookPassage] { [] }
}
