import XCTest
@testable import RSSearch

final class IndexTests: XCTestCase {
    func testReplaceRemovesTheOldText() throws {
        let i = try index([doc("古い本文に飽和がある", keywords: ["ほうわ"])])
        try i.replace(owner: "other", stamp: "1", with: [doc("別の飽和")])
        try i.replace(owner: "book:b0042", stamp: "2", with: [doc("新しい本文")])
        XCTAssertEqual(try i.search(SearchQuery("飽和")).map(\.document.text), ["別の飽和"])
        XCTAssertEqual(try i.search(SearchQuery("ほうわ")).count, 0)
        XCTAssertEqual(try i.search(SearchQuery("新しい")).count, 1)
        XCTAssertEqual(try i.stamp(of: "book:b0042"), "2")
        try i.remove(owner: "book:b0042")
        XCTAssertNil(try i.stamp(of: "book:b0042"))
        XCTAssertEqual(try i.search(SearchQuery("本文")).count, 0)
        XCTAssertEqual(try i.owners(), ["other"])
    }

    func testReopenKeepsTheContents() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "cache/index.sqlite")
        do {
            let i = try SearchIndex(at: file)
            XCTAssertTrue(i.wasRebuilt)
            try i.replace(owner: "b", stamp: "v3", with: [doc("飽和蒸気圧")])
        }
        let i = try SearchIndex(at: file)
        XCTAssertFalse(i.wasRebuilt)
        XCTAssertEqual(try i.stamp(of: "b"), "v3")
        XCTAssertEqual(try i.search(SearchQuery("蒸気圧")).count, 1)
    }

    func testBrokenOrOldIndexIsRebuilt() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "index.sqlite")
        try Data("これは SQLite のファイルではない。".utf8).write(to: file)
        XCTAssertTrue(try SearchIndex(at: file).wasRebuilt)

        do { try SearchIndex(at: file).replace(owner: "b", stamp: "1", with: (0..<200).map { doc("飽和蒸気圧 \($0)") }) }
        // 途中のページを壊す
        var data = try Data(contentsOf: file)
        XCTAssertGreaterThan(data.count, 12_000)
        data.replaceSubrange(4096..<12_000, with: Data(repeating: 0xAB, count: 12_000 - 4096))
        try data.write(to: file)
        XCTAssertThrowsError(try { let i = try SearchIndex(at: file); _ = try i.search(SearchQuery("蒸気圧")); try i.remove(owner: "b") }()) {
            XCTAssertEqual($0 as? SearchError, .corrupted)
        }
        let repaired = try SearchIndex(at: file, checksIntegrity: true)
        XCTAssertTrue(repaired.wasRebuilt)
        XCTAssertNil(try repaired.stamp(of: "b"), "作り直したら印も消えるので、入れ直しの対象になる")

        // 形の版が違う
        do {
            let db = try SQLiteConnection(path: file.path)
            try db.execute("PRAGMA user_version = 999")
        }
        XCTAssertTrue(try SearchIndex(at: file).wasRebuilt)
    }

    func testConcurrentUse() throws {
        let i = try index([doc("飽和蒸気圧")])
        DispatchQueue.concurrentPerform(iterations: 40) { n in
            if n % 4 == 0 {
                try? i.replace(owner: "o\(n)", stamp: "1", with: [doc("気体 \(n)")])
            } else {
                XCTAssertEqual(try? i.search(SearchQuery("蒸気圧")).count, 1)
            }
        }
        XCTAssertEqual(try i.owners().count, 11)
    }

    func testHandwritingTranscriptsAreSearchable() throws {
        let request = HandwritingRequest(sheetID: "s1", rid: "r-ch03", strokeIDs: ["a", "b", "c"])
        let documents = HandwritingIndex.documents(
            [.init(strokeIDs: ["a", "b"], text: "温度一定ならこれ", alternatives: ["温度一走ならこれ"]), .init(strokeIDs: ["c"], text: "")],
            request: request, container: "b0042", section: "ch03")
        let i = try SearchIndex(at: nil)
        try i.replace(owner: HandwritingIndex.owner(sheetID: "s1", rid: "r-ch03"), stamp: "pkstroke/1", with: documents)
        let hit = try XCTUnwrap(try i.search(SearchQuery("温度一定", kinds: [.handwriting])).first)
        XCTAssertEqual(hit.document.refs, ["a", "b"])
        XCTAssertEqual(hit.document.uri, "rs://sheet/s1/r/r-ch03")
        XCTAssertEqual(try i.search(SearchQuery("一走")).count, 1, "ほかの候補でも当たる")
    }

    /// P19 の目安（本 50 冊、最初の結果まで 200ms）。`RS_BENCH=1` のときだけ、最適化ビルドで測る。
    func testBench() throws {
        guard ProcessInfo.processInfo.environment["RS_BENCH"] != nil else { throw XCTSkip("RS_BENCH=1 で測る") }
        let words = ["飽和蒸気圧", "気体", "状態方程式", "圧力", "は", "の", "を", "が", "温度", "一定", "液体", "蒸発", "する", "ある", "Henry", "溶解", "平衡", "定数", "である", "求める"]
        var seed: UInt64 = 1
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let kanji = (0..<2000).map { String(Unicode.Scalar(UInt32(0x4E00 + $0 * 7))!) }
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "index.sqlite")
        let i = try SearchIndex(at: file)
        let clock = ContinuousClock()
        var characters = 0
        let build = try clock.measure {
            for b in 0..<50 {
                let blocks = (0..<4000).map { n -> SearchDocument in
                    let text = (0..<20).map { _ in next(3) == 0 ? kanji[next(2000)] + kanji[next(2000)] : words[next(words.count)] }.joined()
                    characters += text.unicodeScalars.count
                    return doc(text, uri: "kocr://b\(b)/b/\(n)-0", in: "b\(b)")
                }
                try i.replace(owner: "b\(b)", stamp: "1", with: blocks)
            }
        }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! Int
        print("索引: \(characters) 字を \(build)、\(size / 1_000_000) MB")
        print("開く:", try clock.measure { _ = try SearchIndex(at: file) })
        for q in ["飽和蒸気圧", "圧", "の", "気体 圧力", "henry", "丂丆"] {
            var count = 0
            let one = try clock.measure { count = try i.search(SearchQuery(q, container: "b7", limit: 8)).count }
            let grouped = try clock.measure { _ = try i.searchGrouped(SearchQuery(q)) }
            print("「\(q)」 本の中 \(one)（\(count) 件）、全体 \(grouped)")
        }
        print("広げた検索:", try clock.measure { _ = try i.search(SearchQuery("飽和蒸気圧とは何のことですか", container: "b7", limit: 8, relaxes: true)) })
    }
}
