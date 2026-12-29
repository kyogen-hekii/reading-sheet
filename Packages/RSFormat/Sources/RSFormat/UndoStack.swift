import Foundation

/// undo / redo のスタック（§4.17）。デバイスごとに持ち、そのデバイスのログからいつでも組み立て直せる。
///
/// 持つのはグループの名前だけで、深さに上限は無い。
public struct UndoStack: Equatable, Sendable {
    public let device: String
    private var done: [String] = []
    private var undone: [String] = []
    private var seen: Set<String> = []

    /// - Parameter ops: シートの op。ほかのデバイスのものは無視する。
    public init(device: String, ops: [Op] = []) {
        self.device = device
        for op in ops.filter({ $0.hlc.device == device }).sorted(by: { ($0.hlc, $0.id) < ($1.hlc, $1.id) }) { record(op) }
    }

    /// 次に undo するグループ。
    public var undoTarget: String? { done.last }
    /// 次に redo するグループ。
    public var redoTarget: String? { undone.last }

    /// 戻せるグループと、やり直せるグループ（どちらも、次に動かすものが最後）。履歴の画面が使う。
    public var undoable: [String] { done }
    public var redoable: [String] { undone }

    /// このデバイスが出した op を 1 つ加える。`undo`・`redo` 自身もここに渡す。
    public mutating func record(_ op: Op) {
        guard op.hlc.device == device else { return }
        switch op.body {
        case .undo(let grp):
            guard let i = done.lastIndex(of: grp) else { return }
            done.remove(at: i)
            undone.append(grp)
        case .redo(let grp):
            guard let i = undone.lastIndex(of: grp) else { return }
            undone.remove(at: i)
            done.append(grp)
        default:
            // 自動のグループと、実行の記録（flow.step）は undo の単位にしない。
            guard let grp = op.grp, ScopedID(grp)?.kind != .automaticGroup, op.body.name != "flow.step" else { return }
            // 問いのように、長く続く 1 つの行為の後半の op は、新しい行為として数えない。
            guard seen.insert(grp).inserted else { return }
            done.append(grp)
            undone.removeAll()
        }
    }
}
