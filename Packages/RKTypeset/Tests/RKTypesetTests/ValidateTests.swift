import XCTest
@testable import RKTypeset

final class ValidateTests: XCTestCase {
    var refs = ValidationRefs(
        bookText: ["kocr://b0042/b/41-3": "はじめに。密閉した容器の中で、液体が蒸発できる\n圧力には限界がある。続き。"],
        bookURIs: ["kocr://b0042/fig/f0041-1", "kocr://b0042/fig/f0041-2", "kocr://b0042/ch/ch01"],
        objects: ["77c1", "77c2", "9d21"], picks: ["4f2a", "aa31"], patterns: patternRevs, previousBids: ["b3"], mustKeep: ["9d21"])

    private func codes(_ d: PrintDoc) -> [String] { validate(d, refs: refs).map(\.code) }

    func testSampleIsClean() throws { XCTAssertEqual(validate(try all20(), refs: refs), []) }

    func testReferences() {
        XCTAssertEqual(codes(doc([Block(Meta("b1"), .fig(Fig(ref: "obj:none", size: .S))), Block(Meta("b2"), .keep(ref: "obj:9d21"))])).filter { $0 != "pick.dropped" }, ["ref.missing"])
        refs.mustKeep = []; refs.picks = []
        XCTAssertEqual(codes(doc([p("b1", "a", src: ["kocr://b0042/b/99-0"])])), ["ref.missing"])
        XCTAssertEqual(codes(doc([p("b1", "a", lineage: ["b77"])])), ["lineage"])
        XCTAssertEqual(codes(doc([p("b1", "a", lineage: ["pick:zz"])])), ["lineage"])
        XCTAssertEqual(codes(doc([Block(Meta("b1"), .callout(label: nil, smd: "a", leaderTo: "b9"))])), ["ref.missing"])
        XCTAssertEqual(codes(doc([Block(Meta("b1"), .fig(Fig(ref: FigureRef.pin("kocr://b0042/fig/f0041-1", sha256: String(repeating: "a", count: 64)), size: .S)))])), [], "実体に固定した図も、出典の URI で確かめる")
        XCTAssertEqual(codes(doc([p("b1", "")])), ["text.empty"])
        XCTAssertEqual(codes(doc([p("b1", "[[box:a")])), ["smd"])
        XCTAssertEqual(codes(doc([p("b1", "a"), p("b1", "b")])), ["bid.duplicate"])
    }

    func testPreservation() {
        refs.picks = []
        XCTAssertEqual(codes(doc([p("b1", "a")])), ["keep.missing"])
        XCTAssertEqual(codes(doc([p("b1", "a", lineage: ["qa:9d21"])])), [])
        XCTAssertEqual(codes(doc([Block(Meta("b1"), .keep(ref: "obj:9d21"))])), [])
        XCTAssertEqual(codes(doc([Block(Meta("b1"), .keep(ref: "obj:9d21")), Block(Meta("b2"), .keep(ref: "obj:9d21"))])), ["keep.duplicate"])
    }

    func testQuote() {
        refs.mustKeep = []; refs.picks = []
        refs.bookText["kocr://b0042/b/41-3"] = "｜飽和《ほうわ》蒸気圧は  温度で\n決まる。か\u{3099}ある。"
        func q(_ s: String) -> [String] { codes(doc([p("b1", s, src: ["kocr://b0042/b/41-3"], quote: true)])) }
        XCTAssertEqual(q("[[box:｜飽和《ほうわ》蒸気圧]]は **温度**で決まる。[^kocr://b0042/b/41-3]"), [])
        XCTAssertEqual(q("飽和蒸気圧は 温度で"), ["quote.mismatch"], "ルビはそのまま比べる")
        XCTAssertEqual(q("蒸気圧は 温度で{{v:ね}}"), ["quote.voice"])
        XCTAssertEqual(q("がある。"), ["quote.mismatch"], "合成済みの「が」と、結合文字の「が」は別の文字として扱う")
        XCTAssertEqual(q("温度が決まる。"), ["quote.mismatch"])
    }

    func testBookTextJoinsContinuation() {
        let t = BookRow.texts(bookID: "b0042", [BookRow(seq: 41, idx: 3, text: "前半は", cont: [.init(seq: 42, idx: 0)]), BookRow(seq: 42, idx: 0, text: "後半。")])
        XCTAssertEqual(t["kocr://b0042/b/41-3"], "前半は後半。")
    }
}
