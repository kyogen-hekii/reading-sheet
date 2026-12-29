import Foundation
import RSFormat
import Testing

@testable import RSStore

/// スナップショットと undo の関係（§4.16・§4.17。F-23 の確定どおり）。
@Suite(.timeLimit(.minutes(1))) struct SnapshotTests {
    private func snapshots(_ w: World, _ device: String = ipad) -> [String] { Files.names(in: w.package.appending(path: "snapshots/" + device)) }
    private func logs(_ w: World) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: files(w.package, "jsonl").map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    private func loader(_ w: World) -> LogLoader {
        LogLoader(device: ipad, journal: w.root.appending(path: "none"), vault: w.package, coordinator: w.coordinator, timeout: 1)
    }

    @Test func 量を超えるごとに作り新しい2個を残しログは変えない() throws {
        let w = try World()
        w.tuning.checkpointOps = 5
        let (_, sheet) = try w.start()
        for _ in 0..<5 { try sheet.draw() }
        w.settle()
        #expect(snapshots(w).isEmpty)
        try w.deliver([Writer().op(addText(UUID()))])
        let theirs = w.package.appending(path: "snapshots/\(mac)/2026-12-30T000000.000Z~0000~\(mac).json")
        try write("{}", theirs)
        var seen: Set<String> = [], before = try logs(w)
        for _ in 0..<4 {
            for _ in 0..<8 { try sheet.draw() }
            w.settle()
            seen.formUnion(snapshots(w))
            let after = try logs(w)
            for (name, data) in before { #expect(after[name]?.starts(with: data) == true) }
            before = after
        }
        #expect(seen.count == 4)
        #expect(snapshots(w) == Array(seen.sorted().suffix(2)))
        #expect(Files.exists(theirs))
        for name in snapshots(w) { #expect(!name.contains(":") && Checkpoint.time(fileName: name)?.device == ipad) }
    }

    /// 反映した所までの op が、必ず Vault にある（ほかの端末が読んでも、見えない op を指さない）。
    @Test func Vaultに移し終えたopだけから作る() throws {
        let w = try World()
        w.tuning.checkpointOps = 5
        let (_, sheet) = try w.start()
        for _ in 0..<8 { try sheet.draw() }
        // 移し終えてからチェックポイントを作るまでの間にも書いている。
        w.coordinator.onNextWrite { for _ in 0..<3 { try sheet.draw() }; try sheet.flush() }
        w.wait(20_600)
        w.scheduler.kill()
        let journal = files(w.home.journal, "json").filter { $0.path.contains("/snapshots/") }
        let snapshot = try Snapshot(decoding: Data(contentsOf: try #require(journal.first)))
        #expect(snapshot.upto.values.map(\.lines) == [8])
        #expect(try ops(w.package).count == 8)
        #expect(sheet.sids.count == 11)
    }

    @Test func 後のopと合わせると全部の再生と同じになる() throws {
        let w = try World()
        w.tuning.checkpointOps = 5
        let (_, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        for _ in 0..<6 { try sheet.draw() }
        w.settle()
        #expect(snapshots(w).count == 1)
        try sheet.perform([setText(oid, "二")])
        try sheet.draw()
        try sheet.undo()
        w.settle()
        let resumed = try #require(loader(w).resumeFromVault())
        #expect(resumed.view.base != nil)
        #expect(canon(resumed.view.state) == canon(sheet.state))
        #expect(resumed.view.state.object(oid)?.props["smd"] == "二")
    }

    /// `upto` までに始まった行為を後から undo していたら、戻す先の値がスナップショットに無い。
    @Test func 前の行為をundoしていたら使わず1つ前か全再生に戻る() throws {
        let w = try World()
        w.tuning.checkpointOps = 5
        var (_, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        for _ in 0..<6 { try sheet.draw() }
        w.settle()
        try sheet.perform([setText(oid, "二")])
        for _ in 0..<6 { try sheet.draw() }
        w.settle()
        #expect(snapshots(w).count == 2)
        func resumed() -> LogLoader.Loaded? { loader(w).resumeFromVault() }
        #expect(try #require(resumed()).view.base?.upto.values.map(\.lines) == [14])

        // 「二」を書いた行為まで戻す。新しい方のチェックポイントは使えなくなり、古い方は使える。
        w.tuning.checkpointOps = 1000
        sheet = try w.start().sheet
        for _ in 0..<7 { try sheet.undo() }
        w.settle()
        #expect(sheet.text(oid) == "一")
        let older = try #require(resumed())
        #expect(older.view.base?.upto.values.map(\.lines).max() == 7)
        #expect(canon(older.view.state) == canon(sheet.state))

        // さらに前まで戻すと、どちらも使えない。全部の再生で正しくなる。
        try sheet.undo()
        w.settle()
        #expect(resumed() == nil)
        #expect(canon(try loader(w).full().view.state) == canon(sheet.state))
        w.reinstall()
        let (_, again) = try w.start()
        #expect(canon(again.state) == canon(sheet.state))
    }

    /// 乱数で作った操作のどこで切っても、使えると判定したチェックポイントの結果は、全部の再生と一致する。
    @Test(arguments: 1...12) func どこで切っても使えるなら正しい(_ seed: Int) throws {
        var state = UInt64(seed) &* 0x9E37_79B9
        func random(_ n: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) % n }
        let w = try World()
        let writers = [Writer(ipad, session: "20261230T090000-aaaa"), Writer(mac, session: "20261230T090000-bbbb")]
        let objects = (0..<3).map { _ in UUID() }
        var logs: [[Op]] = [[], []], groups: [[String]] = [[], []]
        for oid in objects { logs[0].append(writers[0].op(addText(oid))) }
        for n in 0..<60 {
            let who = random(2)
            let op: Op
            if random(10) == 0, let grp = groups[who].suffix(3).randomElement(at: random) {
                op = writers[who].op(random(2) == 0 ? .undo(grp: grp) : .redo(grp: grp))
            } else {
                op = writers[who].op(setText(objects[random(3)], "\(n)"))
                groups[who].append(op.grp!)
            }
            logs[who].append(op)
        }
        try FileManager.default.createDirectory(at: w.package, withIntermediateDirectories: true)
        try w.deliver(logs[0], device: ipad, session: "20261230T090000-aaaa")
        try w.deliver(logs[1], device: mac, session: "20261230T090000-bbbb")
        let all = try loader(w).full()
        var used = 0
        for _ in 0..<20 {
            var view = LogView(device: ipad)
            let cuts = [random(logs[0].count + 1), random(logs[1].count + 1)]
            view.merge(Array(logs[0][..<cuts[0]]), segment: ipad + "/20261230T090000-aaaa", lines: cuts[0])
            view.merge(Array(logs[1][..<cuts[1]]), segment: mac + "/20261230T090000-bbbb", lines: cuts[1])
            let snapshot = try Snapshot(decoding: Snapshot(state: view.state, upto: view.positions).encoded())
            guard let resumed = loader(w).resume(from: snapshot, latestHLC: view.latestHLC) else { continue }
            used += 1
            #expect(canon(resumed.view.state) == canon(all.view.state))
            #expect(resumed.view.positions == all.view.positions)
            #expect(resumed.view.latestHLC == all.view.latestHLC)
        }
        #expect(used > 0)
    }

    /// 番号を振ったのとは別のセグメントに続きの op がある行為（問いの答えなど）も、見落とさない。
    @Test func 区切りをまたぐ行為のundoも見分ける() throws {
        let w = try World()
        w.tuning.segmentLimit = 800
        let (_, sheet) = try w.start()
        let oid = UUID(), group = sheet.beginGroup()
        try sheet.perform([addText(oid, "一")])
        try sheet.perform([setText(oid, "二")], .existing(group))
        for _ in 0..<6 { try sheet.draw(); w.wait(500) }
        try sheet.perform([setText(oid, "三")], .existing(group))
        w.settle()
        let snapshot = Snapshot(state: sheet.state, upto: try loader(w).full().view.positions)
        try sheet.perform([.undo(grp: group)])
        w.settle()
        #expect(sheet.text(oid) == "一")
        #expect(loader(w).resume(from: snapshot, latestHLC: nil) == nil)
    }

    // MARK: 端末の中のチェックポイントと、起動をまたぐ undo

    @Test func 開き直してもチェックポイントより前まで戻せる() throws {
        let w = try World(), (store, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        try sheet.perform([setText(oid, "二")])
        try sheet.perform([setText(oid, "三")])
        try store.close(sheet)
        #expect(try store.cache(w.sheetID).checkpoint() != nil)
        w.settle()

        let next = try w.launch()
        let again = try next.openSheet(sheet.ref)
        // 残りの履歴を裏で読む前。戻す先の値はまだ手元に無い。
        #expect(!again.isHistoryComplete && again.text(oid) == "三" && again.canUndo)
        try again.undo()
        #expect(again.text(oid) == "二" && again.isHistoryComplete)
        try again.undo()
        #expect(again.text(oid) == "一")
        try again.redo()
        #expect(again.text(oid) == "二")
        try again.undo()
        try again.undo()
        #expect(again.state.object(oid) == nil)
        #expect(try again.undo().isEmpty)
        let state = canon(again.state)
        w.settle()
        #expect(canon(try loader(w).full().view.state) == state)
    }

    @Test func 履歴に届かなければ戻せないと言い書いた分は戻せる() throws {
        let w = try World(), (store, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        w.settle()
        try store.close(sheet)
        w.settle()
        // 14 日たってジャーナルから消えた後、Vault の無いまま開く。
        let cleaner = try w.launch()
        w.wait(15 * StoreTuning.day)
        try cleaner.transfer().request(.foreground)
        w.settle()
        #expect(try ops(w.journal(cleaner)).isEmpty)
        let (offline, again) = try w.start(open: false)
        #expect(again.text(oid) == "一" && !again.isHistoryComplete)
        try again.perform([setText(oid, "二")])
        try again.undo()
        #expect(again.text(oid) == "一")
        #expect(throws: StoreError.historyUnavailable) { try again.undo() }
        #expect(again.text(oid) == "一")
        try offline.openVault()
        w.wait(1000)
        #expect(again.isHistoryComplete)
        try again.undo()
        #expect(again.text(oid) == nil)
    }

    @Test(arguments: ["壊れた", "消えた", "形式が違う", "先の水位"]) func 端末の中のチェックポイントが使えなければログから作る(_ kind: String) throws {
        let w = try World(), (store, sheet) = try w.start()
        for _ in 0..<3 { try sheet.draw() }
        try store.close(sheet)
        let cache = try store.cache(w.sheetID), state = cache.root.appending(path: "state")
        switch kind {
        case "壊れた": try write("{", state.appending(path: "checkpoint.json"))
        case "消えた": Files.remove(cache.root)
        case "形式が違う":
            let meta = state.appending(path: "meta.json")
            try write(try String(contentsOf: meta, encoding: .utf8).replacingOccurrences(of: "rs-cache/1", with: "rs-cache/0"), meta)
        default:
            var ahead = try #require(cache.checkpoint()).snapshot
            for key in ahead.upto.keys { ahead.upto[key]!.lines += 5 }
            try cache.saveCheckpoint(ahead, latest: nil)
        }
        let progress = Progress()
        let next = try w.launch()
        let again = try next.openSheet(sheet.ref) { progress.add($0) }
        #expect(again.sids == sheet.sids)
        #expect(again.isHistoryComplete)
        #expect(progress.last == LoadProgress(done: 1, total: 1))
    }

    @Test func 端末の時計が戻っても新しい書き込みが勝つ() throws {
        let w = try World(), (store, sheet) = try w.start()
        let oid = UUID()
        try sheet.perform([addText(oid, "一")])
        w.settle()
        let far = Writer(at: w.scheduler.nowMS + 3_600_000)
        try w.deliver([far.op(setText(oid, "先の時刻"))])
        if let plan = try sheet.refresh() { sheet.applyMerge(plan) }
        #expect(sheet.text(oid) == "先の時刻")
        try store.close(sheet)
        let again = try w.launch().openSheet(sheet.ref)
        try again.perform([setText(oid, "後から")])
        #expect(again.text(oid) == "後から")
    }
}

private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [LoadProgress] = []
    func add(_ p: LoadProgress) { lock.withLock { all.append(p) } }
    var last: LoadProgress? { lock.withLock { all.last } }
}
extension ArraySlice {
    fileprivate func randomElement(at random: (Int) -> Int) -> Element? { isEmpty ? nil : self[startIndex + random(count)] }
}
