import RSFormat
import RSSearch
import XCTest
@testable import RKBooks

final class LibraryTests: XCTestCase {
    private func label(_ s: BookLibrary.State) -> String {
        switch s {
        case .new: "new"
        case .current: "current"
        case .update: "update"
        case .receiving: "receiving"
        case .invalid: "invalid"
        }
    }

    // MARK: 取り込み

    func testFromArrivalToImport() throws {
        let vault = try Vault(), library = vault.library()
        let manifest = try Data(contentsOf: vault.file("delivery.json"))
        try FileManager.default.removeItem(at: vault.file("delivery.json"))
        try FileManager.default.createDirectory(at: vault.books.appending(path: ".tmp"), withIntermediateDirectories: true)
        XCTAssertEqual(library.scan().deliveries.map { "\($0.bookID) \(label($0.state))" }, ["b0042 receiving"])
        XCTAssertThrowsError(try library.importBook("b0042")) { error in
            guard case BookLibrary.ImportError.notAcceptable(let report) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(report.missing, ["delivery.json"])
        }
        XCTAssertNil(library.book("b0042"))

        try manifest.write(to: vault.file("delivery.json"))
        XCTAssertEqual(label(library.state(of: "b0042")), "new")
        let book = try library.importBook("b0042")
        XCTAssertEqual(book.book.title, "気体と溶液の基礎")
        XCTAssertEqual(book.blocks.count, 12); XCTAssertEqual(book.paragraphs.count, 11)
        XCTAssertEqual(label(library.state(of: "b0042")), "current")
        // 別の起動でも、配送フォルダが無くても開ける
        try FileManager.default.removeItem(at: vault.folder)
        let next = vault.library()
        XCTAssertEqual(next.book("b0042")?.paragraphs.count, 11)
        XCTAssertEqual(try next.resolve("kocr://b0042/b/3-1").text, "密閉した容器の中で、液体が蒸発できる圧力には限界がある。")
    }

    func testScanSeparatesEmptyShareFromUnreachableShare() throws {
        let vault = try Vault(empty: true), library = vault.library()
        guard case .available(let empty) = library.scan() else { return XCTFail("空の共有は列挙できる") }
        XCTAssertTrue(empty.isEmpty)
        try FileManager.default.removeItem(at: vault.books)
        XCTAssertEqual(library.scan(), .unreachable)
    }

    func testImportCopiesFiguresButLeavesAudioAndPagesOnShare() throws {
        let vault = try Vault(), library = vault.library()
        let expected = try Data(contentsOf: vault.file("figures/f0004-1.png"))
        let book = try library.importBook("b0042")

        let figure = try XCTUnwrap(book.resolve(try XCTUnwrap(KocrURI("kocr://b0042/fig/f0004-1"))).imageURL)
        XCTAssertEqual(try Data(contentsOf: figure), expected)
        XCTAssertTrue(figure.path.hasPrefix(vault.root.appending(path: "cache/b0042").path), "図は端末内キャッシュを指す")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.root.appending(path: "cache/b0042/audio/ch01.m4a").path), "音声は配送側に残す")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.root.appending(path: "cache/b0042/pages/4.webp").path), "ページ画像は配送側に残す")
        XCTAssertTrue(FileManager.default.fileExists(atPath: book.directory.appending(path: "audio/ch01.m4a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: book.directory.appending(path: "pages/4.webp").path))

        try FileManager.default.removeItem(at: vault.books)
        let next = vault.library()
        XCTAssertTrue(next.scan().isUnreachable)
        XCTAssertEqual(try XCTUnwrap(try next.resolve("kocr://b0042/fig/f0004-1").imageURL).path, figure.path, "共有が消えても図は写しから開ける")
    }

    func testBrokenCacheMeansNotImported() throws {
        let vault = try Vault()
        try vault.library().importBook("b0042")
        try Data("壊れた写し".utf8).write(to: vault.root.appending(path: "cache/b0042/blocks.jsonl"))
        let library = vault.library()
        XCTAssertNil(library.book("b0042"))
        XCTAssertEqual(label(library.state(of: "b0042")), "new", "もう一度取り込めば直る")
        XCTAssertNoThrow(try library.importBook("b0042"))
        XCTAssertNotNil(vault.library().book("b0042"))

        let figure = vault.root.appending(path: "cache/b0042/figures/f0004-1.png")
        try FileManager.default.removeItem(at: figure)
        XCTAssertNotNil(vault.library().book("b0042"), "共有に届くときは、欠けた図の写しを補う")
        XCTAssertTrue(FileManager.default.fileExists(atPath: figure.path))

        // アプリ更新前のキャッシュ（図の写しが無い）でも、共有に届かない間は本文だけ開ける。
        let aside = vault.root.appending(path: "books-away")
        try FileManager.default.moveItem(at: vault.books, to: aside)
        try FileManager.default.removeItem(at: figure)
        let offline = vault.library()
        XCTAssertNotNil(offline.book("b0042"))
        XCTAssertTrue(offline.scan().isUnreachable)
        XCTAssertEqual(try offline.resolve("kocr://b0042/b/3-1").text, "密閉した容器の中で、液体が蒸発できる圧力には限界がある。")
        XCTAssertFalse(FileManager.default.fileExists(atPath: figure.path))

        try FileManager.default.moveItem(at: aside, to: vault.books)
        XCTAssertNotNil(vault.library().book("b0042"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: figure.path), "共有に戻れば、図の写しを追って補う")
    }

    func testInvalidDeliveryIsNotImported() throws {
        let vault = try Vault(), library = vault.library()
        try vault.write("audio/ch01.m4a", "NOT a real m4a; only the hash is checked\n")
        XCTAssertEqual(label(library.state(of: "b0042")), "invalid")
        XCTAssertEqual(library.state(of: "b0042"), .invalid(DeliveryValidator.validate(vault.folder)), "2 度目も同じ理由を返す")
        XCTAssertThrowsError(try library.importBook("b0042"))
        XCTAssertEqual(try library.searchBook("b0042", "蒸気圧").count, 0)
        try vault.write("audio/ch01.m4a", "not a real m4a; only the hash is checked\n")
        XCTAssertEqual(label(library.state(of: "b0042")), "new", "直ったら、すぐに気づく")
    }

    // MARK: 再配送

    private func redeliver(_ vault: Vault) throws {
        try vault.editLine(3) { $0.set(["text"], "密閉した容器の中で、液体が蒸発できる圧力には上限がある。") }
        try vault.editLine(5) { $0.set(["text"], "る。容器の体積にはよらない。") }
        try vault.editLine(11) { $0.set(["idx"], 5) }
        try vault.write("figures/f0004-1.png", "切り出し直した図")
        try vault.seal(version: 2)
    }

    func testRedeliveryWaitsForTheUser() throws {
        let vault = try Vault(), library = vault.library()
        try library.importBook("b0042")
        try redeliver(vault)

        guard case .update(let report, let changes) = library.state(of: "b0042") else { return XCTFail() }
        XCTAssertEqual(report.manifest?.version, 2)
        XCTAssertEqual(changes.blocks.modified.map(\.description), ["3-1", "3-2"], "続きの部分だけが変わっても、代表のキーで知らせる")
        XCTAssertEqual(changes.blocks.removed.map(\.description), ["8-2"])
        XCTAssertEqual(changes.blocks.added.map(\.description), ["8-5"])
        XCTAssertEqual(changes.figures.modified, ["f0004-1"])
        XCTAssertEqual(changes.blocks.count, 4)

        // 適用するまでは前の本文
        XCTAssertEqual(try library.resolve("kocr://b0042/b/3-1").text?.contains("限界"), true)
        XCTAssertEqual(try library.searchBook("b0042", "限界").first?.isRelaxed, false)
        let new = try library.importBook("b0042")
        XCTAssertEqual(try library.resolve("kocr://b0042/b/3-1").text?.contains("上限"), true)
        XCTAssertEqual(try library.searchBook("b0042", "上限").first?.document.uri, "kocr://b0042/b/3-1")
        XCTAssertFalse(try library.searchBook("b0042", "限界がある").contains { !$0.isRelaxed }, "古い本文は索引に残らない")
        XCTAssertEqual(label(library.state(of: "b0042")), "current")

        // 版の中の参照に付ける印
        func effect(_ uri: String) -> BookChanges.Effect? { changes.effect(on: KocrURI(uri)!, in: new) }
        XCTAssertEqual(effect("kocr://b0042/b/3-1"), .modified)
        XCTAssertEqual(effect("kocr://b0042/b/4-0"), .modified)
        XCTAssertEqual(effect("kocr://b0042/b/8-2"), .removed)
        XCTAssertNil(effect("kocr://b0042/b/8-1"))
        XCTAssertEqual(effect("kocr://b0042/fig/f0004-1"), .modified)
        XCTAssertThrowsError(try library.resolve("kocr://b0042/b/8-2")) { XCTAssertEqual($0 as? ResolveError, .notFound(KocrURI("kocr://b0042/b/8-2")!)) }
    }

    /// iCloud は届く順番を守らない。どちらが先に届いても「壊れている」とは言わない。
    func testRedeliveryArrivingInAnyOrder() throws {
        let vault = try Vault(), library = vault.library()
        try library.importBook("b0042")
        let old = try Dictionary(uniqueKeysWithValues: ["delivery.json", "blocks.jsonl", "figures/f0004-1.png"].map { ($0, try Data(contentsOf: vault.file($0))) })
        try redeliver(vault)
        let newManifest = try Data(contentsOf: vault.file("delivery.json"))

        // ファイルが先: 目録はまだ前の版
        try old["delivery.json"]!.write(to: vault.file("delivery.json"))
        XCTAssertEqual(label(library.state(of: "b0042")), "current")
        // 目録が先: 図だけがまだ前の版
        let newFigure = try Data(contentsOf: vault.file("figures/f0004-1.png"))
        try newManifest.write(to: vault.file("delivery.json"))
        try old["figures/f0004-1.png"]!.write(to: vault.file("figures/f0004-1.png"))
        XCTAssertEqual(label(library.state(of: "b0042")), "receiving")
        // 前の版でも新しい版でもない中身は、壊れている
        try vault.write("figures/f0004-1.png", "どちらでもない")
        XCTAssertEqual(label(library.state(of: "b0042")), "invalid")
        try newFigure.write(to: vault.file("figures/f0004-1.png"))
        XCTAssertEqual(label(library.state(of: "b0042")), "update")
    }

    // MARK: 解決

    func testResolve() throws {
        let vault = try Vault(), library = vault.library()
        try library.importBook("b0042")

        let block = try library.resolve("kocr://b0042/b/3-2")
        XCTAssertEqual(block.kind, .block(.paragraph))
        XCTAssertEqual(block.text, "この限界圧力を｜飽和《ほうわ》蒸気圧と言い、温度だけで決まる。容器の体積には関係しない。", "ページをまたぐ段落は、間に何も入れずにつなぐ")
        XCTAssertEqual(block.displayText, "この限界圧力を飽和蒸気圧と言い、温度だけで決まる。容器の体積には関係しない。")
        XCTAssertEqual(block.chapterID, "ch01")
        XCTAssertEqual(block.loc, .init(seq: 3, idx: 2, printedPage: "1"))
        let part = try library.resolve("kocr://b0042/b/4-0")
        XCTAssertEqual(part, block, "続きの部分は、代表に寄せる")
        XCTAssertEqual(part.uri.description, "kocr://b0042/b/3-2")

        let figure = try library.resolve("kocr://b0042/fig/f0004-1")
        XCTAssertEqual(figure.text, "体積を変えたときの容器の様子"); XCTAssertEqual(figure.internalText, "気体／液体 小 大")
        XCTAssertEqual(figure.imageURL?.lastPathComponent, "f0004-1.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: figure.imageURL!.path))
        XCTAssertEqual(try library.resolve("kocr://b0042/b/4-1").imageURL, figure.imageURL)

        let chapter = try library.resolve("kocr://b0042/ch/ch02")
        XCTAssertEqual(chapter.text, "第2章 気体の溶解度\nHenryの法則によれば、溶解量は気体の分圧に比例する。\n計算が速い\n単位を間違えにくい")
        let page = try library.resolve("kocr://b0042/p/4")
        XCTAssertEqual(page.imageURL?.lastPathComponent, "4.webp"); XCTAssertEqual(page.loc.printedPage, "2")
        XCTAssertNil(try library.resolve("kocr://b0042/p/5").imageURL, "ページの画像は任意")
    }

    func testResolveFailures() throws {
        let vault = try Vault(), library = vault.library()
        XCTAssertThrowsError(try library.resolve("kocr://b0042/b/3-1")) { XCTAssertEqual($0 as? ResolveError, .bookNotImported("b0042")) }
        try library.importBook("b0042")
        for missing in ["kocr://b0042/b/3-9", "kocr://b0042/fig/f0009-1", "kocr://b0042/ch/ch09", "kocr://b0042/p/77"] {
            XCTAssertThrowsError(try library.resolve(missing), missing) { XCTAssertEqual($0 as? ResolveError, .notFound(KocrURI(missing)!)) }
        }
        for bad in ["", "kocr://", "kocr://b0042", "kocr://b0042/b/3", "kocr://b0042/b/03-1", "kocr://b0042/b/3-1/x", "kocr://b0042/b/-3-1", "kocr://../b/3-1", "kocr://b0042/fig/../../x", "rs://sheet/x", "kocr://b0042/x/1", "kocr://b0042/p/４"] {
            XCTAssertThrowsError(try library.resolve(bad), bad) { XCTAssertEqual($0 as? ResolveError, .malformed(bad)) }
        }
        for good in ["kocr://b0042/b/41-3", "kocr://b0042/fig/f0041-1", "kocr://b0042/ch/ch03", "kocr://b0042/p/0"] {
            XCTAssertEqual(KocrURI(good)?.description, good)
        }
    }

    func testNeighborsAndTiming() throws {
        let vault = try Vault(), book = try vault.library().importBook("b0042")
        let near = book.neighbors(of: BlockKey(seq: 4, idx: 0), count: 2)
        XCTAssertEqual(near.before.map(\.key.description), ["3-0", "3-1"]); XCTAssertEqual(near.after.map(\.key.description), ["4-1", "4-2"])
        XCTAssertEqual(book.neighbors(of: BlockKey(seq: 1, idx: 0)).before.count, 0)
        XCTAssertEqual(book.timing(ofChapter: "ch01")?.segments.last?.end, 18.25)
        XCTAssertNil(book.timing(ofChapter: "ch02"))
        try vault.write("timing/ch01.json", "{")
        XCTAssertNil(book.timing(ofChapter: "ch01"))
    }

    // MARK: 検索

    func testSearchBook() throws {
        let vault = try Vault(), library = vault.library()
        try library.importBook("b0042")
        func uris(_ q: String, chapter: String? = nil) throws -> [String] {
            try library.searchBook("b0042", q, chapter: chapter).filter { !$0.isRelaxed }.map { String($0.document.uri.dropFirst("kocr://b0042/".count)) }.sorted()
        }
        XCTAssertEqual(try uris("飽和蒸気圧"), ["b/3-0", "b/3-2"], "ルビの入った語にも当たる。目次は入れない")
        XCTAssertEqual(try uris("ほうわ"), ["b/3-0", "b/3-2"], "読みでも当たる")
        XCTAssertEqual(try uris("温度だけで決まる"), ["b/3-2"], "ページの切れ目をまたいで当たる")
        XCTAssertEqual(try uris("液体"), ["b/3-1", "fig/f0004-1"], "図の中の文字にも当たる")
        XCTAssertEqual(try uris("気体", chapter: "ch02"), ["b/8-0", "b/8-1"])
        XCTAssertEqual(try uris("溶解度"), ["b/8-0"], "巻末の索引は入れない")
        let hit = try XCTUnwrap(try library.searchBook("b0042", "温度だけで決まる").first)
        XCTAssertEqual(hit.document.text, try library.resolve(hit.document.uri).displayText)
        XCTAssertEqual(try library.searchBook("b0042", "ヘンリーの法則とは何ですか、分圧との関係は").first?.document.uri, "kocr://b0042/b/8-1", "問いの文のままでも引ける")
        XCTAssertEqual(try library.searchBook("b9999", "気体").count, 0)
    }

    func testIndexIsRefilledAfterRebuild() throws {
        let vault = try Vault()
        try vault.library().importBook("b0042")
        let fresh = try SearchIndex(at: nil)
        let library = BookLibrary(books: vault.books, cache: vault.root.appending(path: "cache"), search: fresh)
        XCTAssertEqual(try library.searchBook("b0042", "飽和").count, 0)
        try library.refreshIndex()
        XCTAssertEqual(try library.searchBook("b0042", "飽和").count, 2)
    }

    func testRuby() {
        func check(_ s: String, _ display: String, _ readings: [String]) {
            let r = RubyText(s)
            XCTAssertEqual(r.display, display); XCTAssertEqual(r.readings, readings)
        }
        check("…｜飽和《ほうわ》｜蒸気圧《じょうきあつ》…", "…飽和蒸気圧…", ["ほうわ", "じょうきあつ"])
        check("《書名》と｜だけ", "《書名》と｜だけ", [])
        check("｜《》｜a《》", "｜《》｜a《》", [])
        check("｜外｜漢字《かんじ》", "｜外漢字", ["かんじ"])
        check("｜改\n行《x》", "｜改\n行《x》", [])
    }
}
