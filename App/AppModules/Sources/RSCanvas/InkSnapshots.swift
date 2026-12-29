import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 写しを 1 枚ずつ描く係。
///
/// PencilKit は、鉛筆などの模様を初めて読むとき、別のスレッドの仕事が終わるのを待つ。Swift の並行処理のスレッドで何枚も同時に描くと、
/// 全部が待ちに入って、読む仕事を動かすスレッドが無くなり、画面ごと固まる（iOS 27.3 で確認）。専用の列で、順番に描く。
private actor InkPress {
    static let shared = InkPress()
    private let queue = DispatchSerialQueue(label: "rs.ink-snapshots", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// 待っている間に要らなくなったら nil
    func image(_ ink: PKDrawing, _ rect: CGRect, scale: CGFloat, isDark: Bool) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        // インクの色は、システムの外観ではなく、紙の明るさに合わせる（キャンバスと同じ見え方にする）。
        var out = UIImage()
        UITraitCollection(userInterfaceStyle: isDark ? .dark : .light).performAsCurrent { out = ink.image(from: rect, scale: scale) }
        return out
    }
}

/// 帯 1 本を見せるビュー。何を見せているかを覚えて、同じものを作り直さない。
final class InkTile: UIImageView { var shown = "" }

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

    /// 今の中身の名前。中身・範囲・倍率・紙の明るさのどれかが変わると変わる。
    func name(_ key: Key, rect: CGRect) -> String {
        "\(key.rid)|\(key.isMarker)|\(key.row)|\(key.scale)|\(key.isDark)|\(versions[key.rid] ?? 0)|\(rect.minX)|\(rect.width)"
    }

    /// 画像があれば返し、無ければ裏で作って `ready` に渡す。置き場（`cache`）は溢れると捨てるので、`ready` の側で引き直してはいけない（作り直しが終わらなくなる）。
    /// - Parameter rect: 帯の範囲（リージョンの座標）
    func image(_ key: Key, rect: CGRect, drawing: @escaping @MainActor () -> PKDrawing, ready: @escaping @MainActor (UIImage) -> Void) -> UIImage? {
        let name = name(key, rect: rect) as NSString
        if let hit = cache.object(forKey: name) { return hit }
        guard jobs[key] == nil else { return nil }
        let ink = drawing(), scale = CGFloat(key.scale) / 100
        jobs[key] = Task { [weak self] in
            let image = await InkPress.shared.image(ink, rect, scale: scale, isDark: key.isDark)
            guard let self, !Task.isCancelled, let image else { return }
            self.jobs[key] = nil
            self.cache.setObject(image, forKey: name, cost: Int(rect.width * rect.height * scale * scale * 4))
            ready(image)
        }
        return nil
    }
}
