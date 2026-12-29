import UIKit

/// 一覧の 1 行。アプリの一覧（ライブラリ・設定・目次・拾い・型・運び方・版）は、全部これで作る。
@MainActor struct Row {
    enum Accessory {
        case none, open, check
        case value(String)
        case toggle(Bool, @MainActor (Bool) -> Void)
    }
    var title: String
    var subtitle: String?
    var symbol: String?
    /// 見えるときに作る絵（長い一覧で、全部を先に読まないため）
    var picture: (@MainActor () -> UIImage?)?
    var accessory = Accessory.none
    var isDimmed = false
    var isHeading = false
    /// 左へスワイプしたときの操作
    var swipe: [Command] = []
    /// 長押しのメニュー。開くときに作る
    var menu: @MainActor () -> [Command] = { [] }
    var action: (@MainActor () -> Void)?

    init(_ title: String, _ subtitle: String? = nil, symbol: String? = nil, accessory: Accessory = .none, action: (@MainActor () -> Void)? = nil) {
        self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.accessory = accessory; self.action = action
    }
    func with(_ change: (inout Row) -> Void) -> Row { var r = self; change(&r); return r }
}
@MainActor struct RowSection {
    var title: String?
    var footer: String?
    var rows: [Row]
    init(_ title: String?, footer: String? = nil, _ rows: [Row]) { self.title = title; self.footer = footer; self.rows = rows }
    init(footer: String? = nil, _ rows: [Row]) { self.init(nil, footer: footer, rows) }
}

final class RowListView: UIView, UITableViewDataSource, UITableViewDelegate {
    var sections: [RowSection] = [] {
        didSet { table.reloadData(); empty.isHidden = sections.contains { !$0.rows.isEmpty } }
    }
    /// 何も無いときに出す文
    var emptyText = "" { didSet { empty.text = emptyText } }
    private let table: UITableView, empty = UILabel()

    init(isGrouped: Bool = true) {
        table = UITableView(frame: .zero, style: isGrouped ? .insetGrouped : .plain)
        super.init(frame: .zero)
        table.dataSource = self; table.delegate = self
        table.backgroundColor = .clear
        table.keyboardDismissMode = .onDrag
        empty.textAlignment = .center; empty.numberOfLines = 0; empty.textColor = .secondaryLabel; empty.font = .preferredFont(forTextStyle: .subheadline)
        for v in [table, empty] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func layoutSubviews() {
        super.layoutSubviews()
        table.frame = bounds
        empty.frame = bounds.insetBy(dx: 32, dy: 0)
    }

    private func row(_ at: IndexPath) -> Row { sections[at.section].rows[at.row] }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].rows.count }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row") ?? UITableViewCell(style: .default, reuseIdentifier: "row")
        let r = row(indexPath)
        var c = cell.defaultContentConfiguration()
        c.text = r.title; c.secondaryText = r.subtitle
        c.textProperties.color = r.isDimmed ? .secondaryLabel : .label
        c.secondaryTextProperties.color = .secondaryLabel
        if r.isHeading { c.textProperties.font = .preferredFont(forTextStyle: .headline) }
        let picture = r.picture?()
        c.image = picture ?? r.symbol.flatMap { UIImage(systemName: $0) }
        if picture != nil { c.imageProperties.maximumSize = CGSize(width: 72, height: 72); c.imageProperties.cornerRadius = 4 }
        cell.contentConfiguration = c
        cell.backgroundColor = .clear
        cell.selectionStyle = r.action == nil ? .none : .default
        cell.accessoryView = nil
        cell.accessoryType = .none
        switch r.accessory {
        case .none: break
        case .open: cell.accessoryType = .disclosureIndicator
        case .check: cell.accessoryType = .checkmark
        case .value(let text):
            let label = UILabel()
            label.text = text; label.textColor = .secondaryLabel; label.font = .preferredFont(forTextStyle: .body)
            label.sizeToFit()
            cell.accessoryView = label
        case .toggle(let isOn, let change):
            let s = UISwitch(frame: .zero, primaryAction: UIAction { action in if let s = action.sender as? UISwitch { change(s.isOn) } })
            s.isOn = isOn
            cell.accessoryView = s
        }
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        row(indexPath).action?()
    }
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let r = row(indexPath)
        guard !r.swipe.isEmpty else { return nil }
        return UISwipeActionsConfiguration(actions: r.swipe.map { c in
            UIContextualAction(style: c.isDestructive ? .destructive : .normal, title: c.title) { _, _, done in c.action(); done(true) }
        })
    }
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let menu = row(indexPath).menu()
        guard !menu.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(children: menu.map(\.element)) }
    }
}

/// 一覧だけの画面。上に、切り替えか検索の欄を付けられる。
/// `@MainActor` を書いておく。親から暗黙に決まるだけだと、Swift 6.4（Xcode 27.3）ではクロージャを取る関数の記号名がファイルごとにずれて、リンクできない。
@MainActor class ListController: UIViewController, UISearchResultsUpdating {
    let list = RowListView()
    /// 中身。`reload` のたびに作り直す
    var make: @MainActor () -> [RowSection] = { [] }
    var onSearch: (@MainActor (String) -> Void)?

    init(title: String, make: @escaping @MainActor () -> [RowSection] = { [] }) {
        self.make = make
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func loadView() { view = list }
    override func viewDidLoad() {
        super.viewDidLoad()
        list.backgroundColor = .systemGroupedBackground
        if onSearch != nil {
            let search = UISearchController(searchResultsController: nil)
            search.searchResultsUpdater = self
            search.obscuresBackgroundDuringPresentation = false
            navigationItem.searchController = search
            navigationItem.hidesSearchBarWhenScrolling = false
        }
        reload()
    }
    override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); reload() }
    func reload() { list.sections = make() }
    func updateSearchResults(for searchController: UISearchController) { onSearch?(searchController.searchBar.text ?? "") }

    func push(_ title: String, _ make: @escaping @MainActor () -> [RowSection]) {
        navigationController?.pushViewController(ListController(title: title, make: make), animated: true)
    }
    /// いくつかの中から 1 つ選ぶ画面。
    func pushChoice<T: Equatable>(_ title: String, _ choices: [(T, String)], current: T, _ pick: @escaping @MainActor (T) -> Void) {
        push(title) { [weak self] in
            [RowSection(choices.map { value, name in
                Row(name, accessory: value == current ? .check : .none) { pick(value); self?.navigationController?.popViewController(animated: true) }
            })]
        }
    }
}
