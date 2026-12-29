import XCTest
@testable import RSSearch

/// 日本語の検索の実例。本文は塾プリント（蒸気圧・気体の溶解度）の言葉で作った。
final class SearchTests: XCTestCase {
    private let book = [
        doc("密閉した容器の中で、液体が蒸発できる圧力には限界がある。", uri: "kocr://b0042/b/41-1"),
        doc("この限界圧力を飽和蒸気圧と言う。", uri: "kocr://b0042/b/41-2", keywords: ["ほうわ"]),
        doc("気体の状態方程式で圧力を求め、飽和蒸気圧と比べる。", uri: "kocr://b0042/b/42-0"),
        doc("Henryの法則：溶解量は気体の分圧に比例する。", uri: "kocr://b0042/b/90-0", chapter: "ch02"),
        doc("東京都の水道水を27℃で1.0L用意する。", uri: "kocr://b0042/b/91-0", chapter: "ch02"),
        doc("ﾍﾝﾘｰ定数はＫ＝１．３×１０＾３とする。", uri: "kocr://b0042/b/92-0", chapter: "ch02"),
    ]
    private func uris(_ query: String, _ index: SearchIndex? = nil) throws -> Set<String> {
        Set(try (index ?? RSSearchTests.index(book)).search(SearchQuery(query)).map { String($0.document.uri.dropFirst("kocr://b0042/b/".count)) })
    }

    func testCompoundWordAndItsParts() throws {
        XCTAssertEqual(try uris("飽和蒸気圧"), ["41-2", "42-0"])
        XCTAssertEqual(try uris("蒸気"), ["41-2", "42-0"], "複合語の途中だけでも当たる")
        XCTAssertEqual(try uris("和蒸気"), ["41-2", "42-0"], "語の切れ目に関係なく、部分文字列で当たる")
        XCTAssertEqual(try uris("蒸気飽和"), [], "順番が違えば当たらない")
    }

    func testBigramsDoNotMatchAcrossGaps() throws {
        // 「京都」は「東京都」の部分文字列なので当たる（部分文字列の検索として正しい）。
        XCTAssertEqual(try uris("京都"), ["91-0"])
        // 「限界圧力」の組（限界・界圧・圧力）のうち、41-1 には「限界」と「圧力」があるが、続いていない。
        XCTAssertEqual(try uris("限界圧力"), ["41-2"])
    }

    func testSingleCharacter() throws {
        XCTAssertEqual(try uris("圧"), ["41-1", "41-2", "42-0", "90-0"])
        XCTAssertEqual(try uris("水"), ["91-0"])
        let one = try index([doc("気圧")]).search(SearchQuery("圧"))
        XCTAssertEqual(one.first?.matched, ["圧"], "最後の 1 文字にも当たる")
    }

    func testAllTermsMustAppear() throws {
        XCTAssertEqual(try uris("気体 圧力"), ["42-0"])
        XCTAssertEqual(try uris("気体　分圧"), ["90-0"])
        XCTAssertEqual(try uris("気体 存在しない"), [])
    }

    func testWidthCaseAndKana() throws {
        XCTAssertEqual(try uris("ヘンリー定数"), ["92-0"], "半角カナの本文に全角で当たる")
        XCTAssertEqual(try uris("henry"), ["90-0"])
        XCTAssertEqual(try uris("ＨＥＮＲＹの法則"), ["90-0"])
        XCTAssertEqual(try uris("hen"), ["90-0"], "打ちかけの英単語")
        XCTAssertEqual(try uris("enry"), [], "英単語は先頭から")
        XCTAssertEqual(try uris("27°C"), ["91-0"])
        XCTAssertEqual(try uris("K=1.3"), ["92-0"])
    }

    func testReadingMatchesWithoutBeingShown() throws {
        let hits = try index(book).search(SearchQuery("ほうわ"))
        XCTAssertEqual(hits.map(\.document.uri), ["kocr://b0042/b/41-2"])
        XCTAssertEqual(hits[0].ranges, [])
        XCTAssertEqual(hits[0].snippet().text, "この限界圧力を飽和蒸気圧と言う。")
    }

    func testRareIdeographs() throws {
        let i = try index([doc("𠮷野家で𩸽を食べる"), doc("人名の髙橋と高橋")])
        XCTAssertEqual(try i.search(SearchQuery("𠮷野")).first?.matched, ["𠮷野"])
        XCTAssertEqual(try i.search(SearchQuery("𩸽")).first?.matched, ["𩸽"])
        XCTAssertEqual(try i.search(SearchQuery("高橋")).first?.matched, ["高橋"], "別の字はならさない")
    }

    func testRangesAndSnippetPointAtTheMatch() throws {
        let hit = try XCTUnwrap(try index(book).search(SearchQuery("圧力 飽和蒸気圧")).first { $0.document.uri.hasSuffix("41-2") })
        XCTAssertEqual(hit.matched, ["圧力", "飽和蒸気圧"])
        XCTAssertEqual(hit.ranges[1], 7..<12)

        let long = String(repeating: "前置きの文。", count: 20) + "ここに飽和蒸気圧がある。" + String(repeating: "後の文。", count: 20)
        let snippet = try XCTUnwrap(try index([doc(long)]).search(SearchQuery("飽和蒸気圧")).first).snippet(length: 30)
        XCTAssertEqual(snippet.text.unicodeScalars.count, 30)
        XCTAssertEqual(snippet.highlights.map { part(snippet.text, $0) }, ["飽和蒸気圧"])
        XCTAssertTrue(snippet.isCutAtStart && snippet.isCutAtEnd)

        let tail = try XCTUnwrap(try index([doc(long + "終点")]).search(SearchQuery("終点")).first).snippet(length: 10)
        XCTAssertEqual(tail.text, "文。後の文。後の文。終点".suffix(10).description)
        XCTAssertFalse(tail.isCutAtEnd)
    }

    func testRelaxedSearchForQuestions() throws {
        let i = try index(book)
        XCTAssertEqual(try i.search(SearchQuery("飽和蒸気圧とは何ですか")).count, 0)
        let hits = try i.search(SearchQuery("飽和蒸気圧とは何ですか", limit: 8, relaxes: true))
        XCTAssertEqual(Set(hits.prefix(2).map(\.document.uri)), ["kocr://b0042/b/41-2", "kocr://b0042/b/42-0"])
        XCTAssertTrue(hits.allSatisfy(\.isRelaxed))
        XCTAssertFalse(try i.search(SearchQuery("飽和蒸気圧", relaxes: true)).contains(where: \.isRelaxed), "そのまま当たれば広げない")
    }

    func testFilters() throws {
        let i = try index(book)
        try i.replace(owner: "book:b0099", stamp: "1", with: [doc("別の本の圧力", uri: "kocr://b0099/b/1-0", in: "b0099")])
        try i.replace(owner: "sheet", stamp: "1", with: [doc("これなんだっけ。圧力の限界のこと", uri: "rs://sheet/s/o/1", kind: .qa)])
        XCTAssertEqual(try i.search(SearchQuery("圧力", container: "b0099")).map(\.document.container), ["b0099"])
        XCTAssertEqual(try i.search(SearchQuery("気体", container: "b0042", section: "ch02")).map(\.document.uri), ["kocr://b0042/b/90-0"])
        XCTAssertEqual(try i.search(SearchQuery("圧力", kinds: [.qa])).map(\.document.uri), ["rs://sheet/s/o/1"])
        XCTAssertEqual(try i.search(SearchQuery("圧力", limit: 2)).count, 2)

        let groups = try i.searchGrouped(SearchQuery("圧力"), hitsPerGroup: 2)
        XCTAssertEqual(Set(groups.map(\.container)), ["b0042", "b0099"])
        let main = try XCTUnwrap(groups.first { $0.container == "b0042" })
        XCTAssertEqual(main.total, 4); XCTAssertEqual(main.hits.count, 2)
    }

    func testQueriesNeverBreakTheExpression() throws {
        let i = try index(book)
        for q in ["\"", "圧力\"", "*", "a OR b", "NEAR(圧力)", "body:圧力", "圧力 -限界", "(", "^圧", "'; DROP TABLE doc; --", "\u{0}圧力", ""] {
            XCTAssertNoThrow(try i.search(SearchQuery(q, relaxes: true)), q)
        }
        XCTAssertEqual(try uris("圧力", i).count, 3)
    }

    /// どの部分文字列で引いても、素朴な部分文字列の検索と同じ結果になる。
    func testAgreesWithPlainSubstringSearch() throws {
        let alphabet = Array("圧力気体の蒸ア")
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let texts = (0..<200).map { _ in String((0..<(1 + next(12))).map { _ in alphabet[next(alphabet.count)] }) }
        let i = try index(texts.enumerated().map { doc($1, uri: "\($0)") })
        for _ in 0..<300 {
            let q = String((0..<(1 + next(4))).map { _ in alphabet[next(alphabet.count)] })
            let hits = try i.search(SearchQuery(q, limit: 1000))
            XCTAssertEqual(Set(hits.map(\.document.uri)), Set(texts.indices.filter { texts[$0].contains(q) }.map(String.init)), q)
            XCTAssertTrue(hits.allSatisfy { !$0.ranges.isEmpty }, q)
        }
    }
}
