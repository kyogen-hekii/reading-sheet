import RKBible
import RSAppCore
import RSCanvasCore
import RSFormat
import UIKit

extension Pattern.Level { var title: String { switch self { case .block: "ブロック"; case .section: "節"; case .region: "章" } } }
extension Pattern.Status {
    var title: String {
        switch self { case .candidate: "候補"; case .active: "使えます"; case .paused: "一時停止"; case .retired: "引退"; case .rejected: "却下"; case .withdrawn: "指名を取り消しました" }
    }
}
private let lapKinds = [("pass", "通し"), ("deepen", "詰め"), ("reharvest", "刈り直し")]

/// 一覧の 1 行（見本・名前・出所・使われ方）。
@MainActor private func row(_ entry: PatternShelf.Entry, _ shelf: PatternShelf, _ action: @escaping @MainActor () -> Void) -> Row {
    let p = entry.pattern
    var notes = [PatternShelf.badge(p), p.level.title]
    if p.stats.used > 0 { notes.append("使った \(p.stats.used)・採用 \(p.stats.adopted)") }
    if p.status != .active { notes.append(p.status.title) }
    return Row(p.name, notes.joined(separator: "・"), symbol: "square.on.square.dashed", accessory: .open, action: action).with {
        $0.picture = { shelf.example(of: p).flatMap { UIImage(contentsOfFile: $0.path) } }
        $0.isDimmed = p.status != .active
    }
}

extension SheetViewController {
    /// パネルの「型」（画面G の縮小版）。
    func showPatternTab() {
        let shelf = services.shelf
        Task { [self] in
            // 初期在庫まで読むので、裏で読む。
            let entries = await Task.detached { shelf.load().entries }.value
            guard panelState.tab == .patterns else { return }
            let active = entries.filter { $0.pattern.status == .active }
            panel.patterns.sections = [
                RowSection("使える型", active.map { e in row(e, shelf) { [weak self] in self?.openPattern(e) } }),
                RowSection([Row("型の一覧", "候補 \(entries.count { $0.pattern.status == .candidate }) 件", symbol: "list.bullet", accessory: .open) { [weak self] in if let self { self.presentSheet(PatternListController(self), startsLarge: true) } }]),
            ].filter { !$0.rows.isEmpty }
        }
    }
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
    fileprivate func save(_ blocks: CircledBlocks, _ selection: RSCanvasCore.Selection, id: String, name: String, goodPoint: String, laps: [String], picture: Data?) throws {
        var made = try document.nominate(blocks, with: selection, name: name, goodPoint: goodPoint, device: services.device, id: id)
        made.entry.pattern.when.lapKinds = laps
        // 型のファイルを先に書く。指名の op は、ある型だけを指す。
        try services.shelf.write(made.entry, example: picture)
        session.append([made.op])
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
        guard let host else { return }
        do {
            try host.save(blocks, selection, id: id, name: name, goodPoint: goodPoint, laps: laps, picture: picture.image?.pngData())
            saved = true
            dismiss(animated: true)
        } catch { host.toast("型を保存できませんでした") }
    }
}

/// 画面G 型の一覧。`picks` があれば、当てる型を選ぶ画面になる。
final class PatternListController: ListController {
    private weak var host: SheetViewController?
    private let picks: (@MainActor (PatternShelf.Entry) -> Void)?
    private var entries: [PatternShelf.Entry] = [], problems: [String] = [], query = ""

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
            (entries, problems) = await Task.detached { shelf.load() }.value
            show()
        }
    }
    private func sections() -> [RowSection] {
        guard let shelf = host?.services.shelf else { return [] }
        let found = entries.filter { e in query.isEmpty || SheetSearch.fold(e.pattern.name + e.pattern.description + PatternShelf.badge(e.pattern)).contains(query) }
        func part(_ title: String, _ footer: String? = nil, _ which: (Pattern.Status) -> Bool) -> RowSection {
            RowSection(title, footer: footer, found.filter { which($0.pattern.status) }.map { e in
                row(e, shelf) { [weak self] in
                    guard let self, let host = self.host else { return }
                    if let picks = self.picks { picks(e) } else { self.navigationController?.pushViewController(PatternDetailController(host, e), animated: true) }
                }
            })
        }
        var out = [part("使える型") { $0 == .active }]
        // 当てられるのは、使える型だけ。
        if picks == nil {
            out += [part("候補（塾プリント）", "登録すると使えるようになります") { $0 == .candidate }, part("使っていない型") { [.paused, .retired, .rejected, .withdrawn].contains($0) }]
            if !problems.isEmpty { out.append(RowSection("読めなかったもの", problems.map { Row($0) })) }
        }
        return out.filter { !$0.rows.isEmpty }
    }
}

final class PatternDetailController: ListController {
    private weak var host: SheetViewController?
    private var entry: PatternShelf.Entry

    init(_ host: SheetViewController, _ entry: PatternShelf.Entry) {
        self.host = host; self.entry = entry
        super.init(title: entry.pattern.name)
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func edit(_ change: (PatternShelf) throws -> PatternShelf.Entry) {
        guard let host else { return }
        do { entry = try change(host.services.shelf); title = entry.pattern.name; reload(); host.showPatternTab() } catch { host.toast("この型は、ここでは変えられません") }
    }
    private func sections() -> [RowSection] {
        guard let host else { return [] }
        let p = entry.pattern, isOwn = p.status != .candidate
        let laps = p.when.lapKinds.map { k in lapKinds.first { $0.0 == k }?.1 ?? k }
        var out = [RowSection([
            Row(p.name, p.description).with { $0.picture = { [shelf = host.services.shelf] in shelf.example(of: p).flatMap { UIImage(contentsOfFile: $0.path) } }; $0.isHeading = true },
            Row("状態", accessory: .value(p.status.title)), Row("大きさ", accessory: .value(p.level.title)), Row("要素", accessory: .value(p.elements.joined(separator: "・"))),
            Row("いつ使うか", accessory: .value(laps.isEmpty ? "いつでも" : laps.joined(separator: "・"))), Row("使われ方", accessory: .value("使った \(p.stats.used)・採用 \(p.stats.adopted)")),
        ])]
        var origin = Row("出所", PatternShelf.badge(p))
        if case .sheet(let s) = p.origin { origin = Row("出所", PatternShelf.badge(p), accessory: .open) { [weak self, weak host] in self?.dismiss(animated: true) { host?.openLink(s.uri) } } }
        out.append(RowSection([origin]))
        guard isOwn else {
            out.append(RowSection(footer: "塾プリントの PDF を取り込んで登録すると、使えるようになります", [Row("まだ登録していません").with { $0.isDimmed = true }]))
            return out
        }
        out.append(RowSection([
            Row("この型で清書", symbol: "wand.and.stars") { [weak self] in
                guard let self, let host = self.host, let rid = host.here else { return }
                let id = self.entry.pattern.id
                self.dismiss(animated: true) { [weak host] in host?.startJob(.pattern, .region(rid), pattern: id) }
            },
            Row("名前を変える", symbol: "pencil") { [weak self] in self?.ask("名前", text: p.name) { [weak self] name in if !name.isEmpty { self?.edit { try $0.revise(self!.entry, name: name, description: p.description) } } } },
            Row("説明を変える", symbol: "text.alignleft") { [weak self] in self?.ask("説明", text: p.description) { [weak self] text in self?.edit { try $0.revise(self!.entry, name: p.name, description: text) } } },
            p.status == .active ? Row("一時停止", symbol: "pause") { [weak self] in self?.edit { try $0.set(.paused, self!.entry) } } : Row("また使う", symbol: "play") { [weak self] in self?.edit { try $0.set(.active, self!.entry) } },
            Row("引退させる", symbol: "archivebox") { [weak self] in self?.edit { try $0.set(.retired, self!.entry) } },
        ]))
        out.append(RowSection("版の履歴", p.changelog.reversed().map { Row("v\($0.rev)　\($0.reason)", $0.at) }))
        return out
    }
}

// MARK: 画面F 版の履歴

extension SheetViewController {
    func openHistory(_ rid: String) {
        let history = ListController(title: "版の履歴")
        history.list.emptyText = "この章には、まだ版がありません"
        presentSheet(history)
        Task { [self] in
            let all = await session.editions().filter { $0.rid == rid }, names = Dictionary(services.shelf.load().entries.map { ($0.pattern.id, $0.pattern.name) }, uniquingKeysWith: { a, _ in a })
            history.make = { [weak self] in
                let now = self?.session.state.currentEdition(of: rid)
                return [RowSection(self?.document.region(rid)?.title, footer: "押すと、今の版と見比べてから戻せます", all.map { e in
                    let why = switch e.reason { case .typeset: "清書"; case .akapen: "赤ペンの反映"; case .manual: "手での変更"; case .patternApply: "型の適用" }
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
            toast("前の版に戻しました", action: Command("取り消す") { [weak self] in self?.undo() })
        } catch { toast("この版には、手書きを全部は引き継げません") }
    }
}
