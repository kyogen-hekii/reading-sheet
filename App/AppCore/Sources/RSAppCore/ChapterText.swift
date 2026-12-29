import Foundation
import RSSpeechCore

/// 章の本文（画面C の「本文」）。1 本の文字列にして、位置とブロックを行き来できるようにする。位置はどれも UTF-16 の単位。
public struct ChapterText: Equatable, Sendable {
    public struct Piece: Equatable, Sendable {
        public var key: SpeechSegment.Key
        public var type: String
        public var range: Range<Int>
        public var isHeading: Bool { ["heading", "title", "h1", "h2", "h3"].contains(type.lowercased()) }
    }
    public private(set) var string = ""
    public private(set) var pieces: [Piece] = []

    public init(_ blocks: [SpeechBlock]) {
        for block in blocks {
            let text = SpeechScript.shown(block.text)
            guard !text.isEmpty else { continue }
            if !string.isEmpty { string += "\n" }
            let start = string.utf16.count
            string += text
            pieces.append(Piece(key: block.key, type: block.type, range: start..<string.utf16.count))
        }
    }

    public func range(of key: SpeechSegment.Key) -> Range<Int>? { pieces.first { $0.key == key }?.range }
    public func piece(at offset: Int) -> Piece? { pieces.last { $0.range.lowerBound <= offset } }

    /// 選んだ範囲の文と、その始まりのブロック。ブロックをまたいでいたら、始まりのブロックの分だけにする（出典を 1 つに決めるため）。
    public func selection(_ range: Range<Int>) -> (key: SpeechSegment.Key, text: String)? {
        guard !range.isEmpty, let piece = piece(at: range.lowerBound) else { return nil }
        let to = min(range.upperBound, piece.range.upperBound)
        guard range.lowerBound < to, let text = String(string.utf16[string.utf16.index(string.utf16.startIndex, offsetBy: range.lowerBound)..<string.utf16.index(string.utf16.startIndex, offsetBy: to)]) else { return nil }
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.isEmpty ? nil : (piece.key, word)
    }
}
