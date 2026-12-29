import Foundation

/// 全文索引（`RSCache/index.sqlite`。§4.15・§5.10）。
///
/// 正本から作り直せる派生物なので、形が古いか SQLite のファイルでなければ、開くときに黙って作り直す。作り直した後は
/// `stamp(of:)` が nil になるので、使う側は「印が違うものを入れ直す」だけでよい。
/// 使っている途中で `SearchError.corrupted` が出たら、`checksIntegrity: true` で開き直す。
///
/// 入れ替えの単位は `owner`（本 1 冊、シートのリージョン 1 つなど）。中身が変わったら、その owner の分を丸ごと入れ直す。
/// どのスレッドから呼んでもよいが、終わるまで戻らないので、メインからは呼ばない。
public final class SearchIndex: @unchecked Sendable {
    /// 表の形か、`Grams` の切り方を変えたら上げる。古い索引は開いたときに作り直される。
    static let version = 1

    private let lock = NSLock()
    private let db: SQLiteConnection
    /// 開いたときに空から作った（無かった・古かった・壊れていた）。
    public let wasRebuilt: Bool

    /// - Parameters:
    ///   - url: nil ならメモリの上に作る（試験用）。
    ///   - checksIntegrity: 全ページを検査し、壊れていれば作り直す。80MB で 0.5 秒ほどかかるので、ふだんは検査しない。
    public init(at url: URL?, checksIntegrity: Bool = false) throws(SearchError) {
        guard let url else {
            db = try Self.create(path: ":memory:")
            wasRebuilt = true
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let existing = try Self.openExisting(path: url.path, checksIntegrity) {
            db = existing
            wasRebuilt = false
        } else {
            for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            db = try Self.create(path: url.path)
            wasRebuilt = true
        }
    }

    /// 使える索引なら開く。無い・古い・壊れているなら nil。
    private static func openExisting(path: String, _ checksIntegrity: Bool) throws(SearchError) -> SQLiteConnection? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        do {
            let db = try SQLiteConnection(path: path)
            var found = 0
            try db.run("PRAGMA user_version") { found = $0.int(0) }
            guard found == version else { return nil }
            var isHealthy = !checksIntegrity
            if checksIntegrity { try db.run("PRAGMA quick_check(1)") { isHealthy = $0.text(0) == "ok" } }
            guard isHealthy else { return nil }
            try configure(db)
            return db
        } catch {
            if error == .corrupted { return nil }
            throw error
        }
    }

    private static func configure(_ db: SQLiteConnection) throws(SearchError) {
        // 消えても作り直せるので、書き込みのたびの fsync はしない。
        try db.run("PRAGMA journal_mode = WAL")
        try db.execute("PRAGMA synchronous = NORMAL")
    }

    private static func create(path: String) throws(SearchError) -> SQLiteConnection {
        let db = try SQLiteConnection(path: path)
        try configure(db)
        do {
            try db.execute("CREATE VIRTUAL TABLE temp.probe USING fts5(x); DROP TABLE temp.probe")
        } catch {
            if case .sqlite(_, let message) = error, message.contains("no such module") { throw .fts5Unavailable }
            throw error
        }
        try db.transaction { () throws(SearchError) in
            // 本文は doc だけに置き、gram は語の並びだけを持つ（content=''）。同じ文を二重に持たないためである。
            // 消すときに要る元の語の並びは、doc の文から作り直せる。
            try db.execute(
                """
                CREATE TABLE owner(name TEXT PRIMARY KEY, stamp TEXT NOT NULL) WITHOUT ROWID;
                CREATE TABLE doc(
                    id INTEGER PRIMARY KEY, owner TEXT NOT NULL, container TEXT NOT NULL, section TEXT, kind TEXT NOT NULL,
                    uri TEXT NOT NULL, refs TEXT NOT NULL, body TEXT NOT NULL, extra TEXT NOT NULL);
                CREATE INDEX doc_owner ON doc(owner);
                CREATE VIRTUAL TABLE gram USING fts5(body, extra, content='', tokenize='ascii');
                PRAGMA user_version = \(version);
                """)
        }
        return db
    }

    // MARK: 入れる

    /// 入れたときの印。無ければ nil（まだ入れていないか、索引を作り直した）。
    public func stamp(of owner: String) throws(SearchError) -> String? {
        lock.lock()
        defer { lock.unlock() }
        var stamp: String?
        try db.run("SELECT stamp FROM owner WHERE name = ?", [.text(owner)]) { stamp = $0.text(0) }
        return stamp
    }

    /// 入っている owner の一覧（もう無い本やシートの分を消すため）。
    public func owners() throws(SearchError) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String] = []
        try db.run("SELECT name FROM owner ORDER BY name") { out.append($0.text(0) ?? "") }
        return out
    }

    /// `owner` の分を丸ごと入れ替える。途中で失敗したら、前の中身のまま残る。
    /// - Parameter stamp: 中身を表す印（配送の版やハッシュ）。次に同じなら入れ直さなくてよい。
    public func replace(owner: String, stamp: String, with documents: [SearchDocument]) throws(SearchError) {
        // 語に分けるのは時間がかかるので、鍵の外で済ませる。
        let rows = documents.map { d in
            (d, extra: d.keywords.joined(separator: "\n"), grams: Self.gramColumn(d.text), extraGrams: Self.gramColumn(d.keywords.joined(separator: "\n")))
        }
        lock.lock()
        defer { lock.unlock() }
        try db.transaction { () throws(SearchError) in
            try delete(owner)
            for (d, extra, grams, extraGrams) in rows {
                try db.run(
                    "INSERT INTO doc(owner, container, section, kind, uri, refs, body, extra) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    [
                        .text(owner), .text(d.container), .init(d.section), .text(d.kind.rawValue), .text(d.uri),
                        .text(d.refs.joined(separator: "\n")), .text(d.text), .text(extra),
                    ])
                try db.run(
                    "INSERT INTO gram(rowid, body, extra) VALUES (?, ?, ?)", [.init(db.lastInsertedID), .text(grams), .text(extraGrams)])
            }
            try db.run("INSERT INTO owner(name, stamp) VALUES (?, ?)", [.text(owner), .text(stamp)])
        }
    }

    public func remove(owner: String) throws(SearchError) {
        lock.lock()
        defer { lock.unlock() }
        try db.transaction { () throws(SearchError) in try delete(owner) }
    }

    private func delete(_ owner: String) throws(SearchError) {
        var old: [(id: Int, body: String, extra: String)] = []
        try db.run("SELECT id, body, extra FROM doc WHERE owner = ?", [.text(owner)]) {
            old.append(($0.int(0), $0.text(1) ?? "", $0.text(2) ?? ""))
        }
        for row in old {
            try db.run(
                "INSERT INTO gram(gram, rowid, body, extra) VALUES ('delete', ?, ?, ?)",
                [.init(row.id), .text(Self.gramColumn(row.body)), .text(Self.gramColumn(row.extra))])
        }
        try db.run("DELETE FROM doc WHERE owner = ?", [.text(owner)])
        try db.run("DELETE FROM owner WHERE name = ?", [.text(owner)])
    }

    private static func gramColumn(_ text: String) -> String {
        Grams.split(FoldedText(text)).map(\.text).joined(separator: " ")
    }

    // MARK: 引く

    /// 合う順に返す。
    public func search(_ query: SearchQuery) throws(SearchError) -> [SearchHit] {
        try find(query) { (match) throws(SearchError) in
            // 並べ替えに要る分だけを FTS5 から取り、文は上位の分だけ読む。
            var top: [(id: Int, score: Double)] = []
            let (filter, values) = Self.filter(query)
            try self.db.run(
                "SELECT d.id, bm25(gram, 1.0, 0.5) AS rank FROM gram JOIN doc d ON d.id = gram.rowid WHERE gram MATCH ?\(filter) ORDER BY rank, d.id LIMIT ?",
                [.text(match)] + values + [.init(query.limit)]
            ) { top.append(($0.int(0), -$0.double(1))) }
            return top
        } build: { (top, phrases, isRelaxed) throws(SearchError) in
            try top.map { (t) throws(SearchError) in try self.hit(t.id, t.score, phrases, isRelaxed) }
        }
    }

    /// 本ごとにまとめて返す（ライブラリの全体の検索。§5.10）。いちばん合う件を持つ本から並べる。
    public func searchGrouped(_ query: SearchQuery, hitsPerGroup: Int = 3) throws(SearchError) -> [SearchGroup] {
        typealias Rough = (container: String, total: Int, top: [(id: Int, score: Double)])
        return try find(query) { (match) throws(SearchError) in
            var groups: [Rough] = []
            var positions: [String: Int] = [:]
            let (filter, values) = Self.filter(query)
            try self.db.run(
                "SELECT d.id, bm25(gram, 1.0, 0.5) AS rank, d.container FROM gram JOIN doc d ON d.id = gram.rowid WHERE gram MATCH ?\(filter) ORDER BY rank, d.id",
                [.text(match)] + values
            ) { row in
                let container = row.text(2) ?? ""
                if let i = positions[container] {
                    groups[i].total += 1
                    if groups[i].top.count < hitsPerGroup { groups[i].top.append((row.int(0), -row.double(1))) }
                } else {
                    positions[container] = groups.count
                    groups.append((container, 1, [(row.int(0), -row.double(1))]))
                }
            }
            return Array(groups.prefix(query.limit))
        } build: { (groups, phrases, isRelaxed) throws(SearchError) in
            try groups.map { (g) throws(SearchError) in
                SearchGroup(
                    container: g.container, total: g.total,
                    hits: try g.top.map { (t) throws(SearchError) in try self.hit(t.id, t.score, phrases, isRelaxed) })
            }
        }
    }

    private func find<Rough, Result>(
        _ query: SearchQuery, _ run: (String) throws(SearchError) -> [Rough],
        build: ([Rough], [Grams.Phrase], Bool) throws(SearchError) -> [Result]
    ) throws(SearchError) -> [Result] {
        let phrases = Grams.phrases(of: query.text)
        guard !phrases.isEmpty, query.limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        let strict = try run(phrases.map(\.expression).joined(separator: " AND "))
        if !strict.isEmpty || !query.relaxes { return try build(strict, phrases, false) }

        // 問いの文は長くて、そのままでは当たらない。語（日本語は 2 文字の組）のどれかを含むものを、珍しい語に重みを置いて並べる。
        var seen: Set<String> = []
        let loose = phrases.flatMap { phrase in
            phrase.grams.enumerated().compactMap { i, gram in
                // 1 文字だけの語は、広げた検索では雑音にしかならない。
                gram.unicodeScalars.count > 1 && seen.insert(gram).inserted
                    ? Grams.Phrase(grams: [gram], lastIsPrefix: phrase.lastIsPrefix && i == phrase.grams.count - 1) : nil
            }
        }
        guard !loose.isEmpty else { return [] }
        return try build(try run(loose.map(\.expression).joined(separator: " OR ")), loose, true)
    }

    private static func filter(_ query: SearchQuery) -> (sql: String, values: [SQLiteConnection.Value]) {
        var sql = "", values: [SQLiteConnection.Value] = []
        if let container = query.container { sql += " AND d.container = ?"; values.append(.text(container)) }
        if let section = query.section { sql += " AND d.section = ?"; values.append(.text(section)) }
        if !query.kinds.isEmpty {
            sql += " AND d.kind IN (" + query.kinds.map { _ in "?" }.joined(separator: ", ") + ")"
            values += query.kinds.map { .text($0.rawValue) }
        }
        return (sql, values)
    }

    private func hit(_ id: Int, _ score: Double, _ phrases: [Grams.Phrase], _ isRelaxed: Bool) throws(SearchError) -> SearchHit {
        func lines(_ text: String?) -> [String] { (text ?? "").split(separator: "\n").map(String.init) }
        var document = SearchDocument(container: "", kind: .text, uri: "", text: "")
        try db.run("SELECT container, section, kind, uri, refs, body, extra FROM doc WHERE id = ?", [.init(id)]) { row in
            document = SearchDocument(
                container: row.text(0) ?? "", section: row.text(1), kind: .init(rawValue: row.text(2) ?? ""), uri: row.text(3) ?? "",
                refs: lines(row.text(4)), text: row.text(5) ?? "", keywords: lines(row.text(6)))
        }
        let folded = FoldedText(document.text), grams = Grams.split(folded)
        let ranges = phrases.flatMap { Grams.matches(of: $0, in: grams) }.map(folded.origin(of:))
        return SearchHit(document: document, score: score, ranges: Self.merged(ranges), isRelaxed: isRelaxed)
    }

    /// 重なるか、隣り合う範囲を 1 つにする。
    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for range in ranges.sorted(by: { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }) {
            if let last = out.last, range.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }
}
