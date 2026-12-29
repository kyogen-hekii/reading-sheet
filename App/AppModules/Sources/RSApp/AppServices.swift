import Foundation
import Network
import RKListen
import RSAppCore
import RSCanvas
import RSCanvasCore
import RSFlow
import RSFormat
import RSObjects
import RSSpeech
import UIKit

/// アプリの部品を 1 か所で作って、つなぐ所。ほかのレーンの実装は、ここの `asks`・`jobs`・`books` に入れる。
@MainActor public final class AppServices {
    public static let shared = AppServices()

    // ほかのレーンとの口（Ports.swift）
    public var asks: any AskService = OfflineAskService()
    public var jobs: any JobService = UnavailableJobs()
    public var books: any BookSource = NoBooks()
    /// 運び方の操作のうち、画面のものでないもの（結論、型の整え、マインドマップなど）
    public var flowActions: (any FlowActionHandler)?
    /// API キー・予算・使うモデルの設定の画面
    public var moreSettings: (@MainActor () -> UIViewController)?
    /// 手書きの文字起こし（PNG → 文字）。端末の認識器が日本語を読めないときに使う（§6.7 の `transcribe`、レーン F）
    public var transcribe: (@Sendable (Data) async -> String?)?
    /// S1・S2・S10 の結果で切り替える（`CanvasPlan.fallback`）
    public var canvasPlan = CanvasPlan.standard

    /// この端末の名前（op の作者。§4.3）
    public let device: String
    /// `Library/Application Support/`
    let support: URL
    /// `Library/Caches/`
    let caches: URL
    let store: JournalStore
    /// 型と運び方の置き場所（`_system/`）。Vault ができるまで、端末の中に置く
    let system: URL
    let shelf: PatternShelf
    let elements: ElementShelf
    let flows: FlowStore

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

    private let settingsFile: LocalFile<AppSettings>, launchFile: LocalFile<LaunchState>
    private(set) var settings: AppSettings
    private(set) var isOnline = true
    private let network = NWPathMonitor()
    /// 開いているシート。同じシートを 2 つの窓で開いても、書き手は 1 つにする
    private var open: [URL: Open] = [:]
    private struct Open { weak var session: (any SheetSession)? }
    private var opening: [URL: Task<any SheetSession, any Error>] = [:]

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
        // Vault の ID は RSStore（レーン E）が決める。それまでは決まった名前にしておく。
        store = JournalStore(applicationSupport: support, vaultID: "local")
        system = store.root.appending(path: "_system", directoryHint: .isDirectory)
        shelf = PatternShelf(system: system)
        elements = ElementShelf(system: system)
        flows = FlowStore(files: DiskFlowFiles(root: system.appending(path: "flows", directoryHint: .isDirectory)), author: OpAuthor(clock: HLC(device: device)))
        audio = ChapterAudio(caches: caches)
        audio.reading = settings.reading
        player.rate = settings.speechRate

        images.onArrival { [weak self] in Task { @MainActor in self?.onImages.send(()) } }
        audio.onProgress = { [weak self] id, p in self?.onAudio.send((id, p)) }
        player.onEvent = { [weak self] in self?.onPlayer.send($0) }
        network.pathUpdateHandler = { @Sendable [weak self] path in
            let on = path.status == .satisfied
            Task { @MainActor in self?.isOnline = on }
        }
        network.start(queue: DispatchQueue(label: "rs.network"))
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
    /// 選んである保存場所。中身を読み書きするのは RSStore（レーン E）
    var vault: URL? {
        var isStale = false
        return settings.vaultBookmark.flatMap { try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &isStale) }
    }

    // MARK: 起動の状態（§5.4 A）

    /// 起動でいちばん先に読む。小さなファイル 1 つだけなので、メインのスレッドで読んでよい。
    func launchState() -> LaunchState? { launchFile.load() }
    func save(_ launch: LaunchState) {
        if let id = launch.sheetID.flatMap(UUID.init(rsString:)) { lastSheet = id }
        try? launchFile.save(launch)
    }
    func bootstrap(_ sheet: UUID) -> BootstrapStore { BootstrapStore(cache: caches, sheetID: sheet) }

    // MARK: 開く

    var renderer: PlaneRenderer { PlaneRenderer(tone: settings.tone, images: images) }
    func composer() -> SheetComposer { SheetComposer(metrics: metrics) }

    func sheet(_ id: UUID) async throws -> any SheetSession { try await session(store.sheetURL(id)) { try await LocalSheetSession.open(at: $0, device: $1) } }
    func document(_ doc: PDFDocManifest) async throws -> any SheetSession {
        let store = store
        return try await session(store.documentURL(doc.id)) { try await store.openDocument(doc, device: $1) }
    }
    func importDocument(_ data: Data, title: String, sizes: [(width: Double, height: Double)]) async throws -> (PDFDocManifest, any SheetSession) {
        // もう開いている文書なら、2 つ目の書き手は作らない。
        let known = PDFDocManifest(title: title, sha256: Digest.sha256Hex(data)), url = store.documentURL(known.id)
        if let held = open[url]?.session { return (store.manifest(known.id) ?? known, held) }
        let (manifest, session) = try await store.importDocument(data, title: title, sizes: sizes, device: device)
        open[url] = Open(session: session)
        return (manifest, session)
    }
    /// 本のシート。無ければ、章のリージョン付きで作る（§5.4 C）。
    func sheet(book id: String, title: String) async throws -> any SheetSession {
        let chapters = await books.chapters(of: id).map { (id: $0.id, title: $0.title) }, store = store
        return try await session(store.sheetURL(RSID.sheet(bookID: id))) { try await store.openSheet(bookID: id, title: title, chapters: chapters, device: $1) }
    }

    /// 運び方を動かす窓。先に開いた方が受け持ち、閉じたら次の窓に移る
    private var flowOwners: [UUID: FlowOwner] = [:]
    private struct FlowOwner { weak var host: FlowHost? }
    func owns(flowOf sheet: UUID, _ host: FlowHost) -> Bool {
        if let owner = flowOwners[sheet]?.host { return owner === host }
        flowOwners[sheet] = FlowOwner(host: host)
        return true
    }

    /// 開いているどれかのシートにある、アセットのファイル。
    func assetURL(_ sha: String) -> URL? { open.values.lazy.compactMap { $0.session?.assetURL(sha) }.first }

    private func session(_ url: URL, _ make: @escaping @MainActor (URL, String) async throws -> any SheetSession) async throws -> any SheetSession {
        if let held = open[url]?.session { return held }
        if let task = opening[url] { return try await task.value }
        let task = Task { try await make(url, device) }
        opening[url] = task
        defer { opening[url] = nil }
        let made = try await task.value
        open[url] = Open(session: made)
        return made
    }

    /// メモリの警告。
    func releaseMemory() { images.releaseMemory() }
}
