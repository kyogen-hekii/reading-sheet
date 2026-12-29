import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.JSONValue
import struct RSFormat.JSONObject

/// 型の整え（役割 `nominate`）に渡す、選んだ部分の中身。
public struct TidyMaterial: Sendable {
    /// 選んだ部分の画像（手書き込み）
    public var image: Data?
    public var blocks: [Block]
    /// 選んだ部分にあるオブジェクトの説明（「問答: 沸点とは」など）
    public var objects: [String]
    public init(image: Data? = nil, blocks: [Block] = [], objects: [String] = []) { self.image = image; self.blocks = blocks; self.objects = objects }
}

/// 名前・説明・手がかりの案。
public struct TidySuggestion: Equatable, Sendable {
    public var name: String, description: String
    public var elements: [String], signals: [String]
    /// 役割の名前を付け直した骨格。形は元と同じ
    public var skeleton: Skeleton
    /// 「どこが良かったか」の案
    public var goodPoint: String

    /// 案を当てる。周回と本の種類は、シートの値でもう決まっているので触らない。
    func apply(to e: inout PatternCollection.Entry, keepsName: Bool) {
        if !keepsName { e.pattern.name = name }
        e.pattern.description = description
        // 中身から決まった要素は残し、画像を見て分かった分を足す
        e.pattern.elements = Set(e.pattern.elements).union(elements).sorted { Int($0.dropFirst())! < Int($1.dropFirst())! }
        if e.pattern.when.signals.isEmpty { e.pattern.when.signals = signals }
        e.skeleton = skeleton
    }

    /// 出力を読む（§6.7 の `nominate`）。型の形は変えさせない。
    init(_ v: JSONValue, for entry: PatternCollection.Entry) throws {
        struct Wire: Decodable {
            struct When: Decodable { var signals: [String] }
            var name: String, description: String, elements: [String], skeleton: [WireBlock], when: When, goodPoints: String
        }
        let w: Wire
        do { w = try v.decode(Wire.self) } catch { throw JobFailure(issues: ["形が違う: \(error)"]) }
        var problems: [String] = []
        name = w.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 40 { problems.append("name は 1〜40 字にする") }
        description = w.description
        if description.isEmpty { problems.append("description が空") }
        elements = w.elements
        for e in elements where !Pattern.elementIDs.contains(e) { problems.append("知らない要素「\(e)」") }
        signals = w.when.signals.filter { !$0.isEmpty }
        goodPoint = w.goodPoints

        var sent = entry.skeleton.wire
        skeleton = entry.skeleton
        if w.skeleton.map(\.bid) != sent.blocks.map(\.bid) { problems.append("skeleton のブロックの数・順番・bid が、渡した骨格と違う") } else {
            for i in sent.blocks.indices {
                let old = sent.blocks[i].smd, new = w.skeleton[i].smd
                if old.isEmpty != new.isEmpty || (!new.isEmpty && !(new.contains("〈") && new.contains("〉"))) {
                    problems.append("skeleton の \(sent.blocks[i].bid) の smd は、〈…〉 の役割の名前にする（もとが空なら空のまま）")
                }
                sent.blocks[i].smd = new
            }
            if problems.isEmpty { do { skeleton = try Skeleton(sent) } catch let e as UnflattenError { problems += e.issues.map(\.message) } catch { problems.append("\(error)") } }
        }
        if !problems.isEmpty { throw JobFailure(issues: problems) }
    }

    static let schema = WireSchema.object([
        "name": WireSchema.string, "level": WireSchema.choice(["block", "section", "region"]), "description": WireSchema.string,
        "elements": WireSchema.array(WireSchema.choice((1...12).map { "E\($0)" })), "skeleton": WireSchema.array(WireSchema.block),
        "when": WireSchema.object(["book_types": WireSchema.array(WireSchema.string), "lap_kinds": WireSchema.array(WireSchema.string), "signals": WireSchema.array(WireSchema.string)]),
        "good_points": WireSchema.string,
    ])
}

/// ここで受け持つ役割のプロンプト。`_system/llm/prompts/` に新しい版があれば、そちらを使う。
enum BiblePrompt {
    static let builtin: [String: Prompt] = [
        "akapen": Prompt(role: "akapen", version: 1, text: String(decoding: PackageResources.akapen_1_md, as: UTF8.self)),
        "nominate": Prompt(role: "nominate", version: 1, text: String(decoding: PackageResources.nominate_1_md, as: UTF8.self)),
        "typeset": Prompt(role: "typeset", version: 1, text: String(decoding: PackageResources.typeset_1_md, as: UTF8.self)),
    ]
    static func prompt(_ role: String, _ client: LLMClient) -> Prompt { client.settings.prompts[role] ?? builtin[role]! }
}

extension Bible {
    /// 名前・説明・手がかりの案を作る。型はまだ保存しない（指名のシートを出すのと同時に頼む。§7.5 の手順 2）。
    public func suggest(_ selection: Selection, _ meta: NominationMeta, _ material: TidyMaterial, client: LLMClient, options: LLMCallOptions) async throws -> TidySuggestion {
        try await suggest(RKBible.nominate(selection, meta).entry, material, client: client, options: options)
    }

    func suggest(_ entry: PatternCollection.Entry, _ material: TidyMaterial, client: LLMClient, options: LLMCallOptions) async throws -> TidySuggestion {
        let wire = entry.skeleton.wire
        let input: JSONValue = [
            "level": .string(entry.pattern.level.rawValue), "skeleton": try json(wire.blocks),
            "blocks": try json(flatten(PrintDoc(eid: "", rid: "", chapterID: nil, sections: [Section(sid: "s1", blocks: material.blocks)])).blocks),
            "objects": JSONValue(strings: material.objects), "book_types": JSONValue(strings: entry.pattern.when.bookTypes), "lap_kinds": JSONValue(strings: entry.pattern.when.lapKinds),
        ]
        let images = material.image.map { [LLMContent.image(LLMImage(data: $0, mime: "image/png", isReusable: false))] } ?? []
        let prompt = BiblePrompt.prompt("nominate", client)
        let job = LLMJob(
            role: "nominate", prompt: prompt.name, system: [LLMSystemText(prompt.text)], content: images + [.text(try input.text)], schema: TidySuggestion.schema,
            summary: .init(target: [entry.pattern.id]))
        return try await client.run(job, options: options) { try TidySuggestion($0, for: entry) }.value
    }
}
