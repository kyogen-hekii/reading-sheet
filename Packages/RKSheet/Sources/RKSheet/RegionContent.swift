import Foundation
import RSFormat

/// 拾い帯に並ぶもの（§4.11 の 3）。
public struct StripItem: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case term, passage, figure
        /// 問答か結論のカード。対象の拾いの直後に並ぶ
        case card
    }
    public var kind: Kind
    /// 周回の印（①②③）
    public var lap: Int?
    public var object: SheetObject
    public var oid: UUID { object.oid }
}

/// リージョン 1 つの中身（§4.11）。寸法は RKTypeset の `assembleRegion` が決めるので、ここは何がどの帯にあるかだけを決める。
public struct RegionContent: Equatable, Sendable {
    /// 帯の中のもの。
    public struct Members: Equatable, Sendable {
        public var strokes: Set<UUID> = []
        /// 作った順
        public var objects: [UUID] = []
        public var isEmpty: Bool { strokes.isEmpty && objects.isEmpty }
    }
    public var region: Region
    /// 見出し帯のバッジ: どの周回で手を入れたか
    public var laps: [Int] = []
    /// 音声解説のチップ
    public var commentary: UUID?
    public var strip: [StripItem] = []
    /// 印刷の流れに入っている、または付いているもの
    public var flow = Members()
    /// 余白置き場。追従先を失ったもの。空なら帯ごと出さない
    public var margin = Members()
    /// 自由領域（と、見出し帯に置いたもの）
    public var free = Members()
    /// 現在の版に付いたアンカーがまだ無いもの。付け替え（`RKTypeset.reanchor`）を待っている
    public var needsReanchor = Members()

    init(region: Region) { self.region = region }
}

/// ある時点のシート。状態と、現在の版の索引を組にしたもの。どの問い合わせも、この 2 つだけから決まる。
public struct SheetModel: Sendable {
    public let sheetID: UUID
    public let state: SheetState
    /// リージョン → 現在の版。まだ届いていない版は入っていない（流れの中が分からないだけで、ほかは同じに扱う）
    public let prints: [String: PrintIndex]

    public init(sheetID: UUID, state: SheetState, prints: [String: PrintIndex] = [:]) {
        self.sheetID = sheetID; self.state = state; self.prints = prints
    }

    /// すべてのリージョンの中身を 1 回で仕分ける。
    ///
    /// ストロークの数に比例する（開発機の release で 1 万本 約 40ms）。開いたときと合流したときに、画面の外で呼ぶこと。
    public func contents() -> [String: RegionContent] {
        var out = Dictionary(uniqueKeysWithValues: state.regions.map { ($0.rid, RegionContent(region: $0)) })
        var laps: [String: Set<Int>] = [:]

        func place(_ where: EffectiveAnchor, _ body: (inout RegionContent.Members) -> Void) {
            // リージョンごと undo されていると行き先が無い。redo で戻る。
            guard out[`where`.rid] != nil else { return }
            switch `where` {
            case .margin: body(&out[`where`.rid]!.margin)
            case .reanchor: body(&out[`where`.rid]!.needsReanchor)
            case .use(let anchor, let rid):
                switch anchor.target {
                case .block, .text: body(&out[rid]!.flow)
                case .region(_, .margin, _, _, _): body(&out[rid]!.margin)
                default: body(&out[rid]!.free)
                }
            }
        }

        let strips = strips()
        let inStrip = Set(strips.values.flatMap { $0.map(\.oid) })
        let flowObjects = Dictionary(uniqueKeysWithValues: out.keys.map { ($0, inFlow($0)) })
        for object in state.objects {
            guard let anchor = state.effectiveAnchor(ofObject: object.oid) else { continue }
            if let lap = object.lap { laps[anchor.rid, default: []].insert(lap) }
            if object.kind == "audio", object.props["ak"] == "commentary" { out[anchor.rid]?.commentary = object.oid }
            if inStrip.contains(object.oid) { continue }
            if flowObjects[anchor.rid]?.contains(object.oid) == true {
                out[anchor.rid]?.flow.objects.append(object.oid)
            } else if object.isShown {
                place(anchor) { $0.objects.append(object.oid) }
            }
        }
        for stroke in state.strokes {
            guard let anchor = state.effectiveAnchor(ofStroke: stroke.sid) else { continue }
            if let lap = stroke.lap { laps[anchor.rid, default: []].insert(lap) }
            place(anchor) { $0.strokes.insert(stroke.sid) }
        }
        for rid in out.keys {
            out[rid]!.strip = strips[rid] ?? []
            out[rid]!.laps = (laps[rid] ?? []).sorted()
        }
        return out
    }

    /// 現在の版の流れに入っているオブジェクト（`ed.insert` か `keep`、または図のブロック）。
    func inFlow(_ rid: String) -> Set<UUID> {
        var out = Set(state.inserts(in: rid).compactMap(\.ref))
        for block in prints[rid]?.blocks ?? [] {
            if let oid = block.kept { out.insert(oid) }
            if case .object(let oid)? = block.figure { out.insert(oid) }
        }
        return out
    }

    /// 拾い帯の並び（§4.11 の 3）。
    ///
    /// 拾いは作った順。問答と結論のカードは、`targets`・`target` の指す拾いの直後に置く。位置を op に書かないので、
    /// 前の拾いを消しても、ほかの端末の拾いが後から入っても、並びは状態だけから同じに決まる。
    public func strips() -> [String: [StripItem]] {
        var picks: [String: [StripItem]] = [:], cards: [String: [SheetObject]] = [:]
        var flows: [String: Set<UUID>] = [:]
        for object in state.objects where ["pick", "qa", "concl"].contains(object.kind) {
            guard case .use(let anchor, let rid)? = state.effectiveAnchor(ofObject: object.oid) else { continue }
            // ドラッグで自由領域などへ動かしたものは、帯から外れる。
            guard case .region(_, .picks, _, _, _) = anchor.target else { continue }
            if object.kind == "pick" {
                let isWoven = object.props["state"] == "woven" && prints[rid]?.unused.contains(object.oid) != true
                guard !isWoven, let kind = object.props["pk"]?.stringValue.flatMap(StripItem.Kind.init), kind != .card else { continue }
                picks[rid, default: []].append(StripItem(kind: kind, lap: object.lap, object: object))
            } else {
                if flows[rid] == nil { flows[rid] = inFlow(rid) }
                if object.isShown, !flows[rid]!.contains(object.oid) { cards[rid, default: []].append(object) }
            }
        }
        var out: [String: [StripItem]] = [:]
        for rid in Set(picks.keys).union(cards.keys) {
            let base = picks[rid] ?? []
            var after: [UUID: [StripItem]] = [:], tail: [StripItem] = [], home: [String: UUID?] = [:]
            for card in cards[rid] ?? [] {
                let item = StripItem(kind: .card, lap: card.lap, object: card), thread = card.props["thread"]?.stringValue
                var hook = Self.pick(for: card.targets, in: base.map(\.object))
                // 落とす場所の決まらなかった結論は、スレッドのカードに続ける（§15.3.3）。
                let isUnplaced = card.kind == "concl" && card.props["placed"] != "user" && (card.props["conf"]?.doubleValue ?? 0) < Self.enoughConfidence
                if hook == nil, isUnplaced, let thread, let known = home[thread] { hook = known }
                if let hook { after[hook, default: []].append(item) } else { tail.append(item) }
                if let thread, card.kind == "qa", home[thread] == nil { home[thread] = .some(hook) }
            }
            out[rid] = base.flatMap { [$0] + (after[$0.oid] ?? []) } + tail
        }
        return out
    }

    /// 対象の指す拾い。オブジェクトとして指しているか、同じ出典のもの。
    static func pick(for targets: [SourceRef], in picks: [SheetObject]) -> UUID? {
        for target in targets {
            if case .object(let oid) = target, picks.contains(where: { $0.oid == oid }) { return oid }
            if let same = picks.last(where: { $0.source == target }) { return same.oid }
        }
        return nil
    }
}

extension SheetObject {
    /// 本の出典（`props.src`）。
    var source: SourceRef? { props["src"]?.stringValue.map { SourceRef($0) } }

    /// 問答の `targets[].ref`、結論の `target`。
    var targets: [SourceRef] {
        if kind == "concl" { return props["target"]?.stringValue.map { [SourceRef($0)] } ?? [] }
        return (props["targets"]?.arrayValue ?? []).compactMap { $0["ref"]?.stringValue.map { SourceRef($0) } }
    }

    /// 本文に織り込まれたものと、隠したものは出さない（消えてはいない）。
    var isShown: Bool {
        switch kind {
        case "qa": return props["vis"]?.stringValue ?? "shown" == "shown"
        case "concl", "pick": return props["state"] != "woven"
        default: return true
        }
    }
}
