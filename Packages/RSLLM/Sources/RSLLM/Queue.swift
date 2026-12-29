import Foundation
import RSFormat

/// 送れるまで待つものの列（§6.9・§15.9）。前面にいてオンラインのときに、1 件ずつ送る。
///
/// 列はファイルに残さない。何が残っているかの正本は、それぞれの状態（`queued` の問い、`xid` の無い仮置きの結論、
/// `"tidy":"pending"` の型）で、起動したときに作り直す。
public actor LLMQueue {
    public enum Result: Equatable, Sendable {
        case finished
        /// まだ通信できない。列の先頭に残し、つながるまで止める
        case offline
        /// 予算の確認を待つ。`approve` されるまで飛ばす
        case needsConfirmation
        case failed
    }
    public struct Item: Sendable {
        /// 同じものを 2 度入れないための名前（`qa:<oid>:1`、`concl:<oid>`、`tidy:<pattern_id>`）
        public var id: String
        /// `approved` は、予算の確認が済んでいるか
        public var run: @Sendable (_ approved: Bool) async -> Result
        public init(id: String, run: @escaping @Sendable (_ approved: Bool) async -> Result) { self.id = id; self.run = run }
    }
    private var items: [Item] = []
    private var parked: Set<String> = []
    private var approved: Set<String> = []
    private var isOnline: Bool
    private var isForeground: Bool
    private var worker: Task<Void, Never>?
    private let onFinish: @Sendable (String, Result) -> Void

    public init(isOnline: Bool = false, isForeground: Bool = false, onFinish: @escaping @Sendable (String, Result) -> Void = { _, _ in }) {
        self.isOnline = isOnline; self.isForeground = isForeground; self.onFinish = onFinish
    }

    /// 残っているものの名前（並んだ順）
    public var waiting: [String] { items.map(\.id) }
    /// 予算の確認を待っているもの
    public var unconfirmed: Set<String> { parked }

    public func enqueue(_ item: Item) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
        start()
    }
    /// カードが消された・ユーザーが手で済ませたなど、送らなくてよくなったもの。
    public func remove(_ id: String) {
        items.removeAll { $0.id == id }
        parked.remove(id)
        approved.remove(id)
    }
    public func setOnline(_ v: Bool) { isOnline = v; start() }
    public func setForeground(_ v: Bool) { isForeground = v; start() }
    public func approve(_ id: String) {
        guard parked.remove(id) != nil else { return }
        approved.insert(id)
        start()
    }

    private func start() {
        guard worker == nil else { return }
        worker = Task { await self.work() }
    }

    private func work() async {
        while isOnline, isForeground, let item = items.first(where: { !parked.contains($0.id) }) {
            let result = await item.run(approved.contains(item.id))
            switch result {
            case .offline: isOnline = false  // `setOnline` が来るまで待つ
            case .needsConfirmation: parked.insert(item.id)
            case .finished, .failed: remove(item.id)
            }
            onFinish(item.id, result)
        }
        worker = nil
    }

    /// 今動いているものが終わるまで待つ（試験用）。
    func idle() async { while let w = worker { await w.value } }
}

extension SheetState {
    /// 送るのを待っている問い（作った順）。
    public var queuedAsks: [(card: AskCard, turn: Int)] {
        objects.compactMap(AskCard.init).flatMap { card in card.turns.filter { $0.state == "queued" }.map { (card, $0.number) } }
    }
    /// 送っている途中でアプリが終わった問い。起動したときだけ、`queued` と同じに扱う（そのときに動いているものは無い）。
    public var interruptedAsks: [(card: AskCard, turn: Int)] {
        objects.compactMap(AskCard.init).flatMap { card in card.turns.filter { $0.state == "streaming" }.map { (card, $0.number) } }
    }
    /// 仮置きのまま、LLM で作り直していない結論。ユーザーが手を入れたもの（`kept`）は含まない。
    public var provisionalConclusions: [UUID] {
        objects.filter { $0.kind == "concl" && $0.props["state"]?.stringValue == "provisional" && ($0.props["xid"]?.isNull ?? true) }.map(\.oid)
    }
}
