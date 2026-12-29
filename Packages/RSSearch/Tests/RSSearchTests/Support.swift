import Foundation
import XCTest
@testable import RSSearch

func doc(_ text: String, uri: String = "kocr://b0042/b/1-0", in book: String = "b0042", chapter: String? = "ch01", keywords: [String] = [], kind: SearchDocument.Kind = .bookBlock) -> SearchDocument {
    SearchDocument(container: book, section: chapter, kind: kind, uri: uri, text: text, keywords: keywords)
}

func index(_ documents: [SearchDocument], owner: String = "book:b0042") throws -> SearchIndex {
    let index = try SearchIndex(at: nil)
    try index.replace(owner: owner, stamp: "1", with: documents)
    return index
}

extension SearchHit {
    /// 当たった場所の文字列
    var matched: [String] { ranges.map { part(document.text, $0) } }
}

func part(_ text: String, _ range: Range<Int>) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: Array(text.unicodeScalars)[range])
    return String(view)
}

final class TemporaryFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "rssearch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
