import Foundation

/// 索引に入れる 1 件。検索の結果もこの単位で返る。
public struct SearchDocument: Equatable, Sendable {
    /// 検索の対象（§5.10）。
    public struct Kind: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// 本の本文のブロック
        public static let bookBlock = Kind(rawValue: "book.block")
        /// 本の図（キャプションと図の中の文字）
        public static let bookFigure = Kind(rawValue: "book.figure")
        /// 印刷層（版）のブロック
        public static let printBlock = Kind(rawValue: "sheet.print")
        /// 問答
        public static let qa = Kind(rawValue: "sheet.qa")
        /// 拾い
        public static let pick = Kind(rawValue: "sheet.pick")
        /// 会話の結論
        public static let conclusion = Kind(rawValue: "sheet.concl")
        /// テキストオブジェクト
        public static let text = Kind(rawValue: "sheet.text")
        /// 手書きの文字起こし
        public static let handwriting = Kind(rawValue: "sheet.ink")
        /// PDF 文書のページの文字
        public static let pdfPage = Kind(rawValue: "pdf.page")
    }

    /// 結果をまとめる単位（§5.10「本ごと」）。本とそのシートには同じ値を使う。例 `b0042`
    public var container: String
    /// 章など、範囲を絞る単位。例 `ch03`
    public var section: String?
    public var kind: Kind
    /// 飛び先（`kocr://…` か `rs://…`。§4.3）
    public var uri: String
    /// URI だけでは指せないもの。手書きなら、強調するストロークの `sid`
    public var refs: [String]
    /// 表示する文。装飾とルビは外してから渡す
    public var text: String
    /// 当たるが表示しない言葉。ルビの読みなど
    public var keywords: [String]

    public init(
        container: String, section: String? = nil, kind: Kind, uri: String, refs: [String] = [], text: String, keywords: [String] = []
    ) {
        self.container = container; self.section = section; self.kind = kind; self.uri = uri
        self.refs = refs; self.text = text; self.keywords = keywords
    }
}

public struct SearchQuery: Sendable {
    /// 空白で区切った語を、すべて含むものを探す。
    public var text: String
    public var container: String?
    public var section: String?
    /// 空なら全部
    public var kinds: [SearchDocument.Kind]
    public var limit: Int
    /// 1 件も無いとき、語の一部だけを含むものまで広げる。問いの文をそのまま渡す `search_book`（§6.3）で使う。
    public var relaxes: Bool

    public init(
        _ text: String, container: String? = nil, section: String? = nil, kinds: [SearchDocument.Kind] = [], limit: Int = 50,
        relaxes: Bool = false
    ) {
        self.text = text; self.container = container; self.section = section; self.kinds = kinds
        self.limit = limit; self.relaxes = relaxes
    }
}

public struct SearchHit: Equatable, Sendable {
    public var document: SearchDocument
    /// 大きいほどよく合う。同じ検索の中でだけ比べられる。
    public var score: Double
    /// `document.text` の中の当たった場所（Unicode スカラ値）。`keywords` だけに当たったときは空。
    public var ranges: [Range<Int>]
    /// 語を全部は含まないが、広げて見つけた（`SearchQuery.relaxes`）。
    public var isRelaxed: Bool

    /// 当たった場所のまわりの抜粋。
    public func snippet(length: Int = 60) -> Snippet {
        let scalars = Array(document.text.unicodeScalars)
        let first = ranges.first ?? 0..<0
        // 当たった場所の前を 1/3 ほど見せる。末尾に近ければ、その分だけ前を足す。
        let start = max(0, min(first.lowerBound - max(0, length - first.count) / 3, scalars.count - length))
        let end = min(scalars.count, max(start + length, first.upperBound))
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end].lazy.map { $0 == "\n" ? " " : $0 })
        return Snippet(
            text: String(view), highlights: ranges.filter { $0.overlaps(start..<end) }.map { $0.clamped(to: start..<end) }.map { ($0.lowerBound - start)..<($0.upperBound - start) },
            isCutAtStart: start > 0, isCutAtEnd: end < scalars.count)
    }
}

public struct Snippet: Equatable, Sendable {
    public var text: String
    /// `text` の中の強調する場所（Unicode スカラ値）
    public var highlights: [Range<Int>]
    public var isCutAtStart: Bool
    public var isCutAtEnd: Bool
}

/// 本ごとにまとめた結果。
public struct SearchGroup: Equatable, Sendable {
    public var container: String
    /// 当たった件数の合計（`hits` は上位だけ）
    public var total: Int
    public var hits: [SearchHit]
}
