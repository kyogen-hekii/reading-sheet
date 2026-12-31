import Foundation
import RSFormat

/// コア層の入口。置き場所・シートの開閉・移し替え・走査をまとめて受け持つ（§3.4 の RSStore）。
///
/// 書き込みはどれも、まず端末内のジャーナルに入る。Vault（iCloud Drive）が開いていなくても、
/// 一度開いたことがあれば、シートを開いて書ける。
///
/// アプリで 1 つだけ作り、動いている間ずっと持つ。捨てると、開いているシートから Vault が見えなくなる。
public final class Store: @unchecked Sendable {
    private struct Current: Codable, Equatable {
        var vaultID: UUID
        /// folder / bookmark / container
        var kind: String
        var path: String?
        var bookmark: Data?

        init(vaultID: UUID, location: VaultLocation) {
            self.vaultID = vaultID
            switch location {
            case .folder(let url): kind = "folder"; path = url.path
            case .bookmark(let data): kind = "bookmark"; bookmark = data
            case .container(let name): kind = "container"; path = name
            }
        }
        var location: VaultLocation? {
            switch kind {
            case "folder": return path.map { .folder(URL(filePath: $0)) }
            case "bookmark": return bookmark.map(VaultLocation.bookmark)
            case "container": return .container(path)
            default: return nil
            }
        }
    }
    private struct TransferMemory: Codable { var lastSuccessAt: Int64 }

    /// Vault が決まってから作るもの。
    private final class Bound: Sendable {
        let vaultID: UUID
        let paths: JournalPaths
        let index: PackageIndex
        let scanner: Scanner
        let system: SystemFileStore
        let transfer: VaultTransfer
        init(vaultID: UUID, paths: JournalPaths, index: PackageIndex, scanner: Scanner, system: SystemFileStore, transfer: VaultTransfer) {
            self.vaultID = vaultID; self.paths = paths; self.index = index
            self.scanner = scanner; self.system = system; self.transfer = transfer
        }
    }

    public let home: StoreHome
    public let device: String
    public let tuning: StoreTuning
    /// この端末の時計。どのシートでも同じものを使う。
    public let clock: HLC
    private let scheduler: any StoreScheduler
    private let coordinator: any VaultCoordinator
    private let openFile: @Sendable (URL) throws -> any AppendFile
    private let launch: LaunchStateStore

    private let lock = NSLock()
    private var bound: Bound?
    private var vault: Vault?
    private var sessions: [UUID: SheetSession] = [:]
    /// 開いている数（同じシートを別のウィンドウでも開ける。§5.9）
    private var holders: [UUID: Int] = [:]
    /// Vault に置いた最後のチェックポイントの量（シートごと）
    private var checkpointed: [UUID: Checkpoint.Volume] = [:]
    /// 開く・閉じるを 1 つずつにする。`lock` より先に取る。
    private let opening = NSLock()
    private var scanTicket = 0
    /// 移し替えと、その後の保守が終わったときに呼ぶ（git のような Vault の外側の仕事用）。
    private var transferListener: (@Sendable (VaultTransfer.Status) -> Void)?

    /// - Parameters:
    ///   - device: `ipad-<8桁>`（Keychain に保存した値。§4.3）
    ///   - coordinator: 協調ロック。iOS では NSFileCoordinator の実装を渡す
    public convenience init(
        home: StoreHome, device: String, coordinator: any VaultCoordinator = DirectCoordinator(),
        scheduler: any StoreScheduler = SystemScheduler(), tuning: StoreTuning = .proposed
    ) throws {
        try self.init(home: home, device: device, coordinator: coordinator, scheduler: scheduler, tuning: tuning) { try DiskAppendFile(url: $0) }
    }

    /// 試験では、書き込みの失敗を起こすファイルを `openFile` で差し込む。
    init(
        home: StoreHome, device: String, coordinator: any VaultCoordinator, scheduler: any StoreScheduler, tuning: StoreTuning,
        openFile: @escaping @Sendable (URL) throws -> any AppendFile
    ) throws {
        try home.prepare()
        self.home = home; self.device = device; self.coordinator = coordinator; self.scheduler = scheduler; self.tuning = tuning
        self.openFile = openFile
        clock = HLC(device: device, now: { scheduler.nowMS })
        launch = LaunchStateStore(url: home.launchState, scheduler: scheduler, delay: tuning.launchStateDelay)
        if let current { bind(current.vaultID) }
    }

    private var currentURL: URL { home.journal.appending(path: "current.json") }
    private var current: Current? { Files.decode(Current.self, from: currentURL) }

    // MARK: Vault

    public var openedVault: Vault? { lock.withLock { vault } }
    /// 前に選んだ場所。nil なら、まだ選んでいない（画面A）。
    public var location: VaultLocation? { current?.location }

    /// 前に選んだ場所を開く。
    @discardableResult
    public func openVault(resolver: any VaultResolver = FolderResolver()) throws -> Vault {
        guard let location else { throw StoreError.needsPick }
        return try openVault(location, resolver: resolver)
    }

    /// 場所を選んで開く（§3.4）。失敗は `StoreError` の `.needsPick`・`.stale`・`.unavailable` など。
    ///
    /// - Parameters:
    ///   - createMarker: `vault.json` の無いフォルダに、確かめた後で目印を作る
    ///   - switching: いまのと違う Vault に切り替える（確かめた後で）。シートはすべて閉じておくこと。
    ///     前の Vault のジャーナルは残り、選び直せば続きから移る
    @discardableResult
    public func openVault(
        _ location: VaultLocation, resolver: any VaultResolver = FolderResolver(), createMarker: Bool = false, switching: Bool = false
    ) throws -> Vault {
        opening.lock()
        defer { opening.unlock() }
        let opened = try Vault.open(
            at: try resolver.resolve(location), device: device, coordinator: coordinator, timeout: tuning.lockTimeout,
            now: Date(timeIntervalSince1970: Double(scheduler.nowMS) / 1000), createMarker: createMarker)
        let (expected, hasSheets) = lock.withLock { (bound?.vaultID, !sessions.isEmpty) }
        if let expected, expected != opened.id {
            guard switching else { throw StoreError.differentVault(expected: expected, found: opened.id) }
            guard !hasSheets else { throw StoreError.sheetsOpen }
        }
        // 場所を先に残す。ここで落ちても、次の起動で同じ Vault を開くだけで済む。
        let next = Current(vaultID: opened.id, location: location)
        if next != current { try Files.write(Files.encode(next), to: currentURL) }
        if expected != opened.id { bind(opened.id) }
        let (nextBound, open) = lock.withLock {
            vault = opened
            return (self.bound!, Array(sessions.values))
        }
        nextBound.system.attach(opened)
        nextBound.transfer.vaultOpened()
        for session in open { refreshLater(session) }
        return opened
    }

    /// 使えなくなった（サインアウトなど）。書く操作はそのまま続けられる。
    public func detachVault() {
        let bound = lock.withLock { vault = nil; return self.bound }
        bound?.system.attach(nil)
    }

    private func bind(_ id: UUID) {
        let paths = JournalPaths(home: home, vaultID: id), cache = home.cache.appending(path: id.rsString)
        let index = PackageIndex(cacheFile: cache.appending(path: "packages.json"))
        let scanner = Scanner(
            file: cache.appending(path: "scan.json"), paths: paths, device: device, index: index, coordinator: coordinator,
            timeout: tuning.lockTimeout)
        let scheduler = scheduler
        let transfer = VaultTransfer(
            scheduler: scheduler, tuning: tuning, lastSuccess: Files.decode(TransferMemory.self, from: paths.status)?.lastSuccessAt,
            work: { [weak self] in self?.moveAll(shouldStop: $0) ?? .init() }, finished: { [weak self] in self?.maintain($0) })
        let system = SystemFileStore(
            paths: paths, copies: cache.appending(path: "system"), coordinator: coordinator, tuning: tuning, now: { scheduler.nowMS },
            openFile: openFile, journalChanged: { [weak transfer] in transfer?.journalChanged($0) },
            didWrite: { [weak self, scanner] path, hash in
                if let vault = self?.openedVault { scanner.noteOwnWrite(path, hash: hash, vault: vault) }
            })
        let next = Bound(vaultID: id, paths: paths, index: index, scanner: scanner, system: system, transfer: transfer)
        lock.withLock {
            bound = next
            vault = nil
            checkpointed = [:]
        }
        // 前の起動の移し残し。
        let engine = engine(next)
        for sheet in paths.sheetIDs() {
            let rest = engine.pending(sheet, active: [:])
            transfer.restore(pendingBytes: rest.bytes, since: rest.since)
        }
        let rest = system.pending()
        transfer.restore(pendingBytes: rest.bytes, since: rest.since)
    }

    private func requireBound() throws -> Bound {
        guard let bound = lock.withLock({ bound }) else { throw StoreError.needsPick }
        return bound
    }

    private func engine(_ bound: Bound) -> TransferEngine {
        let scheduler = scheduler
        return TransferEngine(
            paths: bound.paths, device: device, index: bound.index, coordinator: coordinator, tuning: tuning, now: { scheduler.nowMS })
    }

    /// まだ場所を選んでいなければ `StoreError.needsPick`。
    public func transfer() throws -> VaultTransfer { try requireBound().transfer }

    /// 移し替えとチェックポイント・掃除が終わったとき。裏の列で呼ばれるので、重い仕事は別の列へ回す。
    public func onTransferFinished(_ listener: @escaping @Sendable (VaultTransfer.Status) -> Void) {
        lock.withLock { transferListener = listener }
    }
    public func system() throws -> SystemFileStore { try requireBound().system }

    // MARK: シート

    /// 本のシート。無ければ作る。何度呼んでも、2 台で同時に呼んでも、同じシートになる（§3.4・§4.3）。
    public func ensureSheet(bookID: String, title: String) throws -> SheetRef {
        opening.lock()
        defer { opening.unlock() }
        let bound = try requireBound()
        let ref = SheetRef(sheetID: RSID.sheet(bookID: bookID), bookID: bookID)
        let package = bound.paths.sheet(ref.sheetID)
        guard !Files.exists(package.appending(path: "sheet.json")) else { return ref }
        if let data = manifestInVault(ref.sheetID, bound) {
            // ほかの端末か、入れ直す前の自分が作っている。同じものを手元に置く。
            try Files.write(data, to: package.appending(path: "sheet.json"))
            return ref
        }
        let now = Date(timeIntervalSince1970: Double(scheduler.nowMS) / 1000)
        let manifest = SheetManifest(bookID: bookID, title: title, device: device, createdAt: now)
        try Files.write(try manifest.json.prettyPrinted(), to: package.appending(path: "sheet.json"))
        bound.transfer.journalChanged(Files.size(package.appending(path: "sheet.json")) ?? 0)
        return ref
    }

    private func manifestInVault(_ sheetID: UUID, _ bound: Bound) -> Data? {
        guard let vault = openedVault, let package = bound.index.find(sheetID, in: vault) else { return nil }
        return try? Data(contentsOf: package.appending(path: "sheet.json"))
    }

    /// 知っているシート（ジャーナルにあるものと Vault にあるもの）。
    public func sheets() throws -> [SheetRef] {
        let bound = try requireBound()
        var out = openedVault.map { bound.index.packages(in: $0).map { SheetRef(sheetID: $0.sheetID, bookID: $0.bookID) } } ?? []
        let known = Set(out.map(\.sheetID))
        for id in bound.paths.sheetIDs() where !known.contains(id) {
            if let package = try? SheetPackage(opening: bound.paths.sheet(id)) { out.append(SheetRef(sheetID: id, bookID: package.manifest.bookID)) }
        }
        return out.sorted { $0.bookID.utf8.lexicographicallyPrecedes($1.bookID.utf8) }
    }

    /// 一覧（画面D）に出すシート。最後に書いた順。ファイルの日時を見るので、裏から呼ぶこと。
    public func catalog() throws -> [SheetInfo] {
        let bound = try requireBound()
        var out: [UUID: SheetInfo] = [:]
        func add(_ id: UUID, _ bookID: String, _ title: String, _ package: URL) {
            let paths = ["sheet.json"] + Files.tree(package.appending(path: "ops")).map { "ops/" + $0 }
            let modified = paths.compactMap { Files.stamp(package.appending(path: $0))?.modified }.max() ?? 0
            var info = out[id] ?? SheetInfo(ref: SheetRef(sheetID: id, bookID: bookID), title: title, modifiedAt: 0)
            info.modifiedAt = max(info.modifiedAt, modified / 1000)
            out[id] = info
        }
        for id in bound.paths.sheetIDs() {
            let package = bound.paths.sheet(id)
            if let manifest = try? SheetPackage(opening: package).manifest { add(id, manifest.bookID, manifest.title, package) }
        }
        if let vault = openedVault {
            for entry in bound.index.packages(in: vault) { add(entry.sheetID, entry.bookID, entry.title, vault.library.appending(path: entry.path)) }
        }
        return out.values.sorted { ($0.modifiedAt, $0.ref.bookID) > ($1.modifiedAt, $1.ref.bookID) }
    }

    /// 全部のシートの交換ログ（§4.14）。使った額を数え直すために、起動したときに読む。裏から呼ぶこと。
    ///
    /// 手元のジャーナルと Vault の両方を読むので、同じ行が 2 度出ることがある（`xid` で見分ける）。
    public func exchangeLogs() throws -> [(bookID: String, data: Data)] {
        let bound = try requireBound()
        var out: [(bookID: String, data: Data)] = []
        func add(_ bookID: String, _ package: URL) {
            let folder = package.appending(path: "llm")
            for name in Files.tree(folder) where name.hasSuffix(".jsonl") {
                if let data = try? Data(contentsOf: folder.appending(path: name)) { out.append((bookID, data)) }
            }
        }
        for id in bound.paths.sheetIDs() {
            let package = bound.paths.sheet(id)
            if let manifest = try? SheetPackage(opening: package).manifest { add(manifest.bookID, package) }
        }
        if let vault = openedVault { for entry in bound.index.packages(in: vault) { add(entry.bookID, vault.library.appending(path: entry.path)) } }
        return out
    }

    /// よその置き場所にあるパッケージを、いまの Vault のジャーナルに足す（保存場所を後から選んだとき）。
    ///
    /// 足すだけのログと、名前が中身で決まるファイルしか無いので、何度呼んでも、途中で落ちても同じ結果になる。
    /// もうあるファイルは、長い方を残す。シートは閉じておくこと。Vault には、次の移し替えで入る。
    @discardableResult
    public func adoptPackage(_ source: URL) throws -> SheetRef {
        opening.lock()
        defer { opening.unlock() }
        let bound = try requireBound()
        let manifest = try SheetPackage(opening: source).manifest
        guard lock.withLock({ sessions[manifest.sheetID] }) == nil else { throw StoreError.sheetsOpen }
        let journal = bound.paths.sheet(manifest.sheetID)
        var bytes = 0
        // op から先に見えないように、指される側から写す。`sheet.json` は、行き先にもうあればそちらを残す。
        for file in JournalFile.list(source) where file.kind != .snapshot && file.kind != .view {
            let target = journal.appending(path: file.path)
            if let have = Files.size(target), !file.kind.isAppendOnly || have >= file.size { continue }
            if file.kind == .manifest, let theirs = manifestInVault(manifest.sheetID, bound) {
                try Files.write(theirs, to: target)
                continue
            }
            try Files.write(try Data(contentsOf: source.appending(path: file.path)), to: target)
            bytes += file.size
        }
        // 前に作ったチェックポイントは、足した分を含まない。
        try cache(manifest.sheetID).removeCheckpoint()
        if bytes > 0 { bound.transfer.journalChanged(bytes) }
        return SheetRef(sheetID: manifest.sheetID, bookID: manifest.bookID)
    }

    /// この端末にあるシートか。Vault が開いていなくても分かる。
    public func hasSheet(_ sheetID: UUID) -> Bool {
        lock.withLock { bound }.map { Files.exists($0.paths.sheet(sheetID).appending(path: "sheet.json")) } ?? false
    }

    /// いま開いているシート。
    public func openedSheet(_ sheetID: UUID) -> SheetSession? { lock.withLock { sessions[sheetID] } }

    public func cache(_ sheetID: UUID) throws -> SheetCache {
        SheetCache(root: home.cache.appending(path: try requireBound().vaultID.rsString + "/" + sheetID.rsString))
    }

    /// シートを開く（§3.4）。もう開いていれば同じものを返す。開いた回数だけ `close` を呼ぶこと。
    ///
    /// 端末の中のチェックポイントがあれば、Vault に触らずにすぐ返る。その後の変更と残りの履歴は裏で読み、
    /// `SheetSession.pendingMerge` に届く。チェックポイントが無いか壊れていれば、ログから作り直す（「履歴から復元中」）。
    /// この場合は協調ロックと取り寄せを待つことがあるので、裏から呼ぶこと。
    ///
    /// 見えているリージョンのインクは、`SheetSession.cache` の `bootstrap()`・`region(_:)` から先に出す。
    public func openSheet(_ ref: SheetRef, progress: (@Sendable (LoadProgress) -> Void)? = nil) throws -> SheetSession {
        opening.lock()
        defer { opening.unlock() }
        let opened = lock.withLock { () -> SheetSession? in
            guard let session = sessions[ref.sheetID] else { return nil }
            holders[ref.sheetID, default: 0] += 1
            return session
        }
        if let opened { return opened }
        let bound = try requireBound()
        let journal = bound.paths.sheet(ref.sheetID)
        if !Files.exists(journal.appending(path: "sheet.json")) {
            guard let data = manifestInVault(ref.sheetID, bound) else { throw StoreError.unknownSheet(ref.sheetID) }
            try Files.write(data, to: journal.appending(path: "sheet.json"))
        }
        let manifest = try SheetPackage(opening: journal).manifest
        let cache = try cache(ref.sheetID)

        let locate: @Sendable () -> URL? = { [weak self, index = bound.index] in
            guard let vault = self?.openedVault else { return nil }
            return index.find(ref.sheetID, in: vault)
        }
        func loader(_ vault: URL?) -> LogLoader {
            LogLoader(device: device, journal: journal, vault: vault, coordinator: coordinator, timeout: tuning.lockTimeout)
        }
        let loaded: LogLoader.Loaded
        if let saved = cache.checkpoint(), let resumed = loader(nil).resume(from: saved.snapshot, latestHLC: saved.latest) {
            loaded = resumed
        } else {
            let loader = loader(locate())
            loaded = try loader.resumeFromVault() ?? loader.full(progress: progress)
        }

        let session = SheetSession(
            ref: ref, manifest: manifest, cache: cache,
            env: .init(
                device: device, journal: journal, clock: clock, tuning: tuning, scheduler: scheduler, coordinator: coordinator,
                openFile: openFile, vaultPackage: locate, journalChanged: { [weak transfer = bound.transfer] in transfer?.journalChanged($0) }),
            loaded: loaded)
        lock.withLock {
            sessions[ref.sheetID] = session
            holders[ref.sheetID] = 1
        }
        refreshLater(session)
        return session
    }

    /// 自分のジャーナルのうち、水位より後の op。起動用キャッシュが古いまま残ったときに、シートを開くのを待たずに
    /// 重ねる分（§3.6 の段階 2）。Vault には触らない。
    public func journalOps(_ ref: SheetRef, after watermark: [String: Int]) throws -> [Op] {
        LogLoader(
            device: device, journal: try requireBound().paths.sheet(ref.sheetID), vault: nil, coordinator: coordinator, timeout: tuning.lockTimeout
        ).own(after: watermark)
    }

    private func refreshLater(_ session: SheetSession) {
        scheduler.background { [weak session] in _ = try? session?.refresh() }
    }

    /// 残りを書いて閉じ、すぐに移し替える。ほかでも開いていれば、書くだけで閉じない。書けなければ投げ、開いたままにする。
    public func close(_ session: SheetSession) throws {
        opening.lock()
        defer { opening.unlock() }
        let id = session.ref.sheetID
        guard lock.withLock({ sessions[id] }) === session else { return }
        if lock.withLock({ holders[id] ?? 1 }) > 1 {
            try session.flush()
            lock.withLock { holders[id]! -= 1 }
            return
        }
        try session.close()
        lock.withLock {
            sessions[id] = nil
            holders[id] = nil
        }
        try transfer().request(.close)
    }

    /// ユーザーが「戻す」を選んだ。見つからないパッケージを、ジャーナルから作り直す。
    ///
    /// ジャーナルから消した後（14 日）の分は戻らない。
    public func restorePackage(_ sheetID: UUID) throws {
        let bound = try requireBound()
        var ledger = Ledger.load(bound.paths.ledger(sheetID))
        ledger.entries = ledger.entries.filter(\.value.purged)
        ledger.entries["sheet.json"] = nil
        try ledger.save(bound.paths.ledger(sheetID))
        bound.transfer.request(.foreground)
    }

    // MARK: 前面と裏

    /// 前面に来た。移し残しをすぐ移し、走査して、以後 60 秒ごとに走査を続ける。
    /// - Parameter onChange: 変更があったときに、裏で呼ぶ
    public func enterForeground(onChange: @escaping @Sendable (ChangeSet) -> Void) {
        let ticket = lock.withLock { scanTicket += 1; return scanTicket }
        try? transfer().request(.foreground)
        keepScanning(ticket, onChange)
    }

    private func keepScanning(_ ticket: Int, _ onChange: @escaping @Sendable (ChangeSet) -> Void) {
        scheduler.background { [weak self] in
            guard let self, self.lock.withLock({ self.scanTicket == ticket }) else { return }
            if let changes = try? self.scan(), !changes.isEmpty { onChange(changes) }
            self.scheduler.after(self.tuning.scanInterval) { [weak self] in self?.keepScanning(ticket, onChange) }
        }
    }

    /// 裏に回る。先にジャーナルへ書き終えてから移す（§4.20）。
    ///
    /// iOS では `beginBackgroundTask` を取ってから呼び、期限が来たら `VaultTransfer.expire()` を呼ぶ。
    public func enterBackground() {
        let open = lock.withLock { () -> [SheetSession] in
            scanTicket += 1
            return Array(sessions.values)
        }
        for session in open { try? session.flush() }
        launch.flush()
        try? transfer().request(.background)
        // 移した後に、次の起動のためのチェックポイントを作る。間に合わなくても、次の起動がログを余分に読むだけ。
        scheduler.background { for session in open { try? session.saveCheckpoint(always: true) } }
    }

    // MARK: 走査

    /// Vault の変更を見る（§3.4）。ファイルを読むので、裏から呼ぶこと。
    ///
    /// 開いているシートにほかの書き手の op があれば、続けて裏で読み、`SheetSession.pendingMerge` に届ける。
    public func scan() throws -> ChangeSet {
        let bound = try requireBound()
        guard let vault = openedVault else { throw StoreError.unavailable }
        guard Files.isDirectory(vault.root) else { throw StoreError.unavailable }
        let changes = bound.scanner.scan(vault)
        for id in Set(changes.foreignOps.map(\.sheetID)) {
            if let session = lock.withLock({ sessions[id] }) { refreshLater(session) }
        }
        return changes
    }

    /// 配送を取り込み終えた。呼ぶまでは、走査のたびに知らせ続ける（受信中のものがそろうのを待てるように）。
    public func acknowledge(_ delivery: DeliveryNotice) throws { try requireBound().scanner.acknowledge(delivery) }

    // MARK: 起動の状態

    public var launchState: LaunchState? { launch.current }
    public func updateLaunchState(_ state: LaunchState) { launch.update(state) }

    // MARK: 移し替えの中身

    private func moveAll(shouldStop: () -> Bool) -> VaultTransfer.Report {
        var report = VaultTransfer.Report()
        guard let bound = lock.withLock({ bound }) else { return report }
        let engine = engine(bound)
        for session in lock.withLock({ Array(sessions.values) }) { try? session.flush() }
        // 移している間に開かれることもあるので、長さはシートごとに、その場で聞く。
        func active(_ id: UUID) -> [String: Int] { lock.withLock { sessions[id] }?.activeLengths ?? [:] }
        var errors: [String] = []
        if let vault = openedVault, Files.isDirectory(vault.root) {
            for id in bound.paths.sheetIDs() {
                do { _ = try engine.transfer(id, to: vault, active: active(id), shouldStop: shouldStop) } catch let error as StoreError where error == .packageMissing(id) {
                    report.missingPackages.append(id)
                } catch {
                    errors.append("\(id.rsString): \(error)")
                }
            }
            do { try bound.system.transfer(shouldStop: shouldStop) } catch { errors.append("_system: \(error)") }
        } else {
            errors.append("\(StoreError.unavailable)")
        }
        var oldest: [Int64] = []
        for id in bound.paths.sheetIDs() where !report.missingPackages.contains(id) {
            let rest = engine.pending(id, active: active(id))
            report.remainingBytes += rest.bytes
            if let since = rest.since { oldest.append(since) }
        }
        let rest = bound.system.pending()
        report.remainingBytes += rest.bytes
        if let since = rest.since { oldest.append(since) }
        report.oldestPending = oldest.min()
        report.systemConflicts = bound.system.conflicts
        report.error = errors.isEmpty ? nil : errors.joined(separator: "\n")
        if errors.isEmpty { try? Files.write(Files.encode(TransferMemory(lastSuccessAt: scheduler.nowMS)), to: bound.paths.status) }
        return report
    }

    /// 移し終えた後の、急がない仕事。
    private func maintain(_ status: VaultTransfer.Status) {
        guard let bound = lock.withLock({ bound }) else { return }
        let open = lock.withLock { sessions }
        for session in open.values { try? session.saveCheckpoint() }
        guard status.lastError == nil, let vault = openedVault else { return }
        for session in open.values { try? checkpointIfDue(session, vault, bound) }
        engine(bound).clean(bound.paths.sheetIDs().map { ($0, open[$0]?.activeLengths ?? [:]) }, vault: vault)
        lock.withLock { transferListener }?(status)
    }

    /// Vault の `snapshots/` に置くチェックポイント（§4.16）。
    private func checkpointIfDue(_ session: SheetSession, _ vault: Vault, _ bound: Bound) throws {
        let id = session.ref.sheetID
        guard Checkpoint.isDue(session.volume, last: nil, tuning: tuning), let package = bound.index.find(id, in: vault) else { return }
        let directory = "snapshots/" + device
        if lock.withLock({ checkpointed[id] }) == nil, let name = Files.names(in: package.appending(path: directory)).last,
            let data = try? Data(contentsOf: package.appending(path: directory + "/" + name)), let old = try? Snapshot(decoding: data)
        {
            lock.withLock { checkpointed[id] = Checkpoint.Volume(old.upto) }
        }
        guard Checkpoint.isDue(session.volume, last: lock.withLock { checkpointed[id] }, tuning: tuning) else { return }
        // Vault に移し終えた op だけから作る。ほかの端末が、まだ見えない op を指す `upto` を読まないように。
        let loader = LogLoader(
            device: device, journal: bound.paths.root.appending(path: "none"), vault: package, coordinator: coordinator, timeout: tuning.lockTimeout)
        let loaded = try loader.full()
        guard loaded.unreadable.isEmpty, let latest = loaded.view.latestHLC else { return }
        let snapshot = Snapshot(state: loaded.view.state, upto: loaded.view.positions)
        let data = try snapshot.encoded()
        try Files.write(data, to: bound.paths.sheet(id).appending(path: directory + "/" + Checkpoint.fileName(latest)))
        lock.withLock { checkpointed[id] = Checkpoint.Volume(snapshot.upto) }
        bound.transfer.journalChanged(data.count)
    }
}
