import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 消しゴムの 1 回の動き。触れた線だけを差し替え、離したときに op にする（§5.9）。
@MainActor final class EraseSession {
    struct Piece { var parent: UUID; var stroke: PKStroke }
    private let canvas: RegionCanvas
    private let strategy: EraseStrategy
    private let settings: EraserSettings
    /// 今キャンバスにある線。`isPiece` は、もう一部が消えたもの
    private var items: [(parent: UUID, stroke: PKStroke, isPiece: Bool, outline: StrokeOutline)]
    private(set) var erased: Set<UUID> = []
    /// 消しゴムの軌跡の全部（離したときに分けるやり方で使う）
    private var trail: [[Point2D]] = []
    private var radius = 0.0

    init(_ canvas: RegionCanvas, strategy: EraseStrategy, settings: EraserSettings) {
        self.canvas = canvas; self.strategy = strategy; self.settings = settings
        items = canvas.contents.map { ($0.sid, $0.stroke, false, Self.outline($0.stroke, $0.sid)) }
    }

    /// 残った部分（元の線ごと）。
    var pieces: [Piece] {
        guard strategy == .splitOnLift, settings.mode != .stroke else { return items.filter(\.isPiece).map { Piece(parent: $0.parent, stroke: $0.stroke) } }
        return hidden.flatMap { h -> [Piece] in
            var parts = [h.stroke]
            for path in trail { parts = parts.flatMap { split($0, path) ?? [$0] } }
            return parts.map { Piece(parent: h.parent, stroke: $0) }
        }
    }
    private var hidden: [(parent: UUID, stroke: PKStroke)] = []

    private static func outline(_ s: PKStroke, _ sid: UUID) -> StrokeOutline {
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
        var next: [(parent: UUID, stroke: PKStroke, isPiece: Bool, outline: StrokeOutline)] = [], changed = false
        for item in items {
            guard hit.contains(item.parent), Eraser.touched([item.outline], path: path, radius: radius, settings: settings).count == 1 else { next.append(item); continue }
            switch (settings.mode, strategy) {
            case (.stroke, _): erased.insert(item.parent); changed = true
            case (_, .splitOnLift):
                // 代わりの案: 消している間は隠すだけにして、離したときに分ける。
                erased.insert(item.parent); hidden.append((item.parent, item.stroke)); changed = true
            case (.precise, .pencilKitPath):
                erased.insert(item.parent); changed = true
                next += cut(item.stroke, path).map { (item.parent, $0, true, Self.outline($0, item.parent)) }
            case (.standard, .pencilKitPath):
                guard let parts = split(item.stroke, path) else { next.append(item); continue }
                erased.insert(item.parent); changed = true
                next += parts.map { (item.parent, $0, true, Self.outline($0, item.parent)) }
            }
        }
        items = next
        if changed { canvas.replace(rid: canvas.rid, items.map(\.stroke), items.map { shown($0.parent) }) }
    }

    private func shown(_ sid: UUID) -> PlacedStroke {
        canvas.shown.first { $0.sid == sid } ?? PlacedStroke(sid: sid, inkType: "pen", color: nil, anchor: nil, placed: Placed(rid: canvas.rid ?? "", origin: .zero, scale: 1), m: .identity,
                                                             bounds: Rect2D(0, 0, 0, 0), tags: [], createdAt: HLCTime(wallMS: 0, counter: 0, device: ""))
    }

    /// 精密: 円の通った所だけを消す（iOS 27 の消去パス）。
    private func cut(_ stroke: PKStroke, _ path: [Point2D]) -> [PKStroke] {
        let size = CGSize(width: radius * 2, height: radius * 2)
        let points = path.enumerated().map { n, p in
            PKStrokePoint(location: CGPoint(p), timeOffset: TimeInterval(n) * 0.01, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        // 点が 1 つのときは、同じ所にもう 1 つ置いて円にする。
        let eraser = PKStrokePath(controlPoints: points.count == 1 ? points + points : points, creationDate: Date())
        // 要Mac確認 S1 (b): 消し終わった線の `id` と、マスクと分割のどちらになるか。どちらでも `StrokeBridge` で保存できる。
        return PKDrawing(strokes: [stroke]).erasingPath(eraser, mask: nil, transform: .identity).strokes
    }

    /// 標準: 線を、残る区間に分ける。何も消えていなければ nil。
    private func split(_ stroke: PKStroke, _ path: [Point2D]) -> [PKStroke]? {
        let points = Self.outline(stroke, UUID()).points
        let keep = Eraser.remaining(points, path: path, radius: radius)
        if keep.count == 1, points.count > 1, keep[0].lowerBound <= 0, keep[0].upperBound >= Double(points.count - 1) { return nil }
        return keep.map { stroke.substroke(range: CGFloat($0.lowerBound)...CGFloat($0.upperBound)) }
    }
}

/// 図形補正の結果を、ふつうのストロークにする。
enum PlacedShape {
    static func stroke(_ fit: ShapeFit, preset: PenPreset) -> PKStroke { stroke(fit.path(), preset: preset) }
    static func stroke(_ path: [Point2D], preset: PenPreset) -> PKStroke {
        let tool = StrokeBridge.tool(preset), size = CGSize(width: tool.width, height: tool.width)
        let points = path.enumerated().map { n, p in
            PKStrokePoint(location: CGPoint(p), timeOffset: TimeInterval(n) * 0.008, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: tool.ink, path: PKStrokePath(controlPoints: points, creationDate: Date()), transform: .identity, mask: nil)
    }
    static func json(_ fit: ShapeFit) -> JSONValue {
        ["kind": .string(fit.kind.rawValue), "points": .array(fit.vertices.map { .array([.double($0.x), .double($0.y)]) }), "rot": .double(fit.rotation)]
    }
}
