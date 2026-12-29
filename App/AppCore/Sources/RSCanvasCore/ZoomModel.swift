import Foundation
import RSFormat

/// ズームの停止点（§5.1.3）。
public struct ZoomModel: Equatable, Sendable {
    public enum Stop: String, CaseIterable, Sendable { case overview, read, write }

    /// 見えている範囲の幅と高さ（画面の pt）
    public var viewWidth: Double
    public var viewHeight: Double
    public var sheetWidth: Double
    /// 書く倍率（設定で 2.2〜3.2）
    public var writeScale: Double {
        didSet { writeScale = min(3.2, max(2.2, writeScale)) }
    }
    /// 停止点に吸着する範囲（±8%）
    public static let snapRange = 0.08
    /// 画面の上の本文がこれより小さくなったら、意味ズームにする
    public static let legibleSize = 13.0

    public init(viewWidth: Double, viewHeight: Double, sheetWidth: Double = 595, writeScale: Double = 2.6) {
        self.viewWidth = viewWidth; self.viewHeight = viewHeight; self.sheetWidth = sheetWidth
        self.writeScale = min(3.2, max(2.2, writeScale))
    }

    /// 幅に合わせる倍率
    public var fit: Double { sheetWidth > 0 ? viewWidth / sheetWidth : 1 }

    public func scale(_ stop: Stop) -> Double {
        switch stop {
        case .overview: fit
        // 横持ちでは「読む」も幅に合わせる（表の 1.90）。
        case .read: viewWidth > viewHeight ? fit : max(2.0, fit)
        case .write: max(writeScale, fit)
        }
    }

    /// 全リージョンの一覧（倍率 0.4〜0.6）まで縮められる。
    public var minimum: Double { min(0.4, fit) }
    public var maximum: Double { max(6, scale(.write) * 1.5) }

    /// ピンチの終わりの倍率。停止点の ±8% なら停止点にする。
    public func settled(_ scale: Double) -> Double {
        let near = Stop.allCases.map(self.scale).filter { abs(scale / $0 - 1) <= Self.snapRange }
        return near.min { abs(scale / $0 - 1) < abs(scale / $1 - 1) } ?? min(maximum, max(minimum, scale))
    }

    /// 指のダブルタップ: 読む ↔ 全体。横持ちではこの 2 つが同じなので、書くと全体を行き来する。
    public func toggled(from scale: Double) -> Stop {
        let near: Stop = self.scale(.read) > self.scale(.overview) * 1.05 ? .read : .write
        return scale > self.scale(.overview) * 1.05 ? .overview : near
    }

    public func usesSemanticZoom(_ scale: Double, bodySize: Double = 9.5) -> Bool { bodySize * scale < Self.legibleSize }
    /// リージョンの一覧として見せる倍率か（文字は読ませない）。
    public func isRegionList(_ scale: Double) -> Bool { scale <= 0.6 }

    /// `anchor`（画面の点）の下にあるシートの点を動かさずに、倍率を変えた後の contentOffset。
    public func offset(_ offset: Point2D, anchor: Point2D, from old: Double, to new: Double, contentHeight: Double) -> Point2D {
        let p = (offset + anchor) * (1 / old)
        return clamped(p * new - anchor, scale: new, contentHeight: contentHeight)
    }

    /// 端からはみ出さない位置。シートの方が狭いときは中央に置く。
    public func clamped(_ offset: Point2D, scale: Double, contentHeight: Double) -> Point2D {
        func axis(_ value: Double, _ content: Double, _ view: Double) -> Double {
            content <= view ? (content - view) / 2 : min(content - view, max(0, value))
        }
        // 縦は、短いシートでも上端から始める。
        let y = min(max(0, contentHeight * scale - viewHeight), max(0, offset.y))
        return Point2D(axis(offset.x, sheetWidth * scale, viewWidth), y)
    }
}

/// 右端のミニマップ（§5.1.2）: 触った位置とシートの位置の対応。
public struct MinimapModel: Equatable, Sendable {
    public static let width = 10.0
    public static let expandedWidth = 56.0
    public struct Mark: Equatable, Sendable { public var rid: String; public var y: Double; public var height: Double }

    public var marks: [Mark]
    /// 今見えている範囲
    public var window: (y: Double, height: Double)
    private let sheetHeight: Double
    private let height: Double

    public init(scene: SheetScene, viewport: Rect2D, height: Double) {
        self.height = height; sheetHeight = max(scene.height, 1)
        let k = height / sheetHeight
        marks = zip(scene.regions, scene.tops).map { Mark(rid: $0.rid, y: $1 * k, height: max(2, $0.height * k)) }
        window = (max(0, viewport.y * k), min(height, viewport.height * k))
    }
    /// なぞった位置が画面の中央に来る、シートの y。
    public func sheetY(at y: Double) -> Double { min(1, max(0, y / max(height, 1))) * sheetHeight }
    public func region(at y: Double) -> String? { marks.last { $0.y <= y }?.rid ?? marks.first?.rid }

    public static func == (a: Self, b: Self) -> Bool { a.marks == b.marks && a.window == b.window && a.height == b.height }
}
