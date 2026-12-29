import Foundation
import RSFormat

/// RKSheet が出す事象（§15.4.4 の表の「RKSheet」）。名前と引数は語彙のとおりで、アプリが `FlowEvent` に写す。
public enum SheetSignal: Equatable, Sendable {
    case opened(sheetID: UUID)
    /// ビューポートの中心が章に入った。`index` は章の番号（1 から）
    case regionEntered(rid: String, index: Int, from: Int?)
    case pickAdded(oid: UUID, rid: String, kind: String)
    case threadClosed(thread: String, rid: String, turns: Int, targets: Int)
    case materialChanged(rid: String, RegionMaterial)
    /// すべての章に版がそろった
    case firstComplete

    public var name: String {
        switch self {
        case .opened: return "sheet.opened"
        case .regionEntered: return "region.entered"
        case .pickAdded: return "pick.added"
        case .threadClosed: return "thread.closed"
        case .materialChanged: return "region.material.changed"
        case .firstComplete: return "sheet.first_complete"
        }
    }

    public var args: JSONObject {
        switch self {
        case .opened(let id): return ["sheet_id": .string(id.rsString)]
        case .regionEntered(let rid, let index, let from):
            return ["rid": .string(rid), "index": JSONValue(index), "from_index": from.map { JSONValue($0) } ?? .null]
        case .pickAdded(let oid, let rid, let kind): return ["oid": .string(oid.rsString), "rid": .string(rid), "pk": .string(kind)]
        case .threadClosed(let thread, let rid, let turns, let targets):
            return ["thread": .string(thread), "rid": .string(rid), "turns": JSONValue(turns), "targets": JSONValue(targets)]
        case .materialChanged(let rid, let m):
            return ["rid": .string(rid), "picks": JSONValue(m.picks), "qas": JSONValue(m.qas), "concls": JSONValue(m.conclusions)]
        case .firstComplete: return [:]
        }
    }
}

/// 状態の変化から事象を見つける。ほかの端末の変更を合流したときも、同じように見つかる。
public struct SheetWatcher: Sendable {
    private var picks: Set<UUID>
    private var material: [String: RegionMaterial]
    private var isComplete: Bool
    private var chapter: Int?

    /// 今あるものは、起きた後のこととして扱う。
    public init(_ model: SheetModel, _ facts: SheetFacts) {
        picks = Set(model.state.objects.filter { $0.kind == "pick" }.map(\.oid))
        material = facts.regions.mapValues(\.material)
        isComplete = facts.phase != .draft
    }

    public mutating func update(_ model: SheetModel, _ facts: SheetFacts) -> [SheetSignal] {
        var out: [SheetSignal] = []
        for object in model.state.objects where object.kind == "pick" {
            // undo して redo したものは、もう 1 度は知らせない。
            guard picks.insert(object.oid).inserted, let rid = model.state.effectiveAnchor(ofObject: object.oid)?.rid else { continue }
            out.append(.pickAdded(oid: object.oid, rid: rid, kind: object.props["pk"]?.stringValue ?? ""))
        }
        for region in model.state.regions {
            let now = facts.regions[region.rid]?.material ?? RegionMaterial()
            if now != material[region.rid] ?? RegionMaterial() { out.append(.materialChanged(rid: region.rid, now)) }
        }
        material = facts.regions.mapValues(\.material)
        let complete = facts.phase != .draft
        if complete, !isComplete { out.append(.firstComplete) }
        isComplete = complete
        return out
    }

    /// ビューポートの中心のあるリージョンが変わった。見出しや付録は章ではないので、間に挟まっても前の章を覚えておく。
    public mutating func viewportEntered(_ rid: String, in state: SheetState) -> SheetSignal? {
        guard let index = SheetStructure.chapterIndex(of: rid, in: state), index != chapter else { return nil }
        defer { chapter = index }
        return .regionEntered(rid: rid, index: index, from: chapter)
    }
}
