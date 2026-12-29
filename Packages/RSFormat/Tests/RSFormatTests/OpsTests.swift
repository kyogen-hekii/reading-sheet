import Foundation
import RSFormat
import Testing

/// すべての種類の op を 1 つずつ。
func oneOfEach(_ w: Writer) -> [Op] {
    let sid = UUID(), oid = UUID()
    return [
        w.op(.sheetSet(path: "title", value: "蒸気圧")),
        w.op(.lapStart(lap: 2, kind: "deepen")),
        w.op(.regionAdd(RegionAdd(rid: region, kind: "chapter", chapterID: "ch03", title: "第3章", order: "a1"))),
        w.op(.regionSet(rid: region, path: "hidden", value: true)),
        w.op(inkAdd(sid, Anchor(.text(rid: region, eid: "e-1", bid: "b2", range: 34..<39, quote: "飽和蒸気圧", dx: 0, dy: 11)), tags: ["akapen"])),
        w.op(.inkDel(sids: [sid])),
        w.op(.inkXform(items: [StrokeTransform(sid: sid, m: Linear2D(0, 1, -1, 0))])),
        w.op(.inkStyle(sids: [sid], color: [1, 0, 0, 1], inkType: "pen")),
        w.op(.inkAnchor(items: [
            StrokeAnchor(sid: sid, anchor: Anchor(.block(rid: region, eid: "e-1", bid: "b4", dx: 120, dy: 64, figure: .init(u: 0.42, v: 0.31, fw: 286)))),
            StrokeAnchor(sid: sid, anchor: Anchor(.region(rid: region, band: .margin, x: 1, y: 2, eid: "e-2"), extra: ["from": ["eid": "e-1", "bid": "b4", "q": ""]])),
        ])),
        w.op(.inkTag(sids: [sid], add: ["akapen-done"], remove: ["akapen"], shape: ["kind": "rect"])),
        w.op(addObject(oid, Anchor(.object(oid: UUID(), dx: 8, dy: -6, figure: nil)), kind: "qa", props: ["q": ["text": "これなんだっけ"]])),
        w.op(.objSet(oid: oid, set: ["props.a.state": "done", "anchor": blockAnchor("e-1").json])),
        w.op(.objDel(oid: oid)),
        w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1")),
        w.op(.edOverride(eid: "e-2", bid: "b4", set: ["size": "L", "dy": 12])),
        w.op(.edInsert(EditionInsert(rid: region, eid: "e-2", iid: "i1", after: "b12", kind: "qa", ref: oid, height: 48))),
        w.op(.edUninsert(rid: region, iid: "i1")),
        w.op(.assetAdd(AssetAdd(sha256: String(repeating: "ab", count: 32), ext: "png", bytes: 183220, mime: "image/png", src: "kocr://b0042/fig/f0041-1"))),
        w.op(.patNominate(PatternNomination(patternID: "pt-20261229-a1b2", rev: 1, rid: region, eid: "e-2", bids: ["b4"], sids: [sid], oids: [oid], bbox: [28, 640, 539, 420]))),
        w.op(.undo(grp: "ipad-3fa1c2d0.20261230T091203-k3x9.g3")),
        w.op(.redo(grp: "ipad-3fa1c2d0.20261230T091203-k3x9.g3")),
        w.op(.pageAdd(pid: "p1", fields: ["after": .null, "kind": "pdf", "src_index": 0])),
        w.op(.pageMove(pid: "p1", fields: ["order": "a1"])),
        w.op(.pageDel(pid: "p1")),
        w.op(.pageSet(pid: "p1", path: "template", value: "grid")),
        w.op(.flow(name: "flow.step", payload: ["run": "fr-1-lap-k3x9", "sid": "L1", "key": "once", "state": "done", "by": "app"])),
    ]
}

@Suite struct OpsTests {
    /// DESIGN.md §4.5 の例そのもの（省略記号の部分だけ、正しい UUID などに直した）。
    static let designInk = #"{"v":1,"id":"ipad-3fa1c2d0.20261230T091203-k3x9.58","hlc":"2026-12-30T00:15:42.020Z~0000~ipad-3fa1c2d0","grp":"ipad-3fa1c2d0.20261230T091203-k3x9.g22","lap":1,"op":"ink.add","sid":"0b6c0000-0000-4000-8000-000000000001","chunk":"ink/ipad-3fa1c2d0/20261230T091203-k3x9.inkc","rid":"r-ch03","anchor":{"k":"text","rid":"r-ch03","eid":"e-20261231-101530-ch03-q7m2","bid":"b2","r":[34,39],"q":"飽和蒸気圧","dx":0.0,"dy":11.0},"tags":[]}"#
    static let designAsk = #"{"v":1,"id":"ipad-3fa1c2d0.20261230T091203-k3x9.59","hlc":"2026-12-30T00:16:05.441Z~0000~ipad-3fa1c2d0","grp":"ipad-3fa1c2d0.20261230T091203-k3x9.g23","lap":1,"op":"obj.add","oid":"9d210000-0000-4000-8000-000000000001","kind":"qa","rid":"r-ch03","anchor":{"k":"region","rid":"r-ch03","x":28,"y":640},"size":[539,0],"z":"a1","props":{"q":{"text":"これなんだっけ"},"a":{"state":"streaming","xid":"x-7Q2M"},"targets":[{"kind":"figure","ref":"kocr://b0042/fig/f0041-1"}],"vis":"shown","locked":false}}"#

    @Test func 設計書の例を読んで書き戻す() throws {
        let ops = try Ops.decode(Data((Self.designInk + "\n" + Self.designAsk + "\n").utf8))
        #expect(ops.count == 2)
        guard case .inkAdd(let ink) = ops[0].body else { Issue.record("ink.add ではない"); return }
        #expect(ink.anchor.target == .text(rid: "r-ch03", eid: "e-20261231-101530-ch03-q7m2", bid: "b2", range: 34..<39, quote: "飽和蒸気圧", dx: 0, dy: 11))
        // キーの並びまで同じ行になる
        #expect(String(decoding: try ops[0].line(), as: UTF8.self) == Self.designInk)
        #expect(ops[1].json == (try json(Self.designAsk)))
    }

    @Test func 全種類のopが往復する() throws {
        let ops = oneOfEach(Writer())
        #expect(try Ops.decode(Ops.encode(ops)) == ops)
        #expect(ops.allSatisfy { Schema.validate($0.json, kind: .op).isEmpty })
        // §4.5 の表の op が、すべて「知っている op」になっている
        #expect(Set(ops.map(\.body.name)).count == 26)
    }

    @Test func undoのgrpは対象のグループを指す() throws {
        let op = Writer().op(.undo(grp: "ipad-1.s.g3"))
        #expect(op.grp == nil)
        #expect(op.json["grp"]?.stringValue == "ipad-1.s.g3")
    }

    @Test func 未知のopは元のバイト列のまま書き戻す() throws {
        let line = #"{"v":1, "id":"x.s.1","hlc":"2026-12-30T00:15:42.020Z~0000~x","op":"ink.sparkle","n":1.50,"u":"\u3042"}"#
        let ops = try Ops.decode(Data((line + "\n").utf8))
        #expect(ops[0].body.name == "ink.sparkle")
        #expect(!ops[0].isApplicable)
        #expect(try Ops.encode(ops) == Data((line + "\n").utf8))
        #expect(Replay.apply(SheetState(), ops).isReadOnly)
        #expect(!Replay.apply(SheetState(), oneOfEach(Writer())).isReadOnly)
    }

    @Test func 新しい大版のopは解釈せずに保つ() throws {
        let line = Self.designInk.replacingOccurrences(of: #""v":1"#, with: #""v":2"#)
        let op = try Op(line: Data(line.utf8))
        guard case .unknown(let name, _) = op.body else { Issue.record("解釈してしまった"); return }
        #expect(name == "ink.add")
    }

    @Test func 知っているopの未知のフィールドを保つ() throws {
        let line = Self.designInk.replacingOccurrences(of: #""tags":[]"#, with: #""tags":[],"pressure_curve":"soft""#)
        let op = try Op(line: Data(line.utf8))
        #expect(op.extra == ["pressure_curve": "soft"])
        #expect(String(decoding: try op.line(), as: UTF8.self) == line)
    }

    @Test func 壊れた中身のopは反映せずに保つ() throws {
        let line = Self.designInk.replacingOccurrences(of: #""sid":"0b6c0000-0000-4000-8000-000000000001","#, with: "")
        let segment = Ops.read(Data((line + "\n").utf8))
        #expect(segment.issues.isEmpty)
        let state = Replay.apply(SheetState(), segment.ops)
        #expect(state.strokeIDs.isEmpty && state.invalidOps.count == 1 && !state.isReadOnly)
        #expect(try Ops.encode(segment.ops) == Data((line + "\n").utf8))
    }

    @Test func どこで切れても書きかけの行だけを読み飛ばす() throws {
        let first = Data((Self.designInk + "\n").utf8), second = Data((Self.designAsk + "\n").utf8)
        for cut in stride(from: 1, to: second.count - 1, by: 7) {
            let segment = Ops.read(first + second.prefix(cut))
            #expect(segment.ops.count == 1 && segment.hasTruncatedTail && segment.issues.isEmpty)
            #expect(segment.validLength == first.count)
        }
        // 改行だけが無い場合は、行そのものは完全なので読む。
        let noNewline = Ops.read(first + second.dropLast())
        #expect(noNewline.ops.count == 2 && noNewline.endsWithoutNewline && !noNewline.hasTruncatedTail)
    }

    @Test func 途中の壊れた行は知らせる() throws {
        let data = Data((Self.designInk + "\n{broken\n" + Self.designAsk + "\n").utf8)
        #expect(throws: OpsSegment.Issue.self) { try Ops.decode(data) }
        let segment = Ops.read(data)
        #expect(segment.ops.count == 2 && segment.issues.map(\.line) == [2] && segment.lines == 3)
    }

    @Test func スライスしたDataも読める() throws {
        let data = Data(("xx" + Self.designInk + "\n").utf8).dropFirst(2)
        #expect(try Ops.decode(data).count == 1)
    }
}
