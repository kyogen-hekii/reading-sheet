import CoreGraphics
import Foundation
import RSCanvas
import RSCanvasCore
import RSFormat
import UIKit

/// ベクタ PDF・PNG・サムネイル（§5.9 の「書き出し」、§4.15）。
public struct SheetExporter: Sendable {
    public enum Paging: Equatable, Sendable {
        /// A4 の高さで分ける（既定）
        case a4
        /// 1 枚の長いページ
        case long
        /// リージョンごとに 1 枚（PDF 文書。ページの大きさは元のまま）
        case perRegion
    }
    public enum Failure: Error { case cannotCreate, empty }

    public var method: InkMethod
    public init(method: InkMethod = .outline) { self.method = method }

    /// PDF を書く。裏で動かしてよい。取り消すと、書きかけのファイルは残さない。
    public func writePDF(_ sheet: ExportSheet, paging: Paging = .a4, to url: URL) async throws {
        let pages = Self.pages(sheet, paging)
        guard !pages.isEmpty else { throw Failure.empty }
        let part = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: part) }
        let info = [kCGPDFContextTitle: sheet.title, kCGPDFContextCreator: "ReadingSheet"] as CFDictionary
        guard let consumer = CGDataConsumer(url: part as CFURL), let ctx = CGContext(consumer: consumer, mediaBox: nil, info) else { throw Failure.cannotCreate }
        // 画像にする線は 300dpi 相当。
        let painter = SheetPainter(sheet, method: method, pixels: 300 / 72)
        for (area, height) in pages {
            try Task.checkCancellation()
            var box = CGRect(x: 0, y: 0, width: area.width, height: height)
            ctx.beginPage(mediaBox: &box)
            ctx.translateBy(x: 0, y: height); ctx.scaleBy(x: 1, y: -1)
            await painter.draw(area, in: ctx)
            ctx.endPage()
        }
        ctx.closePDF()
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }

    /// ページごとの、シートの範囲と紙の高さ。
    static func pages(_ sheet: ExportSheet, _ paging: Paging) -> [(area: Rect2D, height: Double)] {
        let scene = sheet.scene, a4 = 842.0
        guard scene.height > 0, scene.width > 0 else { return [] }
        switch paging {
        // PDF の 1 辺は 14400pt まで（それを超えると開けないアプリがある）。超えるときは分ける。
        case .long: return Pagination.pages(height: scene.height, pageHeight: 14400, solids: solids(sheet)).map { (Rect2D(0, $0.lowerBound, scene.width, $0.upperBound - $0.lowerBound), $0.upperBound - $0.lowerBound) }
        case .a4: return Pagination.pages(height: scene.height, pageHeight: a4, solids: solids(sheet)).map { (Rect2D(0, $0.lowerBound, scene.width, $0.upperBound - $0.lowerBound), a4) }
        case .perRegion: return scene.regions.compactMap { r in scene.top(of: r.rid).map { (Rect2D(0, $0, r.width, r.height), r.height) } }
        }
    }

    /// 途中で切りたくないもの: 行・図・オブジェクト・手書き。
    private static func solids(_ sheet: ExportSheet) -> [Rect2D] {
        sheet.scene.regions.flatMap { region -> [Rect2D] in
            let top = Point2D(0, sheet.scene.top(of: region.rid) ?? 0)
            let lines = region.blocks.flatMap { b in b.lines.map(\.frame) + [b.figure].compactMap { $0 } }
            return (lines + region.objects.map(\.bounds) + (sheet.regions[region.rid]?.strokes.map(\.bounds) ?? [])).map { $0.offsetBy(top) }
        }
    }

    /// シートの一部を PNG にする。
    public func png(_ sheet: ExportSheet, area: Rect2D, scale: Double) async -> Data? {
        await picture(sheet, area, scale).flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// ライブラリのサムネイル。シートの先頭を、幅に合わせて切り取る。
    public func thumbnail(_ sheet: ExportSheet, width: Double = 480, aspect: Double = 4.0 / 3) async -> Data? {
        guard sheet.scene.width > 0 else { return nil }
        let height = min(max(sheet.scene.height, 1), sheet.scene.width * aspect)
        return await png(sheet, area: Rect2D(0, 0, sheet.scene.width, height), scale: width / sheet.scene.width)
    }

    private func picture(_ sheet: ExportSheet, _ area: Rect2D, _ scale: Double) async -> CGImage? {
        let w = Int((area.width * scale).rounded(.up)), h = Int((area.height * scale).rounded(.up))
        // 1 辺 16384 画素まで。長いリージョンは、呼ぶ側が倍率を下げる。
        guard w > 0, h > 0, max(w, h) <= 16384, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, 
                            bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast, component: .integer, byteOrder: .orderDefault)) else { return nil }
        ctx.setFillColor(PaperTone.light.paper.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: scale, y: -scale)
        // 画像では、線は PencilKit の見た目のままでよい。
        await SheetPainter(sheet, method: .picture, pixels: scale).draw(area, in: ctx)
        return ctx.makeImage()
    }
}
