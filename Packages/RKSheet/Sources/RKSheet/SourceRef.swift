import Foundation
import RSFormat

/// 出典や対象を指す参照（§4.3・§4.9）。
public enum SourceRef: Hashable, Sendable, CustomStringConvertible {
    /// `kocr://<book_id>/b/<seq>-<idx>`
    case block(book: String, key: String)
    /// `kocr://<book_id>/fig/<fig_id>`
    case figure(book: String, id: String)
    /// `kocr://<book_id>/ch/<chapter_id>`
    case chapter(book: String, id: String)
    /// `rs://sheet/<sheet_id>/r/<rid>/b/<bid>?e=<eid>`
    case printed(sheet: UUID, rid: String, bid: String, eid: String?)
    /// `rs://sheet/<sheet_id>/o/<oid>`、`obj:<oid>`、`pick:<oid>`
    case object(UUID)
    /// ページの画像、Web のリンクなど。そのまま持つ
    case other(String)

    public init(_ text: String) {
        self = Self.parse(text) ?? .other(text)
    }

    private static func parse(_ original: String) -> SourceRef? {
        // 印刷層では `kocr://…/fig/…#sha256=<hex>` が画像実体を指す。出典としては前の URI である。
        let text = original.range(of: "#sha256=").map { String(original[..<$0.lowerBound]) } ?? original
        for prefix in ["obj:", "pick:"] where text.hasPrefix(prefix) {
            return UUID(rsString: String(text.dropFirst(prefix.count))).map(SourceRef.object)
        }
        func parts(_ scheme: String) -> [String]? {
            guard text.hasPrefix(scheme) else { return nil }
            return text.dropFirst(scheme.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        }
        if let p = parts("kocr://"), p.count == 3, !p[0].isEmpty, !p[2].isEmpty {
            switch p[1] {
            case "b": return .block(book: p[0], key: p[2])
            case "fig": return .figure(book: p[0], id: p[2])
            case "ch": return .chapter(book: p[0], id: p[2])
            default: return nil
            }
        }
        if let p = parts("rs://sheet/"), let sheet = p.first.flatMap({ UUID(rsString: $0) }) {
            if p.count == 3, p[1] == "o" { return UUID(rsString: p[2]).map(SourceRef.object) }
            if p.count == 5, p[1] == "r", p[3] == "b" {
                let tail = p[4].components(separatedBy: "?e=")
                guard !p[2].isEmpty, !tail[0].isEmpty, tail.count <= 2 else { return nil }
                return .printed(sheet: sheet, rid: p[2], bid: tail[0], eid: tail.count == 2 ? tail[1] : nil)
            }
        }
        return nil
    }

    public var description: String {
        switch self {
        case .block(let book, let key): return "kocr://\(book)/b/\(key)"
        case .figure(let book, let id): return "kocr://\(book)/fig/\(id)"
        case .chapter(let book, let id): return "kocr://\(book)/ch/\(id)"
        case .printed(let sheet, let rid, let bid, let eid): return "rs://sheet/\(sheet.rsString)/r/\(rid)/b/\(bid)" + (eid.map { "?e=" + $0 } ?? "")
        case .object(let oid): return "obj:" + oid.rsString
        case .other(let text): return text
        }
    }
}
