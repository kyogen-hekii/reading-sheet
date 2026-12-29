import Foundation
import RSFormat

/// 本の目次。`book.json`（§8.3）のうち、シートの骨組みに要る分だけを持つ。
public struct BookOutline: Equatable, Sendable {
    public struct Chapter: Equatable, Sendable {
        public var id: String
        public var title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }
    public var bookID: String
    public var title: String
    /// 本の順
    public var chapters: [Chapter]

    public init(bookID: String, title: String, chapters: [Chapter]) { self.bookID = bookID; self.title = title; self.chapters = chapters }

    /// - Parameter bookJSON: `book.json` の中身
    public init(bookJSON: Data) throws {
        let json = try JSONValue(parsing: bookJSON)
        let issues = Schema.validate(json, kind: .book).filter { $0.severity == .error }
        guard issues.isEmpty else { throw SheetError.invalidBook(issues.map(\.description).joined(separator: "、")) }
        var r = try FieldReader(json)
        bookID = try r.string("book_id")
        title = try r.string("title")
        var numbered: [(index: Int, chapter: Chapter)] = []
        for (n, item) in try r.array("chapters").enumerated() {
            var c = try FieldReader(item, at: "chapters[\(n)]")
            numbered.append((try c.int("index"), Chapter(id: try c.string("chapter_id"), title: try c.optionalString("title") ?? "")))
        }
        chapters = numbered.sorted { $0.index < $1.index }.map(\.chapter)
    }
}

public enum SheetError: Error, Equatable, Sendable {
    /// 配送の `book.json` が読めない。
    case invalidBook(String)
    /// シートに無いリージョン。
    case unknownRegion(String)
    /// 今より前の周回は始められない。
    case lapNotAhead(current: Int, requested: Int)
}
