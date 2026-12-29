import Foundation
import RSFormat

/// 章リージョン単位の仮想化（§3.6）: どのリージョンにキャンバスを割り当てるかを決める。
public struct RegionVirtualizer: Sendable {
    public struct Limits: Equatable, Sendable {
        /// 割り当てるリージョンの数。S10 が不合格なら 1 にする
        public var active: Int
        /// 割り当て中のリージョンの前後いくつまでを待機にするか。S10 が不合格なら 0 にする
        public var standbyReach: Int
        public init(active: Int = 2, standbyReach: Int = 1) { self.active = active; self.standbyReach = standbyReach }
        public static let standard = Limits()
        /// S10 が不合格のときの代わり（§12.2）
        public static let reduced = Limits(active: 1, standbyReach: 0)
    }

    public enum Residency: Equatable, Sendable {
        /// キャンバスを持つ
        case active
        /// PKDrawing と写しを読み込んでおく
        case standby
    }

    public struct Plan: Equatable, Sendable {
        /// 画面の中央に近い順
        public var active: [String] = []
        public var standby: Set<String> = []
        /// 今見えているもの（上から）
        public var visible: [String] = []
        public init() {}
        public func residency(of rid: String) -> Residency? { active.contains(rid) ? .active : standby.contains(rid) ? .standby : nil }
    }

    public var limits: Limits
    /// 割り当てを入れ替えるのに要る、中央への近さの差（シートの pt）。境目での往復を防ぐ。
    public var hysteresis = 40.0

    public init(limits: Limits = .standard) { self.limits = limits }

    /// - Parameters:
    ///   - viewport: 見えている範囲（シートの座標）
    ///   - current: 今の割り当て
    ///   - pinned: 離してはいけないもの（Pencil が触れている、選択がある）
    public func plan(_ scene: SheetScene, viewport: Rect2D, current: [String] = [], pinned: Set<String> = []) -> Plan {
        var plan = Plan()
        let middle = viewport.center.y
        var visible: [(n: Int, distance: Double)] = []
        for (n, region) in scene.regions.enumerated() {
            let top = scene.tops[n], bottom = top + region.height
            guard bottom >= viewport.y, top <= viewport.maxY else { continue }
            // 見えている部分の中央からの近さ。中央を覆っているものは 0。
            var distance = max(0, top - middle, middle - bottom)
            if current.contains(region.rid) { distance -= hysteresis }
            visible.append((n, distance))
        }
        plan.visible = visible.map { scene.regions[$0.n].rid }
        let kept = scene.regions.indices.filter { pinned.contains(scene.regions[$0].rid) }
        let byDistance = visible.sorted { ($0.distance, $0.n) < ($1.distance, $1.n) }.map(\.n)
        var active: [Int] = Array(kept.prefix(max(limits.active, 1)))
        for n in byDistance where active.count < limits.active && !active.contains(n) { active.append(n) }
        // 近い順に並べ直す（pinned は見えていなくても先頭）
        plan.active = active.map { scene.regions[$0].rid }
        for n in active where limits.standbyReach > 0 {
            for m in max(0, n - limits.standbyReach)...min(scene.regions.count - 1, n + limits.standbyReach) {
                plan.standby.insert(scene.regions[m].rid)
            }
        }
        for item in visible { plan.standby.insert(scene.regions[item.n].rid) }
        plan.standby.subtract(plan.active)
        return plan
    }
}

/// スクロールとズームの間、キャンバスをどう見せるか（スパイク S2 の切り替え点）。
public enum StageMotion: String, Sendable, CaseIterable {
    /// S2 が合格のとき: キャンバスの `contentOffset`・`zoomScale` を毎コマ合わせる。
    case live
    /// だめなときの代わり: 動いている間は写しに切り替え、止まったら戻す。
    case snapshotWhileMoving
}
