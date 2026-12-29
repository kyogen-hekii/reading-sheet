import RSFormat
import Testing

@testable import RSCanvasCore

@Suite struct パスと数式 {
    @Test func SVGは往復する() throws {
        let p: [SVGPath.Element] = [.move(Point2D(0, 0)), .line(Point2D(10.5, -3)), .quad(Point2D(1, 2), Point2D(3, 4)), .curve(Point2D(1, 1), Point2D(2, 2), Point2D(3.125, 3)), .close]
        #expect(SVGPath.parse(SVGPath.format(p)) == p)
        #expect(SVGPath.format([.move(Point2D(1, 2)), .line(Point2D(3.5, 4))]) == "M1 2L3.5 4")
    }
    @Test func 相対と続けた座標も読む() {
        #expect(SVGPath.parse("m1,2 3,4 h-2 V0z") == [.move(Point2D(1, 2)), .line(Point2D(4, 6)), .line(Point2D(2, 6)), .line(Point2D(2, 0)), .close])
        #expect(SVGPath.parse("") == [])
    }
    @Test(arguments: ["L1 2", "M1", "M0 0A1 1 0 0 0 1 1", "M0 0 L x", "?"]) func 読めなければnil(_ s: String) { #expect(SVGPath.parse(s) == nil) }

    @Test func 数式の添字と分数() {
        #expect(MathText.runs("P_{sat} = 3.2 \\times 10^{3}") == [.init("P"), .init("sat", level: -1), .init("=3.2×10"), .init("3", level: 1)])
        #expect(MathText.runs("\\frac{nRT}{V}") == [.init("(nRT)/V")])
        #expect(MathText.runs("\\text{温度 一定}, T") == [.init("温度 一定,T")])
        #expect(MathText.runs("x^{a_{b}") == [.init("x"), .init("ab", level: 1)])  // 閉じていなくても落ちない
        #expect(MathText.runs("\\") == [] && MathText.runs("}_") == [])
    }
}
