import XCTest
@testable import RSSearch

final class GramTests: XCTestCase {
    private func grams(_ s: String) -> [String] { Grams.split(FoldedText(s)).map(\.text) }
    /// String の比較は合成と分解の違いを無視するので、スカラ値の並びで比べる。
    private func check(_ s: String, _ expected: String, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(FoldedText(s).scalars, Array(expected.unicodeScalars), message, line: line)
    }

    func testJapaneseBecomesBigramsWithTheLastCharacterAlone() {
        XCTAssertEqual(grams("飽和蒸気圧"), ["飽和", "和蒸", "蒸気", "気圧", "圧"])
        XCTAssertEqual(grams("圧"), ["圧"])
        XCTAssertEqual(grams("ルシャトリエ"), ["ルシ", "シャ", "ャト", "トリ", "リエ", "エ"])
        XCTAssertEqual(grams("サーバー々〆〇"), ["サー", "ーバ", "バー", "ー々", "々〆", "〆〇", "〇"])
    }

    func testWordsAndSymbolsSplit() {
        XCTAssertEqual(grams("Henry の法則"), ["henry", "の法", "法則", "則"])
        XCTAssertEqual(grams("圧力。限界・温度"), ["圧力", "力", "限界", "界", "温度", "度"], "記号をまたぐ組は作らない")
        XCTAssertEqual(grams("p_v=nRT/V、27℃"), ["p", "v", "nrt", "v", "27", "c"])
        XCTAssertEqual(grams("。、…「」 \n"), [])
        XCTAssertEqual(grams(""), [])
    }

    func testFoldingRemovesOnlyTheShapeDifferences() {
        check("ＡＢＣ１２３", "abc123")
        check("ｶﾞｽ ﾊﾟｰﾄ", "ガス パート", "半角カナの濁点は前の文字と合わせる")
        check("か\u{3099}す", "がす", "結合文字の濁点")
        check("葛\u{E0100}城", "葛城", "異体字セレクタは落とす")
        check("①㌔", "1キロ")
        XCTAssertNotEqual(FoldedText("ガス").scalars, FoldedText("がす").scalars, "ひらがなとカタカナは区別する")
    }

    func testFoldedPositionsPointBackIntoTheOriginal() {
        let text = "圧力ｶﾞ㌔Ｐａ"
        let f = FoldedText(text)
        check(text, "圧力ガキロpa")
        XCTAssertEqual(part(text, f.origin(of: 2..<3)), "ｶﾞ")
        XCTAssertEqual(part(text, f.origin(of: 3..<4)), "㌔", "1 文字が 2 文字に広がっても、元の 1 文字を指す")
        XCTAssertEqual(part(text, f.origin(of: 5..<7)), "Ｐａ")
    }

    func testQueryPhrases() {
        XCTAssertEqual(Grams.phrases(of: "飽和蒸気圧"), [.init(grams: ["飽和", "和蒸", "蒸気", "気圧"], lastIsPrefix: false)])
        XCTAssertEqual(Grams.phrases(of: "圧"), [.init(grams: ["圧"], lastIsPrefix: true)])
        XCTAssertEqual(Grams.phrases(of: "圧力　Hen"), [.init(grams: ["圧力"], lastIsPrefix: false), .init(grams: ["hen"], lastIsPrefix: true)], "全角の空白でも区切る")
        XCTAssertEqual(Grams.phrases(of: "圧力、限界。"), [.init(grams: ["圧力", "力", "限界"], lastIsPrefix: false)])
        XCTAssertEqual(Grams.phrases(of: " 、\"* "), [])
    }
}
