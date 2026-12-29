import Foundation
import RSFormat
import Testing

@testable import RSStore

/// 層 1（ジャーナル）: 追記の原子性（§4.20）。
@Suite(.timeLimit(.minutes(1))) struct JournalTests {
    @Test func 書いたものは半秒でジャーナルに入りVaultには触らない() throws {
        let w = try World(), (store, sheet) = try w.start()
        let sid = try sheet.draw()
        #expect(sheet.sids == [sid])
        #expect(files(w.journal(store), "jsonl").isEmpty)
        w.wait(500)
        #expect(try ops(w.journal(store)) == sheet.state.compactedOps())
        #expect(try inkIDs(w.journal(store)) == [sid])
        #expect(try ops(w.package).isEmpty && inkIDs(w.package).isEmpty)
        #expect(try store.transfer().status.pendingBytes > 0)
    }

    @Test(arguments: [("jsonl", Faults.Kind.partial), ("jsonl", .sync), ("inkc", .partial), ("inkc", .sync)])
    func 追記に失敗しても中身は残りやり直しで一度だけ入る(_ suffix: String, _ kind: Faults.Kind) throws {
        let w = try World(), (store, sheet) = try w.start()
        let first = try sheet.draw()
        w.wait(500)
        w.faults.fail(kind, suffix)
        let second = try sheet.draw()
        #expect(throws: Broken.self) { try sheet.flush() }
        // 失敗した分は、まだ書けていない。画面には出ていて、前に書いた分も無事。
        #expect(sheet.sids == [first, second])
        #expect(sheet.loadInk(sheet.state.strokes).records.count == 2)
        #expect(Set(try ops(w.journal(store)).map(\.id)).isSuperset(of: [sheet.state.compactedOps()[0].id]))
        #expect(sheet.activeLengths.filter { $0.value > 0 }.count == 2)

        let third = try sheet.draw()
        w.wait(500)
        let written = try ops(w.journal(store))
        #expect(written.count == 3 && Set(written.map(\.id)).count == 3)
        #expect(try inkIDs(w.journal(store)) == [first, second, third])
        for file in files(w.journal(store), "jsonl") {
            let segment = Ops.read(try Data(contentsOf: file))
            #expect(segment.issues.isEmpty && !segment.hasTruncatedTail)
        }
        for file in files(w.journal(store), "inkc") { #expect(Ink.read(try Data(contentsOf: file)).validLength == Files.size(file)) }
    }

    @Test func 切り詰めにも失敗したら次の回まで待つ() throws {
        let w = try World(), (store, sheet) = try w.start()
        w.faults.fail(.partial, "jsonl")
        w.faults.fail(.truncate, "jsonl")
        try sheet.draw()
        w.wait(1000)
        #expect(try ops(w.journal(store)).isEmpty)
        w.wait(500)
        #expect(try ops(w.journal(store)).count == 1)
    }

    /// 書いている途中のどのバイトで落ちても、前の op は残り、次の起動でそのまま続けられる。
    @Test func どこで落ちても前に書いた分は残る() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        try sheet.flush()
        let file = files(w.journal(store), "jsonl")[0], kept = try Data(contentsOf: file)
        try sheet.draw()
        try sheet.flush()
        let whole = try Data(contentsOf: file)
        for cut in kept.count...whole.count {
            try whole.prefix(cut).write(to: file)
            let loader = LogLoader(device: ipad, journal: w.journal(store), vault: nil, coordinator: w.coordinator, timeout: 1)
            let loaded = try loader.full()
            #expect(loaded.view.state.strokes.count == (cut >= whole.count - 1 ? 2 : 1), "改行だけが欠けた行は、書き終えた op として読む")
            #expect(loaded.issues.isEmpty)
        }

        try whole.prefix(whole.count - 10).write(to: file)
        let (again, next) = try w.start()
        #expect(next.sids.count == 1)
        try next.draw()
        w.settle()
        // 新しい起動は新しいセグメントに書く。書きかけの末尾は Vault に移らない。
        #expect(files(w.journal(again), "jsonl").count == 2)
        #expect(try ops(w.package).count == 2)
        #expect(try Data(contentsOf: w.package.appending(path: "ops/\(ipad)/" + file.lastPathComponent)) == kept)
    }

    @Test func インクだけ書けて落ちても害は無い() throws {
        let w = try World(), (_, sheet) = try w.start()
        let kept = try sheet.draw()
        try sheet.flush()
        w.faults.fail(.partial, "jsonl")
        try sheet.draw()
        #expect(throws: Broken.self) { try sheet.flush() }
        let (store, next) = try w.start()
        #expect(next.sids == [kept])
        #expect(try inkIDs(w.journal(store)).count == 2)
        #expect(next.loadInk(next.state.strokes).records.keys.map { $0 } == [kept])
    }

    @Test func 書けない形のものは積まない() throws {
        let w = try World(), (store, sheet) = try w.start()
        let sid = UUID()
        var bad = stroke(sid)
        bad.x[2] = .nan
        #expect(throws: (any Error).self) { try sheet.perform([inkAdd(sid)], strokes: [bad]) }
        let broken = InkAdd(sid: sid, chunk: "", rid: region, anchor: freeAnchor(.infinity, 0))
        #expect(throws: (any Error).self) { try sheet.perform([.inkAdd(broken)]) }
        let good = try sheet.draw()
        w.wait(500)
        #expect(sheet.sids == [good])
        #expect(try ops(w.journal(store)).count == 1)
    }

    @Test func 上限を超えたら両方のファイルを区切る() throws {
        let w = try World()
        w.tuning.segmentLimit = 3_000
        let (store, sheet) = try w.start()
        // 区切る前に作った op を、区切った後に積む。
        let late = UUID(), waiting = sheet.stamp([inkAdd(late)])
        for _ in 0..<40 {
            try sheet.draw()
            w.wait(500)
        }
        try sheet.append(waiting, [stroke(late)])
        w.wait(500)
        let logs = files(w.journal(store), "jsonl"), inks = files(w.journal(store), "inkc")
        #expect(logs.count > 2 && logs.count == inks.count)
        for file in logs + inks { #expect(Files.size(file)! < 5_000) }
        for file in logs { #expect(Ops.read(try Data(contentsOf: file)).ops.allSatisfy { ScopedID($0.id)?.session == file.deletingPathExtension().lastPathComponent }) }
        for file in inks { #expect(Ink.read(try Data(contentsOf: file)).validLength == Files.size(file)) }
        #expect(sheet.loadInk(sheet.state.strokes).waiting.isEmpty)
        // `chunk` は、実体の入っているファイルを指す。
        for s in sheet.state.strokes { #expect(try inkIDs(w.journal(store)).contains(s.sid) && Files.exists(w.journal(store).appending(path: s.chunk))) }

        let before = canon(sheet.state)
        let (_, next) = try w.start()
        #expect(canon(next.state) == before)
        #expect(next.isHistoryComplete)
    }

    @Test func 閉じると残りを書き以後は書けない() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        try store.close(sheet)
        #expect(try ops(w.journal(store)).count == 1)
        #expect(throws: StoreError.closed) { try sheet.draw() }
        #expect(throws: StoreError.closed) { try sheet.writeAsset(Data([1]), ext: "png") }
        let again = try store.openSheet(sheet.ref)
        #expect(again !== sheet && again.sids.count == 1)
    }

    @Test func 書けなければ閉じずに残す() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.faults.fail(.sync, "jsonl")
        #expect(throws: Broken.self) { try store.close(sheet) }
        #expect(try store.openSheet(sheet.ref) === sheet)
        try sheet.draw()
        try store.close(sheet)
        #expect(try ops(w.journal(store)).count == 2)
    }

    @Test func 二か所で開いたシートは両方が閉じるまで書ける() throws {
        let w = try World(), (store, sheet) = try w.start()
        #expect(try store.openSheet(sheet.ref) === sheet)
        try sheet.draw()
        try store.close(sheet)
        #expect(try ops(w.journal(store)).count == 1)
        try sheet.draw()
        try store.close(sheet)
        #expect(throws: StoreError.closed) { try sheet.draw() }
        try store.close(sheet)
        #expect(store.openedSheet(w.sheetID) == nil && store.hasSheet(w.sheetID) && !store.hasSheet(UUID()))
    }

    @Test func 別の書き手のopは積めない() throws {
        let w = try World(), (_, sheet) = try w.start()
        let foreign = Writer().op(addText(UUID()))
        #expect(throws: StoreError.foreignOp(foreign.id)) { try sheet.append([foreign]) }
    }

    @Test func 知らないopを含むシートは読み取り専用() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        var line = try JSONValue(parsing: Writer().op(addText(UUID())).line()).objectValue!
        line["op"] = "ink.sparkle"
        try w.deliver([try Op(json: .object(line))])
        let plan = try sheet.refresh()
        if let plan { sheet.applyMerge(plan) }
        #expect(sheet.isReadOnly)
        #expect(throws: StoreError.readOnly) { try sheet.draw() }
    }

    @Test func 版とアセットと交換ログもまずジャーナルに入る() throws {
        let w = try World(), (store, sheet) = try w.start()
        let png = Data((0..<100).map { UInt8($0) })
        let hash = try sheet.writeAsset(png, ext: "png")
        #expect(try sheet.writeAsset(png, ext: "png") == hash)
        #expect(sheet.assetURL(hash, ext: "png")?.path.hasPrefix(w.journal(store).path) == true)
        #expect(throws: StoreError.self) { try sheet.writeAsset(png, ext: "../x") }
        let edition = sampleEdition("e-20261230-101530-ch03-q7m2", sheet.ref.sheetID)
        try sheet.writeEdition(edition)
        try sheet.appendExchange(["model": "m", "usd": 0.01])
        try sheet.appendExchange(["model": "m", "usd": 0.02])
        w.settle()
        #expect(try Data(contentsOf: w.package.appending(path: "assets/\(hash).png")) == png)
        #expect(try SheetPackage(opening: w.package).edition(edition.meta.eid) == edition)
        #expect(try String(contentsOf: files(w.package.appending(path: "llm"), "jsonl")[0], encoding: .utf8).split(separator: "\n").count == 2)
        // 版は不変。ジャーナルから消えた後も、書き換えられない。
        Files.remove(w.journal(store).appending(path: "editions"))
        var changed = edition
        changed.meta.parent = "e-x"
        #expect(throws: PackageError.editionExists(edition.meta.eid)) { try sheet.writeEdition(changed) }
        #expect(try sheet.edition(edition.meta.eid) == edition)
        #expect(sheet.editionIDs() == [edition.meta.eid])
        #expect(throws: StoreError.missingEdition("e-1")) { try sheet.edition("e-1") }
    }
}

func sampleEdition(_ eid: String, _ sheetID: UUID, rid: String = region) -> Edition {
    let meta = EditionMeta(
        eid: eid, rid: rid, sheetID: sheetID, createdAt: "2026-12-30T10:15:30.000+09:00", lap: 1, lapKind: "pass", parent: nil, reason: .typeset)
    return Edition(meta: meta, print: ["format": "rs-print/1", "eid": .string(eid), "rid": .string(rid), "sections": []])
}
