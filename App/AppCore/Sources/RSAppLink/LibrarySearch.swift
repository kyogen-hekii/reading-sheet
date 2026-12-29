import Foundation
import RKTypeset
import RSAppCore
import RSFormat
import RSObjectsCore
import RSSearch
import RSSpeechCore
import RSStore

/// 全体の検索（§5.10）。本の本文、シートに書いたもの、PDF の文字を、本ごとにまとめて返す。
extension BookShelf {
    /// 見つかった 1 件。
    public struct Found: Equatable, Sendable {
        public enum Goal: Equatable, Sendable {
            /// - Parameters:
            ///   - rid: 本の本文が当たったときは、その章のリージョン
            ///   - target: 飛んだ先で強調するもの（`b/<bid>` か `o/<oid>`）
            case sheet(UUID, rid: String?, target: String?)
            /// `page` は 0 から
            case document(String, page: Int)
        }
        public var goal: Goal
        /// 「本文」「問答」など
        public var kind: String
        public var snippet: Snippet
    }
    public struct FoundGroup: Equatable, Sendable {
        /// 本か PDF の名前
        public var title: String
        public var total: Int
        public var hits: [Found]
    }

    /// 索引の作り方を変えたら上げる（全部のシートを入れ直す）
    private static let version = 1
    private static func owner(_ sheet: UUID) -> String { "sheet:" + sheet.rsString }
    private static func pdfOwner(_ id: String) -> String { "pdf:" + id }

    // MARK: 索引に入れる

    /// 書き換わったシートだけを索引に入れ直す。検索の画面を開いたときに、裏で呼ぶ。
    /// - Returns: 1 つでも入れ直したか
    @discardableResult public func refreshSheets() async -> Bool {
        await Task.detached(priority: .userInitiated) { [self] () -> Bool in
            var changed = false
            let catalog = (try? store.catalog()) ?? []
            for info in catalog {
                if Task.isCancelled { return changed }
                // 開いているシートは、まだファイルに無い分があるので、中身から見る。
                let owner = Self.owner(info.ref.sheetID), newest = store.openedSheet(info.ref.sheetID)?.state.latestHLC
                let stamp = newest.map { "\(Self.version)/op/\($0)" } ?? "\(Self.version)/at/\(info.modifiedAt)"
                guard (try? index.stamp(of: owner)) != stamp, let session = try? store.openSheet(info.ref) else { continue }
                let made = Self.documents(session)
                try? store.close(session)
                if (try? index.replace(owner: owner, stamp: stamp, with: made)) != nil { changed = true }
            }
            let known = Set(catalog.map { Self.owner($0.ref.sheetID) })
            // いまの保存場所に無いシートは、索引からも外す。
            for owner in (try? index.owners()) ?? [] where owner.hasPrefix("sheet:") && !known.contains(owner) { try? index.remove(owner: owner); changed = true }
            return changed
        }.value
    }

    static func documents(_ session: RSStore.SheetSession) -> [SearchDocument] {
        let state = session.state, id = session.ref.sheetID.rsString, container = session.ref.bookID
        var out: [SearchDocument] = []
        func add(_ kind: SearchDocument.Kind, _ region: Region, _ target: String, _ smd: String) {
            let text = SpeechScript.shown(smd)
            guard !text.isEmpty else { return }
            out.append(SearchDocument(container: container, section: region.chapterID, kind: kind, uri: "rs://sheet/\(id)/r/\(region.rid)/\(target)", text: text))
        }
        let regions = Dictionary(state.regions.map { ($0.rid, $0) }) { a, _ in a }
        for region in state.regions where !region.isHidden {
            guard let eid = region.currentEdition, let doc = try? PrintDoc(json: session.edition(eid).print) else { continue }
            for section in flatten(doc).grouped() {
                for (n, b) in section.blocks.enumerated() {
                    let cells = b.attrs.filter { ["cond", "result", "cell", "head", "label", "tex"].contains($0.key) }.map(\.value)
                    add(.printBlock, region, "b/" + b.bid, ([n == 0 ? section.head ?? "" : "", b.smd] + cells).filter { !$0.isEmpty }.joined(separator: "\n"))
                }
            }
        }
        for o in state.objects {
            guard let rid = state.effectiveAnchor(ofObject: o.oid)?.rid, let region = regions[rid] else { continue }
            let target = "o/" + o.oid.rsString
            switch o.objectKind {
            case .qa where o.text("vis") != "hidden": add(.qa, region, target, o.text("q.text") + "\n" + o.text("a.smd"))
            case .pick: add(.pick, region, target, o.text("text"))
            case .concl: add(.conclusion, region, target, o.text("smd"))
            case .text: add(.text, region, target, o.text("smd"))
            case .figure, .image: add(.text, region, target, o.text("caption"))
            case .mindmap: add(.text, region, target, Mindmap(o.props).nodes.map { Smd.escape($0.label) }.joined(separator: "・"))
            case .audio: add(.text, region, target, o.text("transcript_smd"))
            default: break
            }
        }
        return out
    }

    /// PDF の文字が、もう索引に入っているか。
    public func hasPages(of id: String, sha256: String) async -> Bool {
        await Task.detached { [index] in (try? index.stamp(of: Self.pdfOwner(id))) == "\(Self.version)/\(sha256)" }.value
    }
    /// PDF 文書の文字を索引に入れる。文字を取り出すのは PDFKit を使う側。
    /// - Parameter pages: 元の PDF のページ順
    public func index(pages: [String], of id: String, sha256: String) async {
        await Task.detached(priority: .utility) { [index] in
            let documents = pages.enumerated().compactMap { n, text -> SearchDocument? in
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : SearchDocument(container: Self.pdfOwner(id), kind: .pdfPage, uri: "pdfdoc://\(id)/p/\(n)", text: text)
            }
            try? index.replace(owner: Self.pdfOwner(id), stamp: "\(Self.version)/\(sha256)", with: documents)
        }.value
    }

    // MARK: 探す

    /// - Parameter documents: PDF 文書の名前（id → 題）。ここに無い文書は出さない
    public func find(_ text: String, documents: [String: String] = [:], perBook: Int = 6) async -> [FoundGroup] {
        await Task.detached(priority: .userInitiated) { [self] () -> [FoundGroup] in
            // 1 冊に当たりが集まっても、ほかの本が隠れないように、多めに引いてからまとめる。
            guard let groups = try? index.searchGrouped(SearchQuery(text, limit: 400), hitsPerGroup: perBook) else { return [] }
            let sheets = Dictionary(((try? store.catalog()) ?? []).map { ($0.ref.bookID, $0) }) { a, _ in a }
            return groups.compactMap { g -> FoundGroup? in
                if g.container.hasPrefix("pdf:") {
                    let id = String(g.container.dropFirst(4))
                    guard let title = documents[id] else { return nil }
                    return FoundGroup(title: title, total: g.total, hits: g.hits.compactMap { h in
                        h.document.uri.split(separator: "/").last.flatMap { Int($0) }.map { Found(goal: .document(id, page: $0), kind: "\($0 + 1) ページ", snippet: h.snippet()) }
                    })
                }
                guard let sheet = sheets[g.container] else { return nil }
                return FoundGroup(title: sheet.title, total: g.total, hits: g.hits.map { h in
                    let rid = h.document.section.map { RSID.region(chapterID: $0) }, parts = h.document.uri.split(separator: "/").map(String.init)
                    if h.document.uri.hasPrefix("rs://"), let r = parts.firstIndex(of: "r"), parts.count > r + 3 {
                        return Found(goal: .sheet(sheet.ref.sheetID, rid: parts[r + 1], target: parts[r + 2] + "/" + parts[r + 3]), kind: Self.name(h.document.kind), snippet: h.snippet())
                    }
                    return Found(goal: .sheet(sheet.ref.sheetID, rid: rid, target: nil), kind: Self.name(h.document.kind), snippet: h.snippet())
                })
            }
        }.value
    }
    private static func name(_ kind: SearchDocument.Kind) -> String {
        switch kind {
        case .bookBlock: "本の本文"
        case .bookFigure: "図"
        case .printBlock: "清書"
        case .qa: "問答"
        case .pick: "拾い"
        case .conclusion: "結論"
        case .handwriting: "手書き"
        default: "ノート"
        }
    }
}
