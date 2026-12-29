import Foundation
import RSFormat

/// 問いで使うツールの定義（§6.3）。中身の実行は `ContextProvider` が受け持つ。
extension LLMTool {
    public static let searchBook = LLMTool(
        name: "search_book",
        description: "今読んでいる本の本文を検索し、上位 8 件の {uri, text} を返す。渡された章の本文に答えの材料が無いときや、ほかの章での扱いを確かめるときに使う。本の外の一般知識で答えられる問いには使わない。",
        schema: object(["query": ["type": "string", "description": "探す語句（日本語）。文ではなく、重要な語を並べる"],
                        "scope": ["type": "string", "enum": ["chapter", "book"], "description": "今の章だけを探すか、本の全体を探すか"]]))
    public static let getBlocks = LLMTool(
        name: "get_blocks",
        description: "本文のブロックの全文を返す。検索の結果の前後を読むときや、URI だけ分かっている段落を確かめるときに使う。",
        schema: object(["uris": ["type": "array", "items": ["type": "string"], "description": "kocr://<book_id>/b/<seq>-<idx> の形の URI"]]))
    public static let getFigure = LLMTool(
        name: "get_figure",
        description: "本の図の画像と、キャプション・図の中の文字を返す。図の一覧の説明だけでは答えられないときに使う。",
        schema: object(["fig_id": ["type": "string", "description": "図の一覧にある fig_id（例 f0041-1）"]]))

    private static func object(_ properties: JSONObject) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": JSONValue(strings: properties.keys), "additionalProperties": false]
    }
}
