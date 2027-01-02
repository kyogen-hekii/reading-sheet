import Foundation
import RSFormat
import Testing

/// 2 台の端末が、同じストロークやオブジェクトを取り合う op の列を乱数で作る。
private func randomOps(_ count: Int, seed: UInt64) -> [Op] {
    var rng = SeededRandom(seed)
    let clock = FakeClock()
    let writers = [Writer("ipad-1", session: "s1", clock: clock), Writer("win-2", session: "s2", clock: clock)]
    let sids = (0..<8).map { _ in UUID() }, oids = (0..<4).map { _ in UUID() }
    let editions = ["e-1", "e-2", "e-3"], rids = [region, "r-ch04"]
    var groups: [String] = []
    var ops: [Op] = []
    for _ in 0..<count {
        let w = writers.randomElement(using: &rng)!
        // ときどき前のグループの続きを書く
        let grp = Int.random(in: 0..<4, using: &rng) == 0 ? groups.last ?? w.group() : w.group()
        groups.append(grp)
        let sid = sids.randomElement(using: &rng)!, oid = oids.randomElement(using: &rng)!
        let eid = editions.randomElement(using: &rng)!, rid = rids.randomElement(using: &rng)!
        let n = Double(Int.random(in: 0..<100, using: &rng))
        let anchor = [blockAnchor(eid, dx: n, rid: rid), freeAnchor(n, rid: rid), Anchor(.object(oid: oid, dx: n, dy: 0, figure: nil))].randomElement(using: &rng)!
        let body: OpBody
        switch Int.random(in: 0..<22, using: &rng) {
        case 0...3: body = inkAdd(sid, anchor, rid: rid, tags: ["a"])
        case 4: body = .inkDel(sids: [sid])
        case 5: body = .inkXform(items: [StrokeTransform(sid: sid, m: Linear2D(n, 0, 0, n))])
        case 6: body = .inkAnchor(items: [StrokeAnchor(sid: sid, anchor: anchor)])
        case 7: body = .inkTag(sids: [sid], add: n < 50 ? ["a", "b"] : [], remove: n < 50 ? [] : ["a"], shape: n < 20 ? ["n": .double(n)] : nil)
        case 8: body = .inkStyle(sids: [sid], color: [n, 0, 0, 1], inkType: n < 50 ? "pen" : nil)
        case 9, 10: body = addObject(oid, anchor, props: ["smd": .double(n), "a": ["state": "new"]])
        case 11: body = .objSet(oid: oid, set: ["props.a.state": .double(n), "size": [.double(n), 1]])
        case 12: body = .objSet(oid: oid, set: ["props.a": ["state": "whole", "n": .double(n)], "anchor": anchor.json])
        case 13: body = .objDel(oid: oid)
        case 14: body = .edAdopt(rid: rid, eid: eid, prev: nil)
        case 15: body = .edInsert(EditionInsert(rid: rid, eid: eid, iid: "i\(Int(n) % 3)", after: "b1", kind: "obj", ref: oid, height: n))
        case 16: body = .edUninsert(rid: rid, iid: "i\(Int(n) % 3)")
        case 17: body = .regionAdd(RegionAdd(rid: rid, kind: "chapter", title: "\(n)", order: "a\(Int(n) % 10)"))
        case 18: body = .lapStart(lap: 1 + Int(n) % 3, kind: "pass")
        case 19: body = .patNominate(PatternNomination(patternID: "pt-\(Int(n) % 2)", rev: 1, rid: rid, eid: eid))
        case 20: body = .undo(grp: groups.randomElement(using: &rng)!)
        default: body = .redo(grp: groups.randomElement(using: &rng)!)
        }
        ops.append(w.op(body, grp, lap: 1))
    }
    return ops
}

@Suite struct ReplayTests {
    @Test(arguments: 0..<30)
    func 届いた順番によらず同じ状態になる(_ seed: UInt64) {
        let ops = randomOps(150, seed: seed)
        let expected = Replay.apply(SheetState(), ops)
        var rng = SeededRandom(seed &+ 1000)
        for _ in 0..<4 {
            // 並べ替え、何回かに分け、一部は 2 度届く。
            var shuffled = ops.shuffled(using: &rng)
            shuffled += shuffled.prefix(20)
            var state = SheetState()
            for start in stride(from: 0, to: shuffled.count, by: 37) {
                state = Replay.apply(state, Array(shuffled[start..<min(start + 37, shuffled.count)]))
            }
            #expect(state == expected)
            #expect(state.strokes == expected.strokes && state.objects == expected.objects && state.regions == expected.regions)
            #expect(state.nominations == expected.nominations && state.laps == expected.laps)
        }
    }

    @Test(arguments: 0..<20)
    func 無効なグループのopは初めから無かったのと同じ(_ seed: UInt64) {
        let ops = randomOps(150, seed: seed)
        let state = Replay.apply(SheetState(), ops)
        let disabled = Set(state.disabledGroups)
        let without = Replay.apply(SheetState(), ops.filter { op in
            if case .undo = op.body { return false }
            if case .redo = op.body { return false }
            return op.grp.map { !disabled.contains($0) } ?? true
        })
        #expect(state.strokes == without.strokes && state.objects == without.objects && state.regions == without.regions)
        #expect(state.laps == without.laps)
        for rid in [region, "r-ch04"] { #expect(state.inserts(in: rid) == without.inserts(in: rid)) }
    }

    @Test func applyは元の状態を変えない() {
        let w = Writer()
        let before = Replay.apply(SheetState(), [w.op(inkAdd(UUID(), freeAnchor()))])
        _ = Replay.apply(before, [w.op(inkAdd(UUID(), freeAnchor()))])
        #expect(before.strokes.count == 1)
    }

    @Test func 消したストロークは戻せる() {
        let w = Writer(), sid = UUID(), del = w.group()
        var state = Replay.apply(SheetState(), [w.op(inkAdd(sid, freeAnchor())), w.op(.inkDel(sids: [sid]), del)])
        #expect(state.strokeIDs.isEmpty)
        state.merge(w.op(.undo(grp: del)))
        #expect(state.strokeIDs == [sid])
        state.merge(w.op(.redo(grp: del)))
        #expect(state.strokeIDs.isEmpty)
    }

    @Test func 変形は掛け合わせず絶対値の後勝ち() {
        let w = Writer(), sid = UUID(), first = w.group()
        var state = Replay.apply(SheetState(), [
            w.op(inkAdd(sid, freeAnchor())),
            w.op(.inkXform(items: [StrokeTransform(sid: sid, m: Linear2D(2, 0, 0, 2))]), first),
            w.op(.inkXform(items: [StrokeTransform(sid: sid, m: Linear2D(3, 0, 0, 3))])),
        ])
        #expect(state.stroke(sid)?.transform == Linear2D(3, 0, 0, 3))
        // 途中のグループだけを undo しても、後の値は変わらない
        state.merge(w.op(.undo(grp: first)))
        #expect(state.stroke(sid)?.transform == Linear2D(3, 0, 0, 3))
    }

    @Test func 親と子のパスが混ざっても時刻順に当てた結果になる() {
        let w = Writer(), oid = UUID()
        var state = Replay.apply(SheetState(), [
            w.op(addObject(oid, props: ["a": ["state": "streaming", "smd": "途中"], "vis": "shown"])),
            w.op(.objSet(oid: oid, set: ["props.a.state": "done"])),
        ])
        #expect(state.object(oid)?.props == ["a": ["state": "done", "smd": "途中"], "vis": "shown"])
        state.merge(w.op(.objSet(oid: oid, set: ["props.a": ["state": "queued"]])))
        #expect(state.object(oid)?.props["a"] == ["state": "queued"])
        // 途中が文字列なら、その下には書けない
        state.merge(w.op(.objSet(oid: oid, set: ["props.vis.x": 1, "props.n.m": 2])))
        #expect(state.object(oid)?.props == ["a": ["state": "queued"], "vis": "shown", "n": ["m": 2]])
    }

    @Test func 二台が同じ章のリージョンを作っても一つになる() {
        let clock = FakeClock()
        let a = Writer("ipad-1", clock: clock), b = Writer("ipad-2", clock: clock)
        let state = Replay.apply(SheetState(), [
            a.op(.regionAdd(RegionAdd(rid: region, kind: "chapter", chapterID: "ch03", title: "旧", order: "a1"))),
            b.op(.regionAdd(RegionAdd(rid: region, kind: "chapter", chapterID: "ch03", title: "新", order: "a2"))),
            a.op(.regionAdd(RegionAdd(rid: "r-header", kind: "header", order: "a1V"))),
        ])
        #expect(state.regions.map(\.rid) == ["r-header", region])
        #expect(state.region(region)?.title == "新")
    }

    @Test func 差し込みは現在の版のものだけで中身が消えたら出さない() {
        let w = Writer(), oid = UUID(), asked = w.group()
        var state = Replay.apply(SheetState(), [
            w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1")), w.op(addObject(oid), asked),
            w.op(.edInsert(EditionInsert(rid: region, eid: "e-1", iid: "i0", after: nil, kind: "space", ref: nil, height: 48))),
            w.op(.edInsert(EditionInsert(rid: region, eid: "e-2", iid: "i1", after: "b1", kind: "qa", ref: oid, height: nil))),
            w.op(.edInsert(EditionInsert(rid: region, eid: "e-2", iid: "i2", after: "b1", kind: "space", ref: nil, height: 48))),
        ])
        #expect(state.inserts(in: region).map(\.iid) == ["i1", "i2"])
        state.merge(w.op(.undo(grp: asked)))
        #expect(state.inserts(in: region).map(\.iid) == ["i2"])
        state.merge(w.op(.edUninsert(rid: region, iid: "i2")))
        #expect(state.inserts(in: region).isEmpty)
    }

    @Test func 指名をundoすると取り下げになる() {
        let w = Writer(), grp = w.group()
        var state = Replay.apply(SheetState(), [w.op(.patNominate(PatternNomination(patternID: "pt-1", rev: 1, rid: region, eid: nil)), grp)])
        #expect(state.nominations.map(\.isWithdrawn) == [false])
        state.merge(w.op(.undo(grp: grp)))
        #expect(state.nominations.map(\.isWithdrawn) == [true])
    }

    @Test func flowStepはundoの影響を受けない() {
        let w = Writer(), grp = w.group()
        let state = Replay.apply(SheetState(), [
            w.op(.flow(name: "flow.step", payload: ["run": "r"]), grp), w.op(.flow(name: "flow.bind", payload: ["bind_id": "b"]), grp),
            w.op(.undo(grp: grp)),
        ])
        #expect(state.flowOps.map(\.body.name) == ["flow.step"])
    }

    @Test func 十秒以内に別の端末が書き換えた文は知らせる() {
        let clock = FakeClock(), oid = UUID()
        let a = Writer("ipad-1", clock: clock), b = Writer("win-1", clock: clock)
        var state = Replay.apply(SheetState(), [
            a.op(addObject(oid)), a.op(.objSet(oid: oid, set: ["props.smd": "iPad の文"])), b.op(.objSet(oid: oid, set: ["props.smd": "Windows の文"])),
        ])
        #expect(state.textConflict(of: oid) == "iPad の文")
        clock.ms += 60_000
        state.merge(b.op(.objSet(oid: oid, set: ["props.smd": "後の文"])))
        #expect(state.textConflict(of: oid) == nil)
    }
}

@Suite struct SnapshotTests {
    @Test(arguments: 0..<20)
    func チェックポイントから戻しても同じ状態になる(_ seed: UInt64) throws {
        let ops = randomOps(200, seed: seed)
        let head = Array(ops.prefix(120)), tail = Array(ops.dropFirst(120))
        let groupMax = Dictionary(grouping: head.compactMap { $0.grp.flatMap(ScopedID.init) }, by: \.segment).mapValues { $0.map(\.number).max()! }
        let snapshot = Snapshot(state: Replay.apply(SheetState(), head), upto: groupMax.mapValues { .init(lines: 0, groupMax: $0) })
        let decoded = try Snapshot(decoding: snapshot.encoded())
        #expect(decoded == snapshot)
        #expect(decoded.restore() == Replay.apply(SheetState(), head))

        let full = Replay.apply(SheetState(), ops)
        if decoded.isUsable(with: tail) {
            #expect(Replay.apply(decoded.restore(), tail) == full)
        } else {
            // 使えないと判定したものは、前のグループを後から undo・redo している。
            #expect(tail.contains { if case .undo = $0.body { true } else if case .redo = $0.body { true } else { false } })
        }
        // 後の op が、前のグループを触らなければ必ず使えて、必ず同じになる。
        let safe = tail.filter { op in
            switch op.body {
            case .undo(let g), .redo(let g): return ScopedID(g).map { $0.number > (groupMax[$0.segment] ?? 0) } ?? false
            default: return true
            }
        }
        #expect(decoded.isUsable(with: safe))
        #expect(Replay.apply(decoded.restore(), safe) == Replay.apply(SheetState(), head + safe))
    }

    @Test func 前のグループをundoしたら使えない() {
        let w = Writer(), sid = UUID(), moved = w.group()
        let head = [
            w.op(inkAdd(sid, freeAnchor(1))), w.op(.inkAnchor(items: [StrokeAnchor(sid: sid, anchor: freeAnchor(2))]), moved),
        ]
        let segment = ScopedID(moved)!.segment
        let snapshot = Snapshot(state: Replay.apply(SheetState(), head), upto: [segment: .init(lines: 2, groupMax: 2)])
        #expect(!snapshot.isUsable(with: [w.op(.undo(grp: moved))]))
        #expect(snapshot.isUsable(with: [w.op(.undo(grp: segment.replacingOccurrences(of: "/", with: ".") + ".g3"))]))
        #expect(snapshot.isUsable(with: [w.op(.undo(grp: "win-1.other.g1"))]))
        #expect(!snapshot.isUsable(with: [w.op(.undo(grp: "読めない名前"))]))
    }
}

@Suite struct UndoStackTests {
    @Test func 積み方とredoの消え方() {
        let w = Writer()
        var stack = UndoStack(device: "ipad-3fa1c2d0")
        let g1 = w.group(), g2 = w.group(), g3 = w.group()
        for op in [w.op(inkAdd(UUID(), freeAnchor()), g1), w.op(inkAdd(UUID(), freeAnchor()), g2)] { stack.record(op) }
        #expect(stack.undoTarget == g2 && stack.redoTarget == nil)
        stack.record(w.op(.undo(grp: g2)))
        #expect(stack.undoTarget == g1 && stack.redoTarget == g2)
        stack.record(w.op(.redo(grp: g2)))
        #expect(stack.undoTarget == g2 && stack.redoTarget == nil)
        stack.record(w.op(.undo(grp: g2)))
        // 前の行為の続きの op では redo を消さず、新しい行為で消す
        stack.record(w.op(.objSet(oid: UUID(), set: [:]), g1))
        #expect(stack.redoTarget == g2)
        stack.record(w.op(inkAdd(UUID(), freeAnchor()), g3))
        #expect(stack.undoTarget == g3 && stack.redoTarget == nil)
    }

    @Test func ログから組み立て直せて自動の操作とほかの端末は積まない() {
        let clock = FakeClock()
        let mine = Writer(clock: clock), other = Writer("win-1", clock: clock)
        let g1 = mine.group(), g2 = mine.group(), automatic = mine.author.beginAutomaticGroup()
        let ops = [
            mine.op(inkAdd(UUID(), freeAnchor()), g1), other.op(inkAdd(UUID(), freeAnchor())), mine.op(inkAdd(UUID(), freeAnchor()), g2),
            mine.op(.undo(grp: g2)), mine.op(.inkAnchor(items: []), automatic), mine.op(.flow(name: "flow.step", payload: [:])),
        ]
        var live = UndoStack(device: mine.author.device)
        ops.forEach { live.record($0) }
        #expect(live == UndoStack(device: mine.author.device, ops: ops.reversed()))
        #expect(live.undoTarget == g1 && live.redoTarget == g2)
    }
}

@Suite struct TouchedTests {
    @Test func 行為が書いた項目を引ける() {
        let w = Writer(), a = UUID(), b = UUID(), oid = UUID(), g = w.group(), other = w.group()
        var state = Replay.apply(SheetState(), [
            w.op(inkAdd(a, freeAnchor()), other), w.op(inkAdd(b, freeAnchor()), g), w.op(addObject(oid), other),
            w.op(.objSet(oid: oid, set: ["props.x": 1]), g), w.op(.edAdopt(rid: region, eid: "e-1", prev: nil), g),
            w.op(.edOverride(eid: "e-1", bid: "b1", set: ["dy": 1]), g),
        ])
        var expected = TouchedItems()
        expected.strokes = [b]; expected.objects = [oid]; expected.regions = [region]; expected.editions = ["e-1"]
        #expect(state.items(writtenBy: g) == expected)
        state.merge(w.op(.undo(grp: g)))
        #expect(state.items(writtenBy: g) == expected)
        #expect(state.items(writtenBy: "無い.s.g1").isEmpty)
    }

    @Test func 自動の原文初版は遅れて届いても清書を隠さない() {
        let clock = FakeClock()
        let a = Writer("ipad-1", session: "20261230T091203-aaaa", clock: clock), b = Writer("ipad-2", session: "20261230T091203-bbbb", clock: clock)
        let original = EditionMeta.originalIDPrefix + "ch03-0123456789abcdef"
        let typesetEid = "e-20270102-101530-ch03-abcd"
        let typeset = a.op(.edAdopt(rid: region, eid: typesetEid, prev: original), a.group())
        let automatic = b.author.beginAutomaticGroup()
        let baseline = b.op(.edAdopt(rid: region, eid: original, prev: nil), automatic)
        #expect(baseline.hlc > typeset.hlc)

        var state = Replay.apply(SheetState(), [baseline, typeset])
        #expect(state.currentEdition(of: region) == typesetEid)
        // ユーザーが履歴から初版へ戻したときは、自動の土台ではないので新しい採用が効く。
        state.merge(a.op(.edAdopt(rid: region, eid: original, prev: typesetEid), a.group()))
        #expect(state.currentEdition(of: region) == original)
    }

    @Test func 今の版を採用した記録を引ける() throws {
        let w = Writer(), g = w.group()
        let first = w.op(.edAdopt(rid: region, eid: "e-1", prev: nil)), second = w.op(.edAdopt(rid: region, eid: "e-2", prev: "e-1"), g)
        #expect(SheetState().currentAdoption(of: region) == nil)
        var state = Replay.apply(SheetState(), [first, second])
        let now = try #require(state.currentAdoption(of: region))
        #expect(now.eid == "e-2" && now.previous == "e-1" && now.adoptedAt == second.hlc)
        // 採用を取り消せば、前の採用に戻る
        state.merge(w.op(.undo(grp: g)))
        let back = try #require(state.currentAdoption(of: region))
        #expect(back.eid == "e-1" && back.previous == nil && back.adoptedAt == first.hlc)
    }
}
