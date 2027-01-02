import RKBible
import RSAppCore
import RSCanvasCore
import RSExport
import RSFormat
import RSPDF
import UIKit

extension Pattern.Level { var title: String { switch self { case .block: "ブロック"; case .section: "節"; case .region: "章" } } }
extension Pattern.Status {
    var title: String {
        switch self { case .candidate: "候補"; case .active: "使えます"; case .paused: "一時停止"; case .retired: "引退"; case .rejected: "却下"; case .withdrawn: "指名を取り消しました" }
    }
}
private let lapKinds = [("pass", "通し"), ("deepen", "詰め"), ("reharvest", "刈り直し")]

/// 読み終えた型の一覧。見本の絵も、裏で一緒に読んでおく。
struct PatternEntries: Sendable {
    var entries: [PatternShelf.Entry] = [], problems: [String] = [], examples: [String: Data] = [:]
    static func load(_ shelf: PatternShelf) async -> PatternEntries {
        await Task.detached {
            let (entries, problems) = shelf.load()
            return PatternEntries(entries: entries, problems: problems, examples: Dictionary(uniqueKeysWithValues: entries.compactMap { e in shelf.example(of: e.pattern).map { (e.pattern.id, $0) } }))
        }.value
    }
}

/// 一覧の 1 行（見本・名前・出所・使われ方）。
@MainActor private func row(_ entry: PatternShelf.Entry, _ example: Data?, _ action: @escaping @MainActor () -> Void) -> Row {
    let p = entry.pattern
    var notes = [PatternShelf.badge(p), p.level.title]
    if p.stats.used > 0 { notes.append("使った \(p.stats.used)・採用 \(p.stats.adopted)") }
    if p.status != .active { notes.append(p.status.title) }
    return Row(p.name, notes.joined(separator: "・"), symbol: "square.on.square.dashed", accessory: .open, action: action).with {
        if let example { $0.picture = { UIImage(data: example) } }
        $0.isDimmed = p.status != .active
    }
}

extension SheetViewController {
    /// パネルの「型」（画面G の縮小版）。
    func showPatternTab() {
        let shelf = services.shelf
        Task { [self] in
            let found = await PatternEntries.load(shelf), entries = found.entries
            guard panelState.tab == .patterns else { return }
            let active = entries.filter { $0.pattern.status == .active }
            let waiting = await openProposals(), names = Dictionary(entries.map { ($0.pattern.id, $0.pattern.name) }, uniquingKeysWith: { a, _ in a })
            guard panelState.tab == .patterns else { return }
            panel.patterns.sections = [
                RowSection("改訂の提案", rows(waiting, names) { [weak self] p in if let self { self.presentSheet(ProposalController(self, p, names)) } }),
                RowSection("使える型", active.map { e in row(e, found.examples[e.pattern.id]) { [weak self] in self?.openPattern(e) } }),
                RowSection([Row("型の一覧", "候補 \(entries.count { $0.pattern.status == .candidate }) 件", symbol: "list.bullet", accessory: .open) { [weak self] in if let self { self.presentSheet(PatternListController(self), startsLarge: true) } }]),
            ].filter { !$0.rows.isEmpty }
        }
    }
    /// 型の名前（ID → 名前）。
    func patternNames() async -> [String: String] { await Task.detached { [shelf = services.shelf] in shelf.names() }.value }
    private func openPattern(_ entry: PatternShelf.Entry) { presentSheet(PatternDetailController(self, entry)) }

    // MARK: 型にする（§7.5）

    func nominate(section sid: String, in rid: String) {
        guard let blocks = document.blocks(ofSection: sid, in: rid) else { return toast("この節は、もうありません") }
        go(to: rid)
        canvas.select(RSCanvasCore.Selection())
        circled = blocks
        canvas.mark(blocks.frame, in: rid)
        send(.selected)
        nominate()
    }
    func nominate() {
        guard let blocks = circled else { return toast("版のある所を囲むと、型にできます") }
        send(.openNominate)
        presentSheet(NominateController(self, blocks, canvas.selection))
    }
    fileprivate func save(_ blocks: CircledBlocks, _ selection: RSCanvasCore.Selection, id: String, name: String, goodPoint: String, laps: [String], picture: Data?) async throws {
        var made = try document.nominate(blocks, with: selection, name: name, goodPoint: goodPoint, device: services.device, id: id)
        made.entry.pattern.when.lapKinds = laps
        // 型のファイルを先に書く。指名の op は、ある型だけを指す。
        try await Task.detached { [shelf = services.shelf, entry = made.entry] in try shelf.write(entry, example: picture) }.value
        session.append([made.op])
        services.patternsChanged()
        flow.emit(.init("pattern.nominated", ["pattern_id": .string(id), "tidy_pending": .bool(made.entry.pattern.tidy == .pending)]))
        clearSelection()
        toast("型にしました", action: Command("取り消す") { [weak self] in self?.undo() })
        if panelState.tab == .patterns { showPatternTab() }
    }
}

/// 「型にする」のシート。すぐに「保存」を押せる。
final class NominateController: UIViewController {
    private weak var host: SheetViewController?
    private let blocks: CircledBlocks, selection: RSCanvasCore.Selection, id = RSID.dated("pt")
    private let picture = UIImageView(), list = RowListView()
    private var name = "", goodPoint = "", laps: [String] = [], level = Pattern.Level.block, saved = false

    init(_ host: SheetViewController, _ blocks: CircledBlocks, _ selection: RSCanvasCore.Selection) {
        self.host = host; self.blocks = blocks; self.selection = selection
        super.init(nibName: nil, bundle: nil)
        title = "型にする"
        if let draft = try? host.document.nominate(blocks, with: selection, name: nil, goodPoint: nil, device: host.services.device, id: id).entry.pattern {
            name = draft.name; laps = draft.when.lapKinds; level = draft.level
        }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        picture.contentMode = .scaleAspectFit; picture.backgroundColor = .systemBackground; picture.layer.cornerRadius = 8; picture.clipsToBounds = true
        if let host, let top = host.document.composed.scene.top(of: blocks.rid) { picture.image = host.canvas.picture(of: blocks.frame.offsetBy(Point2D(0, top)).insetBy(-4), scale: min(3, 3000 / max(1, blocks.frame.height))) }
        for v in [picture, list] { view.addSubview(v) }
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "やめる", primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in self?.save() })
        show()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets, h = min(180, view.bounds.height * 0.3)
        picture.frame = CGRect(x: 16, y: safe.top + 8, width: view.bounds.width - 32, height: h)
        list.frame = CGRect(x: 0, y: picture.frame.maxY + 8, width: view.bounds.width, height: view.bounds.height - picture.frame.maxY - 8)
    }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); if !saved, presentedViewController == nil { host?.send(.closed) } }

    private func show() {
        guard let host else { return }
        let state = host.session.state, lap = state.currentLap, chapter = host.document.region(blocks.rid)?.title ?? ""
        list.sections = [
            RowSection([
                Row("名前", accessory: .value(name)) { [weak self] in self?.ask("名前", text: self?.name ?? "") { [weak self] in if !$0.isEmpty { self?.name = $0; self?.show() } } },
                Row("どこが良かったか", accessory: .value(goodPoint.isEmpty ? "書かなくてもよい" : goodPoint)) { [weak self] in self?.ask("どこが良かったか", text: self?.goodPoint ?? "") { [weak self] in self?.goodPoint = $0; self?.show() } },
            ]),
            RowSection("いつ使うか", footer: "どれも選ばなければ、いつでも使います", lapKinds.map { kind, title in
                Row(title, accessory: laps.contains(kind) ? .check : .none) { [weak self] in
                    guard let self else { return }
                    if let i = self.laps.firstIndex(of: kind) { self.laps.remove(at: i) } else { self.laps.append(kind) }
                    self.show()
                }
            }),
            RowSection("出所", [
                Row("『\(host.session.manifest.title)』", "\(lap?.number ?? 1) 周目・\(chapter)・\(level.title)"),
                Row("囲んだもの", accessory: .value("ブロック \(blocks.bids.count)・手書き \(selection.strokeIDs.count)")),
            ]),
        ]
    }
    private func save() {
        guard let host, !saved else { return }
        saved = true
        Task {
            do {
                try await host.save(blocks, selection, id: id, name: name, goodPoint: goodPoint, laps: laps, picture: picture.image?.pngData())
                dismiss(animated: true)
            } catch { saved = false; tell("型を保存できませんでした") }
        }
    }
}

/// 画面G 型の一覧。`picks` があれば、当てる型を選ぶ画面になる。
final class PatternListController: ListController {
    private weak var host: SheetViewController?
    private let picks: (@MainActor (PatternShelf.Entry) -> Void)?
    private var found = PatternEntries(), query = "", waiting: [Proposal] = []

    init(_ host: SheetViewController, picks: (@MainActor (PatternShelf.Entry) -> Void)? = nil) {
        self.host = host; self.picks = picks
        super.init(title: picks == nil ? "型の一覧" : "当てる型")
        make = { [weak self] in self?.sections() ?? [] }
        onSearch = { [weak self] in self?.query = SheetSearch.fold($0); self?.show() }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    private func show() { list.sections = sections() }
    override func reload() {
        super.reload()
        guard let shelf = host?.services.shelf else { return }
        list.emptyText = "型がまだありません。版のある所を投げ縄で囲んで「型にする」を押すと、ここに並びます"
        Task {
            found = await PatternEntries.load(shelf)
            show()
            waiting = await host?.openProposals() ?? []
            if !waiting.isEmpty { show() }
        }
    }
    private func sections() -> [RowSection] {
        let shown = found.entries.filter { e in query.isEmpty || SheetSearch.fold(e.pattern.name + e.pattern.description + PatternShelf.badge(e.pattern)).contains(query) }
        func part(_ title: String, _ footer: String? = nil, _ which: (Pattern.Status) -> Bool) -> RowSection {
            RowSection(title, footer: footer, shown.filter { which($0.pattern.status) }.map { e in
                row(e, found.examples[e.pattern.id]) { [weak self] in
                    guard let self, let host = self.host else { return }
                    if let picks = self.picks { picks(e) } else { self.navigationController?.pushViewController(PatternDetailController(host, e), animated: true) }
                }
            })
        }
        var out = [part("使える型") { $0 == .active }]
        // 当てられるのは、使える型だけ。
        if picks == nil {
            if query.isEmpty, let host {
                let names = Dictionary(found.entries.map { ($0.pattern.id, $0.pattern.name) }, uniquingKeysWith: { a, _ in a })
                out.insert(RowSection("改訂の提案", host.rows(waiting, names) { [weak self] p in
                    if let self, let host = self.host { self.navigationController?.pushViewController(ProposalController(host, p, names), animated: true) }
                }), at: 0)
            }
            var waiting = part("候補（塾プリント）", "登録すると、清書で使われるようになります。1 件ずつ中身を見て決めることも、まとめて登録することもできます") { $0 == .candidate }
            let all = found.entries.filter { $0.pattern.status == .candidate }
            if query.isEmpty, !all.isEmpty { waiting.rows.insert(Row("まとめて登録", "候補 \(all.count) 件を、いまの「いつ使うか」のまま登録します", symbol: "checkmark.rectangle.stack") { [weak self] in self?.register(all) }, at: 0) }
            out += [waiting, part("使っていない型") { [.paused, .retired, .withdrawn].contains($0) }, part("却下した候補") { $0 == .rejected }]
            if !found.problems.isEmpty { out.append(RowSection("読めなかったもの", found.problems.map { Row($0) })) }
        }
        return out.filter { !$0.rows.isEmpty }
    }
    /// 候補をまとめて型にする（§7.3 の「まとめて登録」）。
    private func register(_ all: [PatternShelf.Entry]) {
        confirm("候補 \(all.count) 件を登録しますか", message: "登録した型は、後から 1 件ずつ、一時停止も引退もできます", done: "登録") { [weak self] in
            guard let self, let services = self.host?.services else { return }
            Task { [weak self] in
                let failed = await Task.detached { [shelf = services.shelf, device = services.device] in
                    all.filter { e in (try? shelf.register(e, device: device)) == nil }.count
                }.value
                services.patternsChanged()
                self?.reload()
                self?.host?.showPatternTab()
                if failed > 0 { self?.tell("登録できなかった候補が \(failed) 件あります") }
            }
        }
    }
}

final class PatternDetailController: ListController {
    private weak var host: SheetViewController?
    private var entry: PatternShelf.Entry
    /// 実物（見本か、塾プリントの切り抜き）と、骨格を組んだ絵
    private var real: UIImage?, preview: UIImage?
    /// 出所の PDF（持っているときだけ）
    private var handout: PDFReader?
    /// 候補を登録するときの「いつ使うか」
    private var laps: [String]

    init(_ host: SheetViewController, _ entry: PatternShelf.Entry) {
        self.host = host; self.entry = entry; laps = entry.pattern.when.lapKinds
        super.init(title: entry.pattern.name)
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let host else { return }
        let p = entry.pattern, shelf = host.services.shelf, origins = host.services.storage.systemFolder?.appending(path: "bible/origins")
        Task {
            preview = await host.picture(of: host.document.composer.preview(entry.skeleton), limit: 2400)
            reload()
            let (example, page) = await Task.detached { () -> (Data?, Data?) in
                let example = shelf.example(of: p)
                // 出所の PDF は、持っている人だけが保存場所に置く。無ければ骨格の絵だけを出す。
                guard case .handout(let h) = p.origin, let file = origins?.appending(path: h.doc), let data = try? Data(contentsOf: file), h.docSha256 == nil || Digest.sha256Hex(data) == h.docSha256 else { return (example, nil) }
                return (example, data)
            }.value
            handout = page.flatMap { try? PDFReader(data: $0) }
            if let example { real = UIImage(data: example) } else if case .handout(let h) = p.origin, let box = h.bbox {
                real = handout?.picture(of: Rect2D(box.x, box.y, box.w, box.h), page: h.page - 1)
            }
            if real != nil || handout != nil { reload() }
        }
    }

    /// 出所のページ全体に、抜き出した所を囲んだもの（§7.6）。
    private static func page(_ h: Origin.Handout, _ reader: PDFReader) -> UIImage? {
        let n = h.page - 1
        guard reader.sizes.indices.contains(n) else { return nil }
        let size = reader.sizes[n]
        guard let whole = reader.picture(of: Rect2D(0, 0, size.width, size.height), page: n) else { return nil }
        guard let box = h.bbox, size.width > 0 else { return whole }
        let k = whole.size.width / size.width
        return UIGraphicsImageRenderer(size: whole.size).image { context in
            whole.draw(in: CGRect(origin: .zero, size: whole.size))
            context.cgContext.setStrokeColor(UIColor.systemRed.cgColor)
            context.cgContext.setLineWidth(2 * k)
            context.cgContext.addPath(CGPath(rect: CGRect(x: box.x * k, y: box.y * k, width: box.w * k, height: box.h * k), transform: nil))
            context.cgContext.strokePath()
        }
    }

    /// 型を変えて、画面を新しくする。ファイルを待つことがあるので、裏で書く。
    private func edit(_ change: @escaping @Sendable (PatternShelf, PatternShelf.Entry) throws -> PatternShelf.Entry) {
        guard let host else { return }
        Task { [weak self, entry] in
            let made = await Task.detached { [shelf = host.services.shelf] in try? change(shelf, entry) }.value
            guard let made else { self?.tell("この型は、いまは変えられません"); return }
            host.services.patternsChanged()
            self?.entry = made
            self?.title = made.pattern.name
            self?.reload()
            host.showPatternTab()
        }
    }
    private func picture(_ title: String, _ note: String, _ image: UIImage?) -> Row? {
        image.map { image in
            Row(title, note, accessory: .open) { [weak self] in self?.navigationController?.pushViewController(PictureController(title, image), animated: true) }.with { $0.picture = { image } }
        }
    }
    private func sections() -> [RowSection] {
        guard host != nil else { return [] }
        let p = entry.pattern
        let laps = p.when.lapKinds.map { k in lapKinds.first { $0.0 == k }?.1 ?? k }
        var facts = [
            Row(p.name, p.description).with { $0.isHeading = true },
            Row("状態", accessory: .value(p.status.title)), Row("大きさ", accessory: .value(p.level.title)), Row("要素", accessory: .value(p.elements.joined(separator: "・"))),
            Row("いつ使うか", accessory: .value(laps.isEmpty ? "いつでも" : laps.joined(separator: "・"))),
        ]
        if !p.when.signals.isEmpty { facts.append(Row("手がかり", p.when.signals.joined(separator: "、"))) }
        if [.candidate, .rejected].contains(p.status) {
            if let note = p.when.note { facts.append(Row("実物での使われ方", note)) }
        } else { facts.append(Row("使われ方", accessory: .value("使った \(p.stats.used)・採用 \(p.stats.adopted)"))) }
        var out = [RowSection(facts)]
        let pictures = [picture("実物", "出所の切り抜き", real), picture("骨格", "〈…〉の所に、本の中身が入ります", preview)].compactMap { $0 }
        if !pictures.isEmpty { out.append(RowSection("見本", pictures)) }
        var origin = Row("出所", PatternShelf.badge(p))
        if case .sheet(let s) = p.origin { origin = Row("出所", PatternShelf.badge(p), accessory: .open) { [weak self, weak host] in self?.dismiss(animated: true) { host?.openLink(s.uri) } } }
        if case .handout(let h) = p.origin, let handout {
            origin = Row("出所", PatternShelf.badge(p), accessory: .open) { [weak self] in
                guard let page = Self.page(h, handout) else { self?.tell("このページを開けませんでした"); return }
                self?.navigationController?.pushViewController(PictureController(PatternShelf.badge(p), page), animated: true)
            }
        }
        out.append(RowSection([origin]))
        switch p.status {
        case .candidate: out += candidate()
        case .rejected: out.append(RowSection([Row("候補に戻す", symbol: "arrow.uturn.backward") { [weak self] in self?.edit { try $0.reject($1, false) } }]))
        default: out += own(p)
        }
        return out
    }
    /// 登録・却下。「保留」は、何もせずに戻ればよい。
    private func candidate() -> [RowSection] {
        [
            RowSection("登録したら、いつ使うか", footer: "どれも選ばなければ、いつでも使います", lapKinds.map { kind, title in
                Row(title, accessory: laps.contains(kind) ? .check : .none) { [weak self] in
                    guard let self else { return }
                    if let i = self.laps.firstIndex(of: kind) { self.laps.remove(at: i) } else { self.laps.append(kind) }
                    self.reload()
                }
            }),
            RowSection(footer: "決めないで戻れば、候補のまま残ります", [
                Row("登録する", symbol: "checkmark.circle") { [weak self] in
                    guard let self, let device = self.host?.services.device else { return }
                    self.edit { [laps = self.laps] in try $0.register($1, lapKinds: laps, device: device) }
                },
                Row("却下する", symbol: "xmark.circle") { [weak self] in self?.edit { try $0.reject($1) } },
            ]),
        ]
    }
    private func own(_ p: Pattern) -> [RowSection] {
        [
            RowSection([
                Row("この型で清書", symbol: "wand.and.stars") { [weak self] in
                    guard let self, let host = self.host, let rid = host.here else { return }
                    let id = self.entry.pattern.id
                    self.dismiss(animated: true) { [weak host] in host?.startJob(.pattern, .region(rid), pattern: id) }
                },
                Row("名前を変える", symbol: "pencil") { [weak self] in self?.ask("名前", text: p.name) { [weak self] name in if !name.isEmpty { self?.edit { try $0.revise($1, name: name, description: $1.pattern.description) } } } },
                Row("説明を変える", symbol: "text.alignleft") { [weak self] in self?.ask("説明", text: p.description) { [weak self] text in self?.edit { try $0.revise($1, name: $1.pattern.name, description: text) } } },
                p.status == .active ? Row("一時停止", symbol: "pause") { [weak self] in self?.edit { try $0.set(.paused, $1) } } : Row("また使う", symbol: "play") { [weak self] in self?.edit { try $0.set(.active, $1) } },
                Row("引退させる", symbol: "archivebox") { [weak self] in self?.edit { try $0.set(.retired, $1) } },
            ]),
            RowSection("版の履歴", p.changelog.reversed().map { Row("v\($0.rev)　\($0.reason)", $0.at) }),
        ]
    }
}

/// 絵を 1 枚、大きく見る。
final class PictureController: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView(), picture = UIImageView()
    init(_ title: String, _ image: UIImage) {
        super.init(nibName: nil, bundle: nil)
        self.title = title
        picture.image = image
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        scroll.delegate = self; scroll.maximumZoomScale = 4
        scroll.addSubview(picture); view.addSubview(scroll)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        guard scroll.zoomScale == 1, let size = picture.image?.size, size.width > 0 else { return }
        let width = view.bounds.width
        picture.frame = CGRect(x: 0, y: 0, width: width, height: size.height * width / size.width)
        scroll.contentSize = picture.frame.size
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
}

// MARK: 画面F 版の履歴

extension SheetViewController {
    func openHistory(_ rid: String) {
        let history = ListController(title: "版の履歴")
        history.list.emptyText = "この章には、まだ版がありません"
        presentSheet(history)
        Task { [self] in
            let all = await session.editions().filter { $0.rid == rid }, names = await patternNames()
            history.make = { [weak self] in
                let now = self?.session.state.currentEdition(of: rid)
                return [RowSection(self?.document.region(rid)?.title, footer: "押すと、今の版と見比べてから戻せます", all.map { e in
                    let why = switch e.reason { case .original: "原文の初版"; case .typeset: "清書"; case .akapen: "赤ペンの反映"; case .manual: "手での変更"; case .patternApply: "型の適用" }
                    let used = (e.details["patterns_used"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue ?? $0.stringValue }.map { names[$0] ?? $0 }
                    let when = e.createdAt.prefix(16).replacingOccurrences(of: "T", with: " ")
                    return Row("\(when)　\(why)", ([e.lap.map { "\($0) 周目" }].compactMap { $0 } + used).joined(separator: "・"), accessory: e.eid == now ? .check : .open) { [weak self] in
                        if e.eid != now { self?.compare(e.eid) }
                    }
                })]
            }
            history.reload()
        }
    }
    private func compare(_ eid: String) {
        Task { [self] in
            guard let edition = await session.edition(eid) else { return toast("この版のファイルを読めませんでした") }
            let preview = PreviewController(self, [.init(edition: edition, plan: Result { try document.preview(edition) })], onAdopt: { [weak self] in self?.restore($0[0]) }, onDiscard: {})
            let nav = UINavigationController(rootViewController: preview)
            nav.modalPresentationStyle = .fullScreen
            dismiss(animated: true) { [weak self] in self?.present(nav, animated: true) }
        }
    }
    /// 前の版に戻す。新しい `ed.adopt` になるので、undo できる（§7.7）。
    private func restore(_ edition: Edition) {
        do {
            try document.adopt(edition)
            if let helper { Task { await helper.finished(edition, adopted: true) } }
            toast("前の版に戻しました", action: Command("取り消す") { [weak self] in self?.undo() })
        } catch { toast("この版には、手書きを全部は引き継げません") }
    }
}
