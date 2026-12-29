import Foundation
import RSFormat

/// マインドマップを作る（役割 `mindmap`。§5.11・§6.7）。材料を集めることと、シートに置くことは、呼ぶ側が受け持つ。
public struct MindmapInput: Sendable {
    public struct Heading: Equatable, Sendable {
        /// 飛び先の目印。答えの `link` は、この中から選ばせる
        public var key: String
        public var text: String
        public var gist: String
        public init(key: String, text: String, gist: String = "") { self.key = key; self.text = text; self.gist = gist }
    }
    public struct Chapter: Equatable, Sendable {
        public var key: String
        public var title: String
        public var headings: [Heading]
        public var terms: [String]
        public init(key: String, title: String, headings: [Heading] = [], terms: [String] = []) {
            self.key = key; self.title = title; self.headings = headings; self.terms = terms
        }
    }
    public var title: String
    public var chapters: [Chapter]
    /// 手で直したか、残すと決めたノード
    public var fixed: [MindmapDraft.Node]
    /// 手で消したノードの文
    public var removed: [String]
    public init(title: String, chapters: [Chapter], fixed: [MindmapDraft.Node] = [], removed: [String] = []) {
        self.title = title; self.chapters = chapters; self.fixed = fixed; self.removed = removed
    }

    var keys: Set<String> { Set(chapters.flatMap { [$0.key] + $0.headings.map(\.key) }) }
    var json: JSONValue {
        [
            "title": .string(title),
            "chapters": .array(chapters.map { c in
                [
                    "key": .string(c.key), "title": .string(c.title), "terms": JSONValue(strings: c.terms),
                    "headings": .array(c.headings.map { h in
                        var o: JSONObject = ["key": .string(h.key), "text": .string(h.text)]
                        if !h.gist.isEmpty { o["gist"] = .string(h.gist) }
                        return .object(o)
                    }),
                ]
            }),
            "fixed": .array(fixed.map(\.json)), "removed": JSONValue(strings: removed),
        ]
    }
}

public struct MindmapDraft: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public var nid: String
        /// 中心なら nil
        public var parent: String?
        public var label: String
        public var link: String?
        public init(nid: String, parent: String?, label: String, link: String? = nil) { self.nid = nid; self.parent = parent; self.label = label; self.link = link }
        var json: JSONValue { ["nid": .string(nid), "parent": parent.map(JSONValue.string) ?? .null, "label": .string(label), "link": link.map(JSONValue.string) ?? .null] }
    }
    /// 答えの順（枝の並びはこの順になる）
    public var nodes: [Node]
    static let most = 90, labelLength = 40

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["nodes"],
        "properties": ["nodes": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["nid", "parent", "label", "link"],
            "properties": [
                "nid": ["type": "string", "description": "n1、n2 のような短い名前"], "parent": ["type": ["string", "null"], "description": "親の nid。中心だけ null"],
                "label": ["type": "string"], "link": ["type": ["string", "null"], "description": "入力の key のどれか。無ければ null"],
            ],
        ]]],
    ]

    static func read(_ v: JSONValue, _ input: MindmapInput) throws -> MindmapDraft {
        var issues: [String] = [], nodes: [Node] = [], seen: Set<String> = []
        let keys = input.keys, fixed = Dictionary(input.fixed.map { ($0.nid, $0) }) { a, _ in a }
        for n in v["nodes"]?.arrayValue ?? [] {
            guard let nid = n["nid"]?.stringValue, !nid.isEmpty, var label = n["label"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else { issues.append("nodes の形が違う"); continue }
            guard seen.insert(nid).inserted else { issues.append("nid「\(nid)」が 2 つある"); continue }
            // 残すと決めた文は、書き換えられていても元に戻す。
            if let keep = fixed[nid] { label = keep.label }
            if label.isEmpty { issues.append("「\(nid)」の label が空") }
            if label.count > labelLength, fixed[nid] == nil { issues.append("「\(nid)」の label が \(label.count) 字ある（20 字以内）") }
            if input.removed.contains(label), fixed[nid] == nil { issues.append("「\(label)」は読者が消した語なので入れない") }
            // 知らない飛び先は、問題にせず捨てる。手で直したノードは、元の飛び先を残す。
            let link = n["link"]?.stringValue.flatMap { keys.contains($0) ? $0 : nil }
            nodes.append(Node(nid: nid, parent: n["parent"]?.stringValue, label: label, link: fixed[nid]?.link ?? link))
        }
        if nodes.isEmpty { issues.append("nodes が空") }
        if nodes.count > most { issues.append("ノードが \(nodes.count) 個ある（60 個まで）") }
        for keep in input.fixed where !seen.contains(keep.nid) { issues.append("残すと決めたノード「\(keep.nid)」（\(keep.label)）が無い") }
        let roots = nodes.filter { $0.parent == nil }.count
        if roots != 1, !nodes.isEmpty { issues.append("parent が null のノードが \(roots) 個ある（中心の 1 つだけにする）") }
        let parents = Dictionary(nodes.compactMap { n in n.parent.map { (n.nid, $0) } }) { a, _ in a }
        for n in nodes {
            if let p = n.parent, !seen.contains(p) { issues.append("「\(n.nid)」の親「\(p)」が無い"); continue }
            var at = n.nid, steps = 0
            while let p = parents[at], steps <= nodes.count { at = p; steps += 1 }
            if steps > nodes.count { issues.append("「\(n.nid)」の親をたどると輪になる") }
        }
        guard issues.isEmpty else { throw JobFailure(issues: issues) }
        return MindmapDraft(nodes: nodes)
    }
}

extension LLMClient {
    public func mindmap(_ input: MindmapInput, options: LLMCallOptions) async throws -> (value: MindmapDraft, exchange: Exchange) {
        let prompt = settings.prompts["mindmap"]
        let job = LLMJob(
            role: "mindmap", prompt: prompt?.name, system: [LLMSystemText(prompt?.text ?? "")],
            content: [.text(String(decoding: try input.json.serialized(), as: UTF8.self))], schema: MindmapDraft.schema, summary: .init(ctx: input.chapters.map(\.key)))
        return try await run(job, options: options) { try MindmapDraft.read($0, input) }
    }
}
