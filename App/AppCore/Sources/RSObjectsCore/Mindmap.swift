import Foundation
import RSCanvasCore
import RSFormat

/// マインドマップのオブジェクト（§4.7・§5.11）。配置は横向きの木で、LLM は使わない。
public struct Mindmap: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public var nid: String
        public var label: String
        public var link: String?
        /// 手で動かした位置
        public var pos: Point2D?
        public var isLocked: Bool
    }
    public var nodes: [Node]
    public var edges: [(String, String)]

    public static func == (a: Self, b: Self) -> Bool { a.nodes == b.nodes && a.edges.map { [$0.0, $0.1] } == b.edges.map { [$0.0, $0.1] } }

    public init(_ props: JSONObject) {
        nodes = (props["nodes"]?.arrayValue ?? []).compactMap { v in
            guard let nid = v["nid"]?.stringValue else { return nil }
            let p = v["pos"]?.arrayValue?.compactMap(\.doubleValue)
            return Node(nid: nid, label: v["label"]?.stringValue ?? "", link: v["link"]?.stringValue,
                        pos: p.flatMap { $0.count == 2 ? Point2D($0[0], $0[1]) : nil }, isLocked: v["locked"]?.boolValue ?? false)
        }
        edges = (props["edges"]?.arrayValue ?? []).compactMap { v in
            guard let e = v.arrayValue?.compactMap(\.stringValue), e.count == 2 else { return nil }
            return (e[0], e[1])
        }
    }

    public struct Placement: Sendable {
        public var frames: [String: Rect2D]
        public var links: [(Point2D, Point2D)]
        public var width: Double
        public var height: Double
    }

    /// 親の右に子を並べ、親は子の縦の真ん中に置く。輪になっている線は、2 度目に来たところで切る。
    public func place(columnGap: Double = 26, rowGap: Double = 6, size: (String) -> (Double, Double)) -> Placement {
        let ids = Set(nodes.map(\.nid))
        var children: [String: [String]] = [:], hasParent: Set<String> = []
        for (a, b) in edges where a != b && ids.contains(a) && ids.contains(b) && !hasParent.contains(b) {
            children[a, default: []].append(b); hasParent.insert(b)
        }
        var frames: [String: Rect2D] = [:], links: [(Point2D, Point2D)] = [], cursor = 0.0
        func walk(_ id: String, _ x: Double) {
            guard frames[id] == nil else { return }
            let (w, h) = size(id)
            frames[id] = Rect2D(x, cursor, w, h)  // 仮。子を置いた後で縦を直す
            let kids = (children[id] ?? []).filter { frames[$0] == nil }
            guard !kids.isEmpty else { cursor += h + rowGap; return }
            let top = cursor
            for kid in kids { walk(kid, x + w + columnGap) }
            let middles = kids.compactMap { frames[$0]?.center.y }
            let middle = ((middles.first ?? top) + (middles.last ?? top)) / 2
            frames[id]!.y = max(top, middle - h / 2)
            cursor = max(cursor, frames[id]!.maxY + rowGap)
        }
        for node in nodes where !hasParent.contains(node.nid) { walk(node.nid, 0) }
        // 輪の中にだけあるもの
        for node in nodes where frames[node.nid] == nil { walk(node.nid, 0) }
        for node in nodes { if let p = node.pos, let f = frames[node.nid] { frames[node.nid] = Rect2D(p.x, p.y, f.width, f.height) } }
        for (a, b) in edges { if let f = frames[a], let g = frames[b], a != b { links.append((Point2D(f.maxX, f.center.y), Point2D(g.x, g.center.y))) } }
        let box = frames.values.reduce(nil as Rect2D?) { $0?.union($1) ?? $1 } ?? Rect2D(0, 0, 0, 0)
        return Placement(frames: frames, links: links, width: box.maxX, height: box.maxY)
    }
}
