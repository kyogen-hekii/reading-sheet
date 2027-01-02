import XCTest
@testable import RKTypeset

final class ReanchorTests: XCTestCase {
    private let text1 = "密閉した容器の中では、飽和蒸気圧が上限になる。"
    private func lay(_ d: PrintDoc) -> RegionLayout { layout(d, resources: sampleResources) }
    private func run(_ items: [AnchoredItem], _ a: PrintDoc, _ b: PrintDoc) -> (anchors: [String: Anchor], orphans: [Orphan], ops: [ReanchorOp]) {
        let r = reanchor(items, oldLayout: lay(a), newLayout: lay(b), lineage: Lineage(old: a, new: b))
        var out: [String: Anchor] = [:]
        for o in r.ops { switch o { case .inkAnchor(let l): for i in l { out[i.sid] = i.anchor }; case .objSet(let oid, let a): out[oid] = a } }
        return (out, r.orphans, r.ops)
    }
    private func text(_ bid: String, _ s: String, _ q: String) -> Anchor {
        let at = find(Scalars(q), in: Scalars(s))!
        return .text(rid: "r-ch03", eid: "e-1", bid: bid, r: at..<(at + q.unicodeScalars.count), q: q, dx: 1, dy: 11)
    }
    private func block(_ bid: String, _ dx: Double = 10, _ dy: Double = 4, fig: FigPoint? = nil, eid: String = "e-1") -> Anchor {
        .block(rid: "r-ch03", eid: eid, bid: bid, dx: dx, dy: dy, fig: fig)
    }

    func testFollowsBidThenLineageThenSource() {
        let old = doc([p("b1", "一"), p("b2", "二"), p("b3", "三", src: ["kocr://b/b/1-0"]), p("b4", "四")])
        let new = doc([p("b9", "新"), p("b8", "三の後継", src: ["kocr://b/b/1-0"]), p("b7", "二の後継", lineage: ["b2"]), p("b1", "一")], eid: "e-2")
        let r = run((1...4).map { AnchoredItem(.stroke("s\($0)"), block("b\($0)"), start: Double($0) * 10, end: Double($0) * 10) }, old, new)
        XCTAssertEqual(r.anchors["s1"], block("b1", eid: "e-2"))
        XCTAssertEqual(r.anchors["s2"], block("b7", eid: "e-2"))
        XCTAssertEqual(r.anchors["s3"], block("b8", eid: "e-2"))
        XCTAssertEqual(r.anchors["s4"], .region(rid: "r-ch03", band: .margin, x: 0, y: 0, eid: "e-2", from: AnchorSource(eid: "e-1", bid: "b4")))
        XCTAssertEqual(r.orphans.map(\.id), [.stroke("s4")])
    }

    func testTextFollowsTheWord() {
        let old = doc([p("b1", text1)])
        func to(_ s: String, bid: String = "b1") -> Anchor? { run([AnchoredItem(.stroke("s"), text("b1", text1, "飽和蒸気圧"))], old, doc([p("b5", "前置き"), p(bid, s)], eid: "e-2")).anchors["s"] }
        func want(_ r: Range<Int>, _ q: String, bid: String = "b1") -> Anchor { .text(rid: "r-ch03", eid: "e-2", bid: bid, r: r, q: q, dx: 1, dy: 11) }
        XCTAssertEqual(to("上限は飽和蒸気圧である。"), want(3..<8, "飽和蒸気圧"))
        XCTAssertEqual(to("上限は飽和蒸気圧である。", bid: "b6"), want(3..<8, "飽和蒸気圧", bid: "b6"), "bid が変わっても、語で探す")
        XCTAssertEqual(to("上限は飽和 蒸気圧である。"), want(3..<9, "飽和 蒸気圧"), "空白を除いて一致")
        XCTAssertEqual(to("上限は飽和蒸汽圧である。"), want(3..<8, "飽和蒸汽圧"), "類似度 0.8")
        guard case .block(_, "e-2", "b1", _, _, nil)? = to("まったく別の文。") else { return XCTFail("語が無ければブロックに付ける") }
        guard case .region(_, .margin, _, _, "e-2", let from)? = to("まったく別の文。", bid: "b6") else { return XCTFail("行き先が無ければ余白置き場") }
        XCTAssertEqual(from, AnchorSource(eid: "e-1", bid: "b1", q: "飽和蒸気圧"))
    }

    func testPinnedFigureReanchorsByDeliveryURI() {
        let uri = "kocr://b0042/fig/f0041-1"
        let old = doc([Block(Meta("b1"), .fig(Fig(ref: FigureRef.pin(uri, sha256: String(repeating: "a", count: 64)), size: .S)))], eid: "e-1")
        let new = doc([Block(Meta("b9"), .fig(Fig(ref: FigureRef.pin(uri, sha256: String(repeating: "b", count: 64)), size: .S)))], eid: "e-2")
        let r = run([AnchoredItem(.stroke("s"), block("b1"), start: 0, end: 1)], old, new)
        XCTAssertEqual(r.anchors["s"], block("b9", eid: "e-2"), "画像実体の固定部を除いて、同じ配送 URI の図に付け直す")
    }

    func testFigureInkKeepsPointingAtTheSamePart() throws {
        func fig(_ size: FigSize, _ eid: String) -> PrintDoc { doc([p("b2", "前"), Block(Meta("b1"), .fig(Fig(ref: "obj:77c1", size: size)))], eid: eid) }
        let old = fig(.S, "e-1"), new = fig(.L, "e-2")
        let ow = lay(old).block("b1")!.figure!, nw = lay(new).block("b1")!.figure!
        let a = block("b1", 0, 0, fig: FigPoint(u: 0.5, v: 0.25, fw: ow.w))
        // 続けて書いた 2 本目は、1 本目との位置関係を保つ
        let r = run([AnchoredItem(.stroke("s1"), a, start: 0, end: 1, bounds: Rect(0, 0, 30, 20)), AnchoredItem(.stroke("s2"), block("b1", ow.w * 0.75, ow.h * 0.5), start: 1.5, end: 2)], old, new)
        XCTAssertEqual(r.anchors["s1"], block("b1", 0, 0, fig: FigPoint(u: 0.5, v: 0.25, fw: ow.w), eid: "e-2"))
        let o = try XCTUnwrap(lay(new).origin(of: r.anchors["s1"]!)), o2 = try XCTUnwrap(lay(new).origin(of: r.anchors["s2"]!))
        XCTAssertEqual(o.scale, nw.w / ow.w)
        XCTAssertEqual(o2.scale, o.scale, accuracy: 1e-9)
        XCTAssertEqual((o2.o.x - nw.x) / nw.w, 0.75, accuracy: 1e-3)
        XCTAssertEqual((o2.o.y - nw.y) / nw.h, 0.5, accuracy: 1e-3)
    }

    func testStrokesWrittenTogetherMoveTogether() {
        // b1 と b2 は新しい版で離れる。続けて書いた 2 本は分かれず、時間か距離が離れたものは別々に動く。
        let old = doc([p("b1", "一"), p("b2", "二"), p("b3", "三")])
        let new = doc([p("b2", "二"), Block(Meta("b9"), .space(h: 200)), p("b1", "一"), p("b3", "三")], eid: "e-2")
        let box = Rect(0, 0, 10, 10)
        func item(_ s: String, _ b: String, _ t: Double, dx: Double = 0) -> AnchoredItem { AnchoredItem(.stroke(s), block(b, dx, 0), start: t, end: t + 0.5, bounds: box) }
        let r = run([item("s1", "b1", 0), item("s2", "b2", 1), item("s3", "b2", 10), item("s4", "b2", 11, dx: 300)], old, new)
        func bid(_ s: String) -> String { if case .block(_, _, let b, _, _, _)? = r.anchors[s] { b } else { "-" } }
        XCTAssertEqual(["s1", "s2", "s3", "s4"].map(bid), ["b1", "b1", "b2", "b2"])
        let l0 = lay(old), l1 = lay(new)
        let d0 = l0.origin(of: block("b2", 0, 0))!.o.y - l0.origin(of: block("b1", 0, 0))!.o.y
        XCTAssertEqual(l1.origin(of: r.anchors["s2"]!)!.o.y - l1.origin(of: r.anchors["s1"]!)!.o.y, d0)
    }

    func testObjectsAndUntouchedAnchors() throws {
        let old = doc([p("b1", "一"), Block(Meta("b2"), .keep(ref: "obj:9d21"))]), new = doc([Block(Meta("b5"), .keep(ref: "obj:9d21"))], eid: "e-2")
        let free = Anchor.region(rid: "r-ch03", band: .free, x: 1, y: 2, eid: nil, from: nil)
        let r = run([AnchoredItem(.object("9d21"), block("b1")), AnchoredItem(.stroke("free"), free), AnchoredItem(.stroke("other"), block("b1", eid: "e-0"))], old, new)
        XCTAssertEqual(r.anchors, ["9d21": block("b5", 0, 0, eid: "e-2")], "keep の位置に置く。前の版に付いていないものは動かさない")
        XCTAssertEqual(String(decoding: try RSJSON.encode(r.ops), as: UTF8.self),
                       #"[{"oid":"9d21","op":"obj.set","set":{"anchor":{"bid":"b5","dx":0,"dy":0,"eid":"e-2","k":"block","rid":"r-ch03"}}}]"#)
    }

    /// 渡した全部に、新しい版で解けるアンカーが付く。順番を変えても同じ結果になる。
    func testNothingIsLostAndOrderDoesNotMatter() throws {
        let old = try all20(); var new = old
        new.eid = "e-2"; new.sections[0].blocks.removeFirst(4); new.sections.swapAt(1, 2)
        var items: [AnchoredItem] = []
        for (n, b) in lay(old).blocks.enumerated() {
            items.append(AnchoredItem(.stroke("s\(n)"), .block(rid: old.rid, eid: old.eid, bid: b.bid, dx: 3, dy: 5, fig: nil), start: Double(n), end: Double(n) + 0.5, bounds: Rect(0, 0, 20, 8)))
            items.append(AnchoredItem(.object("o\(n)"), .block(rid: old.rid, eid: old.eid, bid: b.bid, dx: 0, dy: 0, fig: nil), bounds: Rect(0, 0, 40, 40)))
        }
        let a = run(items, old, new)
        XCTAssertEqual(a.anchors.count, items.count)
        let l = lay(new)
        for (id, x) in a.anchors {
            XCTAssertEqual(x.eid, "e-2", id)
            if case .region(_, let band, _, _, _, let from) = x { XCTAssertEqual(band, .margin); XCTAssertNotNil(from) } else { XCTAssertNotNil(l.origin(of: x), id) }
        }
        XCTAssertFalse(a.orphans.isEmpty)
        let b = run(items.reversed(), old, new)
        XCTAssertEqual(try RSJSON.encode(a.ops), try RSJSON.encode(b.ops))
    }

    func testAnchorJSONMatchesDesign() throws {
        for s in [#"{"band":"free","k":"region","rid":"r-ch03","x":120,"y":40.5}"#,
                  #"{"bid":"b4","dx":120,"dy":64,"eid":"e-1","fw":286,"k":"block","rid":"r-ch03","u":0.42,"v":0.31}"#,
                  #"{"bid":"b12","dx":0,"dy":11,"eid":"e-1","k":"text","q":"飽和蒸気圧","r":[34,39],"rid":"r-ch03"}"#,
                  #"{"bid":"b4","dx":0,"dy":0,"eid":"e-1","k":"block","rid":"r-ch03","u":0.42,"v":0.31}"#,
                  #"{"dx":8,"dy":-6,"k":"object","oid":"9d21"}"#] {
            XCTAssertEqual(String(decoding: try RSJSON.encode(RSJSON.decode(Anchor.self, Data(s.utf8))), as: UTF8.self), s)
        }
    }
}
