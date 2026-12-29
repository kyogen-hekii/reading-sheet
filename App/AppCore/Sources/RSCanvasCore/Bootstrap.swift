import Foundation
import RSFormat

/// 起動用キャッシュの `meta.json`（§3.6）。コールド起動で最初に読む。
public struct BootstrapMeta: Codable, Equatable, Sendable {
    public static let format = "rs-bootstrap/1"
    /// `pen.pkdrawing` に入れるストロークの数の上限（仮の値。S10 で決める）
    public static let strokeLimit = 1_500

    public struct File: Codable, Equatable, Sendable {
        public var name: String
        public var sha256: String
        public init(name: String, sha256: String) { self.name = name; self.sha256 = sha256 }
    }

    public var format = BootstrapMeta.format
    public var sheetID: String
    /// `pen.pkdrawing` の座標の基準になるリージョン
    public var rid: String
    public var eid: String?
    /// シートの座標での、画面の左上
    public var offsetX: Double
    public var offsetY: Double
    /// リージョンの上端の、シートの上での y（リージョンの高さが変わっていても、開いた直後の見え方を保つため）
    public var regionTop: Double
    public var scale: Double
    public var viewWidth: Double
    public var viewHeight: Double
    /// `<device>/<session>` ごとの、反映した行の数
    public var watermark: [String: Int]
    /// `pen.pkdrawing` の中の並び順
    public var sids: [String]
    public var files: [File]

    public init(
        sheetID: String, rid: String, eid: String?, offset: Point2D, regionTop: Double, scale: Double, viewWidth: Double, viewHeight: Double,
        watermark: [String: Int], sids: [UUID], files: [File]
    ) {
        self.sheetID = sheetID; self.rid = rid; self.eid = eid; offsetX = offset.x; offsetY = offset.y; self.regionTop = regionTop
        self.scale = scale; self.viewWidth = viewWidth; self.viewHeight = viewHeight; self.watermark = watermark
        self.sids = sids.map(\.rsString); self.files = files
    }

    /// 使えるか。使えなければ「履歴から復元中」に回す（§4.16）。
    public func isUsable(strokeCount: Int, hash: (String) -> String?) -> Bool {
        format == Self.format && sids.count == strokeCount && scale > 0 && files.allSatisfy { hash($0.name) == $0.sha256 }
    }

    /// 起動用に残すストローク: 見えている範囲とその上下 1 画面分から、画面の中央に近い順に上限まで。返す順は元の順。
    public static func select(_ bounds: [Rect2D], viewport: Rect2D, limit: Int = strokeLimit) -> [Int] {
        let reach = Rect2D(viewport.x, viewport.y - viewport.height, viewport.width, viewport.height * 3)
        let near = bounds.indices.filter { bounds[$0].intersects(reach) }
        guard near.count > limit else { return near }
        let middle = viewport.center.y
        return near.sorted { abs(bounds[$0].center.y - middle) < abs(bounds[$1].center.y - middle) }.prefix(limit).sorted()
    }
}

/// 最後に開いていた場所と道具（`launch_state.json`。§4.15）。
public struct LaunchState: Codable, Equatable, Sendable {
    public static let format = "rs-launch/1"
    public var format = LaunchState.format
    public var sheetID: String?
    public var bookID: String?
    public var rid: String?
    /// リージョンの上端から、画面の上端まで（シートの pt）。前のリージョンが伸びても同じ所を開ける
    public var offsetInRegion = 0.0
    public var offsetX = 0.0
    public var scale = 2.0
    public var tool = ToolState()
    /// 最後に聞いた章
    public var chapterID: String?
    public init() {}
}

/// 線種（§5.9、U-28）。プリセットが持つのは名前だけで、線には、太さから決めた実際の長さ（`ink.dash`）を残す。
/// だから、後で下の比率を変えても、書いてある線の見た目は変わらない。
public enum LineStyle: String, Codable, Sendable, CaseIterable {
    case solid, dashed, dotted

    /// 端の丸みが太さの半分ずつ外に出るので、見える長さは、破線が 3.5・すき間が 1.5、点線は点もすき間も 1（どれも太さとの比）。
    public func dash(width: Double) -> InkDash? {
        let w = Float(max(0.1, width))
        switch self {
        case .solid: return nil
        case .dashed: return InkDash([2.5 * w, 2.5 * w])
        case .dotted: return InkDash([0, 2 * w])
        }
    }
}

/// ペンのプリセット（§5.9）。
public struct PenPreset: Codable, Equatable, Sendable {
    /// rs-inkc/1 の `ink.t`
    public var ink: String
    public var width: Double
    /// RGBA（0〜1）
    public var color: [Double]
    public var line: LineStyle
    public init(ink: String, width: Double, color: [Double], line: LineStyle = .solid) { self.ink = ink; self.width = width; self.color = color; self.line = line }
    /// 線種の無い古い設定や、知らない線種は、実線として読む（道具の設定ごと読めなくならないように）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(ink: try c.decode(String.self, forKey: .ink), width: try c.decode(Double.self, forKey: .width), color: try c.decode([Double].self, forKey: .color),
                  line: (try? c.decode(LineStyle.self, forKey: .line)) ?? .solid)
    }
    public var isMarker: Bool { ink == "marker" }
    /// このペンで書いた線に付ける区切り方
    public var dash: InkDash? { line.dash(width: width) }

    /// 既定の 5 つ。赤と青は、実物の手書きの色（handout-notes L15）。
    public static let standard: [PenPreset] = [
        .init(ink: "pen", width: 2.2, color: [0.07, 0.07, 0.09, 1]),
        .init(ink: "pen", width: 2.2, color: [0.82, 0.1, 0.1, 1]),
        .init(ink: "pen", width: 2.2, color: [0.08, 0.28, 0.72, 1]),
        .init(ink: "marker", width: 12, color: [1, 0.86, 0.1, 1]),
        .init(ink: "pencil", width: 2.6, color: [0.2, 0.2, 0.22, 1]),
    ]
}

/// 選んでいる道具（§3.4 の `setTool`）。
public struct ToolState: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case pen, eraser, lasso, shape, laser
        /// 赤ペン（校正）。書いた線に `akapen` のタグを付ける（§7.8）
        case akapen
        /// 指さし（録音中。インクにならない。§5.6）
        case pointing
    }
    public var mode: Mode = .pen
    public var presets: [PenPreset] = PenPreset.standard
    public var preset = 0
    public var eraserMode = "standard"
    public var eraserWidth = 16.0
    public var eraserFilters: [String] = []
    public var eraserReturns = false
    public var lassoShape = "freeform"
    public var lassoTarget = "both"
    public var isRulerActive = false
    public init() {}

    public var pen: PenPreset { presets.indices.contains(preset) ? presets[preset] : PenPreset.standard[0] }
    public static let akapenPreset = PenPreset(ink: "pen", width: 2.2, color: [0.85, 0.05, 0.05, 1])

    /// 今の道具で書く線。書かない道具なら nil。
    public var inking: PenPreset? {
        switch mode {
        case .pen, .shape: pen
        case .akapen: Self.akapenPreset
        case .eraser, .lasso, .laser, .pointing: nil
        }
    }
    /// マーカーのキャンバスが要るか（§3.6 の表: マーカー・消しゴム・投げ縄を使っている間だけ）。
    public var needsMarkerCanvas: Bool { inking?.isMarker ?? (mode == .eraser || mode == .lasso) }
    /// Pencil の軌跡を、キャンバスではなく RSCanvas が受けるか。
    public var isTrackedByStage: Bool { inking == nil }

    public var eraser: EraserSettings {
        EraserSettings(mode: .init(rawValue: eraserMode) ?? .standard, width: eraserWidth,
                       filters: Set(eraserFilters.compactMap(EraserSettings.Filter.init)), returnsToPreviousTool: eraserReturns)
    }
    public var lasso: LassoSettings {
        LassoSettings(shape: .init(rawValue: lassoShape) ?? .freeform, target: .init(rawValue: lassoTarget) ?? .both)
    }
}
