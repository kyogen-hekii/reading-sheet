import Foundation

/// 本文のひとまとまり。
public struct BookPassage: Equatable, Sendable {
    /// `kocr://<book_id>/b/<seq>-<idx>`
    public var ref: SourceRef
    public var text: String
    public init(_ ref: SourceRef, _ text: String) { self.ref = ref; self.text = text }
}

public struct BookFigure: Equatable, Sendable {
    /// `kocr://<book_id>/fig/<fig_id>`
    public var ref: SourceRef
    public var caption: String
    /// 図の中の文字
    public var internalText: String
    /// 図の出てくる所のブロック
    public var place: SourceRef?
    public var image: URL?
    public init(_ ref: SourceRef, caption: String, internalText: String = "", place: SourceRef? = nil, image: URL? = nil) {
        self.ref = ref; self.caption = caption; self.internalText = internalText; self.place = place; self.image = image
    }
}

/// 文脈に要る本の中身。RKBooks の `BookIndex` と RSSearch の索引につなぐ。
public protocol BookSource: Sendable {
    var outline: BookOutline { get }
    /// ブロックの本文。無ければ nil
    func passage(_ ref: SourceRef) -> BookPassage?
    /// 前後のブロック（`count` 個ずつ、本文の順）
    func neighbors(of ref: SourceRef, count: Int) -> (before: [BookPassage], after: [BookPassage])
    func figure(_ ref: SourceRef) -> BookFigure?
    func passages(inChapter id: String) -> [BookPassage]
    func figures(inChapter id: String) -> [BookFigure]
    /// ブロックか図のある章
    func chapterID(of ref: SourceRef) -> String?
    /// - Parameter chapter: nil なら本の全体
    func search(_ query: String, chapter: String?, limit: Int) throws -> [BookPassage]
}
