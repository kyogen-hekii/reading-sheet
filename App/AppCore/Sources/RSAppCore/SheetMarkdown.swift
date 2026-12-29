import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// `view/sheet.md`（§4.15）。生成物で、取り込まない。
public enum SheetMarkdown {
    /// - Parameter handwriting: 認識できた手書き（リージョンごと）
    public static func make(
        manifest: SheetManifest, state: SheetState, resources: ComposerResources, handwriting: [String: [String]] = [:], now: Date = Date()
    ) -> String {
        var out = ["# \(manifest.title)（book_id: \(manifest.bookID)）", "> 生成物です。編集しても取り込まれません。最終更新 \(stamp(now))"]
        var objects: [String: [SheetObject]] = [:]
        for o in state.objects { if let rid = state.effectiveAnchor(ofObject: o.oid)?.rid { objects[rid, default: []].append(o) } }
        let assets = Dictionary(state.assets.map { ($0.sha256, $0.ext) }, uniquingKeysWith: { a, _ in a })

        for region in state.regions where !region.isHidden {
            let own = objects[region.rid] ?? [], doc = region.currentEdition.flatMap { resources.docs[$0] }
            guard doc != nil || !own.isEmpty || !(handwriting[region.rid] ?? []).isEmpty else { continue }
            let note = [region.rid, doc.map { "版 " + $0.eid }, state.currentLap.map { "\($0.number)周目" }].compactMap { $0 }.joined(separator: " ／ ")
            out += ["", "## \(region.title ?? region.rid)（\(note)）"]

            var cards: [String?: [SheetObject]] = [:], placed: Set<UUID> = []
            for i in state.inserts(in: region.rid) {
                guard let o = i.ref.flatMap({ id in own.first { $0.oid == id } }) else { continue }
                cards[i.after, default: []].append(o); placed.insert(o.oid)
            }
            for section in doc?.sections ?? [] {
                if let head = section.head { out.append("### " + [head.num, line(head.text)].compactMap { $0 }.joined(separator: " ")) }
                for block in section.blocks {
                    out += text(of: block, resources, assets)
                    out += (cards[block.bid] ?? []).compactMap(card)
                }
            }
            out += (cards[nil] ?? []).compactMap(card)
            for o in own where !placed.contains(o.oid) {
                switch o.objectKind {
                case .pick where o.text("state") != "woven": out.append("- 拾い: " + (o.text("text").isEmpty ? "図 " + o.text("src") : line(o.text("text"))))
                case .qa, .concl: if let c = card(o) { out.append(c) }
                case .text: out += o.text("smd").split(separator: "\n").map { line(String($0)) }
                case .figure, .image: if let a = o.asset, let ext = assets[a] { out.append("![\(line(o.text("caption")))](../assets/\(a).\(ext))") }
                case .link: out.append("[\(line(o.text("label")))](\(o.text("to")))")
                default: break
                }
            }
            if let words = handwriting[region.rid], !words.isEmpty { out.append("✍ 手書き（文字起こし）: " + words.joined(separator: " ／ ")) }
        }
        return out.joined(separator: "\n") + "\n"
    }

    static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        String(Timestamp.local(date, timeZone: timeZone).prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    /// 囲みは【】、式は $…$、出典の印は落とす。
    static func line(_ smd: String) -> String {
        var out = "", box: Int?
        func close() { if box != nil { out += "】"; box = nil } }
        for run in SMDText(smd).runs {
            if run.box != box { close(); if run.box != nil { out += "【"; box = run.box } }
            var text = ""
            text.unicodeScalars.append(contentsOf: run.text)
            switch run.kind {
            case .cite: break
            case .math: out += "$\(text)$"
            case .text, .ruby: out += text
            }
        }
        close()
        return out.replacingOccurrences(of: "\n", with: " ")
    }

    private static func card(_ o: SheetObject) -> String? {
        switch o.objectKind {
        case .qa:
            guard o.text("vis") != "hidden", o.text("vis") != "woven" else { return nil }
            let lap = o.lap.map { "（\($0)周目 \(String(Timestamp.utcMilliseconds(o.createdAt.wallMS).prefix(10)))）" } ?? ""
            let answer = o.text("a.smd").isEmpty ? "（まだ答えがない）" : line(o.text("a.smd").replacingOccurrences(of: "\n", with: " "))
            return "> Q\(lap)\(line(o.text("q.text"))) ― A: \(answer)"
        case .concl: return "> 結論: " + line(o.text("smd"))
        case .figure, .image, .text: return nil
        default: return nil
        }
    }

    private static func text(of block: Block, _ r: ComposerResources, _ assets: [String: String]) -> [String] {
        var out: [String] = []
        if case .lead(let sym, let smd) = block.content { return [sym + " " + line(smd)] }
        if case .formula(let tex, _, let label) = block.content { return ["$\(tex)$" + (label.map { "　" + $0 } ?? "")] }
        block.walk(sid: "") { node in
            let words = ([node.main] + node.others).filter { !$0.isEmpty }.map(line).joined(separator: " ")
            for f in node.figs {
                let sha = r.figures[f]
                let name = f.split(separator: "/").last.map(String.init) ?? f
                if let sha, let ext = assets[sha] { out.append("![\(name)](../assets/\(sha).\(ext))") }
            }
            guard !words.isEmpty else { return }
            out.append(node.parent == nil ? words : "- " + words)
        }
        return out
    }
}
