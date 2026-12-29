import Foundation
import RSFormat
import Testing

/// 何をどの順で呼んだかを記録し、決めた回数目の書き込みを途中で失敗させるファイル。
private final class RecordingFile: AppendFile {
    struct Failure: Error {}
    let name: String
    var data = Data()
    var log: Log
    var failNextAppend = false
    var failNextSync = false
    final class Log { var calls: [String] = [] }
    init(_ name: String, _ log: Log) { self.name = name; self.log = log }
    func length() throws -> UInt64 { UInt64(data.count) }
    func append(_ new: Data) throws {
        log.calls.append(name + ".append")
        if failNextAppend { failNextAppend = false; data += new.prefix(new.count / 2); throw Failure() }
        data += new
    }
    func synchronize() throws {
        log.calls.append(name + ".sync")
        if failNextSync { failNextSync = false; throw Failure() }
    }
    func truncate(to length: UInt64) throws {
        log.calls.append(name + ".truncate")
        data = data.prefix(Int(length))
    }
}

@Suite struct SegmentWriterTests {
    private func make() -> (SegmentWriter, ops: RecordingFile, ink: RecordingFile, log: RecordingFile.Log) {
        let log = RecordingFile.Log()
        let ops = RecordingFile("ops", log), ink = RecordingFile("ink", log)
        let header = InkHeader(device: "ipad-1", session: "s1", created: "2026-12-30T09:12:03+09:00")
        return (SegmentWriter(header: header, ops: { ops }, ink: { ink }), ops, ink, log)
    }

    /// §4.20: 必ず「inkc に追記して fsync → 成功したら ops に追記して fsync」
    @Test func インクを同期してからopを書く() throws {
        let (writer, ops, ink, log) = make()
        let w = Writer(), stroke = sampleStroke()
        try writer.append(ops: [w.op(inkAdd(stroke.sid, freeAnchor()))], strokes: [stroke])
        #expect(log.calls == ["ink.append", "ink.sync", "ops.append", "ops.sync"])
        try writer.append(ops: [w.op(.objDel(oid: UUID()))])
        #expect(log.calls.suffix(2) == ["ops.append", "ops.sync"])
        #expect(try Ops.decode(ops.data).count == 2 && Ink.read(ink.data).header != nil && Ink.decode(ink.data) == [stroke])
    }

    @Test func インクが書けなければopは書かない() throws {
        let (writer, ops, ink, _) = make()
        let w = Writer(), stroke = sampleStroke()
        let op = w.op(inkAdd(stroke.sid, freeAnchor()))
        ink.failNextAppend = true
        #expect(throws: RecordingFile.Failure.self) { try writer.append(ops: [op], strokes: [stroke]) }
        #expect(ops.data.isEmpty)
        // やり直すと、書きかけを切り落としてから書く
        try writer.append(ops: [op], strokes: [stroke])
        #expect(try Ink.decode(ink.data) == [stroke] && Ops.decode(ops.data) == [op])
        #expect(Ink.read(ink.data).header != nil)
    }

    @Test func opが書けなくてもやり直せば重ならない() throws {
        let (writer, ops, ink, _) = make()
        let w = Writer(), a = sampleStroke(), b = sampleStroke()
        try writer.append(ops: [w.op(inkAdd(a.sid, freeAnchor()))], strokes: [a])
        let op = w.op(inkAdd(b.sid, freeAnchor()))
        for failure in [\RecordingFile.failNextAppend, \.failNextSync] {
            ops[keyPath: failure] = true
            #expect(throws: RecordingFile.Failure.self) { try writer.append(ops: [op], strokes: [b]) }
        }
        try writer.append(ops: [op], strokes: [b])
        #expect(try Ops.decode(ops.data).count == 2)
        #expect(Set(try Ink.decode(ink.data).map(\.sid)) == [a.sid, b.sid])
    }

    @Test func 検査に通らないストロークは何も書かない() throws {
        let (writer, _, _, log) = make()
        var bad = sampleStroke()
        bad.x[0] = 5
        #expect(throws: InkError.self) { try writer.append(ops: [], strokes: [bad]) }
        #expect(log.calls.isEmpty)
    }
}

@Suite struct SheetPackageTests {
    let root: URL
    let package: SheetPackage
    init() throws {
        root = try temporaryDirectory()
        package = try SheetPackage.ensure(
            at: root.appending(path: SheetPackage.directoryName(title: "蒸気圧: 入門", bookID: "b0042")),
            manifest: SheetManifest(bookID: "b0042", title: "蒸気圧: 入門", device: "ipad-3fa1c2d0"))
    }

    @Test func 作成は冪等で最初の内容が残る() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let again = try SheetPackage.ensure(at: package.url, manifest: SheetManifest(bookID: "b0042", title: "別", device: "ipad-9"))
        #expect(again.manifest == package.manifest && again.manifest.title == "蒸気圧: 入門")
        #expect(package.manifest.sheetID == RSID.sheet(bookID: "b0042"))
        #expect(Schema.validate(package.manifest.json, kind: .sheet).isEmpty)
        #expect(throws: PackageError.notASheet) { try SheetPackage(opening: root) }
    }

    @Test func フォルダ名はWindowsで使える() {
        #expect(SheetPackage.directoryName(title: #"a<b>c:"/\|?*d"#, bookID: "b1") == "a_b_c_______d [b1].sheet")
        #expect(SheetPackage.directoryName(title: "末尾. . ", bookID: "b1") == "末尾 [b1].sheet")
        #expect(SheetPackage.directoryName(title: String(repeating: "あ", count: 200), bookID: "b1").count == 80 + 11)
        #expect(SheetPackage.directoryName(title: "con", bookID: "b1") == "_con [b1].sheet")
        #expect(SheetPackage.directoryName(title: "", bookID: "b1") == "_ [b1].sheet")
    }

    @Test func 書いて閉じて開き直すと同じ状態になる() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let w = Writer(), strokes = (0..<20).map { _ in sampleStroke() }
        let ops = strokes.map { w.op(inkAdd($0.sid, freeAnchor())) }
        let writer = SegmentWriter(package: package.url, device: w.author.device, session: w.author.session)
        for i in stride(from: 0, to: 20, by: 5) { try writer.append(ops: Array(ops[i..<(i + 5)]), strokes: Array(strokes[i..<(i + 5)])) }

        let loaded = try SheetPackage(opening: package.url).loadOps()
        #expect(loaded.ops == ops && loaded.issues.isEmpty)
        #expect(loaded.positions == ["ipad-3fa1c2d0/20261230T091203-k3x9": .init(lines: 20, groupMax: 20)])
        let state = Replay.apply(SheetState(), loaded.ops)
        let ink = try package.loadInk(for: state.strokes)
        #expect(ink.waiting.isEmpty && Set(ink.records.keys) == Set(strokes.map(\.sid)))
    }

    /// F-15: 位置の番号ではなく `sid` で引く。chunk は手がかりでしかない。
    @Test func 実体はsidで引き別のinkcにあっても見つける() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let w = Writer(), here = sampleStroke(), moved = sampleStroke(), late = sampleStroke()
        // moved は、chunk が示すのとは違うセグメントに入っている（退避箱から移したときなど）
        try SegmentWriter(package: package.url, device: w.author.device, session: w.author.session)
            .append(ops: [here, moved, late].map { w.op(inkAdd($0.sid, freeAnchor())) }, strokes: [here])
        try SegmentWriter(package: package.url, device: "ipad-3fa1c2d0", session: "20270101T000000-zzzz").append(ops: [], strokes: [sampleStroke(), moved])
        let state = Replay.apply(SheetState(), try package.loadOps().ops)
        let ink = try package.loadInk(for: state.strokes)
        #expect(ink.records == [here.sid: here, moved.sid: moved])
        // ops だけが先に届いたものは「待ち」。消えたとはみなさない。
        #expect(ink.waiting == [late.sid] && state.strokeIDs.contains(late.sid))
    }

    @Test func 競合コピーと書きかけの末尾があっても重ならない() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let w = Writer(), s = sampleStroke()
        try SegmentWriter(package: package.url, device: w.author.device, session: w.author.session)
            .append(ops: [w.op(inkAdd(s.sid, freeAnchor())), w.op(.objDel(oid: UUID()))], strokes: [s])
        let file = package.url.appending(path: "ops/ipad-3fa1c2d0/20261230T091203-k3x9.jsonl")
        let copy = package.url.appending(path: "ops/ipad-3fa1c2d0/20261230T091203-k3x9 2.jsonl")
        let extra = w.op(.sheetSet(path: "title", value: "新"))
        try (Data(contentsOf: file) + Ops.encode([extra]) + Data("{\"v\":1,".utf8)).write(to: copy)
        let loaded = try package.loadOps()
        #expect(loaded.ops.count == 3 && loaded.issues.isEmpty)
        #expect(Replay.apply(SheetState(), loaded.ops).fields["title"] == "新")
    }

    private func edition(_ eid: String, text: String = "限界") -> Edition {
        let meta = EditionMeta(
            eid: eid, rid: region, sheetID: package.manifest.sheetID, createdAt: "2027-01-02T10:15:30+09:00", lap: 2, lapKind: "deepen",
            parent: nil, reason: .typeset, details: ["stats": ["chars": 3820]])
        return Edition(meta: meta, print: [
            "format": "rs-print/1", "eid": .string(eid), "rid": .string(region), "chapter_id": "ch03",
            "sections": [["sid": "s1", "blocks": [["bid": "b1", "k": "p", "smd": .string(text)]]]], "unused": [],
        ])
    }

    @Test func 版は不変() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = edition("e-20270102-101530-ch03-q7m2")
        #expect(try package.writeEdition(first) == first.meta.eid)
        #expect(try package.edition(first.meta.eid) == first)
        // 同じ中身ならやり直せる。違う中身では書き換えない。
        try package.writeEdition(first)
        #expect(throws: PackageError.editionExists(first.meta.eid)) { try package.writeEdition(edition(first.meta.eid, text: "別")) }
        #expect(try package.edition(first.meta.eid) == first)
        try package.writeEdition(edition("e-20270103-090000-ch03-aaaa"))
        #expect(package.editionIDs() == ["e-20270103-090000-ch03-aaaa", first.meta.eid])
        #expect(throws: PackageError.editionMissing("e-無い".filter(\.isASCII))) { try package.edition("e-") }
    }

    @Test func おかしな版は書かせない() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["../../x", ".hidden", "a/b", "", "a\\b"] {
            #expect(throws: PackageError.unsafeName(name)) { try package.writeEdition(edition(name)) }
            #expect(throws: PackageError.unsafeName(name)) { try package.edition(name) }
        }
        var mismatched = edition("e-1")
        mismatched.print = edition("e-2").print
        #expect(throws: PackageError.self) { try package.writeEdition(mismatched) }
        #expect(package.editionIDs().isEmpty)
    }

    /// 復元は版のファイルを作らないので、edition.json の `reason` には現れない（§4.9）。
    @Test func 版の作り方の列挙() throws {
        for reason in ["typeset", "akapen", "pattern_apply", "manual"] {
            var o = edition("e-1").meta.json.objectValue!
            o["reason"] = .string(reason)
            #expect(try EditionMeta(json: .object(o)).reason.rawValue == reason)
        }
        for reason in ["restore", "first", "reharvest"] {
            var o = edition("e-1").meta.json.objectValue!
            o["reason"] = .string(reason)
            #expect(throws: FieldError.self) { try EditionMeta(json: .object(o)) }
        }
    }
}

@Suite struct PerformanceTests {
    /// P31 の量（10 万 op）。合否の時間は端末（A15）で測るもので、ここでは計算量が崩れていないかだけを見る。
    @Test func 十万opの再生() throws {
        let w = Writer()
        var ops: [Op] = []
        ops.reserveCapacity(100_000)
        let sids = (0..<70_000).map { _ in UUID() }
        for sid in sids { ops.append(w.op(inkAdd(sid, blockAnchor("e-1", dx: 1.5)))) }
        for i in 0..<20_000 { ops.append(w.op(.inkAnchor(items: [.init(sid: sids[i], anchor: blockAnchor("e-2", dx: 2.5))]))) }
        for i in 0..<10_000 { ops.append(w.op(.inkDel(sids: [sids[i * 3]]))) }
        let data = try Ops.encode(ops)

        let clock = ContinuousClock()
        var decoded: [Op] = [], state = SheetState()
        let reading = try clock.measure { decoded = try Ops.decode(data) }
        let replaying = clock.measure { state = Replay.apply(SheetState(), decoded) }
        #expect(state.strokeIDs.count == 60_000)
        let target = decoded.last { $0.body.name == "ink.del" }!.grp!
        let undoing = clock.measure { state.merge(w.op(.undo(grp: target))) }
        #expect(state.strokeIDs.count == 60_001)
        print("10 万 op: 復号 \(reading)（\(data.count / 1_000_000) MB）、再生 \(replaying)、undo \(undoing)")
        #expect(reading + replaying < .seconds(60))
    }
}
