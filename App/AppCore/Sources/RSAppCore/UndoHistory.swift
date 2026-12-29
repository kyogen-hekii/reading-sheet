import Foundation
import RSFormat

/// undo の履歴の 1 段（§5.9 の「深い undo」）。
public struct UndoStep: Equatable, Sendable, Identifiable {
    /// グループの名前
    public var id: String
    public var title: String
    public var at: Date?
}

/// 古い順に並べた履歴。`steps[..<position]` が今効いていて、残りは取り消してある。
public struct UndoHistory: Equatable, Sendable {
    public var steps: [UndoStep]
    public var position: Int
    /// これより前にも、まだ戻れる段があるか
    public var isTruncated: Bool

    /// - Parameters:
    ///   - limit: 戻せる方は、新しいものからこの段数まで
    ///   - groups: グループごとの op（名前を付けるのに使う）
    ///   - times: グループごとの、最初の op の時刻（ミリ秒）
    ///   - isComplete: 履歴をすべて読み終えているか
    public init(_ stack: UndoStack, limit: Int, groups: [String: [OpBody]], times: [String: Int64], isComplete: Bool = true, region: (String) -> String?) {
        let done = stack.undoable.suffix(limit)
        steps = (Array(done) + stack.redoable.reversed().prefix(limit)).map { grp in
            UndoStep(id: grp, title: UndoTitle.make(groups[grp] ?? [], region: region), at: times[grp].map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
        position = done.count
        isTruncated = stack.undoable.count > done.count || !isComplete
    }

    /// つまみを `index` に置いたときの、短い説明。
    public func label(at index: Int) -> String {
        guard index > 0, steps.indices.contains(index - 1) else { return isTruncated ? "これより前" : "開いたときより前" }
        return steps[index - 1].title
    }
}

public enum UndoTitle {
    private static let kinds: [String: String] = [
        "qa": "問い", "pick": "拾い", "concl": "結論", "image": "写真", "figure": "図", "text": "テキスト", "audio": "録音", "tape": "テープ", "link": "リンク", "figslot": "図の空枠", "mindmap": "マインドマップ", "fill": "塗り",
    ]
    /// グループの中身から、ひと目で分かる名前を付ける。いちばん大きな行為の名前にする（図形補正の「線＋塗り」は「ストローク」ではなく「塗り」）。
    public static func make(_ bodies: [OpBody], region: (String) -> String?) -> String {
        var hasInk = false, hasErase = false, found: [(rank: Int, title: String)] = []
        for body in bodies {
            switch body {
            case .edAdopt(let rid, _, _): found.append((0, "清書 " + (region(rid) ?? "")))
            case .patNominate: found.append((1, "型にする"))
            case .lapStart(let lap, _): found.append((1, "\(lap) 周目"))
            case .objAdd(let o): found.append((2, kinds[o.kind] ?? "追加"))
            case .regionAdd: found.append((2, "リージョンの追加"))
            case .edInsert, .edUninsert: found.append((2, "余白"))
            case .pageAdd, .pageMove, .pageDel, .pageSet: found.append((2, "ページ"))
            case .objDel: found.append((3, "削除"))
            case .objSet(_, let set): found.append((set["props.smd"] == nil ? (set["anchor"] == nil && set["size"] == nil ? 5 : 4) : 3, set["props.smd"] == nil ? (set["anchor"] == nil && set["size"] == nil ? "変更" : "移動") : "書き直し"))
            case .inkXform, .inkAnchor: found.append((4, "移動"))
            case .inkStyle: found.append((4, "色"))
            case .edOverride: found.append((5, "変更"))
            case .flow: found.append((5, "運び方"))
            case .inkAdd: hasInk = true
            case .inkDel: hasErase = true
            default: break
            }
        }
        if let best = found.min(by: { $0.rank < $1.rank }) { return best.title.trimmingCharacters(in: .whitespaces) }
        // 線の一部を消すと、消した線と残りの線が 1 つのグループになる。
        return hasErase ? "消しゴム" : hasInk ? "ストローク" : "変更"
    }
}

extension SheetSession {
    /// 履歴の `position` まで、一気に戻す・進める。
    public func jump(to position: Int, in history: UndoHistory) {
        let d = position - history.position
        for _ in 0..<abs(d) where !(d < 0 ? undo() : redo()).isEmpty {}
    }
}
