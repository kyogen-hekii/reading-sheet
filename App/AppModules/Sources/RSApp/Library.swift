import RSAppCore
import RSAppLink
import RSFormat
import RSSpeech
import UIKit
import UniformTypeIdentifiers

/// 画面D ライブラリ（最近・本・お気に入り・検索）。
final class LibraryController: ListController {
    enum Tab: Int, CaseIterable { case recent, books, favorites
        var title: String { switch self { case .recent: "最近"; case .books: "本"; case .favorites: "お気に入り" } }
    }
    private let services: AppServices
    private weak var router: (any SheetRouter)?
    private let tabs = UISegmentedControl(items: Tab.allCases.map(\.title))
    private var sheets: [JournalStore.Summary] = [], documents: [PDFDocManifest] = [], shelf: [ShelfBook] = [], query = ""
    /// 本文と書いたものの中で見つかったもの（§5.10）
    private var found: [BookShelf.FoundGroup] = []
    private var searching: Task<Void, Never>?, isSearching = false
    /// 索引の遅れを取り戻しているところ。画面を開くごとに 1 度だけ
    private var indexing: Task<Bool, Never>?
    private var relay: PickerRelay?

    init(_ services: AppServices, _ router: any SheetRouter) {
        self.services = services; self.router = router
        super.init(title: "ライブラリ")
        make = { [weak self] in self?.sections() ?? [] }
        onSearch = { [weak self] in self?.search($0) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tabs.selectedSegmentIndex = 0
        tabs.addAction(UIAction { [weak self] _ in self?.show() }, for: .valueChanged)
        navigationItem.titleView = tabs
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "足す", menu: UIMenu(children: [
            Command("PDF を取り込む", "doc.badge.plus") { [weak self] in self?.importPDF() },
            Command("白いシートを作る", "square.and.pencil") { [weak self] in self?.makeSheet() },
        ].map(\.element)))
        services.onLibrary.add(self) { [weak self] in self?.reload() }
    }
    private func show() { list.sections = sections() }

    /// 名前はすぐに絞り込み、中身は打つ手が止まってから探す。
    private func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), folded = SheetSearch.fold(text)
        guard folded != query else { return }
        query = folded
        searching?.cancel()
        found = []; isSearching = !text.isEmpty
        show()
        guard isSearching else { return }
        searching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.find(text)
            // 前に開いてから書いた分は、索引に入れてから、もう一度探す。
            guard !Task.isCancelled, let self else { return }
            let services = services
            if indexing == nil {
                indexing = Task {
                    let changed = await services.bookShelf.refreshSheets()
                    await services.indexDocuments()
                    return changed
                }
            }
            _ = await indexing?.value
            guard !Task.isCancelled else { return }
            isSearching = false
            await find(text)
        }
    }
    private func find(_ text: String) async {
        guard !Task.isCancelled else { return }
        let made = await services.bookShelf.find(text, documents: Dictionary(documents.map { ($0.id, $0.title) }) { a, _ in a })
        guard !Task.isCancelled else { return }
        found = made
        show()
    }
    private func section(_ g: BookShelf.FoundGroup) -> RowSection {
        RowSection("『\(g.title)』の中 \(g.total) 件", footer: g.total > g.hits.count ? "全部は、開いてから「探す」で見られます" : nil, g.hits.map { hit in
            let s = hit.snippet
            return Row((s.isCutAtStart ? "…" : "") + s.text + (s.isCutAtEnd ? "…" : ""), hit.kind, symbol: "text.magnifyingglass") { [weak self] in
                switch hit.goal {
                case .sheet(let id, let rid, let target): self?.open(Place(.sheet(id), rid: rid, target: target))
                case .document(let id, let page): self?.open(Place(.document(id), rid: PageOps.pdfPage(page)))
                }
            }
        })
    }
    override func reload() {
        super.reload()
        let store = services.store, books = services.books
        Task {
            sheets = await services.sheets()
            documents = await Task.detached { store.documents() }.value
            show()
            shelf = await books.shelf()
            show()
        }
    }

    private func matches(_ title: String) -> Bool { query.isEmpty || SheetSearch.fold(title).contains(query) }
    private func star(_ id: String) -> Command {
        let isOn = services.settings.favorites.contains(id)
        return Command(isOn ? "お気に入りから外す" : "お気に入り", isOn ? "star.slash" : "star") { [weak self] in
            self?.services.change { s in if isOn { s.favorites.removeAll { $0 == id } } else { s.favorites.append(id) } }
            self?.show()
        }
    }
    private func open(_ place: Place) { dismiss(animated: true) { [router] in router?.open(place) } }
    private func row(_ s: JournalStore.Summary) -> Row {
        let id = s.id.rsString
        return Row(s.title, Self.day(s.modifiedAt), symbol: services.settings.favorites.contains(id) ? "star.fill" : "book.closed") { [weak self] in self?.open(Place(.sheet(s.id))) }.with {
            $0.menu = { [weak self] in [self?.star(id), Command("新しいウィンドウで開く", "macwindow.badge.plus") { SceneRequest.open(Place(.sheet(s.id))) }].compactMap { $0 } }
        }
    }
    private func row(_ d: PDFDocManifest) -> Row {
        Row(d.title, "PDF・\(d.createdAt.prefix(10))", symbol: services.settings.favorites.contains(d.id) ? "star.fill" : "doc.richtext") { [weak self] in self?.open(Place(.document(d.id))) }.with {
            $0.menu = { [weak self] in [self?.star(d.id), Command("新しいウィンドウで開く", "macwindow.badge.plus") { SceneRequest.open(Place(.document(d.id))) }].compactMap { $0 } }
        }
    }
    private func row(_ b: ShelfBook, _ have: Set<String>) -> Row {
        let arrived = "届いた日 \(Self.day(b.arrivedAt))"
        let note = switch b.arrival {
        case .receiving: "受信中"
        case .ready: have.contains(b.id) ? arrived : "新着"
        case .update(let changes): "新しい版が届いています（変わった所 \(changes)）。長押しで入れ替えます"
        case .broken(let why): "読めません: \(why)"
        }
        return Row(b.title, note, symbol: b.arrival.isReadable ? "books.vertical" : "books.vertical.circle").with {
            $0.isDimmed = !b.arrival.isReadable
            if b.arrival.isReadable { $0.action = { [weak self] in self?.open(Place(.book(id: b.id, title: b.title))) } }
            $0.menu = { [weak self] in
                guard b.arrival.isReadable else { return [] }
                var out = [Command("新しいウィンドウで開く", "macwindow.badge.plus") { SceneRequest.open(Place(.book(id: b.id, title: b.title))) }]
                if case .update = b.arrival { out.insert(Command("新しい版に入れ替える", "arrow.triangle.2.circlepath") { self?.update(b) }, at: 0) }
                return out
            }
        }
    }
    /// 届き直した本に入れ替える（§8.7）。書いたものはシートの側にあるので、そのまま残る。
    private func update(_ b: ShelfBook) {
        confirm("『\(b.title)』を新しい版に入れ替えます", message: "本文と図が新しくなります。書き込みと清書は、そのまま残ります", done: "入れ替える") { [weak self] in
            guard let services = self?.services else { return }
            Task { [weak self] in
                do { try await services.bookShelf.update(b.id); services.onLibrary.send(()) } catch { self?.tell("入れ替えられませんでした", "\(error)") }
            }
        }
    }
    private static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    private func sections() -> [RowSection] {
        let mine = sheets.filter { matches($0.title) }, docs = documents.filter { matches($0.title) }
        list.emptyText = query.isEmpty ? "まだ何もありません" : isSearching ? "探しています" : "見つかりませんでした"
        var out: [RowSection]
        switch Tab(rawValue: tabs.selectedSegmentIndex) ?? .recent {
        case .recent: out = [RowSection("シート", mine.map(row)), RowSection("PDF", docs.map(row))]
        case .favorites:
            let stars = services.settings.favorites
            out = [RowSection(mine.filter { stars.contains($0.id.rsString) }.map(row) + docs.filter { stars.contains($0.id) }.map(row))]
        case .books:
            let have = Set(sheets.map(\.bookID))
            let books = shelf.filter { matches($0.title) }
            out = [RowSection(books.map { row($0, have) })]
            if shelf.isEmpty {
                // §5.4: 本が 1 冊も無いときの入口。
                out = [RowSection("本がまだ届いていません", footer: "Windows の kocr から届くと、ここに並びます", [
                    Row("PDF を取り込む", symbol: "doc.badge.plus") { [weak self] in self?.importPDF() }, Row("白いシートを作る", symbol: "square.and.pencil") { [weak self] in self?.makeSheet() },
                ])]
            }
        }
        if !query.isEmpty { out += found.map(section) }
        return out.filter { !$0.rows.isEmpty }
    }

    private func importPDF() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        let relay = PickerRelay(files: { [weak self] urls in
            guard let url = urls.first, let self else { return }
            Task {
                guard let data = await Task.detached(operation: { try? Data(contentsOf: url) }).value else { return }
                self.dismiss(animated: true) { [router = self.router] in router?.importPDF(data, name: url.deletingPathExtension().lastPathComponent) }
            }
        })
        picker.delegate = relay
        self.relay = relay
        present(picker, animated: true)
    }
    /// 本に付かないシート。本が届く前に試し書きするためのもの。
    private func makeSheet() {
        ask("白いシート", placeholder: "名前", done: "作る") { [weak self] name in
            self?.open(Place(.book(id: "memo-" + RSID.random(8), title: name.isEmpty ? "メモ" : name)))
        }
    }
}

/// 画面H 設定。
final class SettingsController: ListController {
    private let services: AppServices
    private var relay: PickerRelay?
    /// 見つからないシートの名前
    private var names: [UUID: String] = [:]
    init(_ services: AppServices) {
        self.services = services
        super.init(title: "設定")
        make = { [weak self] in self?.sections() ?? [] }
        services.onStorage.add(self) { [weak self] in if let self, self.isViewLoaded { self.reload() } }
        services.onLibrary.add(self) { [weak self] in if let self, self.isViewLoaded { self.reload() } }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func change(_ edit: (inout AppSettings) -> Void) { services.change(edit); reload() }
    private func toggle(_ title: String, _ path: WritableKeyPath<AppSettings, Bool>, note: String? = nil) -> Row {
        Row(title, note, accessory: .toggle(services.settings[keyPath: path]) { [weak self] on in self?.services.change { $0[keyPath: path] = on } })
    }
    private func choice<T: Equatable>(_ title: String, _ choices: [(T, String)], _ path: WritableKeyPath<AppSettings, T>) -> Row {
        let now = services.settings[keyPath: path]
        return Row(title, accessory: .value(choices.first { $0.0 == now }?.1 ?? "")) { [weak self] in
            self?.pushChoice(title, choices, current: now) { [weak self] v in self?.change { $0[keyPath: path] = v } }
        }
    }

    private func sections() -> [RowSection] {
        let voices = [("", "いちばん良い声")] + Speaker.voices.map { ($0.id, $0.name) }
        var out = [
            RowSection("書く", [
                toggle("指でも書く", \.allowsFinger, note: "オンのときは、2 本指でスクロールします"),
                choice("書くズームの倍率", [2.2, 2.4, 2.6, 2.8, 3.0, 3.2].map { ($0, String(format: "%.1f 倍", $0)) }, \.writeScale),
                toggle("暗い紙", \.isDarkPaper), toggle("読み取り専用", \.isReadOnly),
                toggle("パネルを横に並べる", \.docksPanel, note: "横幅が広いときだけ"),
            ]),
            RowSection("問う", [toggle("指さしの囲みを残す", \.keepsPointing, note: "録音中に描いた囲みを、手書きとして残します"), toggle("費用を出す", \.showsCost, note: "答えの下に、小さく出します")]),
            RowSection("聞く", footer: "声は、設定アプリの「アクセシビリティ → 読み上げコンテンツ」で足せます", [
                choice("声", voices, \.voice),
                choice("速さ", [0.8, 1, 1.2, 1.5, 1.75, 2].map { ($0, String(format: "%.2g 倍", $0)) }, \.speechRate),
                choice("図", [("skip", "読まない"), ("cue", "「図があります」と言う"), ("caption", "説明を読む")], \.readsFigures),
                choice("注", [("skip", "読まない"), ("chapterEnd", "章の終わりにまとめて読む")], \.readsNotes),
                choice("章の終わり", [("stop", "止まる"), ("continue", "次の章へ続ける")], \.afterChapter),
            ]),
        ] + storageSections()
        out.insert(RowSection("Claude", footer: KeyStore.isSet ? nil : "問いと清書を使うには、API キーを入れてください", [
            Row("API キーと予算", accessory: .open) { [weak self] in if let self { self.navigationController?.pushViewController(ClaudeSettingsController(self.services), animated: true) } },
        ]), at: 0)
        out.insert(RowSection("ノートの履歴", footer: services.settings.gitRemoteURL.isEmpty ? "GitHub private リポジトリを決めると、書いたものの履歴を自動で送ります" : nil, [
            Row("GitHub への保存", accessory: .open) { [weak self] in if let self { self.navigationController?.pushViewController(GitSettingsController(self.services), animated: true) } },
        ]), at: 1)
        out.append(RowSection("このアプリ", [Row("端末の名前", accessory: .value(services.device))]))
        return out
    }
    private func storageSections() -> [RowSection] {
        let storage = services.storage, status = storage.status, waiting = status.transfer.pendingBytes
        var notes: [String] = []
        if status.isLocal {
            notes.append("いまは、書いたものはこの iPad の中に保存しています。iCloud Drive のフォルダを選ぶと、これまでの分もそこへ移します")
        } else {
            if let why = services.storageProblem { notes.append(why + "。書いたものはこの iPad に残っていて、届いたら移します") }
            if status.isStale { notes.append("24 時間より長く、移せていない分があります") }
        }
        var rows = [Row("ReadingSheet フォルダ", accessory: .value(status.isLocal ? "選んでいません" : storage.folderName ?? "届きません")) { [weak self] in self?.pickVault() }]
        if !status.isLocal {
            rows.append(Row("まだ移していない分", accessory: .value(waiting == 0 ? "ありません" : ByteCountFormatter.string(fromByteCount: Int64(waiting), countStyle: .file))))
            if let at = status.transfer.lastSuccessAt { rows.append(Row("最後に移した時刻", accessory: .value(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened)))) }
        }
        var out = [RowSection("保存場所", footer: notes.isEmpty ? nil : notes.joined(separator: "\n"), rows)]
        var bookNotes: [String] = []
        if !services.bookDeliveryHasSelection {
            bookNotes.append("Files で SMB 共有の中の books フォルダを選んでください。届いた本は、本文と図だけ iPad に写します")
        } else if services.bookDeliveryIsUnreachable {
            bookNotes.append("選んだ共有に、いまは届きません。取り込み済みの本文と図は開けます。音声とページ画像は共有に届くときだけ読めます")
        }
        out.append(RowSection("本の取り込み", footer: bookNotes.isEmpty ? nil : bookNotes.joined(separator: "\n"), [
            Row("本のフォルダ", accessory: .value(services.bookDeliveryName ?? "選んでいません")) { [weak self] in self?.pickBookDelivery() },
        ]))
        // 前に移したのに見つからないシート。ユーザーが消したのかもしれないので、黙って戻さない（§4.20）。
        let missing = status.isLocal ? [] : status.transfer.missingPackages
        if !missing.isEmpty {
            out.append(RowSection("見つからないシート", footer: "フォルダから消したものなら、このままで構いません。押すと、この iPad に残っている分から作り直します", missing.map { id in
                Row(names[id] ?? id.rsString, symbol: "arrow.uturn.backward") { [weak self] in
                    Task { try? await storage.restore(id); self?.reload() }
                }
            }))
        }
        return out
    }
    override func reload() {
        super.reload()
        guard !services.storage.status.transfer.missingPackages.isEmpty, names.isEmpty else { return }
        Task { names = Dictionary(await services.sheets().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }); list.sections = make() }
    }
    private func pickVault() { relay = VaultPicker.present(from: self, services) { [weak self] in self?.reload() } }
    private func pickBookDelivery() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        let relay = PickerRelay(files: { [weak self] urls in
            guard let url = urls.first, let self else { return }
            if let why = services.chooseBookDelivery(url) { tell("本のフォルダは使えません", why) }
            reload()
        })
        picker.delegate = relay
        self.relay = relay
        present(picker, animated: true)
    }
}

/// 保存場所（iCloud Drive の ReadingSheet フォルダ）を選んでもらい、これまでの分を移す。
@MainActor enum VaultPicker {
    static func present(from host: UIViewController, _ services: AppServices, done: @escaping @MainActor () -> Void) -> PickerRelay {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        let relay = PickerRelay(files: { [weak host] urls in
            guard let url = urls.first, let host else { return }
            // 選んだフォルダは、許しを得ている間だけ読める。次の起動でも開けるように、しるしを残す。
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            guard let mark = try? url.bookmarkData() else { return host.tell("このフォルダは使えません", "別のフォルダを選んでください") }
            use(mark, from: host, services, done)
        })
        picker.delegate = relay
        host.present(picker, animated: true)
        return relay
    }
    private static func use(_ mark: Data, confirmed: Bool = false, from host: UIViewController, _ services: AppServices, _ done: @escaping @MainActor () -> Void) {
        let wait = UIAlertController(title: "保存場所を用意しています", message: "これまでに書いたものがあれば、新しい場所へ移します", preferredStyle: .alert)
        host.presentSoon(wait)
        Task {
            let failure = await services.choose(mark, confirmed: confirmed)
            wait.dismiss(animated: true)
            switch failure {
            case nil: services.change { $0.hasFinishedSetup = true }; done()
            case .unmarked?:
                host.confirm("ノートの目印が見つかりません", message: "このフォルダには、シートか設定がもうあるのに、目印のファイル（vault.json）がありません。iCloud の同期が終わっていないのかもしれません。同期が済んでいるなら、このまま使えます", done: "このまま使う") {
                    use(mark, confirmed: true, from: host, services, done)
                }
            case .unavailable?: host.tell("このフォルダに届きません", "iCloud Drive が使えるか確かめて、もう一度選んでください")
            case .other(let why)?: host.tell("保存場所を切り替えられませんでした", why + "。これまでの場所を使い続けます")
            }
        }
    }
}

/// 画面A 初回設定。インストール後に 1 回だけ出る。
final class FirstRunController: UIViewController {
    private let services: AppServices, onFinish: @MainActor () -> Void
    private let label = UILabel()
    private var relay: PickerRelay?
    private lazy var pick = UIButton.text("iCloud Drive に ReadingSheet フォルダを作る", isFilled: true) { [weak self] in
        guard let self else { return }
        self.relay = VaultPicker.present(from: self, self.services) { [weak self] in self?.finish() }
    }
    private lazy var later = UIButton.text("後で決める") { [weak self] in self?.finish() }

    init(_ services: AppServices, onFinish: @escaping @MainActor () -> Void) {
        self.services = services; self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.numberOfLines = 0; label.textAlignment = .center; label.font = .preferredFont(forTextStyle: .title3)
        label.text = "ノートの保存場所を決めます。\n\niCloud Drive を開いて「ReadingSheet」という名前のフォルダを作り、それを選んでください。\n\nマイクの許可などは、初めて使うときに聞きます。"
        for v in [label, pick, later] { view.addSubview(v) }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = min(480, view.bounds.width - 48), x = (view.bounds.width - w) / 2, h = label.sizeThatFits(CGSize(width: w, height: 600)).height, y = max(80, view.bounds.height * 0.3 - h / 2)
        label.frame = CGRect(x: x, y: y, width: w, height: h)
        pick.frame = CGRect(x: x, y: y + h + 40, width: w, height: 50)
        later.frame = CGRect(x: x, y: pick.frame.maxY + 12, width: w, height: 44)
    }
    private func finish() {
        services.change { $0.hasFinishedSetup = true }
        onFinish()
    }
}
