import Foundation
import RSAppCore
import RSFormat
import RSStore

/// 書いたものの置き場所（§4.20）。アプリで 1 つだけ作り、動いている間ずっと持つ。
///
/// 保存場所をまだ選んでいない間は、端末の中のふつうのフォルダを Vault として使う。形はどちらも同じなので、
/// 後で iCloud Drive のフォルダを選んだら、中身をそのまま移せる。
public final class Storage: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// 選ばれたフォルダに、目印（`vault.json`）の無いノートがある。同期の途中かもしれないので、確かめてから使う
        case unmarked
        case unavailable
        case other(String)
    }
    /// 画面H に出す様子。
    public struct Status: Equatable, Sendable {
        public var isLocal: Bool
        /// 選んだフォルダに、いま届くか
        public var isReachable: Bool
        public var transfer: VaultTransfer.Status
        /// 24 時間を超えて移せていない
        public var isStale: Bool
    }
    /// 移し終えていない引っ越し（途中で落ちたときに、次の起動で続ける）。
    private struct Move: Codable { var from: UUID }

    public let store: Store
    private let home: StoreHome
    private let scheduler: any StoreScheduler
    private let coordinator: any VaultCoordinator
    private let resolver: any VaultResolver

    /// - Parameters:
    ///   - support: `Application Support/`
    ///   - resolver: ブックマークを URL にする（iOS）。端末の中のフォルダは、いつもここで解く
    public init(support: URL, device: String, coordinator: any VaultCoordinator = DirectCoordinator(), resolver: any VaultResolver = FolderResolver(),
                scheduler: any StoreScheduler = SystemScheduler(), tuning: StoreTuning = .proposed) throws {
        home = StoreHome(applicationSupport: support)
        self.scheduler = scheduler; self.coordinator = coordinator; self.resolver = resolver
        store = try Store(home: home, device: device, coordinator: coordinator, scheduler: scheduler, tuning: tuning)
    }

    /// 選ぶ前の置き場所
    var localRoot: URL { home.root.appending(path: "RSVault", directoryHint: .isDirectory) }
    private var movedRoot: URL { home.root.appending(path: "RSVault-moved", directoryHint: .isDirectory) }
    private var moveURL: URL { home.root.appending(path: "RSLocal/move.json") }

    /// 保存場所をまだ選んでいない。
    public var isLocal: Bool {
        switch store.location {
        case nil: true
        case .folder(let url)?: url.lastPathComponent == localRoot.lastPathComponent
        default: false
        }
    }
    public var status: Status {
        let transfer = (try? store.transfer().status) ?? VaultTransfer.Status()
        return Status(isLocal: isLocal, isReachable: store.openedVault != nil, transfer: transfer, isStale: transfer.isStale(at: scheduler.nowMS))
    }

    /// 裏の列で走らせる。移し替えと同じ列なので、途中で互いのファイルに触らない。
    private func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in scheduler.background { done.resume(with: Result { try work() }) } }
    }

    // MARK: 開く

    /// 前の場所を開く。まだ選んでいなければ、端末の中を使う。届かなくても、前に開いたシートは書ける。
    public func start() async throws {
        try await background { [self] in
            if isLocal {
                try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
                // 端末の中のパスは、アプリを入れ直すと変わる。覚えている値は使わない。
                try store.openVault(.folder(localRoot))
            } else {
                try store.openVault(resolver: resolver)
                try resumeMove()
            }
        }
    }

    /// `start()` が終わる前にシートを開いてよいか。前に使った場所のジャーナルがあれば、書き始められる（§5.4 A）。
    /// 初めての起動と、引っ越しの途中では、終わるまで待つ。
    public var canOpenEarly: Bool { store.location != nil && !Files.exists(moveURL) }

    /// 同じ場所の、作り直したブックマークを覚える（フォルダの名前が変わった、など）。
    public func renew(_ location: VaultLocation) async throws { try await background { [self] in _ = try store.openVault(location, resolver: resolver) } }

    /// 選んだ場所の名前。まだ選んでいないか、届かなければ nil。
    public var folderName: String? { isLocal ? nil : store.openedVault?.root.lastPathComponent }
    /// `_system/` のフォルダ。届かなければ nil。要素（クリップ棚）のように、フォルダごと置くものに使う。
    public var systemFolder: URL? { store.openedVault?.system }

    /// 保存場所を選ぶ。端末の中に書いていた分は、新しい場所に移す。シートはすべて閉じておくこと。
    /// - Parameter confirmed: 目印の無いノートがあるフォルダを、確かめた上で使う
    public func choose(_ location: VaultLocation, confirmed: Bool = false) async throws {
        for attempt in 1... {
            do { return try await background { [self] in try move(to: location, confirmed: confirmed) } } catch StoreError.sheetsOpen where attempt < 30 {
                // 手放したばかりのシートが、裏で閉じている途中。
                try? await Task.sleep(for: .milliseconds(100))
            } catch StoreError.markerMissing { throw Failure.unmarked } catch StoreError.unavailable { throw Failure.unavailable } catch let e as Failure { throw e } catch {
                throw Failure.other(StoreSheetSession.describe(error))
            }
        }
    }

    private func move(to location: VaultLocation, confirmed: Bool) throws {
        let root = try resolver.resolve(location)
        guard isLocal, let old = store.openedVault, Files.isDirectory(localRoot) else {
            try store.openVault(location, resolver: resolver, createMarker: confirmed, switching: true)
            return
        }
        let marker = root.appending(path: "vault.json")
        guard !Files.exists(marker), !Files.exists(root.appending(path: ".vault.json.icloud")) else {
            // もう使っている Vault。目印が違うので、端末の中の分をジャーナルに足して、いつもの移し替えに任せる。
            try Files.write(JSONEncoder().encode(Move(from: old.id)), to: moveURL)
            do { try store.openVault(location, resolver: resolver, switching: true) } catch { Files.remove(moveURL); throw error }
            try resumeMove()
            return
        }
        let hasNotes = ["library", "_system"].contains { !Files.names(root.appending(path: $0)).isEmpty }
        if hasNotes, !confirmed { throw Failure.unmarked }
        // 新しい場所。丸ごと写して、最後に同じ目印を置く。同じ Vault のままなので、ジャーナルも控えも続きから使える。
        // `.git` は Files.tree が隠しファイルを除くので、先にまとめて写す。一時名へ写してから名前を変え、半端なリポジトリを残さない。
        let oldGit = localRoot.appending(path: ".git"), newGit = root.appending(path: ".git"), temporaryGit = root.appending(path: ".git-reading-sheet-tmp")
        if Files.exists(oldGit), !Files.exists(newGit) {
            Files.remove(temporaryGit)
            try FileManager.default.copyItem(at: oldGit, to: temporaryGit)
            try FileManager.default.moveItem(at: temporaryGit, to: newGit)
        }
        for path in Files.tree(localRoot) where path != "vault.json" {
            let target = root.appending(path: path)
            guard Files.size(target).map({ $0 < Files.size(localRoot.appending(path: path)) ?? 0 }) ?? true else { continue }
            let data = try Data(contentsOf: localRoot.appending(path: path))
            try coordinator.write(at: target, timeout: store.tuning.lockTimeout) { try Files.write(data, to: $0) }
        }
        let mark = try Data(contentsOf: localRoot.appending(path: "vault.json"))
        try coordinator.write(at: marker, timeout: store.tuning.lockTimeout) { try Files.write(mark, to: $0) }
        try store.openVault(location, resolver: resolver)
        retire()
    }

    /// 端末の中の分を、選んだ Vault に足す。どこで落ちても、次の起動で続きからやり直せる。
    private func resumeMove() throws {
        guard let move = (try? Data(contentsOf: moveURL)).flatMap({ try? JSONDecoder().decode(Move.self, from: $0) }) else { return clean() }
        let journal = home.journal.appending(path: move.from.rsString)
        let library = localRoot.appending(path: "library")
        let packages = Files.names(library).map { library.appending(path: $0) } + Files.names(journal.appending(path: "sheets")).map { journal.appending(path: "sheets/" + $0) }
        for package in packages where Files.exists(package.appending(path: "sheet.json")) { try store.adoptPackage(package) }

        let system = try store.system(), logs = journal.appending(path: "system/logs"), pending = journal.appending(path: "system/pending")
        // 端末ごとの記録は行の足し合わせ、ほかは無いものだけを入れる。もうある型や設定は、選んだ Vault の方を残す。
        for path in Files.tree(logs) where try system.read(path) == nil { try system.append(path, try Data(contentsOf: logs.appending(path: path))) }
        for root in [pending, localRoot.appending(path: "_system")] {
            for path in Files.tree(root) where try system.read(path) == nil { try system.write(path, try Data(contentsOf: root.appending(path: path)), expectedHash: nil) }
        }
        Files.remove(moveURL)
        retire()
    }

    /// 移し終えた元のフォルダ。すぐには消さず、ジャーナルと同じ 14 日だけ残す。
    private func retire() {
        Files.remove(movedRoot)
        try? FileManager.default.moveItem(at: localRoot, to: movedRoot)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(scheduler.nowMS) / 1000)], ofItemAtPath: movedRoot.path)
    }
    private func clean() {
        guard let at = (try? FileManager.default.attributesOfItem(atPath: movedRoot.path))?[.modificationDate] as? Date else { return }
        if Double(scheduler.nowMS) / 1000 - at.timeIntervalSince1970 > Double(store.tuning.journalRetention) / 1000 { Files.remove(movedRoot) }
    }

    // MARK: シート

    /// 一覧（画面D）。最後に書いた順。
    public func sheets() async -> [JournalStore.Summary] {
        let store = store
        return await Task.detached {
            ((try? store.catalog()) ?? []).map { JournalStore.Summary(id: $0.ref.sheetID, bookID: $0.ref.bookID, title: $0.title, modifiedAt: Date(timeIntervalSince1970: Double($0.modifiedAt) / 1000)) }
        }.value
    }

    @MainActor public func sheet(_ id: UUID) async throws -> StoreSheetSession {
        let store = store
        let ref = try await Task.detached {
            guard let ref = try store.catalog().first(where: { $0.ref.sheetID == id })?.ref else { throw StoreError.unknownSheet(id) }
            return ref
        }.value
        return try await StoreSheetSession.open(ref, in: store)
    }

    /// 本のシートを開く。無ければ、見出し・章・付録のリージョンごと作る（§4.7。冪等）。
    @MainActor public func sheet(book id: String, title: String, chapters: [(id: String, title: String)]) async throws -> StoreSheetSession {
        let store = store
        let ref = try await Task.detached { try store.ensureSheet(bookID: id, title: title) }.value
        let session = try await StoreSheetSession.open(ref, in: store)
        let missing = JournalStore.regions(title: title, chapters: chapters, existing: session.state)
        if !missing.isEmpty { session.append(missing, ink: [], group: .automatic) }
        return session
    }

    // MARK: 前と裏

    /// 前に出た。移し残しを移し、60 秒ごとの走査を始める。
    public func enterForeground(onChange: @escaping @Sendable (ChangeSet) -> Void) { store.enterForeground(onChange: onChange) }
    /// 裏に回る。書き終えて、移し終えるまで待つ。
    public func enterBackground() async {
        let store = store
        // 協調ロックを待つことがあるので、メインでは呼ばない。
        await Task.detached { store.enterBackground() }.value
        // 移し替えは同じ列の先に入っている。これが返れば、終わっている。
        try? await background {}
    }
    /// 裏での時間が足りなくなった。残りは次に前に出たときに移す。
    public func expire() { try? store.transfer().expire() }

    /// 見つからなくなったシートを、手元の分から作り直す。
    public func restore(_ sheet: UUID) async throws { try await background { [store] in try store.restorePackage(sheet) } }
}

/// この層で使う、ファイルの小さな道具。
enum Files {
    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    static func size(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int }
    static func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    static func tree(_ root: URL, _ prefix: String = "") -> [String] {
        names(root).flatMap { name -> [String] in
            let url = root.appending(path: name)
            return isDirectory(url) ? tree(url, prefix + name + "/") : [prefix + name]
        }
    }
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}
