import CoreGraphics
import Foundation
import PDFKit
import RSCanvas
import RSCanvasCore
import RSFormat
import UIKit

/// 元の PDF を読む（§4.12、§5.9 の「PDF の取り込みと注釈」）。書き込みは、PDF ではなくジャーナルに持つ。
@MainActor
public final class PDFReader {
    public enum Failure: Error { case unreadable, locked }

    /// 目次の 1 行
    public struct OutlineItem: Equatable, Sendable, Identifiable {
        public var id: Int
        public var title: String
        public var level: Int
        /// 元の PDF のページ番号（0 から）
        public var page: Int?
    }
    public enum Link: Equatable, Sendable { case url(URL), page(Int) }

    public let document: PDFDocument

    public init(data: Data) throws {
        guard let document = PDFDocument(data: data) else { throw Failure.unreadable }
        guard !document.isLocked else { throw Failure.locked }
        self.document = document
    }
    public init(url: URL) throws {
        guard let document = PDFDocument(url: url) else { throw Failure.unreadable }
        guard !document.isLocked else { throw Failure.locked }
        self.document = document
    }

    public var title: String? { (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 } }

    public var pageCount: Int { document.pageCount }
    private func space(_ page: PDFPage) -> PDFSpace { PDFSpace(crop: page.bounds(for: .cropBox).core, rotation: page.rotation) }

    /// 各ページの大きさ（画面での向き）。`PageOps.importing` に渡す。
    public var sizes: [(width: Double, height: Double)] {
        (0..<document.pageCount).map { n in document.page(at: n).map { let s = space($0); return (s.width, s.height) } ?? (595, 842) }
    }

    public var outline: [OutlineItem] {
        var out: [OutlineItem] = []
        func walk(_ node: PDFOutline, _ level: Int) {
            for n in 0..<node.numberOfChildren {
                guard let child = node.child(at: n) else { continue }
                let page = child.destination?.page.map { document.index(for: $0) }
                out.append(OutlineItem(id: out.count, title: child.label ?? "", level: level, page: page))
                walk(child, level + 1)
            }
        }
        if let root = document.outlineRoot { walk(root, 0) }
        return out
    }

    /// その点のリンク。座標は画面のページの座標。
    public func link(at p: Point2D, page n: Int) -> Link? {
        guard let page = document.page(at: n), let note = page.annotation(at: CGPoint(space(page).toPDF(p))) else { return nil }
        if let url = note.url { return .url(url) }
        return note.destination?.page.map { .page(document.index(for: $0)) }
    }

    /// 範囲の中の文字。
    public func text(in area: Rect2D, page n: Int) -> String {
        guard let page = document.page(at: n) else { return "" }
        return page.selection(for: CGRect(space(page).toPDF(area)))?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    /// 長押しした所の 1 語。
    public func word(at p: Point2D, page n: Int) -> (text: String, frame: Rect2D)? {
        guard let page = document.page(at: n) else { return nil }
        let s = space(page)
        guard let found = page.selectionForWord(at: CGPoint(s.toPDF(p))), let text = found.string, !text.isEmpty else { return nil }
        return (text, s.toView(found.bounds(for: page).core))
    }

    /// ページの一覧のサムネイル。書き込みは含まない（重ねるのは画面の側）。
    public func thumbnail(page n: Int, width: Double) -> UIImage? {
        guard let page = document.page(at: n) else { return nil }
        let s = space(page)
        return page.thumbnail(of: CGSize(width: width, height: width * s.height / max(s.width, 1)), for: .cropBox)
    }

    /// ページの一部の絵（左上を原点とする pt）。型の出所の切り抜きに使う。
    public func picture(of area: Rect2D, page n: Int, scale: Double = 2) -> UIImage? {
        guard let page = document.page(at: n) else { return nil }
        let width = space(page).width
        guard let whole = thumbnail(page: n, width: width * scale)?.cgImage else { return nil }
        let k = Double(whole.width) / max(width, 1)
        return whole.cropping(to: CGRect(x: area.x * k, y: area.y * k, width: area.width * k, height: area.height * k)).map { UIImage(cgImage: $0) }
    }

    /// 検索の索引に渡す、ページごとの文字（レーン G の RSSearch 用）。
    public func strings() -> [String] { (0..<document.pageCount).map(string) }
    public func string(page n: Int) -> String { document.page(at: n)?.string ?? "" }
}

/// PDF から本のシートへ送るもの（§5.3 の画面E）。
public struct PDFExcerpt: Equatable, Sendable {
    /// 切り抜いた絵（書き込みも入る）
    public var png: Data
    public var text: String
    /// 出典: `pdfdoc://<文書>/p/<ページ>`
    public var source: String
    public init(png: Data, text: String, document: String, page: String) { self.png = png; self.text = text; source = "pdfdoc://\(document)/p/\(page)" }
}
