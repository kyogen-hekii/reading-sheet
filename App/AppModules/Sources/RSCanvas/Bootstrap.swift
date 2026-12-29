import Foundation
import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 起動用キャッシュ（§3.6）。コールド起動で最初に読む 3 つのファイルを作り、読む。
public struct BootstrapStore: Sendable {
    public let directory: URL
    public init(cache: URL, sheetID: UUID) { directory = cache.appending(path: "RSCache/\(sheetID.rsString)/bootstrap", directoryHint: .isDirectory) }

    public struct Loaded: Sendable {
        public var meta: BootstrapMeta
        public var frame: UIImage
        public var drawing: PKDrawing
    }

    /// 使えなければ nil（「履歴から復元中」に回す）。
    public func load() -> Loaded? {
        guard let data = try? Data(contentsOf: directory.appending(path: "meta.json")), let meta = try? JSONDecoder().decode(BootstrapMeta.self, from: data),
              let png = try? Data(contentsOf: directory.appending(path: "frame.png")), let ink = try? Data(contentsOf: directory.appending(path: "pen.pkdrawing")),
              let frame = UIImage(data: png), let drawing = try? PKDrawing(data: ink) else { return nil }
        let hashes = ["frame.png": Digest.sha256Hex(png), "pen.pkdrawing": Digest.sha256Hex(ink)]
        return meta.isUsable(strokeCount: drawing.strokes.count, hash: { hashes[$0] }) ? Loaded(meta: meta, frame: frame, drawing: drawing) : nil
    }

    /// 3 つを仮のフォルダに書いてから入れ替えるので、半端な組は残らない。
    public func save(_ frame: Data, _ drawing: PKDrawing, meta: BootstrapMeta) throws {
        let ink = drawing.dataRepresentation(), fm = FileManager.default
        var meta = meta
        meta.files = [.init(name: "frame.png", sha256: Digest.sha256Hex(frame)), .init(name: "pen.pkdrawing", sha256: Digest.sha256Hex(ink))]
        let next = directory.deletingLastPathComponent().appending(path: "bootstrap.new", directoryHint: .isDirectory)
        try? fm.removeItem(at: next)
        try fm.createDirectory(at: next, withIntermediateDirectories: true)
        try frame.write(to: next.appending(path: "frame.png"))
        try ink.write(to: next.appending(path: "pen.pkdrawing"))
        try JSONEncoder().encode(meta).write(to: next.appending(path: "meta.json"))
        try? fm.removeItem(at: directory)
        try fm.moveItem(at: next, to: directory)
    }
}

extension CanvasController {
    /// 今の画面の層 1〜3 の絵と、その周りのペンのインク。アイドル時と裏に回るときに作り直す。
    public func bootstrap(sheetID: UUID, watermark: [String: Int]) -> (frame: UIImage, drawing: PKDrawing, meta: BootstrapMeta)? {
        let v = stage.viewport, seen = v.visible
        guard v.width > 0, let region = scene.region(atY: seen.center.y).flatMap({ regions[$0.rid] }), let top = scene.top(of: region.scene.rid) else { return nil }
        let strokes = region.strokes(marker: false)
        let picked = BootstrapMeta.select(strokes.map(\.bounds), viewport: seen.offsetBy(Point2D(0, -top))).map { strokes[$0] }
        var sids: [UUID] = [], ink: [PKStroke] = []
        for s in picked { if let r = record(s.sid) { sids.append(s.sid); ink.append(StrokeBridge.stroke(r, s)) } }
        let frame = picture(of: seen, scale: v.scale, includesPen: false)
        let meta = BootstrapMeta(sheetID: sheetID.rsString, rid: region.scene.rid, eid: region.scene.eid, offset: v.offset, regionTop: top, scale: v.scale,
                                 viewWidth: v.width, viewHeight: v.height, watermark: watermark, sids: sids, files: [])
        return (frame, PKDrawing(strokes: ink), meta)
    }

    /// シートの一部を、画面と同じ重ね順で 1 枚の絵にする（起動用、選択範囲の画像化、LLM に送る絵）。
    public func picture(of area: Rect2D, scale: Double, includesPen: Bool = true) -> UIImage {
        let size = CGSize(width: area.width * scale, height: area.height * scale)
        return UIGraphicsImageRenderer(size: size).image { context in
            let ctx = context.cgContext
            ctx.setFillColor(renderer.tone.paper.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: scale, y: scale); ctx.translateBy(x: -area.x, y: -area.y)
            for region in regions.values {
                guard let top = scene.top(of: region.scene.rid), top <= area.maxY, top + region.scene.height >= area.y else { continue }
                let local = area.offsetBy(Point2D(0, -top))
                @MainActor func ink(_ isMarker: Bool) {
                    let strokes = region.strokes(marker: isMarker).filter { $0.bounds.insetBy(-20).intersects(local) }
                    guard !strokes.isEmpty else { return }
                    let drawing = PKDrawing(strokes: strokes.compactMap { s in record(s.sid).map { StrokeBridge.stroke($0, s) } })
                    UITraitCollection(userInterfaceStyle: renderer.tone == .dark ? .dark : .light).performAsCurrent {
                        drawing.image(from: CGRect(local), scale: scale * 2).draw(in: CGRect(local))
                    }
                }
                ctx.saveGState(); ctx.translateBy(x: 0, y: top)
                renderer.draw(region.planes.under, in: ctx, clip: local, pixels: scale * 2)
                ink(true)
                renderer.draw(region.planes.glyph, in: ctx, clip: local, pixels: scale * 2)
                if includesPen { ink(false) }
                renderer.draw(region.planes.overlay, in: ctx, clip: local, pixels: scale * 2)
                ctx.restoreGState()
            }
        }
    }
}
