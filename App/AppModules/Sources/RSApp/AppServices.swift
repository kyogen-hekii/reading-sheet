import Foundation
import Network
import RKListen
import RSAppCore
import RSAppLink
import RSCanvas
import RSCanvasCore
import RSFlow
import RSFormat
import RSObjects
import RSPDF
import RSSpeech
import struct RSStore.ChangeSet
import enum RSStore.StoreError
import enum RSStore.VaultLocation
import struct RSLLM.APIKeySource
import UIKit

/// アプリの部品を 1 か所で作って、つなぐ所。
@MainActor public final class AppServices {
    public static let shared = AppServices()

    public var books: any BookSource
    /// Claude を使う仕事（問い・清書・赤ペン・結論・手書きの文字起こし）。シートごとの口は `helper(for:)`
    let assistant: Assistant
    /// S1・S2・S10 の結果で切り替える（`CanvasPlan.fallback`）
    public var canvasPlan = CanvasPlan.standard

    /// この端末の名前（op の作者。§4.3）
    public let device: String
    /// `Library/Application Support/`
    let support: URL
    /// `Library/Caches/`
    let caches: URL
    /// シートと本の置き場所（§4.20）。選ぶ前は端末の中、選んだ後は iCloud Drive のフォルダ
    let storage: Storage
    let bookShelf: BookShelf
    /// Files で選んだ本の配送ルート（SMB 共有）
    let bookDelivery: BookDelivery
    /// ノートの履歴を GitHub へ送る
    let gitSync: VaultGitSync
    /// PDF 文書の置き場所。いまは端末の中だけ
    let store: JournalStore
    let shelf: PatternShelf
    let flows: FlowStore
    /// 要素（クリップ棚）。保存場所に届かない間は使えない
    var elements: ElementShelf? { storage.systemFolder.map(ElementShelf.init(system:)) }
    private let resolver = BookmarkResolver()
    /// 前の保存場所を開いているところ
    @MainActor private final class Opening {
        var task: Task<Void, Never>?
        func wait() async { await task?.value }
    }
    private let first: Opening
    private var starting: Task<Void, Never>? { get { first.task } set { first.task = newValue } }
    private var isInForeground = false
    /// 前に選んだ保存場所を開けなかった理由
    private(set) var storageProblem: String?

    let images = ImageStore()
    let metrics = CoreTextMetrics()
    let clipboard = Clipboard<Clipping>()
    let audio: ChapterAudio
    let player = ChapterPlayer()
    let speaker = Speaker()
    let dictation = Dictation()
    let recorder = Recorder()
    /// 録音メモの再生
    let memo = FilePlayer()
    let notifier = Notifier()

    let onSettings = Signal<AppSettings>()
    let onImages = Signal<Void>()
    let onPlayer = Signal<ChapterPlayer.Event>()
    /// 音声を作っている章と、その進み（0〜1）
    let onAudio = Signal<(String, Double)>()
    let onFlows = Signal<Void>()
    /// シートか本の一覧が変わった
    let onLibrary = Signal<Void>()
    /// 保存場所の様子が変わった
    let onStorage = Signal<Void>()
    /// ネットワークにつながった。待っていた問いを送れる
    let onOnline = Signal<Void>()

    private let settingsFile: LocalFile<AppSettings>, launchFile: LocalFile<LaunchState>
    private(set) var settings: AppSettings
    private(set) var isOnline = true
    private let network = NWPathMonitor()
    /// 開いているシート。同じシートを 2 つの窓で開いても、書き手は 1 つにする
    private var open: [String: Open] = [:]
    private struct Open { weak var session: (any SheetSession)? }
    private var opening: [String: Task<any SheetSession, any Error>] = [:]
    /// 本の配送ルートを、前に出ている間だけ定期的に見る
    private var bookScanning: Task<Void, Never>?

    private init() {
        let fm = FileManager.default
        support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let local = support.appending(path: "RSLocal", directoryHint: .isDirectory)
        let id = LocalFile<String>(local.appending(path: "device.json"))
        if let known = id.load() { device = known } else {
            device = RSID.device(prefix: "ipad")
            try? id.save(device)
        }
        settingsFile = LocalFile(local.appending(path: "settings.json")); launchFile = LocalFile(local.appending(path: "launch_state.json"))
        settings = settingsFile.load() ?? AppSettings()
        store = JournalStore(applicationSupport: support, vaultID: "local")
        let delivery = BookDelivery(file: LocalFile(local.appending(path: "book_delivery.json")))
        bookDelivery = delivery
        do {
            storage = try Storage(support: support, device: device, coordinator: FileCoordination(), resolver: resolver)
            bookShelf = try BookShelf(storage, deliveryRoot: { [delivery] in delivery.rootState })
            let settingsForGit = settingsFile
            let git = VaultGitSync(store: storage.store, remoteURL: { settingsForGit.load()?.gitRemoteURL ?? "" }, token: { GitHubKeyStore.load() })
            gitSync = git
            storage.store.onTransferFinished { [weak git] status in git?.transferFinished(status) }
        } catch {
            // 端末の中に 1 つもファイルを作れない。書いたものを残せないまま動かすより、止める。
            fatalError("保存の用意ができない: \(error)")
        }
        books = bookShelf
        let first = Opening()
        self.first = first
        // 図の線がつぶれないように、写真のほかは PNG で送る。大きさは §6.5 のとおり、長い辺 1,568 画素まで。
        assistant = Assistant(storage, books: bookShelf, device: device, key: APIKeySource { KeyStore.load() }, image: { url in
            guard let picture = PictureFile.decode(url, maxPixels: 1568).map(UIImage.init(cgImage:)) else { return nil }
            if ["jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased()) { return picture.jpegData(compressionQuality: 0.85).map { ($0, "image/jpeg") } }
            return picture.pngData().map { ($0, "image/png") }
        }, ready: { await first.wait() })
        shelf = PatternShelf(files: VaultFolder(storage))
        flows = FlowStore(files: VaultFolder(storage, "flows/"), author: OpAuthor(clock: HLC(device: device)))
        audio = ChapterAudio(caches: caches)
        audio.reading = settings.reading
        player.rate = settings.speechRate
        gitSync.notify = { [weak self] in Task { @MainActor in self?.onStorage.send(()) } }

        images.onArrival { [weak self] in Task { @MainActor in self?.onImages.send(()) } }
        audio.onProgress = { [weak self] id, p in self?.onAudio.send((id, p)) }
        player.onEvent = { [weak self] in self?.onPlayer.send($0) }
        network.pathUpdateHandler = { @Sendable [weak self] path in
            let on = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != on else { return }
                self.isOnline = on
                if on { self.onOnline.send(()); self.gitSync.request() }
            }
        }
        network.start(queue: DispatchQueue(label: "rs.network"))
        _ = bookDelivery.restore()
        startStorage()
    }

    // MARK: 保存場所

    /// 前の保存場所を開く。届かなくても、手元のジャーナルにあるシートは書ける。
    private func startStorage() {
        starting = Task { [storage, resolver] in
            do {
                try await storage.start()
                storageProblem = nil
                if let mark = resolver.renewed() { try? await storage.renew(.bookmark(mark)) }
            } catch { storageProblem = Self.reason(error) }
            onStorage.send(())
            arrived(ChangeSet(), isFirst: true)
            gitSync.request()
        }
    }
    private static func reason(_ error: any Error) -> String {
        switch error {
        case StoreError.stale, StoreError.needsPick: "前に選んだフォルダを開けませんでした。選び直してください"
        case StoreError.unavailable, StoreError.lockTimeout, Storage.Failure.unavailable: "選んだフォルダに、いまは届きません"
        case StoreError.markerMissing: "選んだフォルダに、目印のファイル（vault.json）が見つかりません。iCloud の同期が終わると直ることがあります"
        case StoreError.unsupportedVault: "このフォルダは、新しい版の ReadingSheet で作られています"
        case StoreError.differentVault: "フォルダの中身が、前に選んだものと違います。選び直してください"
        default: "保存場所を開けませんでした（\(error)）"
        }
    }

    /// 走査で見つかったもの。届いた本を取り込み、一覧と運び方を新しくする。
    private func arrived(_ changes: ChangeSet, isFirst: Bool = false) {
        Task { [bookShelf] in
            await Task.detached(priority: .utility) {
                bookShelf.takeDeliveries(changes)
                if isFirst { bookShelf.refreshIndex() }
            }.value
            onLibrary.send(())
            let paths = changes.systemFileChanges.map(\.path)
            if paths.contains(where: { $0.hasPrefix("flows/") }) { onFlows.send(()) }
            // ほかの端末で変えた型・設定は、次に使うときに読み直す。
            if isFirst || paths.contains(where: { p in ["bible/", "skills/", "llm/"].contains { p.hasPrefix($0) } && !p.hasPrefix("llm/logs/") }) { patternsChanged() }
        }
    }

    /// どれかの窓が前に出た。
    func enterForeground() {
        guard !isInForeground else { return }
        isInForeground = true
        Task { [weak self] in
            guard let self else { return }
            await starting?.value
            // 起動したときに届かなかったフォルダは、前に出るたびに開き直す。
            if !storage.status.isReachable { startStorage(); await starting?.value }
            guard isInForeground else { return }
            if case .unreachable = bookDelivery.rootState { _ = bookDelivery.restore() }
            startBookScanning()
            storage.enterForeground { [weak self] changes in Task { @MainActor in self?.arrived(changes) } }
        }
    }
    /// 全部の窓が裏に回った。書き残しをジャーナルに書き、保存場所へ移し終えるまで待つ。
    func enterBackground() async {
        isInForeground = false
        bookScanning?.cancel()
        bookScanning = nil
        await storage.enterBackground()
        onStorage.send(())
    }

    /// SMB 共有は保存場所の走査に載らないので、前に出ている間だけ 1 分ごとに見る。
    private func startBookScanning() {
        guard bookScanning == nil else { return }
        bookScanning = Task { [weak self, bookShelf] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                if let self, case .unreachable = self.bookDelivery.rootState { _ = self.bookDelivery.restore() }
                await Task.detached(priority: .utility) { bookShelf.takeDeliveries() }.value
                self?.onLibrary.send(())
            }
        }
    }

    /// 本の配送フォルダを選ぶ。成功するとすぐ取り込みを始める。
    @discardableResult
    func chooseBookDelivery(_ url: URL) -> String? {
        do {
            try bookDelivery.choose(url)
            arrived(ChangeSet(), isFirst: true)
            onStorage.send(())
            return nil
        } catch {
            return "本のフォルダを開けませんでした（\(error)）"
        }
    }

    var bookDeliveryName: String? { bookDelivery.displayName }
    var bookDeliveryHasSelection: Bool { bookDelivery.hasSelection }
    var bookDeliveryIsUnreachable: Bool {
        if case .unreachable = bookDelivery.rootState { return true }
        return bookShelf.isDeliveryUnreachable
    }

    /// 保存場所を選ぶ。開いているシートを閉じ、これまでの分を移してから、開き直す。
    /// - Parameter confirmed: 目印の無いノートがあるフォルダを、確かめた上で使う
    func choose(_ mark: Data, confirmed: Bool = false) async -> Storage.Failure? {
        await starting?.value
        for task in opening.values { _ = try? await task.value }
        // 画面が先に手放しても、閉じ終えるのを待てるように持っておく。
        let sheets = open.values.compactMap { $0.session as? StoreSheetSession }
        for root in AppActions.roots { await root.release() }
        var failure: Storage.Failure?
        do {
            for sheet in sheets { try await sheet.close() }
            open = open.filter { !($0.value.session is StoreSheetSession) && $0.value.session != nil }
            try await storage.choose(.bookmark(mark), confirmed: confirmed)
            storageProblem = nil
        } catch let e as Storage.Failure { failure = e } catch { failure = .other(Self.reason(error)) }
        for root in AppActions.roots { root.takeBack() }
        onStorage.send(())
        onFlows.send(())
        arrived(ChangeSet(), isFirst: true)
        return failure
    }

    func change(_ edit: (inout AppSettings) -> Void) {
        edit(&settings)
        try? settingsFile.save(settings)
        audio.reading = settings.reading
        player.rate = settings.speechRate
        onSettings.send(settings)
    }

    /// 最後に開いていた本のシート（PDF の切り抜きの送り先）
    var lastSheet: UUID?

    // MARK: 起動の状態（§5.4 A）

    /// 起動でいちばん先に読む。小さなファイル 1 つだけなので、メインのスレッドで読んでよい。
    func launchState() -> LaunchState? { launchFile.load() }
    func save(_ launch: LaunchState) {
        if let id = launch.sheetID.flatMap(UUID.init(rsString:)) { lastSheet = id }
        try? launchFile.save(launch)
    }
    func bootstrap(_ sheet: UUID) -> BootstrapStore { BootstrapStore(cache: caches, sheetID: sheet) }

    // MARK: 開く

    /// このシートの助手。PDF 文書には無い
    func helper(for session: any SheetSession) -> SheetAssistant? { (session as? StoreSheetSession)?.assistant(assistant) }
    /// 型かスキルを、Claude の側の外で書き換えた。
    func patternsChanged() { Task { [assistant] in await assistant.reload() } }

    func renderer(_ tone: PaperTone) -> PlaneRenderer { PlaneRenderer(tone: tone, images: images) }
    func composer() -> SheetComposer { SheetComposer(metrics: metrics) }

    /// 一覧に出すシート（新しい順）。
    func sheets() async -> [JournalStore.Summary] {
        if !storage.canOpenEarly { await starting?.value }
        return await storage.sheets()
    }
    func sheet(_ id: UUID) async throws -> any SheetSession {
        try await session("sheet:" + id.rsString) { [storage] in
            if !storage.canOpenEarly { await self.starting?.value }
            do { return try await storage.sheet(id) } catch StoreError.unknownSheet {
                // 手元に無いシートは、保存場所を開き終えてから探す。
                await self.starting?.value
                return try await storage.sheet(id)
            }
        }
    }
    /// 本のシート。無ければ、章のリージョン付きで作る（§5.4 C）。
    func sheet(book id: String, title: String) async throws -> any SheetSession {
        let chapters = await books.chapters(of: id).map { (id: $0.id, title: $0.title) }
        return try await session("sheet:" + RSID.sheet(bookID: id).rsString) { [storage] in
            // ほかの端末が作ったシートがあれば、その続きに書く。先に保存場所を開いておく。
            await self.starting?.value
            return try await storage.sheet(book: id, title: title, chapters: chapters)
        }
    }
    func document(_ doc: PDFDocManifest) async throws -> any SheetSession {
        try await session("doc:" + doc.id) { [store, device] in try await store.openDocument(doc, device: device) }
    }
    func importDocument(_ data: Data, title: String, sizes: [(width: Double, height: Double)]) async throws -> (PDFDocManifest, any SheetSession) {
        try PDFImportFailure.check(size: data.count)
        // もう開いている文書なら、2 つ目の書き手は作らない。
        let known = PDFDocManifest(title: title, sha256: Digest.sha256Hex(data)), key = "doc:" + known.id
        if let held = open[key]?.session { return (store.manifest(known.id) ?? known, held) }
        let (manifest, session) = try await store.importDocument(data, title: title, sizes: sizes, device: device)
        open[key] = Open(session: session)
        return (manifest, session)
    }

    /// 運び方を動かす窓。先に開いた方が受け持ち、閉じたら次の窓に移る
    private var flowOwners: [UUID: FlowOwner] = [:]
    private struct FlowOwner { weak var host: FlowHost? }
    func owns(flowOf sheet: UUID, _ host: FlowHost) -> Bool {
        if let owner = flowOwners[sheet]?.host { return owner === host }
        flowOwners[sheet] = FlowOwner(host: host)
        return true
    }

    /// まだ索引に無い PDF の文字を読む（§5.10）。1 度に読むと、大きな文書で画面が止まるので、少しずつ進める。
    func indexDocuments() async {
        let store = store
        for d in await Task.detached(operation: { store.documents() }).value where await !bookShelf.hasPages(of: d.id, sha256: d.sha256) {
            guard let reader = try? PDFReader(url: store.sourceURL(d.id)) else { continue }
            var pages: [String] = []
            for n in 0..<reader.pageCount {
                if Task.isCancelled { return }
                pages.append(reader.string(page: n))
                if n % 4 == 3 { try? await Task.sleep(for: .milliseconds(1)) }
            }
            await bookShelf.index(pages: pages, of: d.id, sha256: d.sha256)
        }
    }

    /// 開いているどれかのシートにある、アセットのファイル。
    func assetURL(_ sha: String) -> URL? { open.values.lazy.compactMap { $0.session?.assetURL(sha) }.first }

    private func session(_ key: String, _ make: @escaping @MainActor () async throws -> any SheetSession) async throws -> any SheetSession {
        if let held = open[key]?.session { return held }
        if let task = opening[key] { return try await task.value }
        let task = Task { try await make() }
        opening[key] = task
        defer { opening[key] = nil }
        let made = try await task.value
        open[key] = Open(session: made)
        return made
    }

    /// メモリの警告。
    func releaseMemory() { images.releaseMemory() }
}
