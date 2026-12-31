import Foundation
import RSFormat
import RSSearch

/// 配送の受け口。走査・取り込み・出典の解決・本の中の検索を受け持つ（§3.4 の RKBooks、§8）。
///
/// 取り込むと、本文（delivery.json・book.json・blocks.jsonl）と図を手元のキャッシュに写す。再配送で `books/` の中身が入れ替わっても、
/// ユーザーが更新を適用するまでは前の本文を使い続けるためである（§8.7）。音声とページの画像は大きいので写さず、
/// 配送フォルダのものを読む。図は読書体験の本体なので、共有に届かないときも開けるようにする（2027-01-01 の決定）。
public final class BookLibrary: @unchecked Sendable {
    /// 配送ルート（`books/<book_id>/` の親）。ノートの Vault とは別に、SMB 共有のフォルダを指せる
    public let books: URL
    private let cache: URL
    private let search: SearchIndex
    private let lock = NSLock()
    /// 図の補完と版の入れ替えが、同じキャッシュへ同時に書かないようにする
    private let cacheMutation = NSLock()
    private var opened: [String: BookIndex] = [:]
    /// 前に落ちた配送と、そのときのファイルの様子。変わっていなければ、60 秒ごとの走査でハッシュを計算し直さない。
    private var rejected: [String: (fingerprint: String, report: DeliveryReport)] = [:]

    /// - Parameters:
    ///   - books: 配送フォルダ（`books/<book_id>/`）の親
    ///   - cache: 取り込んだ本文の置き場所（`RSCache/books/`）。消えても、取り込み直せば作り直せる
    ///   - search: 全体の検索と共用の索引
    public init(books: URL, cache: URL, search: SearchIndex) {
        self.books = books; self.cache = cache; self.search = search
    }

    // MARK: 走査

    public enum State: Equatable, Sendable {
        /// 揃っていて、まだ取り込んでいない
        case new(DeliveryReport)
        /// 取り込んだものと同じ
        case current
        /// 新しい版が揃っている。適用はユーザーが選ぶ（§8.7）
        case update(DeliveryReport, BookChanges)
        case receiving(DeliveryReport)
        case invalid(DeliveryReport)
    }

    public struct ScannedDelivery: Equatable, Sendable {
        public var bookID: String
        public var state: State
        public init(bookID: String, state: State) { self.bookID = bookID; self.state = state }
    }

    /// 配送ルートを見た結果。SMB では「共有が空」と「サーバー・ネットワーク・権限の失敗で届かない」を分ける。
    public enum ScanResult: Equatable, Sendable {
        /// ルートを列挙できない。取り込み済みの本文と図はキャッシュから開けるが、新しい配送と更新は分からない
        case unreachable
        /// ルートを列挙できた。配送が 1 件も無ければ「空の共有」
        case available([ScannedDelivery])

        public var deliveries: [ScannedDelivery] {
            switch self {
            case .unreachable: []
            case .available(let deliveries): deliveries
            }
        }
        public var isUnreachable: Bool { if case .unreachable = self { return true }; return false }
    }

    /// 全部の配送フォルダを見る（§3.4 の `scan()` の `newDeliveries`・`updatedDeliveries` の元）。
    public func scan() -> ScanResult {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: books.path) } catch { return .unreachable }
        return .available(names.sorted().compactMap { name in
            var isDirectory: ObjCBool = false
            guard !name.hasPrefix("."), FileManager.default.fileExists(atPath: folder(name).path, isDirectory: &isDirectory), isDirectory.boolValue
            else { return nil }
            return ScannedDelivery(bookID: name, state: state(of: name))
        })
    }

    public func state(of bookID: String) -> State {
        let imported = book(bookID)
        let manifestData = try? Data(contentsOf: folder(bookID).appending(path: "delivery.json"))
        // 目録が取り込んだときのままなら、ほかのファイルは調べない。再配送の途中で先に届いたファイルがあっても、
        // 新しい目録が届くまでは何も起きていないものとして扱う（目録は最後に書かれる）。
        if imported != nil, manifestData == nil || manifestData == (try? Data(contentsOf: cached(bookID, "delivery.json"))) { return .current }

        let fingerprint = fingerprint(of: bookID, manifestData)
        if let known = lock.withLock({ rejected[bookID] }), known.fingerprint == fingerprint { return .invalid(known.report) }
        let (report, content) = DeliveryValidator.check(folder(bookID))
        switch report.status {
        case .receiving: return .receiving(report)
        case .complete:
            guard let imported, let content else { return .new(report) }
            return .update(report, BookChanges(from: imported, to: content.index))
        case .invalid:
            if let imported, Self.isStillArriving(report, over: imported) { return .receiving(report) }
            lock.withLock { rejected[bookID] = (fingerprint, report) }
            return .invalid(report)
        }
    }

    /// 新しい目録が、ほかのファイルより先に届いた状態か。iCloud は届く順番を守らないので、合わないファイルが
    /// どれも前の版のままなら、壊れているのではなく、まだ届いていないだけである。
    private static func isStillArriving(_ report: DeliveryReport, over old: BookIndex) -> Bool {
        report.problems.filter { $0.severity == .error }.allSatisfy { problem in
            guard let path = problem.file, let before = old.manifest.file(path) else { return false }
            switch problem.check {
            case .fileHash: return problem.actual == before.sha256
            case .fileSize: return problem.actual == String(before.bytes)
            default: return false
            }
        }
    }

    private func fingerprint(of bookID: String, _ manifest: Data?) -> String {
        guard let manifest else { return "" }
        let paths = (try? JSONValue(parsing: manifest))?["files"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
        return Digest.sha256Hex(manifest)
            + paths.map { path in
                let a = try? FileManager.default.attributesOfItem(atPath: folder(bookID).appending(path: path).path)
                return " \(a?[.size] ?? "-")/\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }.joined()
    }

    // MARK: 取り込み

    public enum ImportError: Error, Sendable {
        /// 揃っていないか、契約に合わない
        case notAcceptable(DeliveryReport)
    }

    /// 検証し、通れば取り込む。もう取り込んであれば、その版に入れ替える（更新の適用）。
    @discardableResult
    public func importBook(_ bookID: String) throws -> BookIndex {
        let (report, content) = DeliveryValidator.check(folder(bookID))
        guard let content else { throw ImportError.notAcceptable(report) }

        // 隣に全部を書いてから入れ替える。途中で落ちても書きかけの写しは残らず、最悪でも「まだ取り込んでいない」に戻るだけである。
        let manager = FileManager.default
        let target = cache.appending(path: bookID), work = cache.appending(path: ".\(bookID).new")
        try? manager.removeItem(at: work)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        try content.bookData.write(to: work.appending(path: "book.json"))
        try content.blocksData.write(to: work.appending(path: "blocks.jsonl"))
        try content.manifestData.write(to: work.appending(path: "delivery.json"))
        // 図だけは端末内へ写す。音声とページ画像は配送フォルダに残す（2027-01-01 の決定）。
        // 検証した目録のハッシュに合うバイト列だけを書く。取り込みの途中で配送側が差し替わっても、本文と別の版の図を残さない。
        for path in Set(content.index.book.figures.map(\.file)).sorted() {
            let copy = work.appending(path: path)
            try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Data(contentsOf: folder(bookID).appending(path: path), options: .mappedIfSafe)
            let expected = content.index.manifest.file(path)?.sha256, actual = Digest.sha256Hex(data)
            guard actual == expected else {
                var report = DeliveryReport(manifest: content.index.manifest, problems: [])
                report.problems.append(.init(.fileHash, file: path, expected: expected, actual: actual, "取り込みの途中で配送側のファイルが変わった"))
                throw ImportError.notAcceptable(report)
            }
            try data.write(to: copy)
        }
        cacheMutation.lock()
        do {
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.moveItem(at: work, to: target)
            cacheMutation.unlock()
        } catch {
            cacheMutation.unlock()
            throw error
        }

        let imported = BookIndex(directory: folder(bookID), figureDirectory: target, manifest: content.index.manifest, book: content.index.book, blocks: content.index.blocks)
        lock.withLock {
            opened[bookID] = imported
            rejected[bookID] = nil
        }
        try index(imported, manifest: content.manifestData)
        return imported
    }

    /// 取り込んだ本。まだなら nil。図の写しが無い古いキャッシュでも、本文は開ける。
    public func book(_ bookID: String) -> BookIndex? {
        guard KocrURI.isID(bookID) else { return nil }
        if let book = lock.withLock({ opened[bookID] }) { return book }
        guard let loaded = loadCache(bookID) else { return nil }
        // 図が足りない（アプリ更新前のキャッシュなど）ときは、共有に届くたびに補い直せるように、完了までは開きっぱなしにしない。
        if loaded.figuresComplete { lock.withLock { opened[bookID] = loaded.book } }
        return loaded.book
    }

    /// 本文の写しが欠けているか、取り込んだときのハッシュと合わなければ、取り込んでいないものとして扱う（もう一度取り込めば直る）。
    /// 図の写しは、足りなければ配送フォルダから補う。共有に届かない間は図だけ読めないが、本文は無効にしない。
    private func loadCache(_ bookID: String) -> (book: BookIndex, figuresComplete: Bool)? {
        func read(_ name: String) -> Data? { try? Data(contentsOf: cached(bookID, name)) }
        guard let manifestData = read("delivery.json"), let manifest = (try? JSONValue(parsing: manifestData)).flatMap({ try? DeliveryManifest(json: $0) }),
            let bookData = read("book.json"), Digest.sha256Hex(bookData) == manifest.file("book.json")?.sha256,
            let blocksData = read("blocks.jsonl"), Digest.sha256Hex(blocksData) == manifest.file("blocks.jsonl")?.sha256,
            let book = (try? JSONValue(parsing: bookData)).flatMap({ try? BookManifest(json: $0) })
        else { return nil }

        var figuresComplete = true
        for figure in book.figures {
            let target = cached(bookID, figure.file)
            if let data = try? Data(contentsOf: target, options: .mappedIfSafe), Digest.sha256Hex(data) == manifest.file(figure.file)?.sha256 { continue }
            guard let expected = manifest.file(figure.file)?.sha256,
                let data = try? Data(contentsOf: folder(bookID).appending(path: figure.file), options: .mappedIfSafe),
                Digest.sha256Hex(data) == expected
            else { figuresComplete = false; continue }
            do { try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) } catch { figuresComplete = false; continue }
            cacheMutation.lock()
            do {
                // 読んでいる間に新しい版へ入れ替わったときは、古い図で上書きしない。
                var didWrite = false
                if (try? Data(contentsOf: cached(bookID, "delivery.json"))) == manifestData {
                    try data.write(to: target, options: .atomic)
                    didWrite = true
                }
                cacheMutation.unlock()
                if !didWrite { figuresComplete = false }
            } catch {
                cacheMutation.unlock()
                figuresComplete = false
            }
        }
        let blocks = blocksData.split(separator: 0x0A).compactMap { line in (try? JSONValue(parsing: Data(line))).flatMap { try? Block(json: $0) } }
        return (BookIndex(directory: folder(bookID), figureDirectory: cache.appending(path: bookID), manifest: manifest, book: book, blocks: blocks), figuresComplete)
    }

    private func folder(_ bookID: String) -> URL { books.appending(path: bookID) }
    private func cached(_ bookID: String, _ name: String) -> URL { cache.appending(path: bookID).appending(path: name) }

    // MARK: 出典

    /// §3.4 の `RKBooks.resolve(uri)`。
    public func resolve(_ uri: String) throws(ResolveError) -> Source {
        guard let parsed = KocrURI(uri) else { throw .malformed(uri) }
        guard let book = book(parsed.bookID) else { throw .bookNotImported(parsed.bookID) }
        return try book.resolve(parsed)
    }

    // MARK: 索引

    /// 索引に入れる文の作り方を変えたら上げる。
    private static let documentsVersion = 1
    private static func owner(_ bookID: String) -> String { "book:" + bookID }

    /// 端末内キャッシュに取り込み済みの本。配送ルートに届かないときも、棚にはこれを出す。
    public func importedBooks() -> [BookIndex] {
        ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).sorted().compactMap { name in
            name.hasPrefix(".") ? nil : book(name)
        }
    }

    /// 索引が作り直されていたら、取り込んである本を入れ直す。起動した後に裏で呼ぶ。
    public func refreshIndex() throws {
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []).sorted() where !name.hasPrefix(".") {
            guard let book = book(name), let manifest = try? Data(contentsOf: cached(name, "delivery.json")) else { continue }
            try index(book, manifest: manifest)
        }
    }

    private func index(_ book: BookIndex, manifest: Data) throws {
        let owner = Self.owner(book.bookID), stamp = "\(Self.documentsVersion)/" + Digest.sha256Hex(manifest)
        guard try search.stamp(of: owner) != stamp else { return }
        try search.replace(owner: owner, stamp: stamp, with: book.searchDocuments)
    }

    /// 本の中の検索。問いのツール `search_book(query, scope)`（§6.3）の中身で、上位 8 件を返す。
    /// - Parameter chapter: scope が `chapter` のときの章。nil なら本全体
    public func searchBook(_ bookID: String, _ query: String, chapter: String? = nil, limit: Int = 8) throws -> [SearchHit] {
        try search.search(
            SearchQuery(query, container: bookID, section: chapter, kinds: [.bookBlock, .bookFigure], limit: limit, relaxes: true))
    }
}

extension BookIndex {
    /// 全文索引に入れる文（§5.10）。段落はページをまたいでつなぎ、ルビは外して、読みは言葉としてだけ入れる。
    ///
    /// 目次と巻末の索引は入れない。どの語にも当たって、本文を押しのけるためである。
    /// 図はキャプションと図の中の文字を入れる（§8.5）。図のブロックの文は図の側と重なるので入れない。
    public var searchDocuments: [SearchDocument] {
        let text = paragraphs.compactMap { block -> SearchDocument? in
            switch block.kind {
            case .toc, .index, .figure: return nil
            default: break
            }
            let ruby = RubyText(self.text(of: block))
            guard !ruby.display.isEmpty else { return nil }
            return SearchDocument(
                container: bookID, section: block.chapterID, kind: .bookBlock, uri: KocrURI(bookID: bookID, .block(block.key)).description,
                text: ruby.display, keywords: ruby.readings)
        }
        let figures = book.figures.compactMap { figure -> SearchDocument? in
            let caption = RubyText(figure.caption), inside = RubyText(figure.internalText)
            let text = [caption.display, inside.display].filter { !$0.isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { return nil }
            return SearchDocument(
                container: bookID, section: figure.chapterID, kind: .bookFigure, uri: KocrURI(bookID: bookID, .figure(figure.id)).description,
                text: text, keywords: caption.readings + inside.readings)
        }
        return text + figures
    }
}
