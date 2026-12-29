import CoreGraphics
import Foundation
import ImageIO
import RSCanvas

/// 絵を開くところ。ファイルを丸ごと読まずに、要る大きさに縮めて開く。
public enum PictureFile {
    /// - Parameter maxPixels: 長い辺の上限（画素）
    public static func decode(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    /// 見たままの向きでの大きさ（画素）。
    public static func size(_ data: Data) -> (width: Double, height: Double)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Double, let h = info[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return nil }
        // 向き 5〜8 は、縦と横が入れ替わる。
        return (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? (h, w) : (w, h)
    }
}

/// 画面のタイルに絵を渡す。無ければ裏で開き、開けたら知らせる。
///
/// 大きさは 2 倍ごとの段（256・512・…）で持つ。ズームするたびに全部を開き直さないため。
public final class ImageStore: PlaneImages, @unchecked Sendable {
    private struct Key: Hashable { var sha: String; var edge: Int }
    private struct Entry { var image: CGImage; var bytes: Int; var usedAt: UInt64 }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "rs.images", qos: .userInitiated)
    private let limit: Int
    private var urls: [String: URL] = [:]
    private var documents: [String: (url: URL, document: CGPDFDocument?)] = [:]
    private var entries: [Key: Entry] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0
    private var loading: Set<Key> = []
    private var missing: Set<String> = []
    private var arrival: (@Sendable () -> Void)?

    /// - Parameter limit: 開いた絵に使うメモリの上限（バイト）
    public init(limit: Int = 96 << 20) { self.limit = limit }

    /// 絵が開けたとき。裏のスレッドから呼ばれる。
    public func onArrival(_ body: @escaping @Sendable () -> Void) { lock.withLock { arrival = body } }
    public func register(_ sha: String, _ url: URL) { lock.withLock { urls[sha] = url; _ = missing.remove(sha) } }
    public func register(document id: String, _ url: URL) { lock.withLock { documents[id] = (url, nil) } }

    static func step(_ pixels: Double) -> Int {
        var edge = 256
        while Double(edge) < pixels, edge < 4096 { edge *= 2 }
        return edge
    }

    public func image(_ sha256: String, maxPixels: Double) -> CGImage? {
        let key = Key(sha: sha256, edge: Self.step(maxPixels))
        let (found, url): (CGImage?, URL?) = lock.withLock {
            clock += 1
            if entries[key] != nil { entries[key]!.usedAt = clock; return (entries[key]!.image, nil) }
            // 開いている間は、ほかの大きさのもので代わりをする。
            let other = entries.filter { $0.key.sha == sha256 }.max { $0.key.edge < $1.key.edge }?.value.image
            guard let url = urls[sha256], !missing.contains(sha256), loading.insert(key).inserted else { return (other, nil) }
            return (other, url)
        }
        if let url { queue.async { [self] in open(key, url) } }
        return found
    }

    private func open(_ key: Key, _ url: URL) {
        let image = PictureFile.decode(url, maxPixels: key.edge)
        let tell: (@Sendable () -> Void)? = lock.withLock {
            loading.remove(key)
            // まだ届いていないアセットは、届いたときに `register` し直してもらう。
            guard let image else { missing.insert(key.sha); return nil }
            keep(key, image)
            return arrival
        }
        tell?()
    }

    private func keep(_ key: Key, _ image: CGImage) {
        let size = image.bytesPerRow * image.height
        clock += 1
        entries[key] = Entry(image: image, bytes: size, usedAt: clock)
        bytes += size
        while bytes > limit, entries.count > 1, let oldest = entries.min(by: { $0.value.usedAt < $1.value.usedAt }) {
            bytes -= oldest.value.bytes
            entries[oldest.key] = nil
        }
    }

    public func page(_ source: String, index: Int) -> CGPDFPage? {
        lock.withLock {
            guard var held = documents[source] else { return nil }
            if held.document == nil { held.document = CGPDFDocument(held.url as CFURL); documents[source] = held }
            return held.document?.page(at: index + 1)  // CGPDFDocument は 1 から数える
        }
    }

    /// メモリの警告のとき。
    public func releaseMemory() {
        lock.withLock {
            entries = [:]; bytes = 0
            for id in documents.keys { documents[id]!.document = nil }
        }
    }

    /// 書き出し用。待ってでも、頼まれた大きさの絵を返す。
    public var immediate: any PlaneImages { Immediate(store: self) }

    private struct Immediate: PlaneImages {
        let store: ImageStore
        func image(_ sha256: String, maxPixels: Double) -> CGImage? {
            let key = Key(sha: sha256, edge: ImageStore.step(maxPixels))
            let (held, url) = store.lock.withLock { (store.entries[key]?.image, store.urls[sha256]) }
            return held ?? url.flatMap { PictureFile.decode($0, maxPixels: key.edge) }
        }
        func page(_ source: String, index: Int) -> CGPDFPage? { store.page(source, index: index) }
    }
}
