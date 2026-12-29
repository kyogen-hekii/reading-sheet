import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore
import RSSpeechCore

/// シートの中の検索（§5.9）。印刷の本文・問答・拾い・テキスト・章の名前を探す。手書きは、認識した文字を渡せば探す。
public enum SheetSearch {
    public struct Hit: Equatable, Sendable, Identifiable {
        public var id: Int
        public var rid: String
        /// リージョンの座標での枠
        public var frame: Rect2D
        /// 見つかった所の前後
        public var snippet: String
        public var kind: String
    }
    public struct Ink: Sendable {
        public var rid: String
        public var frame: Rect2D
        public var text: String
        public init(rid: String, frame: Rect2D, text: String) { self.rid = rid; self.frame = frame; self.text = text }
    }

    /// 全角と半角、大文字と小文字、ひらがなとカタカナの違いは見ない。
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ja_JP")).applyingTransform(.hiraganaToKatakana, reverse: false) ?? s
    }

    @MainActor public static func find(_ query: String, in document: SheetDocument, handwriting: [Ink] = []) -> [Hit] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let state = document.session.state
        var out: [Hit] = []
        func look(_ rid: String, _ frame: Rect2D, _ text: String, _ kind: String) {
            let plain = SpeechScript.shown(text), folded = fold(plain)
            guard words.allSatisfy(folded.contains) else { return }
            out.append(Hit(id: out.count, rid: rid, frame: frame, snippet: snippet(plain, words[0]), kind: kind))
        }
        for region in document.composed.scene.regions {
            look(region.rid, Rect2D(0, 0, region.width, 24), document.composed.regions[region.rid]?.title ?? "", "章")
            var found: [(y: Double, () -> Void)] = []
            for b in region.blocks where !b.text.isEmpty { found.append((b.frame.y, { look(region.rid, b.frame, b.text, "本文") })) }
            for o in region.objects {
                guard let object = state.object(o.oid) else { continue }
                let (text, kind): (String, String) = switch object.objectKind {
                case .qa: (object.text("q.text") + "\n" + object.text("a.smd"), "問答")
                case .pick: (object.text("text"), "拾い")
                case .text, .concl: (object.text("smd"), object.objectKind == .text ? "テキスト" : "結論")
                case .link: (object.text("label"), "リンク")
                case .figure, .image: (object.text("caption"), "図")
                default: ("", "")
                }
                if !text.isEmpty { found.append((o.frame.y, { look(region.rid, o.frame, text, kind) })) }
            }
            for i in handwriting where i.rid == region.rid { found.append((i.frame.y, { look(i.rid, i.frame, i.text, "手書き") })) }
            for f in found.sorted(by: { $0.y < $1.y }) { f.1() }
        }
        return out
    }

    /// 1 行に収まる抜粋。
    static func snippet(_ text: String, _ word: String, around: Int = 18) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " "), chars = Array(line), folded = chars.map { fold(String($0)) }
        // 1 文字ずつ畳むと長さが変わることがあるので、畳んだ文字の頭から探す。
        let start = chars.indices.first { i in folded[i...].joined().hasPrefix(word) } ?? 0
        let from = max(0, start - around), to = min(chars.count, start + word.count + around)
        return (from > 0 ? "…" : "") + String(chars[from..<to]) + (to < chars.count ? "…" : "")
    }
}
