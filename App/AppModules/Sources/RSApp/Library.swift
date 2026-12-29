import RSAppCore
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
    private var relay: PickerRelay?

    init(_ services: AppServices, _ router: any SheetRouter) {
        self.services = services; self.router = router
        super.init(title: "ライブラリ")
        make = { [weak self] in self?.sections() ?? [] }
        onSearch = { [weak self] in self?.query = SheetSearch.fold($0); self?.show() }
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
    }
    private func show() { list.sections = sections() }
    override func reload() {
        super.reload()
        let store = services.store, books = services.books
        Task {
            (sheets, documents) = await Task.detached { (store.sheets(), store.documents()) }.value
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
    private static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    private func sections() -> [RowSection] {
        let mine = sheets.filter { matches($0.title) }, docs = documents.filter { matches($0.title) }
        list.emptyText = query.isEmpty ? "まだ何もありません" : "見つかりませんでした"
        var out: [RowSection]
        switch Tab(rawValue: tabs.selectedSegmentIndex) ?? .recent {
        case .recent: out = [RowSection("シート", mine.map(row)), RowSection("PDF", docs.map(row))]
        case .favorites:
            let stars = services.settings.favorites
            out = [RowSection(mine.filter { stars.contains($0.id.rsString) }.map(row) + docs.filter { stars.contains($0.id) }.map(row))]
        case .books:
            let have = Set(sheets.map(\.bookID))
            let books = shelf.filter { matches($0.title) }
            out = [RowSection(books.map { b in
                let note = b.arrival == .receiving ? "受信中" : have.contains(b.id) ? "届いた日 \(Self.day(b.arrivedAt))" : "新着"
                var r = Row(b.title, note, symbol: "books.vertical")
                r.isDimmed = b.arrival == .receiving
                if b.arrival == .ready { r.action = { [weak self] in self?.open(Place(.book(id: b.id, title: b.title))) } }
                return r
            })]
            if shelf.isEmpty {
                // §5.4: 本が 1 冊も無いときの入口。
                out = [RowSection("本がまだ届いていません", footer: "Windows の kocr から届くと、ここに並びます", [
                    Row("PDF を取り込む", symbol: "doc.badge.plus") { [weak self] in self?.importPDF() }, Row("白いシートを作る", symbol: "square.and.pencil") { [weak self] in self?.makeSheet() },
                ])]
            }
        }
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
    init(_ services: AppServices) {
        self.services = services
        super.init(title: "設定")
        make = { [weak self] in self?.sections() ?? [] }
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
                toggle("指でも書く", \.allowsFinger, note: "オフなら、指はスクロールと選択だけに使います"),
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
            RowSection("保存場所", footer: "いまは、書いたものはこの iPad の中に保存しています", [
                Row("ReadingSheet フォルダ", accessory: .value(vaultName)) { [weak self] in self?.pickVault() },
            ]),
        ]
        // API キー・予算・使うモデルの画面は、LLM をつなぐ側（RSLLM）が持つ。
        if let more = services.moreSettings { out.insert(RowSection("LLM", [Row("API キーと予算", accessory: .open) { [weak self] in self?.navigationController?.pushViewController(more(), animated: true) }]), at: 0) }
        out.append(RowSection("このアプリ", [Row("端末の名前", accessory: .value(services.device))]))
        return out
    }
    private var vaultName: String { services.vault?.lastPathComponent ?? "選んでいません" }
    private func pickVault() {
        let relay = VaultPicker.present(from: self, services) { [weak self] in self?.reload() }
        self.relay = relay
    }
}

/// 保存場所（iCloud Drive の ReadingSheet フォルダ）を選んでもらう。
@MainActor enum VaultPicker {
    static func present(from host: UIViewController, _ services: AppServices, done: @escaping @MainActor () -> Void) -> PickerRelay {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        let relay = PickerRelay(files: { [weak host] urls in
            guard let url = urls.first else { return }
            // 選んだフォルダは、許しを得ている間だけ読める。次の起動でも開けるように、しるしを残す。
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            guard let mark = try? url.bookmarkData() else { host?.confirm("このフォルダは使えません", message: "別のフォルダを選んでください", done: "閉じる") {}; return }
            services.change { $0.vaultBookmark = mark; $0.hasFinishedSetup = true }
            done()
        })
        picker.delegate = relay
        host.present(picker, animated: true)
        return relay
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
