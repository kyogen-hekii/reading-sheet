import XCTest
@testable import RKTypeset

final class SMDTests: XCTestCase {
    private func shown(_ s: String) -> String { SMDText(s).display.string }

    func testDisplayAndStyles() {
        let t = SMDText("圧力には[[box:限界]]が**必ず**__ある__。{{v:ですね}}｜漢字《かんじ》$p_v$[^kocr://b/b/1-0]〔判読不能〕")
        XCTAssertEqual(t.display.string, "圧力には限界が必ずある。ですね漢字p_v〔判読不能〕")
        XCTAssertEqual(t.problems, [])
        XCTAssertTrue(t.hasVoice)
        func run(_ s: String) -> SMDRun { t.runs.first { $0.text.string == s }! }
        XCTAssertEqual(run("限界").box, 0); XCTAssertTrue(run("必ず").bold); XCTAssertTrue(run("ある").underline); XCTAssertTrue(run("ですね").voice)
        XCTAssertEqual(run("漢字").kind, .ruby("かんじ")); XCTAssertEqual(run("p_v").kind, .math)
        XCTAssertTrue(t.runs.contains { $0.kind == .cite("kocr://b/b/1-0") && $0.text.isEmpty })
    }
    func testEscapes() {
        XCTAssertEqual(shown("\\[[box:語]]と\\{{v:}}"), "[[box:語]]と{{v:}}")
        XCTAssertEqual(SMDText("\\[[x").problems, [])
        for s in ["a*b", "**太字**", "foo_bar__", "$5 と $6", "｜漢字《かんじ》", "[[box:x]]", "{{v:x}}", "C:\\x", "\\\\"] {
            let escaped = s.map { "\\[{*_$｜《".contains($0) ? "\\\($0)" : String($0) }.joined(), t = SMDText(escaped)
            XCTAssertEqual(t.display.string, s); XCTAssertEqual(t.quotable, s); XCTAssertEqual(t.problems, [], s)
        }
        XCTAssertEqual(shown("\\a と \\"), "\\a と \\")
    }
    func testUnclosedIsLiteralAndReported() {
        for s in ["[[box:語", "{{v:語", "**語", "__語", "$x"] {
            XCTAssertEqual(shown(s), s); XCTAssertEqual(SMDText(s).problems.count, 1, s)
        }
        XCTAssertEqual(shown("**a[[box:b**c"), "a[[box:bc")   // 交差したら内側を文字に戻す
        XCTAssertEqual(shown("a]]b}}"), "a]]b}}")
    }
    func testPathologicalInputIsLinear() {
        let t = Date()
        _ = SMDText(String(repeating: "[[box:", count: 3000)); _ = SMDText(String(repeating: "**[[box:", count: 2000))
        XCTAssertLessThan(Date().timeIntervalSince(t), 2)
    }
    func testKeyMarks() {
        var t = SMDText("27℃で、1.0Lの水")
        XCTAssertEqual(t.box(["27℃", "1.0L", "無い"]), ["無い"])
        XCTAssertEqual(t.runs.filter { $0.box != nil }.map(\.text.string), ["27℃", "1.0L"])
        XCTAssertEqual(t.display.string, "27℃で、1.0Lの水")
    }
}
