import Foundation
import PencilKit
import RSCanvasCore
import RSFormat

/// 手書きの読み取り（§5.9 の「手書きのテキスト化」、§6.7 の C、S4）。
public enum Handwriting {
    /// 端末の認識器が日本語を読めるか。iPadOS 27.3 のシミュレータでは読めない（S4。実機は要確認）。読めなければ、LLM の `transcribe` で代える（`SheetViewController.convertToText`）。
    public static var readsJapanese: Bool { PKStrokeRecognizer.supportedLanguages.contains { $0.languageCode?.identifier == "ja" } }

    /// - Parameter strokes: 書いた順
    /// - Returns: 読めなければ nil
    public static func text(_ strokes: [PKStroke]) async -> String? {
        guard !strokes.isEmpty else { return nil }
        let recognizer = PKStrokeRecognizer(preferredLanguages: [Locale.Language(identifier: "ja"), Locale.Language(identifier: "en")])
        await recognizer.updateDrawing(PKDrawing(strokes: strokes))
        guard let text = await recognizer.recognizedText(strokeIDs: nil)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

extension CanvasController {
    /// シートの座標に置いた線（書いた順）。読み取りに渡す。
    public func strokes(of sids: Set<UUID>) -> [PKStroke] {
        regions.values.flatMap { region -> [(Double, PKStroke)] in
            let top = scene.top(of: region.scene.rid) ?? 0
            return region.strokes.compactMap { s in
                guard sids.contains(s.sid), let r = record(s.sid) else { return nil }
                var t = s.transform
                t.translation = t.translation + Point2D(0, top)
                return (r.createdAt, StrokeBridge.stroke(r, inkType: s.inkType, color: s.color, transform: t, isDashed: false))
            }
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
