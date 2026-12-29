import Foundation

// 手書きの索引（§3.3・§3.6）。
//
// ここにあるのは継ぎ目だけである。認識そのもの（PKStrokeRecognizer、日本語に対応していなければ LLM の `transcribe`。
// S4 で決まる）と、いつ認識し直すか（アイドル時に、変わったリージョンだけ）は、PencilKit と実機を使うレーン A が持つ。

/// 認識してもらう 1 リージョン分の手書き。
public struct HandwritingRequest: Equatable, Sendable {
    public var sheetID: String
    public var rid: String
    /// 書いた順
    public var strokeIDs: [String]
    public init(sheetID: String, rid: String, strokeIDs: [String]) {
        self.sheetID = sheetID; self.rid = rid; self.strokeIDs = strokeIDs
    }
}

/// 文字起こしの 1 まとまり（1 行や 1 語）。
public struct HandwritingTranscript: Equatable, Sendable {
    public var strokeIDs: [String]
    public var text: String
    /// ほかの候補。検索では当たるが、表示はしない
    public var alternatives: [String]
    public var confidence: Double?
    public init(strokeIDs: [String], text: String, alternatives: [String] = [], confidence: Double? = nil) {
        self.strokeIDs = strokeIDs; self.text = text; self.alternatives = alternatives; self.confidence = confidence
    }
}

/// 手書きを文字にするもの。
public protocol HandwritingTranscriber: Sendable {
    /// 方式と版（例 `pkstroke/1`、`llm/transcribe@2`）。変わったら認識し直す。
    var engine: String { get }
    func transcribe(_ request: HandwritingRequest) async throws -> [HandwritingTranscript]
}

public enum HandwritingIndex {
    /// リージョンの手書きを入れるときの `owner`。
    public static func owner(sheetID: String, rid: String) -> String { "ink:\(sheetID)/\(rid)" }

    /// 文字起こしを索引の形にする。結果の `refs` が、強調するストロークになる。
    /// - Parameter container: 本文と一緒にまとめるための値（本の book_id）
    public static func documents(
        _ transcripts: [HandwritingTranscript], request: HandwritingRequest, container: String, section: String? = nil
    ) -> [SearchDocument] {
        transcripts.filter { !$0.text.isEmpty }.map {
            SearchDocument(
                container: container, section: section, kind: .handwriting, uri: "rs://sheet/\(request.sheetID)/r/\(request.rid)",
                refs: $0.strokeIDs, text: $0.text, keywords: $0.alternatives)
        }
    }
}
