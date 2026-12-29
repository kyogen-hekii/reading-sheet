import XCTest
@testable import RKTypeset

final class LayoutTests: XCTestCase {
    // MARK: 決定論性

    /// 座標の数値まで、保存してある結果と 1 ビットも違わない。別のプロセスで作った結果と比べるので、
    /// 辞書や集合の並び（プロセスごとに変わる）に頼っていれば、ここで落ちる。
    /// 意図して変えたときは `RK_UPDATE_GOLDEN=1 swift test` で作り直す。
    func testGolden() throws {
        for w in [595, 480] {
            let got = try RSJSON.encode(layout(all20(), width: Double(w), resources: sampleResources))
            let name = "all20.layout-\(w).json"
            if ProcessInfo.processInfo.environment["RK_UPDATE_GOLDEN"] != nil {
                try got.write(to: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)"))
                continue
            }
            let want = try fixture(name)
            if got != want {
                let a = try RSJSON.decode(RegionLayout.self, got), b = try RSJSON.decode(RegionLayout.self, want)
                let d = zip(a.blocks, b.blocks).first { $0 != $1 }
                XCTFail("幅 \(w) の結果が変わった。最初の違い: \(d?.0.bid ?? "ブロック以外") \(String(describing: d?.0.frame)) ← \(String(describing: d?.1.frame))")
            }
        }
    }

    func testSameInputSameBytes() throws {
        let d = try all20()
        let first = try RSJSON.encode(layout(d, resources: sampleResources))
        for _ in 0..<20 { XCTAssertEqual(try RSJSON.encode(layout(d, resources: sampleResources)), first) }
    }

    func testConcurrentRunsAgree() async throws {
        let d = try all20()
        let want = layout(d, resources: sampleResources)
        let same = await withTaskGroup(of: Bool.self) { g in
            for _ in 0..<16 { g.addTask { layout(d, resources: sampleResources) == want } }
            return await g.reduce(true) { $0 && $1 }
        }
        XCTAssertTrue(same)
    }

    func testInsertOrderDoesNotMatter() throws {
        let d = try all20()
        let ins = [Insert(iid: "i1", after: "b4", kind: .qa, ref: "obj:9d21", hlc: "2"), Insert(iid: "i2", after: "b4", kind: .space, h: 48, hlc: "1"),
                   Insert(iid: "i3", after: "b14", kind: .space, h: 20, hlc: "3"), Insert(iid: "i4", after: "b99", kind: .space, h: 30, hlc: "4"),
                   Insert(iid: "i5", after: nil, kind: .space, h: 10, hlc: "5"), Insert(iid: "i6", after: "b98", kind: .space, h: 31, hlc: "0")]
        let want = layout(d, inserts: ins, resources: sampleResources)
        XCTAssertEqual(layout(d, inserts: ins.reversed(), resources: sampleResources), want)
        XCTAssertEqual(Set(want.inserts.map(\.iid)), Set(ins.map(\.iid)), "差し込みは 1 つも失わない")
        XCTAssertEqual(want.inserts.filter { $0.after == "b4" }.map(\.iid), ["i2", "i1"], "同じ場所では HLC の順")
        XCTAssertEqual(want.issues.map(\.code), ["insert.after", "insert.after"])
    }

    /// どの数値も 1/64pt の格子に載っている（足し算の順番で端数がずれない）。
    func testEverythingIsOnTheGrid() throws {
        var styles = Styles.provisional
        styles.gap.block = 5.123; styles.frame.word.padX = 1.337; styles.page.marginLeft = 27.77
        let l = layout(try all20(), styles: styles, width: 533.3, inserts: [Insert(iid: "i", after: "b4", kind: .space, h: 33.33)],
                       overrides: [Override(bid: "b13", dy: 7.77)], resources: sampleResources)
        func on(_ v: Double) -> Bool { v * 64 == (v * 64).rounded() }
        func rect(_ r: Rect) -> Bool { [r.x, r.y, r.w, r.h].allSatisfy(on) }
        for b in l.blocks + l.sections.compactMap(\.head) {
            XCTAssertTrue(rect(b.frame) && b.figure.map(rect) ?? true, b.bid)
            for t in b.lines {
                XCTAssertTrue(rect(t.frame) && on(t.baseline), "\(b.bid) \(t.frame)")
                for r in t.runs { XCTAssertTrue(on(r.x) && on(r.y) && on(r.width) && r.offsets.allSatisfy(on), "\(b.bid) \(r)") }
            }
            for m in b.marks { XCTAssertTrue(on(m.x) && on(m.y) && on(m.width), "\(b.bid) \(m)") }
        }
        for s in l.shapes { XCTAssertTrue(rect(s.rect) && s.points.allSatisfy { on($0.x) && on($0.y) }, "\(s)") }
        for i in l.inserts { XCTAssertTrue(rect(i.frame)) }
        XCTAssertTrue(on(l.height) && on(l.width))
    }

    // MARK: 配置の不変条件

    func testInvariantsAtSeveralWidths() throws {
        let d = try all20()
        for w in [595.0, 480, 360, 744] {
            let l = layout(d, width: w, resources: sampleResources)
            XCTAssertEqual(l.issues, [], "\(w)")
            XCTAssertEqual(l.blocks.map(\.bid), d.nodes.map(\.meta.bid), "読む順のまま、全部ある")
            let left = Styles.provisional.page.marginLeft, right = w - Styles.provisional.page.marginRight
            for b in l.blocks {
                XCTAssertTrue(b.frame.x >= left && b.frame.maxX <= right, "\(w) \(b.bid) が段からはみ出す \(b.frame)")
                XCTAssertTrue(b.frame.y >= 0 && b.frame.maxY <= l.height, "\(b.bid)")
                if let p = b.parent, let pf = l.block(p)?.frame {
                    XCTAssertEqual(pf.union(b.frame), pf, "\(b.bid) が親 \(p) からはみ出す")
                }
                // 行の範囲は、文字列を隙間なく覆う（欄の境目の改行 1 文字だけ空く）
                var at = 0
                for t in b.lines { XCTAssertTrue(t.start == at || t.start == at + 1, "\(b.bid) \(t.start) \(at)"); at = t.end }
                XCTAssertEqual(at, b.text.unicodeScalars.count, b.bid)
            }
            // 最上位のブロックは、回り込みの図を除いて、上から順に重ならずに並ぶ
            var y = 0.0
            for b in l.blocks where b.parent == nil && b.bid != "b3" { XCTAssertGreaterThanOrEqual(b.frame.y, y, b.bid); y = b.frame.maxY }
            // 回り込みの図と文は重ならない
            let fig = l.block("b3")!.frame
            for b in l.blocks where b.bid != "b3" { for t in b.lines { XCTAssertGreaterThan(t.frame.distance(to: fig), 0, "\(w) \(b.bid)") } }
        }
    }

    func testWrapNarrowsThenWidens() {
        let long = String(repeating: "液体が蒸発できる圧力には限界がある。", count: 40)
        func fig(_ b: String) -> Block { Block(Meta(b), .fig(Fig(ref: "obj:77c1", size: .S, side: .right, wrap: true))) }
        let l = layout(doc([fig("b1"), fig("b2"), p("b3", long)]), resources: sampleResources)
        let f1 = l.block("b1")!.frame, f2 = l.block("b2")!.frame, text = l.block("b3")!
        XCTAssertGreaterThanOrEqual(f2.y, f1.maxY, "同じ側の図は下に積む")
        XCTAssertEqual(text.frame.y, f1.y, "文は図の横から始まる")
        let beside = text.lines.filter { $0.frame.y < f2.maxY }, below = text.lines.filter { $0.frame.y >= f2.maxY + 8 }.dropLast()
        XCTAssertFalse(beside.isEmpty); XCTAssertFalse(below.isEmpty)
        XCTAssertTrue(beside.allSatisfy { $0.frame.maxX <= f1.x }); XCTAssertTrue(below.allSatisfy { $0.frame.maxX > f1.x })
    }

    func testLineBreakingRules() {
        let s = "「飽和」、（蒸気）圧。っと…… ーInternational pressure 1.0×10 [[box:飽和蒸気圧]]「不飽和」！？"
        for w in stride(from: 150.0, through: 330, by: 7) {
            let b = layout(doc([p("b1", String(repeating: s, count: 6))]), width: w).block("b1")!
            let us = Scalars(b.text)
            for (n, t) in b.lines.enumerated() {
                XCTAssertLessThanOrEqual(t.frame.w, w - 56)
                guard n > 0 else { continue }
                let first = us[t.start], last = us[t.start - 1]
                XCTAssertFalse(Kinsoku.noStart.contains(first), "行頭に \(first)（幅 \(w)）")
                XCTAssertFalse(Kinsoku.noEnd.contains(last), "行末に \(last)（幅 \(w)）")
                XCTAssertFalse(Kinsoku.isWord(first) && Kinsoku.isWord(last), "語の途中で切れた（幅 \(w)）")
            }
        }
    }

    func testBoxedWordStaysTogether() {
        for w in stride(from: 150.0, through: 260, by: 5) {
            let l = layout(doc([p("b1", "液体が蒸発できる圧力の限界を[[box:飽和蒸気圧]]と言う。")]), width: w)
            XCTAssertEqual(l.shapes.filter { $0.kind == .word }.count, 1, "幅 \(w)")
        }
        let broken = layout(doc([p("b1", "[[box:" + String(repeating: "長い囲み", count: 20) + "]]")]), width: 200)
        XCTAssertGreaterThan(broken.shapes.filter { $0.kind == .word }.count, 1, "段より長い囲みは分ける")
    }

    func testOverlongWordAndFormulaStayInColumn() {
        let l = layout(doc([p("b1", String(repeating: "a", count: 300)), Block(Meta("b2"), .formula(tex: String(repeating: "x+", count: 80), boxed: true, label: "(I)"))]), width: 300)
        for b in l.blocks { XCTAssertLessThanOrEqual(b.frame.maxX, 272) }
        XCTAssertEqual(l.issues.map(\.code), ["formula.width"])
    }

    // MARK: 差し込みと微調整

    func testInsertPushesOnlyWhatFollows() throws {
        let d = try all20(), a = layout(d, resources: sampleResources)
        let b = layout(d, inserts: [Insert(iid: "i", after: "b15", kind: .space, h: 48)], resources: sampleResources)
        let gap = 48 + Styles.provisional.gap.block
        for (x, y) in zip(a.blocks, b.blocks) {
            let n = Int(x.bid.dropFirst())!
            if n <= 12 || n == 14 || n == 15 { XCTAssertEqual(x, y, x.bid) }
            if n >= 16 { XCTAssertEqual(y.frame.y - x.frame.y, gap, x.bid) }
        }
        XCTAssertEqual(b.height - a.height, gap)
    }

    func testOverrides() throws {
        let d = try all20(), a = layout(d, resources: sampleResources)
        let b = layout(d, overrides: [Override(bid: "b3", size: .M), Override(bid: "b42", h: 100), Override(bid: "b13", dy: 12), Override(bid: "b999", dy: 1)], resources: sampleResources)
        XCTAssertGreaterThan(b.block("b3")!.figure!.w, a.block("b3")!.figure!.w)
        XCTAssertEqual(b.block("b42")!.frame.h, 100)
        func gap(_ l: RegionLayout) -> Double { l.block("b13")!.frame.y - l.block("b12")!.frame.maxY }
        XCTAssertEqual(gap(b) - gap(a), 12)
        XCTAssertEqual(b.issues.map(\.code), ["override.bid"])
        // 詰めすぎても、前のブロックには重ならない
        XCTAssertEqual(gap(layout(d, overrides: [Override(bid: "b13", dy: -500)], resources: sampleResources)), 0)
    }

    func testMissingSizesAreReported() {
        let l = layout(doc([Block(Meta("b1"), .fig(Fig(ref: "obj:x", size: .S))), Block(Meta("b2"), .keep(ref: "obj:y"))]))
        XCTAssertEqual(l.issues.map(\.code), ["figure.size", "object.size"])
        XCTAssertGreaterThan(l.block("b2")!.frame.h, 0)
    }

    // MARK: 当たり判定・読む幅・速さ

    func testHitTestFindsEveryCharacter() throws {
        let l = layout(try all20(), resources: sampleResources)
        var n = 0
        for b in l.blocks { for t in b.lines { for r in t.runs { for i in r.starts {
            let g = try XCTUnwrap(b.textRect(at: i))
            let hit = try XCTUnwrap(hitTest(l, Point(g.x + g.w / 2, g.y + g.h / 2)))
            XCTAssertEqual(hit.bid, b.bid); XCTAssertEqual(hit.textRange?.lowerBound, i); n += 1
        } } } }
        XCTAssertGreaterThan(n, 300)
        XCTAssertNil(hitTest(l, Point(2, 2)))
        XCTAssertEqual(hitTest(l, Point(l.block("b3")!.figure!.midX, l.block("b3")!.figure!.midY))?.bid, "b3")
    }

    func testFocusLayout() throws {
        let s = try all20().sections[0]
        let l = focusLayout(s, width: 744, resources: sampleResources)
        XCTAssertEqual(l.block("b4")!.lines[0].runs[0].size, 17)
        XCTAssertEqual(l.block("b3")!.figure!.w, 744 - 56)
        XCTAssertEqual(l.block("b14")!.figure!.w, 744 - 56)
        XCTAssertEqual(l.blocks.map(\.bid), layout(PrintDoc(eid: "", rid: "", chapterID: nil, sections: [s])).blocks.map(\.bid))
    }

    /// P22: 3,000 字・図 6 点のリージョンで 300ms 以内（端末ではなく、この機械の上での目安）。
    func testSpeed() {
        var blocks: [Block] = []
        let s = "液体が蒸発できる圧力には[[box:限界]]がある。この$p_v$を｜飽和《ほうわ》蒸気圧と言う。"
        for i in 0..<6 {
            blocks.append(Block(Meta("b\(i * 2 + 1)"), .fig(Fig(ref: "obj:77c1", size: .S, side: .right, wrap: true))))
            blocks.append(p("b\(i * 2 + 2)", String(repeating: s, count: 16)))
        }
        let d = doc(blocks)
        XCTAssertGreaterThanOrEqual(d.nodes.map { SMDText($0.main).display.count }.reduce(0, +), 3000)
        var best = Double.infinity
        for _ in 0..<5 { let t = Date(); _ = layout(d, resources: sampleResources); best = min(best, Date().timeIntervalSince(t)) }
        print("P22 の目安: \(Int(best * 1000))ms")
        XCTAssertLessThan(best, 0.3)
    }
}
