import Foundation
import RSFormat

/// ズームウィンドウ（§5.1.3）。画面の下の帯に、紙の小さな範囲を大きく映して書く。どこを映すかは、ここが決める。
public struct ZoomWindow: Equatable, Sendable {
    /// 帯の高さ（画面に対する割合）
    public static let share = 0.3
    /// 映している範囲（シートの座標）
    public private(set) var target: Rect2D
    /// 行の頭。改行すると、ここに戻る
    public private(set) var lineStart: Double
    private let paper: Double

    /// - Parameters:
    ///   - point: 書き始める所（シートの座標）。帯の左の上寄りに来る
    ///   - pane: 帯の大きさ（pt）
    ///   - scale: 帯の倍率
    ///   - paper: 紙の幅
    public init(at point: Point2D, pane: (width: Double, height: Double), scale: Double, paper: Double) {
        self.paper = paper
        let w = min(paper, pane.width / scale), h = pane.height / scale
        target = Rect2D(0, 0, w, h)
        lineStart = 0
        aim(at: point)
    }
    /// 別の所を映す。
    public mutating func aim(at point: Point2D) {
        target = Rect2D(clamped(point.x - target.width * 0.1), max(0, point.y - target.height * 0.35), target.width, target.height)
        lineStart = target.x
    }
    private func clamped(_ x: Double) -> Double { min(max(0, paper - target.width), max(0, x)) }

    /// 線を書いた。右の端に近づいたら、右へ進める。
    /// - Parameter ink: 今書いた線の外枠（シートの座標）
    /// - Returns: 動いたら true
    @discardableResult public mutating func wrote(_ ink: Rect2D) -> Bool {
        guard ink.maxX > target.x + target.width * 0.78 else { return false }
        // 書いた線の終わりが、左から 3 割の所に来るまで進める。直前の文字が見えるように、少し残す。
        let next = clamped(ink.maxX - target.width * 0.3)
        guard next > target.x + 1 else { return false }
        target.x = next
        return true
    }
    /// 次の行へ。行の頭に戻って、帯の高さの 6 割だけ下げる。
    public mutating func newline() { target.x = clamped(lineStart); target.y += target.height * 0.6 }
    public mutating func step(right: Bool) { target.x = clamped(target.x + target.width * (right ? 0.5 : -0.5)) }
}
