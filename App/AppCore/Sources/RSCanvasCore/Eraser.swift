import Foundation
import RSFormat

/// 消しゴム・投げ縄・選択が使う、ストロークの形（リージョンのローカル座標）。
public struct StrokeOutline: Equatable, Sendable {
    public var sid: UUID
    /// rs-inkc/1 の `ink.t`
    public var inkType: String
    public var points: [Point2D]
    /// 線の太さの半分
    public var halfWidth: Double
    public var bounds: Rect2D

    public init(sid: UUID, inkType: String, points: [Point2D], halfWidth: Double) {
        self.sid = sid; self.inkType = inkType; self.points = points; self.halfWidth = halfWidth
        bounds = (Rect2D(enclosing: points) ?? Rect2D(0, 0, 0, 0)).insetBy(-halfWidth)
    }

    /// 保存してあるストロークと、その置き場所から作る。
    public init(_ record: StrokeRecord, inkType: String? = nil, transform: Affine2D) {
        let points = (0..<record.pointCount).map { transform.apply(Point2D(Double(record.x[$0]), Double(record.y[$0]))) }
        let width = zip(record.width, record.height).map { Double(max($0, $1)) }.max() ?? 1
        self.init(sid: record.sid, inkType: inkType ?? record.inkType, points: points, halfWidth: width / 2 * transform.linear.meanScale)
    }
    public var isMarker: Bool { inkType == "marker" }
}

public struct EraserSettings: Equatable, Sendable {
    /// §5.9 の消しゴムの 3 つのモード
    public enum Mode: String, CaseIterable, Sendable {
        /// 円の中だけを消す
        case precise
        /// 線の一部を消す
        case standard
        /// 線ごと消す
        case stroke
    }
    /// 何を消すか。空なら全部
    public enum Filter: String, CaseIterable, Sendable { case pen, pencil, marker, tape }

    public var mode: Mode
    /// 画面の上での太さ（pt）
    public var width: Double
    public var filters: Set<Filter>
    /// ペンを離したら、前の道具に戻る
    public var returnsToPreviousTool: Bool
    public init(mode: Mode = .standard, width: Double = 16, filters: Set<Filter> = [], returnsToPreviousTool: Bool = false) {
        self.mode = mode; self.width = width; self.filters = filters; self.returnsToPreviousTool = returnsToPreviousTool
    }

    public func erases(inkType: String) -> Bool {
        guard !filters.isEmpty else { return true }
        switch inkType {
        case "marker": return filters.contains(.marker)
        case "pencil", "crayon": return filters.contains(.pencil)
        default: return filters.contains(.pen)
        }
    }
    public var erasesTape: Bool { filters.isEmpty || filters.contains(.tape) }
}

/// 部分消去のやり方（スパイク S1 (b) の切り替え点）。
public enum EraseStrategy: String, Sendable, CaseIterable {
    /// S1 が合格のとき: PencilKit の `erasePath` を、触れたストロークだけに毎コマ掛ける。
    case pencilKitPath
    /// だめなときの代わり: 消している間は対象を隠すだけにし、離したときに `substroke` で分ける。
    case splitOnLift
}

/// 消しゴムの当たり判定と、線の分割。
public enum Eraser {
    /// 軌跡に触れたストローク。
    public static func touched(_ outlines: [StrokeOutline], path: [Point2D], radius: Double, settings: EraserSettings) -> [UUID] {
        guard let area = Rect2D(enclosing: path)?.insetBy(-radius) else { return [] }
        return outlines.filter { o in
            settings.erases(inkType: o.inkType) && o.bounds.intersects(area) && touches(o, path: path, reach: radius + o.halfWidth)
        }.map(\.sid)
    }

    private static func touches(_ o: StrokeOutline, path: [Point2D], reach: Double) -> Bool {
        forEachSegment(o.points) { a, b in forEachSegment(path) { c, d in distance(a, b, c, d) <= reach } }
    }

    /// 1 つでも真になったら真。点が 1 つのときは、長さ 0 の線分として扱う。
    private static func forEachSegment(_ p: [Point2D], _ body: (Point2D, Point2D) -> Bool) -> Bool {
        guard p.count > 1 else { return p.first.map { body($0, $0) } ?? false }
        return (1..<p.count).contains { body(p[$0 - 1], p[$0]) }
    }

    static func distance(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D) -> Double {
        func cross(_ o: Point2D, _ p: Point2D, _ q: Point2D) -> Double { (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) }
        if cross(a, b, c) * cross(a, b, d) < 0, cross(c, d, a) * cross(c, d, b) < 0 { return 0 }
        return min(a.distance(toSegment: c, d), b.distance(toSegment: c, d), c.distance(toSegment: a, b), d.distance(toSegment: a, b))
    }

    /// 消した後に残る部分。点の番号を実数にした範囲（`PKStroke.substroke(range:)` に渡す形）で返す。
    ///
    /// 何も消えなければ全体、全部消えれば空。短すぎて点になる切れ端は捨てる。
    public static func remaining(_ points: [Point2D], path: [Point2D], radius: Double, minimumLength: Double = 0.5) -> [ClosedRange<Double>] {
        guard points.count > 1 else {
            let hit = points.first.map { p in forEachSegment(path) { p.distance(toSegment: $0, $1) <= radius } } ?? true
            return hit ? [] : [0...0]
        }
        // 1 区間を細かく刻んで、円の中かどうかを見る。刻みは半径の 1/4 以下。
        var ranges: [ClosedRange<Double>] = [], start: Double?
        func erased(_ p: Point2D) -> Bool { forEachSegment(path) { p.distance(toSegment: $0, $1) <= radius } }
        var last = 0.0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i], steps = max(1, Int((a.distance(to: b) / max(radius / 4, 0.25)).rounded(.up)))
            for k in (i == 1 ? 0 : 1)...steps {
                let t = Double(k) / Double(steps), at = Double(i - 1) + t
                if erased(a + (b - a) * t) {
                    if let s = start { ranges.append(s...last); start = nil }
                } else if start == nil {
                    start = at
                }
                last = at
            }
        }
        if let s = start { ranges.append(s...last) }
        return ranges.filter { length(points, $0) >= minimumLength }
    }

    static func length(_ p: [Point2D], _ r: ClosedRange<Double>) -> Double {
        func at(_ t: Double) -> Point2D {
            let i = min(p.count - 2, max(0, Int(t)))
            return p[i] + (p[i + 1] - p[i]) * (t - Double(i))
        }
        var total = 0.0, previous = at(r.lowerBound)
        for i in stride(from: Int(r.lowerBound) + 1, through: Int(r.upperBound), by: 1) where Double(i) < r.upperBound {
            total += previous.distance(to: p[i]); previous = p[i]
        }
        return total + previous.distance(to: at(r.upperBound))
    }

    /// ジグザグで消す（§5.9。任意）: 短い間に向きが何度も反転した、書いたばかりの線か。
    public static func isScribble(_ points: [Point2D], minimumTurns: Int = 5) -> Bool {
        guard let box = Rect2D(enclosing: points), max(box.width, box.height) > 12 else { return false }
        let horizontal = box.width >= box.height
        var turns = 0, direction = 0.0, travelled = 0.0
        let span = max(box.width, box.height)
        for i in points.indices.dropFirst() {
            let d = horizontal ? points[i].x - points[i - 1].x : points[i].y - points[i - 1].y
            guard abs(d) > 0.01 else { continue }
            if direction != 0, (d > 0) != (direction > 0) {
                if travelled > span * 0.4 { turns += 1 }
                travelled = 0
            }
            direction = d; travelled += abs(d)
        }
        return turns >= minimumTurns
    }
}
