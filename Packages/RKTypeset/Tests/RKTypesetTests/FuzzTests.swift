import XCTest
@testable import RKTypeset

/// 崩れた記法や極端な幅でも落ちず、文字を失わず、段からはみ出さないこと。種は固定なので毎回同じ入力になる。
final class FuzzTests: XCTestCase {
    private struct LCG: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) }
    }
    private let parts = ["液体が", "蒸発", "。", "、", "「", "」", "……", "[[box:", "]]", "{{v:", "}}", "**", "__", "$p_v$", "$\\frac{a}{", "$", "｜漢字《かんじ》", "｜", "《", "》",
                         "[^kocr://b/b/1-0]", "[^", "\\[[", "\\", " ", "  ", "\n", "word", "1.0×10", "か\u{3099}", "👩‍🔬", "ﾊﾟ", "（", "）", "ー", "𠮷"]

    func testRandomTextAndWidths() throws {
        var g = LCG(s: 42)
        func text() -> String { (0..<Int.random(in: 0...30, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined() }
        for round in 0..<400 {
            var n = 0
            func m() -> Meta { n += 1; return Meta("b\(n)") }
            func block(_ depth: Int) -> Block {
                switch Int.random(in: 0..<(depth > 2 ? 12 : 15), using: &g) {
                case 0: Block(m(), .title(text: text()))
                case 1: Block(m(), .h(Head(num: ["1", "⓪", "(1)", nil].randomElement(using: &g)!, style: NumStyle.allCases.randomElement(using: &g), text: text())))
                case 2: Block(m(), .p(smd: text()))
                case 3: Block(m(), .lead(sym: "➡", smd: text()))
                case 4: Block(m(), .formula(tex: text(), boxed: Bool.random(using: &g), label: text()))
                case 5, 6: Block(m(), .fig(Fig(ref: "obj:77c1", size: FigSize.allCases.randomElement(using: &g)!, side: FigSide.allCases.randomElement(using: &g)!, wrap: true, caption: text())))
                case 7: Block(m(), .figtable(cols: [FigCol(m(), head: text(), fig: "obj:77c1"), FigCol(m(), head: text())], rows: [TableRow(m(), head: text(), cells: [text(), text()], rel: ["<"])]))
                case 8: Block(m(), .cases([CaseItem(m(), label: "(1)", cond: text(), smd: text(), fig: "obj:77c1", result: text())]))
                case 9: Block(m(), .callout(label: "ツボ", smd: text(), leaderTo: "b1"))
                case 10: Block(m(), .list([ListItem(m(), smd: text()), ListItem(m(), smd: text())]))
                case 11: Block(m(), .pair(left: PairSide(m(), head: text(), fig: "obj:77c1"), right: PairSide(m(), fig: "obj:77c2", caption: text()), bracket: text()))
                case 12: Block(m(), .ref(label: text(), blocks: [block(depth + 1), block(depth + 1)]))
                case 13: Block(m(), .strip(frames: [StripFrame(m(), label: "❶", fig: "obj:77c1", caption: text())], arrow: text(), after: [block(depth + 1)]))
                default: Block(m(), .example(problem: text(), keyMarks: ["蒸発"], solutions: [Solution(m(), label: text(), blocks: [block(depth + 1)])]))
                }
            }
            let d = doc((0..<5).map { _ in block(0) })
            let w = Double.random(in: 120...900, using: &g)
            let l = layout(d, width: w, resources: sampleResources)
            XCTAssertEqual(l.blocks.map(\.bid), d.nodes.map(\.meta.bid), "\(round)")
            for b in l.blocks {
                XCTAssertTrue(b.frame.maxY <= l.height && b.frame.y >= 0 && b.frame.w >= 0 && b.frame.h >= 0, "\(round) \(b.bid) \(b.kind) \(b.frame) \(l.height)")
                var at = 0
                for t in b.lines { XCTAssertTrue(t.start == at || t.start == at + 1, "\(round) \(b.bid)"); at = t.end }
                XCTAssertLessThanOrEqual(b.text.unicodeScalars.count - at, 1, "\(round) \(b.bid)")
            }
            XCTAssertEqual(layout(d, width: w, resources: sampleResources), l)
        }
    }
}
