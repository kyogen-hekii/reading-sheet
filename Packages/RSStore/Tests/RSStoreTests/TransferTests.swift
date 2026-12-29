import Foundation
import RSFormat
import Testing

@testable import RSStore

/// いつ移すか（§4.20「移し替えの契機」）。
@Suite struct ScheduleTests {
    private let t = StoreTuning.proposed
    private let start: Int64 = 1_000_000_000

    @Test func 書くのをやめて20秒で移す() {
        var s = TransferSchedule(tuning: t)
        #expect(s.due(start) == nil)
        s.changed(at: start)
        #expect(s.due(start) == start + 20_000)
        s.changed(at: start + 15_000)
        #expect(s.due(start + 15_000) == start + 35_000)
    }

    @Test func 休まず書いても5分で移す() {
        var s = TransferSchedule(tuning: t, lastSuccess: start - 3_600_000)
        for n in 0..<600 { s.changed(at: start + Int64(n) * 1000) }
        #expect(s.due(start + 599_000) == start + 300_000)
    }

    @Test func 続けて移すときは20秒空けるが裏に回るときは待たない() {
        var s = TransferSchedule(tuning: t)
        s.changed(at: start)
        s.began(at: start)
        s.finished(at: start, succeeded: true, oldest: nil)
        #expect(s.due(start) == nil)
        s.request(.chapter)
        #expect(s.due(start + 5_000) == start + 20_000)
        s.request(.background)
        #expect(s.due(start + 5_000) == start + 5_000)
    }

    @Test func 失敗したら30秒1分5分とあける() {
        var s = TransferSchedule(tuning: t), now = start
        s.changed(at: now)
        for wait in [30_000, 60_000, 300_000, 300_000] as [Int64] {
            s.began(at: now)
            s.finished(at: now, succeeded: false, oldest: start)
            #expect(s.due(now) == now + wait)
            now += wait
        }
        s.request(.background)
        #expect(s.due(now) == now)
        s.began(at: now)
        s.finished(at: now, succeeded: true, oldest: nil)
        s.changed(at: now + 1000)
        #expect(s.due(now) == now + 21_000)
    }

    @Test func 移している間に書いた分は次の回に残る() {
        var s = TransferSchedule(tuning: t)
        s.changed(at: start)
        s.began(at: start + 20_000)
        s.changed(at: start + 21_000)
        s.finished(at: start + 22_000, succeeded: true, oldest: nil)
        #expect(s.pendingSince == start + 21_000)
        #expect(s.due(start + 22_000) == start + 42_000)
    }
}

/// 層 2（Vault への移し替え。§4.20）。
@Suite(.timeLimit(.minutes(1))) struct TransferTests {
    /// Vault にある自分のファイルは、どれもジャーナルの同じファイルの先頭と一致する。
    private func expectPrefixes(_ w: World, _ store: Store, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for path in Files.tree(w.package) where path.contains(ipad) && !path.contains("-kept-") {
            let ours = w.journal(store).appending(path: path)
            guard Files.exists(ours) else { continue }
            #expect(try Data(contentsOf: ours).starts(with: try Data(contentsOf: w.package.appending(path: path))), "\(path)", sourceLocation: sourceLocation)
        }
    }

    @Test func 手を止めて20秒でVaultに入る() throws {
        let w = try World(), (store, sheet) = try w.start()
        let sid = try sheet.draw()
        w.wait(20_400)
        #expect(try ops(w.package).isEmpty)
        w.wait(200)
        #expect(try ops(w.package) == ops(w.journal(store)))
        #expect(try inkIDs(w.package) == [sid])
        #expect(try store.transfer().status.pendingBytes == 0)
        #expect(try store.transfer().status.pendingSince == nil)
        try expectPrefixes(w, store)

        // 足した分だけが、同じファイルの後ろに付く。
        try sheet.draw()
        w.settle()
        #expect(files(w.package, "jsonl").count == 1 && files(w.package, "inkc").count == 1)
        #expect(try ops(w.package).count == 2)
        try expectPrefixes(w, store)
    }

    /// 移し替えがどこで途切れても、Vault の中の op は、必ずそこにある実体を指す。
    @Test func 途中で止まっても指す先の無いopは現れない() throws {
        let w = try World()
        w.tuning.segmentLimit = 800
        let (store, sheet) = try w.start()
        for _ in 0..<12 { try sheet.draw(); w.wait(500) }
        let vault = store.openedVault!, paths = JournalPaths(home: w.home, vaultID: vault.id), scheduler = w.scheduler
        let engine = TransferEngine(
            paths: paths, device: ipad, index: PackageIndex(cacheFile: w.root.appending(path: "i.json")), coordinator: w.coordinator, tuning: w.tuning,
            now: { scheduler.nowMS })
        var rounds = 0
        while true {
            var left = 1
            let result = try engine.transfer(w.sheetID, to: vault, active: sheet.activeLengths, shouldStop: { left -= 1; return left < 0 })
            let inks = try inkIDs(w.package)
            for op in try ops(w.package) { if case .inkAdd(let add) = op.body { #expect(inks.contains(add.sid)) } }
            try expectPrefixes(w, store)
            rounds += 1
            if result.remainingBytes == 0 { break }
        }
        #expect(rounds > 5)
        #expect(try inkIDs(w.package) == sheet.sids)
    }

    @Test func ロックを待っている間も書ける() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.coordinator.onNextWrite {
            try sheet.draw()
            try sheet.flush()
        }
        w.wait(20_600)
        #expect(sheet.sids.count == 2)
        #expect(try ops(w.journal(store)).count == 2)
        // 途中で書いた分は、次の回に移る。
        #expect(try ops(w.package).count == 1)
        w.settle()
        #expect(try ops(w.package).count == 2)
        try expectPrefixes(w, store)
    }

    @Test func ロックが取れなければ間をあけてやり直す() throws {
        let w = try World(), (store, sheet) = try w.start()
        w.settle()
        try sheet.draw()
        w.coordinator.fail(.lockTimeout)
        w.wait(21_000)
        let status = try store.transfer().status
        #expect(status.lastError?.contains("lockTimeout") == true && status.pendingBytes > 0)
        #expect(!status.isStale(at: w.scheduler.nowMS) && status.isStale(at: w.scheduler.nowMS + 25 * StoreTuning.hour))
        w.coordinator.fail(nil)
        w.wait(25_000)
        #expect(try ops(w.package).isEmpty)
        w.wait(10_000)
        #expect(try ops(w.package).count == 1)
        #expect(try store.transfer().status.lastError == nil)
    }

    @Test func 控えが消えても続きから正しく移る() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        Files.remove(JournalPaths(home: w.home, vaultID: store.openedVault!.id).ledger(w.sheetID))
        try sheet.draw()
        w.settle()
        #expect(try ops(w.package) == ops(w.journal(store)))
        #expect(files(w.package, "jsonl").count == 1)
        try expectPrefixes(w, store)
    }

    /// 追記の途中で落ちた、同期で前の中身に戻った、消えた、のどれでも、次に移すときに直る。
    @Test(arguments: ["途中まで", "巻き戻り", "空", "消えた"])
    func Vaultの側が壊れても直す(_ kind: String) throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        let old = try Data(contentsOf: files(w.package, "jsonl")[0])
        try sheet.draw()
        w.settle()
        for url in files(w.package, "jsonl") + files(w.package, "inkc") {
            let whole = try Data(contentsOf: url)
            switch kind {
            case "途中まで": try whole.dropLast(7).write(to: url)
            case "巻き戻り": try whole.prefix(url.pathExtension == "jsonl" ? old.count : 40).write(to: url)
            case "空": try Data().write(to: url)
            default: Files.remove(url)
            }
        }
        try store.transfer().request(.foreground)
        w.settle()
        #expect(try ops(w.package) == ops(w.journal(store)))
        #expect(try inkIDs(w.package) == sheet.sids)
        #expect(!Files.tree(w.package).contains { $0.contains("-kept-") })
        try expectPrefixes(w, store)
    }

    /// 端末をバックアップから戻すと、ジャーナルの方が古い。Vault にだけある分を消してはいけない。
    @Test func Vaultの方が進んでいたら消さずに残す() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        let backup = w.root.appending(path: "backup")
        try FileManager.default.copyItem(at: w.home.root, to: backup)
        let late = try sheet.draw()
        w.settle()
        try store.close(sheet)
        #expect(try ops(w.package).count == 2)

        Files.remove(w.home.root)
        try FileManager.default.moveItem(at: backup, to: w.home.root)
        // 控えも古いので、同じセグメントを置き換えようとする状況を作る。
        for url in files(w.journal(store), "jsonl") { try (Data(contentsOf: url) + Data("{}\n".utf8)).write(to: url) }
        let (_, again) = try w.start()
        w.settle()
        if let plan = again.pendingMerge { again.applyMerge(plan) }
        #expect(again.sids.contains(late) && again.sids.count == 2)
        #expect(Set(try ops(w.package).map(\.id)).count == 2)
        #expect(Files.tree(w.package).contains { $0.contains("-kept-") })
        #expect(again.loadInk(again.state.strokes).waiting.isEmpty)
    }

    @Test func 消されたパッケージは黙って戻さず戻すと言われたら作り直す() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        Files.remove(w.package)
        try sheet.draw()
        w.settle()
        #expect(!Files.exists(w.package))
        #expect(try store.transfer().status.missingPackages == [w.sheetID])
        #expect(try store.transfer().status.lastError == nil)
        try store.restorePackage(w.sheetID)
        w.settle()
        #expect(try ops(w.package).count == 2 && inkIDs(w.package) == sheet.sids)
        #expect(try store.transfer().status.missingPackages.isEmpty)
    }

    @Test func 名前を変えたフォルダにも書き続ける() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        let moved = w.vault.appending(path: "library/試験/分析化学.sheet")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: w.package, to: moved)
        try sheet.draw()
        w.settle()
        #expect(try ops(moved).count == 2)
        #expect(!Files.exists(w.package))
    }

    @Test func Vaultが開く前に書いた分は開いたときに移る() throws {
        let w = try World(), (first, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        try first.close(sheet)
        w.settle()

        let (store, again) = try w.start(open: false)
        #expect(store.openedVault == nil && again.sids.count == 1)
        try again.draw()
        w.settle()
        #expect(try ops(w.package).count == 1)
        #expect(try store.transfer().status.lastError?.contains("unavailable") == true)
        try store.openVault()
        w.wait(1000)
        #expect(try ops(w.package).count == 2)
    }

    @Test func 前の起動の移し残しは次の起動ですぐ移る() throws {
        let w = try World(), (_, sheet) = try w.start()
        w.settle()
        try sheet.draw()
        w.wait(600)
        #expect(try ops(w.package).isEmpty)
        let store = try w.launch()
        #expect(try store.transfer().status.pendingBytes > 0)
        w.wait(30_000)
        #expect(try ops(w.package).count == 1)
    }

    @Test func 裏に回るときはすぐ移し期限が来たら切り上げる() throws {
        let w = try World(), (store, sheet) = try w.start()
        w.wait(1000)
        try sheet.draw()
        store.enterBackground()
        w.scheduler.drain()
        #expect(try ops(w.package).count == 1)

        try sheet.draw()
        w.coordinator.onNextWrite { try store.transfer().expire() }
        store.enterBackground()
        w.scheduler.drain()
        #expect(try ops(w.package).count == 1)
        #expect(try store.transfer().status.pendingBytes > 0)
        store.enterForeground { _ in }
        w.wait(30_000)
        #expect(try ops(w.package).count == 2)
    }

    /// 本物の時計と列で、書き込み・移し替え・走査・合流を同時に走らせる。
    @Test func 本物の列でも滞らず移し終える() async throws {
        let w = try World()
        var tuning = StoreTuning.proposed
        tuning.flushInterval = 5
        tuning.idleDelay = 20
        tuning.minimumInterval = 10
        tuning.scanInterval = 15
        tuning.checkpointOps = 30
        tuning.segmentLimit = 5_000
        let store = try Store(home: w.home, device: ipad, tuning: tuning)
        try store.openVault(.folder(w.vault))
        let sheet = try store.openSheet(try store.ensureSheet(bookID: "b0042", title: "定量分析"))
        store.enterForeground { _ in }
        for n in 0..<100 {
            try sheet.draw()
            if n % 10 == 0 { try store.system().append("metrics/\(ipad).jsonl", Data("{}\n".utf8)) }
            if n % 25 == 0 { try await Task.sleep(for: .milliseconds(30)) }
        }
        for _ in 0..<500 {
            if try ops(w.package).count == 100, try store.transfer().status.pendingBytes == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try ops(w.package).count == 100 && inkIDs(w.package) == sheet.sids)
        #expect(try store.transfer().status.lastError == nil)
        #expect(!Files.names(in: w.package.appending(path: "snapshots/" + ipad)).isEmpty)
        try expectPrefixes(w, store)
        store.enterBackground()
        try store.close(sheet)
    }

    // MARK: ジャーナルの片付け

    @Test func 移して14日たったものだけをジャーナルから消す() throws {
        let w = try World(), (_, sheet) = try w.start()
        let sid = try sheet.draw()
        let hash = try sheet.writeAsset(Data("図".utf8), ext: "png")
        w.settle()
        let (store, next) = try w.start()
        w.wait(13 * StoreTuning.day)
        try next.draw()
        w.settle()
        #expect(files(w.journal(store), "jsonl").count == 2)
        w.wait(2 * StoreTuning.day)
        try next.draw()
        w.settle()
        // 書いている最中のセグメントは残る。
        #expect(files(w.journal(store), "jsonl").count == 1)
        #expect(files(w.journal(store), "png").isEmpty)
        #expect(try ops(w.package).count == 3)
        #expect(next.assetURL(hash, ext: "png")?.path.hasPrefix(w.vault.path) == true)
        #expect(next.loadInk(next.state.strokes).waiting.isEmpty)

        // 消した後も、開き直せば全部あり、移し替えは何も書き直さない。
        let before = canon(next.state)
        let (_, again) = try w.start()
        #expect(canon(again.state) == before && again.sids.contains(sid))
        let stamps = files(w.package, "jsonl").map(Files.stamp)
        w.settle()
        #expect(files(w.package, "jsonl").map(Files.stamp) == stamps)
    }

    @Test func 上限を超えたら移し終えたものを古い順に消す() throws {
        let w = try World()
        w.tuning.journalCapacity = 6_000
        var ids: [String] = []
        for _ in 0..<5 {
            let (store, sheet) = try w.start()
            for _ in 0..<3 { try sheet.draw() }
            w.settle()
            ids = files(w.journal(store), "jsonl").map(\.lastPathComponent)
            try store.close(sheet)
        }
        let store = try w.launch()
        #expect(ids.count < 5 && !ids.isEmpty)
        #expect(files(w.package, "jsonl").count == 5)
        #expect(ids == files(w.package, "jsonl").map(\.lastPathComponent).suffix(ids.count))
        #expect(try store.openSheet(SheetRef(sheetID: w.sheetID, bookID: "b0042")).sids.count == 15)
    }

    @Test func 移していないものは上限を超えても消さない() throws {
        let w = try World()
        w.tuning.journalCapacity = 100
        // 1 か月分の空回りを減らす。
        w.tuning.retryDelays = [StoreTuning.day]
        let (_, sheet) = try w.start()
        w.settle()
        w.coordinator.fail(.lockTimeout)
        for _ in 0..<5 { try sheet.draw() }
        w.wait(30 * StoreTuning.day)
        let (store, again) = try w.start(open: false)
        w.wait(30 * StoreTuning.day)
        #expect(again.sids.count == 5)
        #expect(try ops(w.journal(store)).count == 5)
    }

    @Test func Vaultの中身が違えばジャーナルから消さない() throws {
        let w = try World(), (_, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        let (store, _) = try w.start()
        w.settle()
        // 長さは同じで中身だけが違う（大きさを見るだけでは気づけない）。
        let url = files(w.package, "jsonl")[0]
        var data = try Data(contentsOf: url)
        data[data.count / 2] ^= 1
        try data.write(to: url)
        w.wait(20 * StoreTuning.day)
        try store.transfer().request(.foreground)
        w.settle()
        #expect(files(w.journal(store), "jsonl").count == 1)
    }
}
