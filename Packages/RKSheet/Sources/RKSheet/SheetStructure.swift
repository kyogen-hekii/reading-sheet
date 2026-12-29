import Foundation
import RSFormat

/// リージョンと周回（§2.2・§4.3・§4.5）。どれも状態を読むか op の中身を作るだけで、ファイルには触らない。
public enum SheetStructure {
    public enum LapKind: String, CaseIterable, Sendable {
        /// 通し
        case pass
        /// 詰め
        case deepen
        /// 再収穫
        case reharvest

        /// 周回の種類の既定（§2.2）。ユーザーはいつでも変えられる。
        public static func standard(_ lap: Int) -> LapKind { lap <= 1 ? .pass : lap == 2 ? .deepen : .reharvest }
    }

    /// 本に合わせて足りないリージョンを作る。見出し → 章 → 付録の順で、もうあるものには触らない。
    ///
    /// ID も並びも本だけから決まるので、2 台で同時に作っても同じものになる。配送し直しで章が増えたときは、
    /// 1 つ前の章のすぐ後ろに入れる（ユーザーが並べ替えていても、その並びは変えない）。本から消えた章も残す。
    public static func missingRegions(_ outline: BookOutline, in state: SheetState) -> [OpBody] {
        typealias Wanted = (rid: String, kind: String, chapter: BookOutline.Chapter?)
        let wanted: [Wanted] =
            [(RSID.headerRegion, "header", nil)] + outline.chapters.map { (RSID.region(chapterID: $0.id), "chapter", $0) }
            + [(RSID.appendixRegion, "appendix", nil)]
        var order = state.regions.map { ($0.rid, $0.order) }
        var out: [OpBody] = [], previous: String?
        for item in wanted {
            defer { previous = item.rid }
            if order.contains(where: { $0.0 == item.rid }) { continue }
            let at: Int
            if let previous, let i = order.firstIndex(where: { $0.0 == previous }) { at = i + 1 } else { at = item.kind == "header" ? 0 : order.count }
            let lower = at > 0 ? order[at - 1].1 : nil
            // 同じ値が並んでいる（別々の端末が足した、など）ときは、次に違う値までの間に入れる。
            let upper = order[at...].first { $0.1 != lower }?.1
            guard let value = FractionalIndex.between(lower, upper) ?? FractionalIndex.between(order.last?.1, nil) else { continue }
            order.insert((item.rid, value), at: at)
            out.append(.regionAdd(RegionAdd(rid: item.rid, kind: item.kind, chapterID: item.chapter?.id, title: item.chapter?.title, order: value)))
        }
        return out
    }

    /// 隠していない章のリージョン（並び順）。
    public static func chapters(_ state: SheetState) -> [Region] { state.regions.filter { $0.kind == "chapter" && !$0.isHidden } }

    /// 章の番号（1 から）。章でなければ nil。
    public static func chapterIndex(of rid: String, in state: SheetState) -> Int? {
        chapters(state).firstIndex { $0.rid == rid }.map { $0 + 1 }
    }

    /// 次の章。最後の章か、章でないリージョンの後ろに章が無ければ nil。
    public static func chapter(after rid: String, in state: SheetState) -> Region? {
        let regions = state.regions
        guard let i = regions.firstIndex(where: { $0.rid == rid }) else { return nil }
        return regions[(i + 1)...].first { $0.kind == "chapter" && !$0.isHidden }
    }

    /// 周回を始める op（§3.4 の `startLap(n, kind)`）。
    ///
    /// 最大の周回が現在の周回なので、前の周回には戻せない。今の周回をもう 1 度始めるのは、種類の変更になる。
    public static func startLap(_ number: Int, kind: LapKind? = nil, in state: SheetState) throws(SheetError) -> OpBody {
        let current = state.currentLap?.number ?? 0
        guard number >= max(1, current) else { throw .lapNotAhead(current: current, requested: number) }
        return .lapStart(lap: number, kind: (kind ?? .standard(number)).rawValue)
    }
}
