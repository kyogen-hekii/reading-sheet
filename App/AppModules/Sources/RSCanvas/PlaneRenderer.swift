import CoreGraphics
import CoreText
import Foundation
import RSCanvasCore
import RSFormat

/// 画面のタイルと書き出しが、絵の中身を引く所。裏のスレッドから呼ばれる。
public protocol PlaneImages: Sendable {
    /// 長い辺が `maxPixels` 以上ある中で、いちばん小さいもの。まだ無ければ nil（灰色の枠を描く）
    func image(_ sha256: String, maxPixels: Double) -> CGImage?
    func page(_ source: String, index: Int) -> CGPDFPage?
}

/// 書体。組版が寸法を測るときと、描くときに、必ず同じものを使う。
public enum FontBook {
    /// 印刷の本文。端末にはじめから入っている明朝体。
    public static func font(size: Double, isBold: Bool) -> CTFont {
        CTFontCreateWithName((isBold ? "HiraMinProN-W6" : "HiraMinProN-W3") as CFString, size, nil)
    }
    public static func math(size: Double) -> CTFont { CTFontCreateWithName("STIXTwoMath-Regular" as CFString, size, nil) }  // 要Mac確認: iOS での書体の名前

    static func line(_ text: String, _ font: CTFont, _ color: CGColor) -> CTLine {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)!)
    }
    public static func width(_ text: String, _ font: CTFont) -> Double {
        CTLineGetTypographicBounds(line(text, font, CGColor(gray: 0, alpha: 1)), nil, nil, nil)
    }
    /// 簡易の数式の幅（`MathText` の並び）。
    public static func mathWidth(_ tex: String, size: Double) -> Double {
        MathText.runs(tex).reduce(0) { $0 + width($1.text, math(size: $1.level == 0 ? size : size * MathText.scriptScale)) }
    }
}

/// `DisplayItem` を描く。画面・PDF・PNG が同じ関数を通る。
/// 渡す `CGContext` は、左上が原点で y が下向きになっていること（UIKit と CALayer の描画、`UIGraphicsPDFRenderer` がそう）。
public struct PlaneRenderer: Sendable {
    public var tone: PaperTone
    public var images: any PlaneImages
    public init(tone: PaperTone = .light, images: any PlaneImages) { self.tone = tone; self.images = images }

    /// - Parameters:
    ///   - clip: この範囲に掛かるものだけを描く
    ///   - pixels: 1pt が何画素か（絵の大きさを選ぶ）
    public func draw(_ items: [DisplayItem], in ctx: CGContext, clip: Rect2D? = nil, pixels: Double = 2) {
        for item in items where clip.map({ $0.intersects(item.bounds) }) ?? true {
            ctx.saveGState()
            draw(item, in: ctx, pixels: pixels)
            ctx.restoreGState()
        }
    }

    private func color(_ p: Paint) -> CGColor { tone.color(p).cgColor }

    private func rounded(_ r: Rect2D, _ radius: Double) -> CGPath {
        let k = min(radius, r.width / 2, r.height / 2)
        return k > 0 ? CGPath(roundedRect: CGRect(r), cornerWidth: k, cornerHeight: k, transform: nil) : CGPath(rect: CGRect(r), transform: nil)
    }

    private func draw(_ item: DisplayItem, in ctx: CGContext, pixels: Double) {
        switch item {
        case .fill(let r, let radius, let paint):
            ctx.addPath(rounded(r, radius)); ctx.setFillColor(color(paint)); ctx.fillPath()
        case .stroke(let r, let radius, let width, let dash, let paint):
            ctx.addPath(rounded(r, radius)); ctx.setStrokeColor(color(paint)); ctx.setLineWidth(width)
            if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash.map { CGFloat($0) }) }
            ctx.strokePath()
        case .line(let points, let width, let dash, let arrow, let paint):
            guard let first = points.first, points.count > 1 else { return }
            ctx.setStrokeColor(color(paint)); ctx.setLineWidth(width)
            if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash.map { CGFloat($0) }) }
            ctx.move(to: CGPoint(first))
            for p in points.dropFirst() { ctx.addLine(to: CGPoint(p)) }
            ctx.strokePath()
            if arrow { head(from: points[points.count - 2], to: points[points.count - 1], width, paint, ctx) }
        case .glyphs(let span): draw(span, in: ctx)
        case .image(let sha, let r, let crop, let rotation):
            if rotation != 0 {
                let c = CGPoint(r.center)
                ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: rotation * .pi / 180); ctx.translateBy(x: -c.x, y: -c.y)
            }
            guard let image = images.image(sha, maxPixels: max(r.width, r.height) * pixels / max(0.05, min(crop?.width ?? 1, crop?.height ?? 1))) else {
                ctx.setFillColor(color(.placeholder)); ctx.fill(CGRect(r)); return
            }
            ctx.clip(to: CGRect(r))
            // 切り抜きは、絵の全体を枠より大きく置いて、枠で切る。
            let part = crop ?? Rect2D(0, 0, 1, 1)
            let whole = Rect2D(r.x - part.x * r.width / part.width, r.y - part.y * r.height / part.height, r.width / part.width, r.height / part.height)
            ctx.translateBy(x: 0, y: whole.y + whole.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(whole))
        case .path(let svg, let origin, _, let paint):
            guard let elements = SVGPath.parse(svg) else { return }
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.addPath(SVGPath.path(elements)); ctx.setFillColor(color(paint)); ctx.fillPath()
        case .pdfPage(let source, let index, let r):
            // 暗い紙でも、PDF のページは元の白い紙のまま出す。
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(r))
            guard let page = images.page(source, index: index) else { return }
            ctx.clip(to: CGRect(r))
            ctx.translateBy(x: r.x, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: r.width, height: r.height), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
        }
    }

    private func head(from a: Point2D, to b: Point2D, _ width: Double, _ paint: Paint, _ ctx: CGContext) {
        let angle = atan2(b.y - a.y, b.x - a.x), size = 4 + width * 1.5
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.move(to: CGPoint(Point2D(b.x - size * cos(angle - 0.45), b.y - size * sin(angle - 0.45))))
        ctx.addLine(to: CGPoint(b))
        ctx.addLine(to: CGPoint(Point2D(b.x - size * cos(angle + 0.45), b.y - size * sin(angle + 0.45))))
        ctx.setStrokeColor(color(paint)); ctx.strokePath()
    }

    private func draw(_ span: GlyphSpan, in ctx: CGContext) {
        let ink = color(span.paint)
        // Core Text は y が上向きの座標で描くので、文字だけを上下に返す。
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        func put(_ text: String, _ font: CTFont, x: Double, y: Double) {
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(FontBook.line(text, font, ink), ctx)
        }
        if span.kind == .math {
            var x = span.origin.x
            for run in MathText.runs(span.text) {
                let font = FontBook.math(size: run.level == 0 ? span.size : span.size * MathText.scriptScale)
                let shift = run.level == 0 ? 0 : (run.level > 0 ? MathText.superShift : MathText.subShift) * span.size
                put(run.text, font, x: x, y: span.origin.y - shift)
                x += FontBook.width(run.text, font)
            }
            return
        }
        let font = FontBook.font(size: span.size, isBold: span.isBold)
        guard !span.offsets.isEmpty, span.offsets.count == span.starts.count else { return put(span.text, font, x: span.origin.x, y: span.origin.y) }
        // 組版の決めた位置に 1 文字ずつ置く。字間の計算を 2 度しないので、測った位置と必ず合う。
        let scalars = Array(span.text.unicodeScalars)
        for n in span.starts.indices {
            let from = span.starts[n], to = n + 1 < span.starts.count ? span.starts[n + 1] : scalars.count
            guard from >= 0, from < to, to <= scalars.count else { continue }
            var text = String.UnicodeScalarView()
            text.append(contentsOf: scalars[from..<to])
            put(String(text), font, x: span.origin.x + span.offsets[n], y: span.origin.y)
        }
    }
}
