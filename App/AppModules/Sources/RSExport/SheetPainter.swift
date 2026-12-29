import CoreGraphics
import Foundation
import PencilKit
import RSCanvas
import RSCanvasCore
import RSFormat
import UIKit

/// 書き出すものの中身（書き出している間に画面が変わっても、影響を受けない写し）。
public struct ExportSheet: Sendable {
    public var title: String
    public var scene: SheetScene
    public var regions: [String: StageRegion]
    public var records: [UUID: StrokeRecord]
    /// 待ってでも絵を返すもの（`ImageStore.immediate`）
    public var images: any PlaneImages
    public init(title: String, scene: SheetScene, regions: [String: StageRegion], records: [UUID: StrokeRecord], images: any PlaneImages) {
        self.title = title; self.scene = scene; self.regions = regions; self.records = records; self.images = images
    }
}

/// 手書きの線を、どうやって書き出すか。
///
/// `PKDrawing.draw(in:frame:from:darkUserInterfaceStyle:)` は、PDF の中で粗い画像になる（iOS 27.3 のシミュレータで確認）。ベクタのままの `.outline` を既定にする。
public enum InkMethod: Sendable {
    /// 点列から輪郭を作る（必ずベクタ）。鉛筆などのざらつく種類だけは、細かい画像にする
    case outline
    /// PencilKit に描かせる
    case pencilKit
    /// 全部を細かい画像にする
    case picture
}

/// 5 層を、画面と同じ順（§3.6）で `CGContext` に描く。
struct SheetPainter {
    let sheet: ExportSheet
    let renderer: PlaneRenderer
    let method: InkMethod
    /// 絵と、画像にする線の細かさ（1pt あたりの画素）
    let pixels: Double

    init(_ sheet: ExportSheet, method: InkMethod, pixels: Double) {
        self.sheet = sheet; self.method = method; self.pixels = pixels
        renderer = PlaneRenderer(tone: .light, images: sheet.images)
    }

    /// - Parameters:
    ///   - area: シートの座標での範囲。左上が `ctx` の原点に来る
    ///   - ctx: 左上が原点で、y が下向きになっていること
    func draw(_ area: Rect2D, in ctx: CGContext) async {
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: area.width, height: area.height))
        ctx.translateBy(x: -area.x, y: -area.y)
        for region in sheet.scene.regions {
            guard let stage = sheet.regions[region.rid], let top = sheet.scene.top(of: region.rid), top < area.maxY, top + region.height > area.y else { continue }
            let local = area.offsetBy(Point2D(0, -top))
            ctx.saveGState(); ctx.translateBy(x: 0, y: top)
            renderer.draw(stage.planes.under, in: ctx, clip: local, pixels: pixels)
            await ink(stage.strokes(marker: true), local, ctx)
            renderer.draw(stage.planes.glyph, in: ctx, clip: local, pixels: pixels)
            await ink(stage.strokes(marker: false), local, ctx)
            renderer.draw(stage.planes.overlay, in: ctx, clip: local, pixels: pixels)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private func ink(_ strokes: [PlacedStroke], _ local: Rect2D, _ ctx: CGContext) async {
        let seen = strokes.filter { $0.bounds.insetBy(-20).intersects(local) }
        guard !seen.isEmpty else { return }
        switch method {
        case .pencilKit:
            await drawing(seen).draw(in: ctx, frame: CGRect(local), from: CGRect(local), darkUserInterfaceStyle: false)
        case .picture:
            picture(seen, local, ctx)
        case .outline:
            // 重なりの順を守るために、続いている同じ描き方のものごとに描く。
            var run: [PlacedStroke] = []
            for s in seen {
                if InkOutline.needsTexture(s.inkType) { run.append(s); continue }
                if !run.isEmpty { picture(run, local, ctx); run = [] }
                outline(s, ctx)
            }
            if !run.isEmpty { picture(run, local, ctx) }
        }
    }

    private func drawing(_ strokes: [PlacedStroke]) -> PKDrawing {
        PKDrawing(strokes: strokes.compactMap { s in sheet.records[s.sid].map { StrokeBridge.stroke($0, s) } })
    }

    private func picture(_ strokes: [PlacedStroke], _ local: Rect2D, _ ctx: CGContext) {
        // 画像は、線のある所だけにする。
        guard let box = strokes.map({ $0.bounds.insetBy(-12) }).reduce(nil as Rect2D?, { $0?.union($1) ?? $1 })?.intersection(local), box.width > 0, box.height > 0 else { return }
        UIGraphicsPushContext(ctx)
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            drawing(strokes).image(from: CGRect(box), scale: pixels).draw(in: CGRect(box))
        }
        UIGraphicsPopContext()
    }

    /// 点の大きさを、画面に描かれる太さに直す。ペンと均一の線は、点の大きさ s が 2 × (s − 2) の太さになる（iOS 27.3 で画像にして測った）。
    /// マーカーなどの平らなペン先は、向きで太さが変わり、平均は点の大きさに近いので、そのまま使う。
    private static func asSeen(_ record: StrokeRecord, _ inkType: String) -> StrokeRecord {
        guard ["pen", "monoline"].contains(inkType) else { return record }
        var out = record
        out.width = record.width.map { max(0.3, 2 * ($0 - 2)) }
        out.height = record.height.map { max(0.3, 2 * ($0 - 2)) }
        return out
    }

    private func outline(_ s: PlacedStroke, _ ctx: CGContext) {
        // 破線・点線は、描く区間ごとの形になって来る（U-28）。PDF でも 1 区間ずつベクタになる。
        guard let record = sheet.records[s.sid].map({ Self.asSeen($0, s.inkType) }), case let traces = InkOutline.traces(record), let opacity = traces.first?.opacity else { return }
        let rgba = s.color ?? record.color.map(Double.init)
        guard var c = Paint.RGBA(rgba) else { return }
        c.a *= opacity
        ctx.saveGState()
        ctx.concatenate(CGAffineTransform(s.transform))
        if let mask = record.mask.flatMap(SVGPath.parse) { ctx.addPath(SVGPath.path(mask)); ctx.clip() }
        // マーカーは、下の文字が透けて見えるように掛け合わせる。
        if s.isMarker { ctx.setBlendMode(.multiply) }
        ctx.setFillColor(c.cgColor); ctx.setStrokeColor(c.cgColor)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for trace in traces {
            switch trace.shape {
            case .dot(let p, let r): ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            case .line(let points, let width):
                ctx.setLineWidth(width); ctx.addLines(between: points.map { CGPoint($0) }); ctx.strokePath()
            case .area(let points): ctx.addLines(between: points.map { CGPoint($0) }); ctx.closePath(); ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }
}
