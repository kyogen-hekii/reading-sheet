import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 消しゴムの 1 回の動き。触れた線だけを差し替え、離したときに op にする（§5.9）。
@MainActor final class EraseSession {
    /// `stroke` は破線・点線に区切る前の線。区切り方は `dash` で持つ
    struct Piece { var parent: UUID; var stroke: PKStroke; var dash: InkDash? }
    private let canvas: RegionCanvas
    private let strategy: EraseStrategy
    private let settings: EraserSettings
    /// 今キャンバスにある線
    private struct Item {
        var parent: UUID
        /// 破線・点線に区切る前の線。消すのはこちら
        var stroke: PKStroke
        var dash: InkDash?
        /// キャンバスに入れる姿
        var shown: PKStroke
        /// もう一部が消えたもの
        var isPiece: Bool
        var outline: StrokeOutline
        /// 残った部分
        init(_ p: Piece) {
            parent = p.parent; stroke = p.stroke; dash = p.dash; isPiece = true
            shown = StrokeBridge.dashed(p.stroke, p.dash); outline = EraseSession.outline(p.stroke, p.parent)
        }
        init(sid: UUID, shown: PKStroke, record: StrokeRecord?) {
            parent = sid; stroke = StrokeBridge.undashed(shown, record); dash = record?.dash; self.shown = shown; isPiece = false
            outline = EraseSession.outline(shown, sid)
        }
        var piece: Piece { Piece(parent: parent, stroke: stroke, dash: dash) }
    }
    private var items: [Item]
    private(set) var erased: Set<UUID> = []
    /// 消しゴムの軌跡の全部（離したときに分けるやり方で使う）
    private var trail: [[Point2D]] = []
    private var radius = 0.0

    init(_ canvas: RegionCanvas, strategy: EraseStrategy, settings: EraserSettings, record: (UUID) -> StrokeRecord?) {
        self.canvas = canvas; self.strategy = strategy; self.settings = settings
        items = canvas.contents.map { Item(sid: $0.sid, shown: $0.stroke, record: record($0.sid)) }
    }

    /// 残った部分（元の線ごと）。
    var pieces: [Piece] {
        guard strategy == .splitOnLift, settings.mode != .stroke else { return items.filter(\.isPiece).map(\.piece) }
        return hidden.flatMap { h -> [Piece] in
            var parts = [h]
            for path in trail { parts = parts.flatMap { split($0, path) ?? [$0] } }
            return parts
        }
    }
    private var hidden: [Piece] = []

    private nonisolated static func outline(_ s: PKStroke, _ sid: UUID) -> StrokeOutline {
        let t = s.transform
        let points = s.path.map { $0.location.applying(t).core }, half = s.path.first.map { Double(max($0.size.width, $0.size.height)) / 2 } ?? 1
        return StrokeOutline(sid: sid, inkType: StrokeBridge.name(s.ink.inkType), points: points, halfWidth: half * t.core.linear.meanScale)
    }

    /// - Parameter path: リージョンのローカル座標
    func erase(_ path: [Point2D], radius: Double) {
        guard !path.isEmpty else { return }
        self.radius = radius; trail.append(path)
        let hit = Set(Eraser.touched(items.map(\.outline), path: path, radius: radius, settings: settings))
        guard !hit.isEmpty else { return }
        var next: [Item] = [], changed = false
        for item in items {
            guard hit.contains(item.parent), Eraser.touched([item.outline], path: path, radius: radius, settings: settings).count == 1 else { next.append(item); continue }
            switch (settings.mode, strategy) {
            case (.stroke, _): erased.insert(item.parent); changed = true
            case (_, .splitOnLift):
                // 代わりの案: 消している間は隠すだけにして、離したときに分ける。
                erased.insert(item.parent); hidden.append(item.piece); changed = true
            case (.precise, .pencilKitPath):
                erased.insert(item.parent); changed = true
                next += cut(item.piece, path).map(Item.init)
            case (.standard, .pencilKitPath):
                guard let parts = split(item.piece, path) else { next.append(item); continue }
                erased.insert(item.parent); changed = true
                next += parts.map(Item.init)
            }
        }
        items = next
        if changed { canvas.replace(rid: canvas.rid, items.map(\.shown), items.map { shown($0.parent) }) }
    }

    private func shown(_ sid: UUID) -> PlacedStroke {
        canvas.shown.first { $0.sid == sid } ?? PlacedStroke(sid: sid, inkType: "pen", color: nil, anchor: nil, placed: Placed(rid: canvas.rid ?? "", origin: .zero, scale: 1), m: .identity,
                                                             bounds: Rect2D(0, 0, 0, 0), tags: [], createdAt: HLCTime(wallMS: 0, counter: 0, device: ""))
    }

    /// 精密: 円の通った所だけを消す（iOS 27 の消去パス）。
    private func cut(_ whole: Piece, _ path: [Point2D]) -> [Piece] {
        let size = CGSize(width: radius * 2, height: radius * 2)
        let points = path.enumerated().map { n, p in
            PKStrokePoint(location: CGPoint(p), timeOffset: TimeInterval(n) * 0.01, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        // 点が 1 つのときは、同じ所にもう 1 つ置いて円にする。
        let eraser = PKStrokePath(controlPoints: points.count == 1 ? points + points : points, creationDate: Date())
        // 要Mac確認 S1 (b): 消し終わった線の `id` と、マスクと分割のどちらになるか。どちらでも `StrokeBridge` で保存できる。
        // 点列が元のままなら、残った線の始まりは動かず、区切りの位置も変わらない。
        return PKDrawing(strokes: [whole.stroke]).erasingPath(eraser, mask: nil, transform: .identity).strokes.map {
            Piece(parent: whole.parent, stroke: $0, dash: StrokeBridge.dash(of: $0, cutFrom: whole.stroke, whole.dash))
        }
    }

    /// 標準: 線を、残る区間に分ける。何も消えていなければ nil。
    private func split(_ whole: Piece, _ path: [Point2D]) -> [Piece]? {
        let points = Self.outline(whole.stroke, whole.parent).points
        let keep = Eraser.remaining(points, path: path, radius: radius)
        if keep.count == 1, points.count > 1, keep[0].lowerBound <= 0, keep[0].upperBound >= Double(points.count - 1) { return nil }
        // 区切りの長さは、`transform` を掛ける前の点列で測る。
        let local = whole.stroke.path.map { $0.location.core }
        return keep.map {
            Piece(parent: whole.parent, stroke: whole.stroke.substroke(range: CGFloat($0.lowerBound)...CGFloat($0.upperBound)),
                  dash: whole.dash?.advanced(by: InkOutline.length(of: local, to: $0.lowerBound)))
        }
    }
}

/// 図形補正の結果を、ふつうのストロークにする。
enum PlacedShape {
    static func stroke(_ fit: ShapeFit, preset: PenPreset) -> PKStroke { stroke(fit.path(), preset: preset) }
    static func stroke(_ path: [Point2D], preset: PenPreset) -> PKStroke {
        let tool = StrokeBridge.tool(preset), w = pointSize(tool), size = CGSize(width: w, height: w)
        let points = path.enumerated().map { n, p in
            PKStrokePoint(location: CGPoint(p), timeOffset: TimeInterval(n) * 0.008, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: tool.ink, path: PKStrokePath(controlPoints: points, creationDate: Date()), transform: .identity, mask: nil)
    }
    /// 手で書いた線と同じ太さに見える、点の大きさ。
    ///
    /// ペンと均一の線は、点の大きさ s が 2 × (s − 2) の太さで描かれる（iOS 27.3 で画像にして測った。太さ 2.2 のペンで書いた線の点は 3.2）。
    /// ほかのインクは測れていないので、太さをそのまま使う（要確認）。
    private static func pointSize(_ tool: PKInkingTool) -> CGFloat {
        [.pen, .monoline].contains(tool.inkType) ? tool.width / 2 + 2 : tool.width
    }
    static func json(_ fit: ShapeFit) -> JSONValue {
        ["kind": .string(fit.kind.rawValue), "points": .array(fit.vertices.map { .array([.double($0.x), .double($0.y)]) }), "rot": .double(fit.rotation)]
    }
}
