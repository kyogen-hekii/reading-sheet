import Foundation
import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjectsCore
import RSStore
import Testing

@testable import RSAppLink

@MainActor @Suite(.timeLimit(.minutes(1))) struct 全体の検索 {
    private func shelf(_ storage: Storage) throws -> BookShelf {
        let books = storage.localRoot.appending(path: "books")
        let shelf = try BookShelf(storage, deliveryRoot: { .external(books) })
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: #filePath).appending(path: "../../../../../Packages/RKBooks/Tests/RKBooksTests/Fixtures/b0042").standardizedFileURL, to: books.appending(path: "b0042"))
        shelf.takeDeliveries()
        return shelf
    }

    @Test func 本文と書いたものと_PDF_を_本ごとに探す() async throws {
        let pad = Pad(), storage = try await pad.launch(), shelf = try shelf(storage)
        let session = try await storage.sheet(RSID.sheet(bookID: "b0042")), document = SheetDocument(session: session, measure: { _ in nil })
        let region = try #require(document.region("r-ch01")).scene, oid = UUID()
        session.append(ObjectFactory.text("鍋の[[box:沸騰]]を思い出す", at: Point2D(40, 40), in: region, oid: oid))
        #expect(await shelf.refreshSheets())
        #expect(await !shelf.refreshSheets())  // 変わっていなければ、読み直さない

        // 書いたもの: その場所まで分かる。
        let mine = try #require(await shelf.find("沸騰").first)
        let hit = try #require(mine.hits.first { $0.kind == "ノート" })
        #expect(mine.title == session.manifest.title && hit.snippet.text == "鍋の沸騰を思い出す" && hit.goal == .sheet(session.manifest.sheetID, rid: "r-ch01", target: "o/" + oid.rsString))
        // 本の本文: その章のリージョンに飛ぶ。
        let body = try #require(await shelf.find("限界圧力").first?.hits.first { $0.kind == "本の本文" })
        #expect(body.kind == "本の本文" && body.goal == .sheet(session.manifest.sheetID, rid: "r-ch01", target: nil) && !body.snippet.highlights.isEmpty)

        // 消したものは、次に開いたときに出なくなる。
        document.delete(Selection(objectIDs: [oid]))
        #expect(await shelf.refreshSheets())
        #expect(await shelf.find("鍋").isEmpty)

        // PDF
        #expect(await !shelf.hasPages(of: "d1", sha256: "aa"))
        await shelf.index(pages: ["表紙", "", "臨界点の説明"], of: "d1", sha256: "aa")
        #expect(await shelf.hasPages(of: "d1", sha256: "aa"))
        let page = try #require(await shelf.find("臨界点", documents: ["d1": "塾のプリント"]).first)
        #expect(page.title == "塾のプリント" && page.hits.map(\.goal) == [.document("d1", page: 2)] && page.hits.first?.kind == "3 ページ")
        #expect(await shelf.find("臨界点").isEmpty)
        #expect(await shelf.find("").isEmpty)
    }
}
