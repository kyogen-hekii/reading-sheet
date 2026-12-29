import Foundation
import RSFormat

/// 問答のスレッドのまとまりと、区切りの判定（§15.3.3）。時計は持たず、時刻を渡してもらう。
///
/// 数値は設計の提案値（120 秒でまとめ、90 秒で区切る）。
public struct ThreadTracker: Sendable {
    public struct Closed: Equatable, Sendable {
        public var thread: String
        /// 閉じたスレッドの最後のカードがあるリージョン
        public var rid: String
        public init(thread: String, rid: String) { self.thread = thread; self.rid = rid }
    }
    private struct Open: Sendable {
        var thread: String
        var rid: String
        var targets: Set<SourceRef>
        var cards: Set<UUID>
        var askedAt: Int64
        /// 最後の答えが終わった時刻。まだ答えを待っていれば nil
        var answeredAt: Int64?
    }
    public var joinWithin: Int64 = 120_000
    public var closeAfter: Int64 = 90_000
    private var open: [Open] = []
    private var selected: UUID?

    public init() {}

    /// 新しい問いのスレッドを決める。同じ対象への問いが続いていれば同じスレッド、違えば前のスレッドを区切って新しく始める。
    /// - Returns: `props.thread` に書く値と、これで区切れたスレッド
    public mutating func ask(card: UUID, targets: [SourceRef], rid: String, at now: Int64) -> (thread: String, closed: [Closed]) {
        let wanted = Set(targets)
        if let i = open.firstIndex(where: { $0.targets == wanted && $0.rid == rid && now - max($0.askedAt, $0.answeredAt ?? 0) <= joinWithin }) {
            open[i].cards.insert(card)
            open[i].askedAt = now
            open[i].answeredAt = nil
            return (open[i].thread, [])
        }
        let closed = close { _ in true }
        let thread = "th-" + RSID.random(8)
        open.append(Open(thread: thread, rid: rid, targets: wanted, cards: [card], askedAt: now, answeredAt: nil))
        return (thread, closed)
    }

    /// 同じカードで続けて問うた（§5.6）。
    public mutating func followUp(card: UUID, thread: String, targets: [SourceRef], rid: String, at now: Int64) -> [Closed] {
        if let i = open.firstIndex(where: { $0.thread == thread }) {
            open[i].askedAt = now
            open[i].answeredAt = nil
            return close { $0.thread != thread }
        }
        // 区切った後のカードに続きを積んだ。もう 1 度開く。
        let closed = close { _ in true }
        open.append(Open(thread: thread, rid: rid, targets: Set(targets), cards: [card], askedAt: now, answeredAt: nil))
        return closed
    }

    /// 答えが終わった（失敗とやめた場合も含む）。
    public mutating func answered(thread: String, at now: Int64) {
        if let i = open.firstIndex(where: { $0.thread == thread }) { open[i].answeredAt = now }
    }

    /// カードを選んだ、または選ぶのをやめた（nil）。選んでいる間は区切らない。やめた時点から数え直す。
    public mutating func select(_ card: UUID?, at now: Int64) {
        if let selected, selected != card, let i = open.firstIndex(where: { $0.cards.contains(selected) }), let answered = open[i].answeredAt {
            open[i].answeredAt = max(answered, now)
        }
        selected = card
    }

    /// 時間のたったスレッドを区切る。
    public mutating func tick(at now: Int64) -> [Closed] {
        let (selected, after) = (selected, closeAfter)
        return close { thread in
            guard let answered = thread.answeredAt, now - answered >= after else { return false }
            return selected.map { !thread.cards.contains($0) } ?? true
        }
    }

    /// 次に `tick` を呼ぶ時刻。無ければ nil。
    public var nextCheck: Int64? {
        open.filter { thread in selected.map { !thread.cards.contains($0) } ?? true }.compactMap { $0.answeredAt.map { $0 + closeAfter } }.min()
    }

    /// 次の章の再生を始めた、裏に回った。答えを待っているものは、終わってから区切る。
    public mutating func closeAll() -> [Closed] { close { $0.answeredAt != nil } }

    /// ⋯「結論を落とす」、声で「まとめて」。
    public mutating func close(thread: String) -> [Closed] { close { $0.thread == thread } }

    private mutating func close(_ isClosed: (Open) -> Bool) -> [Closed] {
        let closing = open.filter(isClosed)
        open.removeAll(where: isClosed)
        return closing.map { Closed(thread: $0.thread, rid: $0.rid) }
    }

    /// 会話の途中でアプリが終了した後の、起動のとき。答えの済んだスレッドを区切れたものとして返す。
    /// - Parameter settled: もう処理したスレッド（結論があるか、実行状態に記録のあるもの）
    public static func unsettled(in model: SheetModel, settled: Set<String>) -> [Closed] {
        let done = settled.union(model.state.objects.filter { $0.kind == "concl" }.compactMap { $0.props["thread"]?.stringValue })
        var out: [Closed] = [], waiting: Set<String> = []
        for card in model.state.objects where card.kind == "qa" {
            guard let thread = card.props["thread"]?.stringValue, !done.contains(thread), let rid = model.state.effectiveAnchor(ofObject: card.oid)?.rid
            else { continue }
            // 送り直しを待っている問いがあるうちは、終わっていない。
            if card.turns.contains(where: \.isWaiting) { waiting.insert(thread) }
            out.removeAll { $0.thread == thread }
            out.append(Closed(thread: thread, rid: rid))
        }
        return out.filter { !waiting.contains($0.thread) }
    }
}
