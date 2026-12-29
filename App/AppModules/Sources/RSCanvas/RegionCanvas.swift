import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// undo を PencilKit に任せないキャンバス（§4.17）。undo は自前の 1 系統だけにする。
final class InkCanvasView: PKCanvasView {
    private let silent: UndoManager = {
        let m = UndoManager()
        m.disableUndoRegistration()
        return m
    }()
    override var undoManager: UndoManager? { silent }

    /// Pencil を受ける範囲（ビューポートの座標）。2 枚が重なっているので、リージョンごとに分ける。
    var catchArea = CGRect.infinite
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        catchArea.contains(superview.map { convert(point, to: $0) } ?? point)
    }
}

/// 書かれた線を op にしたもの。
struct WrittenStroke {
    var sid: UUID
    var placed: PlacedStroke
    var dash: InkDash?
}

/// キャンバス 1 枚と、それが受け持つリージョン（§3.6 の「割り当て中」）。
@MainActor final class RegionCanvas: NSObject, PKCanvasViewDelegate {
    let view = InkCanvasView()
    let isMarker: Bool
    private(set) var rid: String?
    private(set) var ledger: StrokeLedger
    /// 入れてある線の、置き場所
    private(set) var shown: [PlacedStroke] = []
    /// Pencil が触れているか
    private(set) var isTouching = false
    /// 触れている間に届いた中身。離れたら入れる
    private var waiting: (rid: String, strokes: [PlacedStroke], record: (UUID) -> StrokeRecord?)?
    private var isReplacing = false
    /// 書き終えたが、まだ実線のままの破線・点線（U-28）。PencilKit の道具は線種を持てないので、書いている間は実線で見える
    private var solid: [UUID: InkDash] = [:]

    /// 新しく書かれた線（キャンバスの中の PKStroke）。戻り値は、付けた sid と、入れ直した後の姿と、線種。
    var onWrite: (RegionCanvas, [PKStroke]) -> [WrittenStroke] = { _, _ in [] }
    var onTouch: (RegionCanvas, Bool) -> Void = { _, _ in }
    var onSelection: (RegionCanvas, Set<UUID>) -> Void = { _, _ in }

    init(isMarker: Bool, identity: StrokeIdentity) {
        self.isMarker = isMarker
        ledger = StrokeLedger(identity: identity)
        super.init()
        view.delegate = self
        view.drawingPolicy = .pencilOnly
        view.isOpaque = false
        view.backgroundColor = .clear
        // 指での移動はステージが受け持つ。キャンバス自身は動かさない。
        view.isScrollEnabled = false
        view.panGestureRecognizer.isEnabled = false
        view.pinchGestureRecognizer?.isEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        view.showsVerticalScrollIndicator = false; view.showsHorizontalScrollIndicator = false
        view.minimumZoomScale = 0.2; view.maximumZoomScale = 12
        // システムの設定でインクの色が変わらないように、明るい外観に固定する。
        view.overrideUserInterfaceStyle = .light
        view.isAccessibilityElement = false
    }

    // MARK: 中身

    /// リージョンの線を入れる。Pencil が触れている間は、離れるまで待つ。
    func show(_ strokes: [PlacedStroke], rid: String, record: @escaping (UUID) -> StrokeRecord?) {
        if isTouching { waiting = (rid, strokes, record); return }
        guard self.rid != rid || !Self.isSame(shown, strokes) else { shown = strokes; return }
        // 変わっていない線は、入っているものを使い回す（鉛筆などの、保存できない描画の状態も保てる）。
        var kept: [UUID: PKStroke] = [:]
        if self.rid == rid {
            let now = view.drawing.strokes
            for (n, entry) in ledger.entries.enumerated() where n < now.count && solid[entry.sid] == nil { kept[entry.sid] = now[n] }
        }
        let old = Dictionary(shown.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
        var made: [PKStroke] = [], placed: [PlacedStroke] = []
        for s in strokes {
            if var stroke = kept[s.sid], let before = old[s.sid], before.color == s.color, before.inkType == s.inkType {
                // 書いたばかりの線は、点列そのものが置き場所を含んでいる（transform は恒等）。上書きせず、前の置き場所からの動きだけを足す。
                if before.transform != s.transform {
                    stroke.transform = stroke.transform.concatenating(CGAffineTransform(before.transform).inverted()).concatenating(CGAffineTransform(s.transform))
                }
                made.append(stroke)
            } else if let r = record(s.sid) {
                made.append(StrokeBridge.stroke(r, s))
            } else { continue }
            placed.append(s)
        }
        replace(rid: rid, made, placed)
    }

    /// 中身を丸ごと入れ替える。この間の変化の知らせは、書かれた・消されたとはみなさない。
    func replace(rid: String?, _ strokes: [PKStroke], _ placed: [PlacedStroke]) {
        isReplacing = true
        // PKCanvasView は、同じ ID の線を入れ直しても描き直さない（iOS 27.3 で確認）。置き場所や色が変わった線があるときは、いったん空にする。
        let before = Dictionary(view.drawing.strokes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if strokes.contains(where: { s in before[s.id].map { !Self.looksSame($0, s) } ?? false }) { view.drawing = PKDrawing() }
        self.rid = rid; shown = placed; solid = [:]
        view.drawing = PKDrawing(strokes: strokes)
        ledger.reset(zip(placed, strokes).map { .init(sid: $0.sid, face: StrokeBridge.face($1)) })
        isReplacing = false
    }

    private static func looksSame(_ a: PKStroke, _ b: PKStroke) -> Bool {
        a.transform == b.transform && a.ink.inkType == b.ink.inkType && a.ink.color == b.ink.color && a.mask?.cgPath == b.mask?.cgPath
    }

    /// 書き終えた線を、破線・点線に替える。Pencil が触れている間は `drawing` を差し替えないので（§3.6）、続けて書いた分は離れたときにまとめて替わる。
    /// 要Mac確認 S1 (c): 替わる瞬間にちらつかないか。
    private func dashWritten() {
        let strokes = view.drawing.strokes
        guard !solid.isEmpty, !isTouching, strokes.count == shown.count else { return }
        replace(rid: rid, zip(shown, strokes).map { StrokeBridge.dashed($1, solid[$0.sid]) }, shown)
    }

    func release() { waiting = nil; replace(rid: nil, [], []); view.isHidden = true }

    private static func isSame(_ a: [PlacedStroke], _ b: [PlacedStroke]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.sid == y.sid && x.color == y.color && x.inkType == y.inkType && x.transform.linear.isClose(to: y.transform.linear)
                && x.transform.translation.distance(to: y.transform.translation) < 0.01
        }
    }

    /// 入っている PKStroke。消しゴムが使う。
    var contents: [(sid: UUID, stroke: PKStroke)] { zip(ledger.entries, view.drawing.strokes).map { ($0.sid, $1) } }

    /// 動かしている間だけ隠す線。op は生まない。
    func hide(_ sids: Set<UUID>) {
        let rest = zip(shown, view.drawing.strokes).filter { !sids.contains($0.0.sid) }
        replace(rid: rid, rest.map(\.1), rest.map(\.0))
    }

    // MARK: ステージに合わせる

    /// - Parameter top: リージョンの上端（シートの座標）
    func follow(_ v: StageViewport, top: Double) {
        let scale = CGFloat(v.scale)
        view.contentSize = CGSize(width: v.width * 2, height: v.height * 2)
        // リージョンの外（負の位置）にも動けるようにしておく。
        view.contentInset = UIEdgeInsets(top: 100_000, left: 100_000, bottom: 1_000_000, right: 100_000)
        if view.zoomScale != scale { view.zoomScale = scale }  // 要Mac確認 S2: 中身を引き伸ばさず、この倍率で描くか
        let offset = CGPoint(x: v.offset.x * v.scale, y: (v.offset.y - top) * v.scale)
        if view.contentOffset != offset { view.contentOffset = offset }
    }

    // MARK: PencilKit から

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if !isTouching { awaitsStroke = false }
        guard !isReplacing, rid != nil else { return }
        let strokes = view.drawing.strokes
        // 消しゴムと投げ縄はステージが受けるので、キャンバスの中で線が減ることは無い。減っていたら、状態から描き直す（§3.6）。
        let delta = ledger.diff(strokes.map(StrokeBridge.face), isErasing: false)
        if !delta.added.isEmpty {
            let written = onWrite(self, delta.added.map { strokes[$0] })
            for (n, w) in zip(delta.added, written) {
                ledger.add(.init(sid: w.sid, face: StrokeBridge.face(strokes[n])))
                shown.append(w.placed)
                solid[w.sid] = w.dash
            }
        }
        if delta.needsRestore { restore() } else { dashWritten() }
    }

    var onRestore: (RegionCanvas) -> Void = { _ in }
    private func restore() { shown = []; ledger.reset([]); onRestore(self) }

    /// 離れたが、書いた線がまだ `drawing` に入っていない
    private var awaitsStroke = false
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { isTouching = true; awaitsStroke = false; onTouch(self, true) }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) { ended() }

    func ended() {
        isTouching = false
        awaitsStroke = true
        onTouch(self, false)
        // 書いた線の知らせ（drawingDidChange）は、離れた後に来る。来る前に中身を入れ替えると、その線が消える。
        Task { [weak self] in
            for _ in 0..<10 where self?.awaitsStroke == true { try? await Task.sleep(for: .milliseconds(10)) }
            guard let self, !self.isTouching else { return }
            self.dashWritten()
            guard let w = self.waiting else { return }
            self.waiting = nil
            self.show(w.strokes, rid: w.rid, record: w.record)
        }
    }
    func canvasViewSelectionDidChange(_ canvasView: PKCanvasView) { onSelection(self, view.selection) }

    /// 書いている途中の線を捨てる（図形補正で、描いた線の代わりに形を置くとき）。
    func cancelStroke() {
        view.drawingGestureRecognizer.isEnabled = false  // 要Mac確認 S1: 途中の線が残らないこと
        view.drawingGestureRecognizer.isEnabled = true
        ended()
    }
}
