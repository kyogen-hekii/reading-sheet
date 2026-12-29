import XCTest
@testable import RKTypeset

final class WireTests: XCTestCase {
    func testFixtureCoversAll20Kinds() throws {
        var kinds = Set<String>()
        for n in try all20().nodes { kinds.insert(n.kind) }
        XCTAssertTrue(Set(Content.kinds).isSubset(of: kinds), "\(Set(Content.kinds).subtracting(kinds))")
        XCTAssertEqual(Content.kinds.count, 20)
    }

    func testUnflattenMatchesHandWrittenPrint() throws {
        let d = try unflatten(all20Wire(), eid: "e-20270102-101530-ch03-q7m2", rid: "r-ch03", chapterID: "ch03", patternRevs: patternRevs)
        XCTAssertEqual(d, try all20())
    }

    func testUnflattenOfFlattenIsIdentity() throws {
        let d = try all20()
        XCTAssertEqual(try unflatten(flatten(d), eid: d.eid, rid: d.rid, chapterID: d.chapterID, patternRevs: patternRevs), d)
    }

    func testJSONRoundTrip() throws {
        let d = try all20()
        XCTAssertEqual(try RSJSON.decode(PrintDoc.self, RSJSON.encode(d)), d)
        let w = try all20Wire()
        XCTAssertEqual(try RSJSON.decode(WireDoc.self, RSJSON.encode(w)), w)
    }

    func testNullsAreWrittenInWire() throws {
        let s = String(decoding: try RSJSON.encode(WireBlock(bid: "b1", sid: "s1", k: "p", smd: "x")), as: UTF8.self)
        XCTAssertTrue(s.contains("\"parent\":null") && s.contains("\"slot\":null"), s)
    }

    /// 1 か所ずつ壊して、狙った問題だけが挙がることを確かめる。
    func testBrokenWire() throws {
        func codes(_ blocks: [WireBlock], sections: [WireSection] = [WireSection(sid: "s1")]) -> [String] {
            do { _ = try unflatten(WireDoc(sections: sections, blocks: blocks), eid: "e", rid: "r", chapterID: nil, patternRevs: [:]); return [] }
            catch { return ((error as? UnflattenError)?.issues ?? []).map(\.code) }
        }
        func b(_ bid: String, _ k: String, _ smd: String = "", _ attrs: [WireAttr] = [], parent: String? = nil, slot: String? = nil, sid: String = "s1", src: [String] = []) -> WireBlock {
            WireBlock(bid: bid, sid: sid, parent: parent, slot: slot, k: k, smd: smd, attrs: attrs, src: src)
        }
        let list = b("b1", "list")
        XCTAssertEqual(codes([b("b1", "p", "a")]), [])
        XCTAssertEqual(codes([b("b1", "p", "a"), b("b1", "p", "b")]), ["bid.duplicate"])
        XCTAssertEqual(codes([b("x1", "p", "a")]), ["bid.format"])
        XCTAssertEqual(codes([b("b1", "poem", "a")]), ["k"])
        XCTAssertEqual(codes([b("b1", "p", "a", sid: "s9")]), ["sid.unknown"])
        XCTAssertEqual(codes([b("b1", "part", "a")]), ["part"])
        XCTAssertEqual(codes([b("b1", "p", "a", slot: "items.0")]), ["slot"])
        XCTAssertEqual(codes([b("b1", "p", "a", parent: "b2", slot: "items.0"), b("b2", "p", "b")]), ["parent"])
        XCTAssertEqual(codes([list, b("b2", "part", "a", parent: "b1", slot: "items.1")]), ["slot.index"])
        XCTAssertEqual(codes([list, b("b2", "part", "a", parent: "b1", slot: "rows.0"), b("b3", "part", "a", parent: "b1", slot: "items.0")]), ["slot"])
        XCTAssertEqual(codes([list, b("b2", "part", "a", parent: "b1", slot: "items.x"), b("b3", "part", "a", parent: "b1", slot: "items.0")]), ["slot"])
        XCTAssertEqual(codes([list, b("b2", "p", "a", parent: "b1", slot: "items.0"), b("b3", "part", "a", parent: "b1", slot: "items.0")]), ["slot.kind"])
        XCTAssertEqual(codes([list]), ["slot.missing"])
        XCTAssertEqual(codes([b("b1", "ref", "", [WireAttr("label", "参考")]), b("b2", "title", "a", parent: "b1", slot: "blocks")]), ["slot.kind"])
        XCTAssertEqual(codes([b("b1", "lead", "a")]), ["attr.missing"])
        XCTAssertEqual(codes([b("b1", "lead", "a", [WireAttr("sym", "→")])]), ["attr.value"])
        XCTAssertEqual(codes([b("b1", "p", "a", [WireAttr("size", "S")])]), ["attr.key"])
        XCTAssertEqual(codes([b("b1", "callout", "a", [WireAttr("label", "")])]), ["attr.empty"])
        XCTAssertEqual(codes([b("b1", "space", "", [WireAttr("h", "4e1")])]), ["attr.value"])
        XCTAssertEqual(codes([b("b1", "space", "", [WireAttr("h", "40"), WireAttr("h", "50")])]), ["attr.repeat"])
        XCTAssertEqual(codes([b("b1", "space", "あ", [WireAttr("h", "40")])]), ["smd"])
        XCTAssertEqual(codes([b("b1", "formula", "", [WireAttr("tex", "$x$")])]), ["attr.value"])
        XCTAssertEqual(codes([b("b1", "title", "a", [WireAttr("quote", "true")], src: ["kocr://b/b/1-0"])]), ["quote"])
        XCTAssertEqual(codes([b("b1", "p", "a", [WireAttr("quote", "true")])]), ["quote.src"])
        XCTAssertEqual(codes([b("b1", "p", "a")], sections: [WireSection(sid: "s1", patternRef: "pt-x")]), ["pattern.unknown"])
        XCTAssertEqual(codes([b("b1", "p", "a")], sections: [WireSection(sid: "s1", headNum: "1")]), ["head"])

        let cols = [b("b1", "figtable"), b("b2", "part", "小", parent: "b1", slot: "cols.0"), b("b3", "part", "大", parent: "b1", slot: "cols.1")]
        XCTAssertEqual(codes(cols + [b("b4", "part", "量", [WireAttr("cell", "1")], parent: "b1", slot: "rows.0")]), ["figtable.cells"])
        XCTAssertEqual(codes(cols + [b("b4", "part", "量", [WireAttr("cell", "1"), WireAttr("cell", ""), WireAttr("rel", "<"), WireAttr("rel", "<")], parent: "b1", slot: "rows.0")]), ["figtable.rel"])

        // 親をたどって 4 段まで
        func nest(_ n: Int) -> [WireBlock] {
            (1...n).map { b("b\($0)", "ref", "", [WireAttr("label", "参考")], parent: $0 == 1 ? nil : "b\($0 - 1)", slot: $0 == 1 ? nil : "blocks") }
        }
        XCTAssertEqual(codes(nest(5)), [])
        XCTAssertEqual(codes(nest(6)), ["depth"])
    }
}
