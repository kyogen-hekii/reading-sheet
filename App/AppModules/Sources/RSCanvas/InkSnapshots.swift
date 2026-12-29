import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// キャンバスを割り当てていないリージョンのインクの「写し」（§3.6）。横長の帯に分けた画像で持つ。
@MainActor final class InkSnapshots {
    struct Key: Hashable { var rid: String; var isMarker: Bool; var row: Int; var scale: Int; var isDark: Bool }
    /// 帯 1 本の高さ（シートの pt）
    static let rowHeight = 512.0
    private let cache = NSCache<NSString, UIImage>()
    private var versions: [String: Int] = [:]
    private var jobs: [Key: Task<Void, Never>] = [:]

    init() { cache.totalCostLimit = 48_000_000 }

    /// リージョンの中身が変わった。
    func invalidate(_ rid: String) {
        versions[rid, default: 0] += 1
        for (key, job) in jobs where key.rid == rid { job.cancel(); jobs[key] = nil }
    }
    func removeAll() { cache.removeAllObjects() }

    /// 画像があれば返し、無ければ裏で作って `ready` で知らせる。
    func image(_ key: Key, width: Double, drawing: @escaping @MainActor () -> PKDrawing, ready: @escaping @MainActor () -> Void) -> UIImage? {
        let name = "\(key.rid)|\(key.isMarker)|\(key.row)|\(key.scale)|\(key.isDark)|\(versions[key.rid] ?? 0)" as NSString
        if let hit = cache.object(forKey: name) { return hit }
        guard jobs[key] == nil else { return nil }
        let ink = drawing(), rect = CGRect(x: 0, y: Double(key.row) * Self.rowHeight, width: width, height: Self.rowHeight), scale = CGFloat(key.scale) / 100
        jobs[key] = Task { [weak self] in
            let image = await Task.detached(priority: .utility) { () -> UIImage in
                // インクの色は、システムの外観ではなく、紙の明るさに合わせる（キャンバスと同じ見え方にする）。
                var out = UIImage()
                UITraitCollection(userInterfaceStyle: key.isDark ? .dark : .light).performAsCurrent { out = ink.image(from: rect, scale: scale) }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            self.jobs[key] = nil
            self.cache.setObject(image, forKey: name, cost: Int(rect.width * rect.height * scale * scale * 4))
            ready()
        }
        return nil
    }
}
