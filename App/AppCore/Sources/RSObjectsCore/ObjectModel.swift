import Foundation
import RSCanvasCore
import RSFormat

/// オブジェクトの種類（§4.7）。知らない種類は保持し、枠だけを描く。
public enum ObjectKind: String, CaseIterable, Sendable {
    case figure, image, text, pick, qa, concl, audio, mindmap, fill, tape, link, figslot

    /// 流れの中（版・拾い帯）に置かれるもの。大きさは中身から決まり、`size` の高さは使わない
    public var isFlowing: Bool { self == .qa || self == .concl || self == .pick }
    /// 選択のハンドルで大きさを変えられるか
    public var isResizable: Bool {
        switch self {
        case .figure, .image, .text, .tape, .figslot, .mindmap, .fill: true
        case .pick, .qa, .concl, .audio, .link: false
        }
    }
    /// 拡縮のとき、縦横の比を保つか
    public var keepsAspect: Bool { self == .figure || self == .image || self == .mindmap || self == .fill }
}

extension SheetObject {
    public var objectKind: ObjectKind? { ObjectKind(rawValue: kind) }
    /// パスで引く（`a.state` など）。
    public func prop(_ path: String) -> JSONValue? {
        path.split(separator: ".").reduce(JSONValue.object(props)) { $0?[String($1)] }
    }
    public func text(_ path: String) -> String { prop(path)?.stringValue ?? "" }
    public var rotation: Double { prop("rot")?.doubleValue ?? 0 }
    public var asset: String? { prop("asset")?.stringValue }
    /// 切り抜き `[x,y,w,h]`（元の画像に対する 0〜1）
    public var crop: Rect2D? {
        guard let v = prop("crop")?.arrayValue?.compactMap(\.doubleValue), v.count == 4, v[2] > 0, v[3] > 0 else { return nil }
        return Rect2D(v[0], v[1], v[2], v[3])
    }
}

/// 組んだ文字。座標は左上が原点。
public struct LaidText: Equatable, Sendable {
    public var width: Double
    public var height: Double
    /// 文字と、囲み・下線
    public var items: [DisplayItem]
    public init(width: Double, height: Double, items: [DisplayItem]) { self.width = width; self.height = height; self.items = items }
    public static let empty = LaidText(width: 0, height: 0, items: [])
}

public enum TextStyle: String, Sendable, CaseIterable { case body, note, title, caption }

/// SMD の文を組む。読書パックでは RKTypeset が実装する（コア層は組版を知らない。§3.2）。
public protocol TextLayouting: Sendable {
    func layout(smd: String, width: Double, style: TextStyle, paint: Paint) -> LaidText
}

/// カードの上の、触ると何かが起きる場所。
public struct Hotspot: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case speak, retry, more, send, cancel
        /// 音声の再生・停止
        case play
        /// テープをめくる・戻す
        case reveal
        case open(String)
        /// マインドマップのノード（`link` があれば飛ぶ）
        case node(String)
        /// 仮に置いた結論を、残す・消す（§15.3.3）
        case keep, discard
    }
    public var frame: Rect2D
    public var action: Action
    public init(frame: Rect2D, action: Action) { self.frame = frame; self.action = action }

    /// 指で押せる大きさ（画面で 44pt）まで広げた枠。
    public func target(scale: Double) -> Rect2D {
        let need = 44 / scale
        return Rect2D(frame.center.x - max(need, frame.width) / 2, frame.center.y - max(need, frame.height) / 2, max(need, frame.width), max(need, frame.height))
    }
    /// 点にいちばん近いもの。隣どうしの枠が重なったら、中心が近い方。
    public static func hit(_ spots: [Hotspot], at p: Point2D, scale: Double) -> Hotspot? {
        spots.filter { $0.target(scale: scale).contains(p) }.min { $0.frame.center.distance(to: p) < $1.frame.center.distance(to: p) }
    }
}
