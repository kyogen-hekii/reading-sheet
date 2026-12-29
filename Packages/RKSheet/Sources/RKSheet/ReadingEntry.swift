import Foundation
import RSFormat
import RSStore

/// 起動時に開く所と、届いた本のシートの用意（§5.4）。継ぎ目 `EntryPolicy` の読書パックでの実装。
public struct ReadingEntry: EntryPolicy {
    private let store: Store
    public init(store: Store) { self.store = store }

    /// 前回の続き。最後に見ていたシート・場所・道具を開く。
    ///
    /// まだ何も開いたことが無ければ、最後に届いた本の第 1 章（Vault を開いて走査した後で尋ね直すこと）。
    public func launchTarget() -> LaunchTarget? {
        if let last = store.launchState, store.hasSheet(last.sheetID) {
            return LaunchTarget(
                sheet: SheetRef(sheetID: last.sheetID, bookID: last.bookID), region: last.region, viewport: last.viewport, tool: last.tool)
        }
        guard let vault = store.openedVault else { return nil }
        let delivered = ((try? store.sheets()) ?? []).compactMap { sheet -> (sheet: SheetRef, at: Int64)? in
            let file = vault.books.appending(path: sheet.bookID).appending(path: "delivery.json")
            guard let data = try? Data(contentsOf: file), let json = try? JSONValue(parsing: data) else { return nil }
            return (sheet, json["generated_at"]?.stringValue.flatMap { Timestamp.parse($0) } ?? 0)
        }
        guard let latest = delivered.max(by: { ($0.at, $1.sheet.bookID) < ($1.at, $0.sheet.bookID) })?.sheet else { return nil }
        let first = try? outline(vault.books.appending(path: latest.bookID)).chapters.first
        return LaunchTarget(sheet: latest, region: first.map { RSID.region(chapterID: $0.id) } ?? RSID.headerRegion)
    }

    /// アプリの外で聞いたときに開く所: 最後に触ったリージョンの次の章（§5.4 B）。最後の章まで来ていれば、その章。
    ///
    /// アプリの外で聞いたかどうかはアプリには分からないので、いつ使うかは呼ぶ側が決める。
    public func targetAfterListeningElsewhere(_ sheet: BookSheet) -> LaunchTarget {
        let state = sheet.session.state, last = store.launchState
        var touched = last?.sheetID == sheet.sheetID ? last?.region : nil
        if touched == nil {
            let stroke = state.strokes.max { $0.createdAt < $1.createdAt }, object = state.objects.last
            if let object, stroke.map({ $0.createdAt < object.createdAt }) ?? true {
                touched = state.effectiveAnchor(ofObject: object.oid)?.rid
            } else if let stroke {
                touched = state.effectiveAnchor(ofStroke: stroke.sid)?.rid
            }
        }
        let next = touched.map { SheetStructure.chapter(after: $0, in: state)?.rid ?? $0 } ?? SheetStructure.chapters(state).first?.rid
        return LaunchTarget(sheet: sheet.session.ref, region: next, tool: last?.tool)
    }

    /// 届いた本のシートを作る。配送し直しなら、増えた章のリージョンだけを足す。
    ///
    /// ファイルの照合（`RKBooks.validateDelivery`）が済んでから呼び、終わったら `Store.acknowledge` を呼ぶこと。
    public func onDelivery(_ delivery: DeliveryNotice) throws -> SheetRef {
        let outline = try outline(delivery.directory)
        guard outline.bookID == delivery.bookID else { throw SheetError.invalidBook("book_id が配送と違う（\(outline.bookID)）") }
        let ref = try store.ensureSheet(bookID: outline.bookID, title: outline.title)
        let session = try store.openSheet(ref)
        do {
            try BookSheet(session).prepareRegions(outline)
        } catch {
            try? store.close(session)
            throw error
        }
        try store.close(session)
        return ref
    }

    private func outline(_ directory: URL) throws -> BookOutline {
        guard let data = try? Data(contentsOf: directory.appending(path: "book.json")) else { throw SheetError.invalidBook("book.json を読めない") }
        return try BookOutline(bookJSON: data)
    }
}
