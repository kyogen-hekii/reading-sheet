import Foundation
import RSFormat
import Testing

@testable import RSStore

/// 置き場所（§4.20・§3.4 の openVault）。
@Suite(.timeLimit(.minutes(1))) struct VaultTests {
    @Test func 初めての空のフォルダには目印を作り次からは同じものを開く() throws {
        let w = try World()
        // アプリより先に本が届いていてもよい。
        try write("{}", w.vault.appending(path: "books/b0100/book.json"))
        let id = try #require(try w.launch().openedVault).id
        let json = try JSONValue(parsing: Data(contentsOf: w.vault.appending(path: "vault.json")))
        #expect(json["format"] == "rs-vault/1" && json["vault_id"]?.stringValue == id.rsString)
        let store = try w.launch(open: false)
        #expect(store.location == .folder(w.vault))
        #expect(try store.openVault().id == id)
    }

    @Test func 選んでいなければ選んでもらう() throws {
        let w = try World(), store = try w.launch(open: false)
        #expect(throws: StoreError.needsPick) { try store.openVault() }
        #expect(throws: StoreError.needsPick) { try store.ensureSheet(bookID: "b0042", title: "") }
        #expect(throws: StoreError.unavailable) { try store.openVault(.folder(w.root.appending(path: "無い"))) }
        #expect(throws: StoreError.unavailable) { try store.openVault(.bookmark(Data())) }
        #expect(store.location == nil)
    }

    @Test func シートがあるのに目印が無ければ確かめてから作る() throws {
        let w = try World(), (store, _) = try w.start()
        w.settle()
        let id = store.openedVault!.id
        Files.remove(w.vault.appending(path: "vault.json"))
        try write("", w.vault.appending(path: ".vault.json.icloud"))
        w.reinstall()
        let again = try w.launch(open: false)
        #expect(throws: StoreError.unavailable) { try again.openVault(.folder(w.vault)) }
        Files.remove(w.vault.appending(path: ".vault.json.icloud"))
        #expect(throws: StoreError.markerMissing) { try again.openVault(.folder(w.vault)) }
        #expect(try again.openVault(.folder(w.vault), createMarker: true).id != id)
    }

    @Test func 知らない形式の目印は開かない() throws {
        let w = try World(), store = try w.launch(open: false)
        try write(#"{"format":"rs-vault/2","vault_id":"5546a631-49d9-5c5e-b9e1-7a3b5eb6e2d5"}"#, w.vault.appending(path: "vault.json"))
        #expect(throws: StoreError.unsupportedVault("rs-vault/2")) { try store.openVault(.folder(w.vault)) }
        try write("{", w.vault.appending(path: "vault.json"))
        #expect(throws: StoreError.self) { try store.openVault(.folder(w.vault)) }
    }

    @Test func 別のVaultを選んだら確かめてから切り替える() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        try sheet.flush()
        let first = store.openedVault!.id, other = w.root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(throws: StoreError.self) { try store.openVault(.folder(other)) }
        #expect(throws: StoreError.sheetsOpen) { try store.openVault(.folder(other), switching: true) }
        #expect(store.openedVault?.id == first)
        w.coordinator.fail(.lockTimeout)
        try store.close(sheet)
        w.settle()
        w.coordinator.fail(nil)
        let second = try store.openVault(.folder(other), switching: true).id
        #expect(second != first)
        w.settle()
        // 前の Vault に移していない分は、混ざらずにジャーナルに残り、戻れば続きから移る。
        #expect(Files.names(in: other.appending(path: "library")).isEmpty)
        #expect(try store.sheets().isEmpty)
        try store.openVault(.folder(w.vault), switching: true)
        w.settle()
        #expect(try ops(w.package).count == 1)
    }

    @Test func シートは何度作っても1つで2台で作っても同じ場所() throws {
        let w = try World(), store = try w.launch()
        let a = try store.ensureSheet(bookID: "b0042", title: "定量分析")
        #expect(try store.ensureSheet(bookID: "b0042", title: "別の題") == a)
        #expect(a.sheetID == w.sheetID)
        w.settle()
        let manifest = try Data(contentsOf: w.package.appending(path: "sheet.json"))
        #expect(Files.names(in: w.vault.appending(path: "library")) == ["定量分析 [b0042].sheet"])

        w.reinstall()
        w.device = "ipad-99999999"
        let second = try w.launch()
        #expect(try second.sheets() == [a])
        #expect(try second.ensureSheet(bookID: "b0042", title: "定量分析") == a)
        w.settle()
        #expect(try Data(contentsOf: w.package.appending(path: "sheet.json")) == manifest)
        #expect(try Data(contentsOf: w.journal(second).appending(path: "sheet.json")) == manifest)
        let unknown = SheetRef(sheetID: UUID(), bookID: "b9")
        #expect(throws: StoreError.unknownSheet(unknown.sheetID)) { try second.openSheet(unknown) }
    }

    @Test func 二台で書いたものはどちらでも同じ状態になる() throws {
        let one = try World(), (_, first) = try one.start()
        for _ in 0..<3 { try first.draw() }
        let oid = UUID()
        try first.perform([addText(oid, "一")])
        one.settle()

        let two = try World()
        Files.remove(two.vault)
        try FileManager.default.createSymbolicLink(at: two.vault, withDestinationURL: one.vault)
        two.device = "ipad-99999999"
        let (_, second) = try two.start()
        #expect(canon(second.state) == canon(first.state))
        two.wait(60_000)
        try second.perform([setText(oid, "二")])
        try second.draw()
        two.settle()
        one.wait(10 * StoreTuning.minute)
        first.applyMerge(try #require(try first.refresh()))
        #expect(first.text(oid) == "二" && first.sids.count == 4)
        #expect(canon(first.state) == canon(second.state))
    }
}

/// `_system/` の読み書き。
@Suite(.timeLimit(.minutes(1))) struct SystemFilesTests {
    private func hash(_ text: String) -> String { Digest.sha256Hex(Data(text.utf8)) }
    private func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }
    private func target(_ w: World, _ path: String) -> URL { w.vault.appending(path: "_system/" + path) }

    @Test func 読んだときから変わっていれば書かない() throws {
        let w = try World(), system = try w.launch().system()
        #expect(try system.read("llm/routing.json") == nil)
        #expect(try system.write("llm/routing.json", Data("一".utf8), expectedHash: nil) == .written)
        #expect(throws: StoreError.conflict("llm/routing.json")) { try system.write("llm/routing.json", Data("二".utf8), expectedHash: nil) }
        try write("よそ", target(w, "llm/routing.json"))
        #expect(throws: StoreError.conflict("llm/routing.json")) { try system.write("llm/routing.json", Data("二".utf8), expectedHash: hash("一")) }
        #expect(try system.write("llm/routing.json", Data("二".utf8), expectedHash: try system.hash(of: "llm/routing.json")) == .written)
        #expect(text(try system.read("llm/routing.json")) == "二")
        #expect(try system.list("llm") == ["routing.json"])
    }

    @Test(arguments: ["../x", "/etc/passwd", "a/../../b", "a//b", ".hidden", "a\\b", ""]) func フォルダの外は触れない(_ path: String) throws {
        let w = try World(), system = try w.launch().system()
        #expect(throws: StoreError.unsafePath(path)) { try system.read(path) }
        #expect(throws: StoreError.unsafePath(path)) { try system.write(path, Data(), expectedHash: nil) }
        #expect(throws: StoreError.unsafePath(path)) { try system.append(path, Data("\n".utf8)) }
    }

    @Test func 書けないときは手元に置き後で移す() throws {
        let w = try World(), store = try w.launch(), system = try store.system()
        try system.write("a.json", Data("一".utf8), expectedHash: nil)
        w.coordinator.fail(.lockTimeout)
        // 読めないときは、書いてよいか分からない。
        #expect(throws: StoreError.lockTimeout) { try system.write("a.json", Data("二".utf8), expectedHash: hash("一")) }
        store.detachVault()
        #expect(text(try system.read("a.json")) == "一")
        #expect(try system.write("a.json", Data("二".utf8), expectedHash: hash("一")) == .queued)
        #expect(try system.write("a.json", Data("三".utf8), expectedHash: hash("二")) == .queued)
        #expect(text(try system.read("a.json")) == "三")
        #expect(text(try Data(contentsOf: target(w, "a.json"))) == "一")

        // 待ったまま起動し直しても残っている。
        w.coordinator.fail(nil)
        let again = try w.launch(open: false)
        #expect(text(try again.system().read("a.json")) == "三")
        try again.openVault()
        w.settle()
        #expect(text(try Data(contentsOf: target(w, "a.json"))) == "三")
        #expect(try again.transfer().status.pendingBytes == 0)
    }

    @Test func 待っている間に変わっていたら両方を残す() throws {
        let w = try World(), store = try w.launch(), system = try store.system()
        try system.write("a.json", Data("一".utf8), expectedHash: nil)
        store.detachVault()
        try system.write("a.json", Data("自分".utf8), expectedHash: hash("一"))
        try write("よそ", target(w, "a.json"))
        try store.openVault()
        w.settle()
        #expect(text(try system.read("a.json")) == "よそ")
        #expect(system.conflicts == ["a.json"])
        #expect(text(try system.conflictedData("a.json")) == "自分")
        #expect(try store.transfer().status.systemConflicts == ["a.json"])
        try system.write("a.json", Data("自分".utf8), expectedHash: hash("よそ"))
        try system.discardConflict("a.json")
        #expect(system.conflicts.isEmpty)
        #expect(text(try Data(contentsOf: target(w, "a.json"))) == "自分")
    }

    @Test func 端末ごとのログは追記だけで移り入れ直しても前の分を消さない() throws {
        let w = try World(), store = try w.launch(), path = "flows/bindings/\(ipad).jsonl"
        try store.system().append(path, Data("一\n".utf8))
        #expect(text(try store.system().read(path)) == "一\n")
        w.settle()
        try store.system().append(path, Data("二\n".utf8))
        w.settle()
        #expect(text(try Data(contentsOf: target(w, path))) == "一\n二\n")

        // 書きかけで落ちた末尾は、次に続ける前に切り落とす。
        let log = files(w.home.journal, "jsonl")[0]
        try (Data(contentsOf: log) + Data("書きか".utf8)).write(to: log)
        let again = try w.launch()
        try again.system().append(path, Data("三\n".utf8))
        w.settle()
        #expect(text(try Data(contentsOf: target(w, path))) == "一\n二\n三\n")

        w.reinstall()
        let fresh = try w.launch()
        try fresh.system().append(path, Data("四\n".utf8))
        w.settle()
        #expect(text(try Data(contentsOf: target(w, path))) == "一\n二\n三\n四\n")
        try fresh.system().append(path, Data("五\n".utf8))
        w.settle()
        #expect(text(try Data(contentsOf: target(w, path))) == "一\n二\n三\n四\n五\n")
        #expect(try fresh.transfer().status.pendingBytes == 0)
    }

    @Test func ログの追記に失敗しても次で直る() throws {
        let w = try World(), store = try w.launch(), path = "metrics/x.jsonl"
        try store.system().append(path, Data("一\n".utf8))
        w.faults.fail(.partial, "x.jsonl")
        #expect(throws: Broken.self) { try store.system().append(path, Data("二二二\n".utf8)) }
        try store.system().append(path, Data("三\n".utf8))
        #expect(text(try store.system().read(path)) == "一\n三\n")
    }
}

/// 端末の中のキャッシュ（§3.6・§4.15）。
@Suite struct CacheTests {
    private func entry(_ text: String) -> SheetCache.Entry {
        .init(
            meta: .init(region: region, edition: "e-1", viewport: .init(x: 0, y: 120, zoom: 1.5), watermark: ["a/b": 3], strokes: ["pen": [UUID()]]),
            files: ["frame.png": Data(text.utf8), "pen.pkdrawing": Data([1, 2])])
    }

    @Test func 書いたものがそのまま読め壊れていれば無いものとして扱う() throws {
        let w = try World(), cache = SheetCache(root: w.root.appending(path: "c"))
        #expect(cache.bootstrap() == nil)
        let first = entry("一"), second = entry("二")
        try cache.saveBootstrap(first)
        try cache.saveBootstrap(second)
        #expect(cache.bootstrap() == second)
        try cache.saveRegion(region, first)
        #expect(cache.region(region) == first && cache.region("r-ch04") == nil)
        #expect(Files.allNames(in: cache.root) == ["bootstrap", "regions"])
        try write("違", cache.root.appending(path: "bootstrap/frame.png"))
        #expect(cache.bootstrap() == nil)
        Files.remove(cache.root.appending(path: "regions/\(region)/pen.pkdrawing"))
        #expect(cache.region(region) == nil)
        try cache.saveLayout("e-1", Data([9]))
        #expect(cache.layout("e-1") == Data([9]) && cache.layout("../x") == nil)
        #expect(throws: StoreError.self) { try cache.saveRegion("../x", first) }
    }

    @Test func 起動の状態は1秒にまとめて書く() throws {
        let w = try World(), store = try w.launch(open: false)
        var state = LaunchState(sheetID: w.sheetID, bookID: "b0042", region: region)
        store.updateLaunchState(state)
        #expect(!Files.exists(w.home.launchState))
        for y in 1...5 { state.viewport = .init(x: 0, y: Double(y), zoom: 1); store.updateLaunchState(state) }
        w.wait(1000)
        #expect(try w.launch(open: false).launchState == state)
        // 裏に回るときは待たない。
        let next = try w.launch(open: false)
        state.tool = "pen"
        next.updateLaunchState(state)
        next.enterBackground()
        #expect(try w.launch(open: false).launchState?.tool == "pen")
        try write("{", w.home.launchState)
        #expect(try w.launch(open: false).launchState == nil)
    }

    @Test func 一覧には端末の中のシートとVaultのシートが出る() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        w.settle()
        #expect(try store.catalog().map(\.ref) == [sheet.ref])
        // 入れ直すと、端末の中には無くなる。Vault の分から出る。
        w.reinstall()
        let again = try w.launch(), listed = try again.catalog()
        #expect(listed.map(\.ref) == [sheet.ref] && listed[0].title == sheet.manifest.title && listed[0].modifiedAt > 0)
    }

    @Test func よその置き場所のシートを何度足しても同じになる() throws {
        let w = try World(), (store, sheet) = try w.start()
        try sheet.draw()
        try sheet.flush()
        w.settle()
        let strokes = sheet.state.strokes.map(\.sid), source = store.home.journal.appending(path: store.openedVault!.id.rsString + "/sheets/" + sheet.ref.sheetID.rsString)
        let other = w.root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(throws: StoreError.sheetsOpen) { try store.adoptPackage(source) }
        try store.close(sheet)
        try store.openVault(.folder(other), switching: true)
        #expect(try store.catalog().isEmpty)
        for _ in 0..<2 { #expect(try store.adoptPackage(source) == sheet.ref) }
        let moved = try store.openSheet(sheet.ref)
        #expect(moved.state.strokes.map(\.sid) == strokes && moved.loadInk(moved.state.strokes).waiting.isEmpty)
        // 次の移し替えで、新しい Vault に入る。
        w.settle()
        #expect(try SheetPackage(opening: other.appending(path: "library").appending(path: SheetPackage.directoryName(title: sheet.manifest.title, bookID: sheet.ref.bookID))).manifest.sheetID == sheet.ref.sheetID)
    }
}
