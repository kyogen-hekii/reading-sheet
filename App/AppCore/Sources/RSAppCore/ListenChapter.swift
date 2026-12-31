import Foundation
import RSFormat
import RSObjectsCore
import RSSpeechCore

/// 聞く章（§5.5・§8.4）。音声の作り方と、拾いの作り方を決める。
public struct ListenChapter: Equatable, Sendable {
    public struct Reading: Equatable, Sendable {
        public var figures: SpeechScript.FigureReading
        public var notes: SpeechScript.NoteReading
        /// 声の識別子。空なら、端末でいちばん良い声
        public var voice: String
        public init(figures: SpeechScript.FigureReading = .skip, notes: SpeechScript.NoteReading = .chapterEnd, voice: String = "") {
            self.figures = figures; self.notes = notes; self.voice = voice
        }
    }

    public var bookID: String
    public var bookTitle: String
    public var chapter: BookChapter
    public var content: BookChapterContent
    public init(bookID: String, bookTitle: String, chapter: BookChapter, content: BookChapterContent) {
        self.bookID = bookID; self.bookTitle = bookTitle; self.chapter = chapter; self.content = content
    }

    public var rid: String { RSID.region(chapterID: chapter.id) }

    public func script(_ reading: Reading) -> [SpeechSegment] {
        SpeechScript.chapter(content.blocks, figures: reading.figures, notes: reading.notes)
    }
    public var anchors: [CueTable.FigureAnchor] {
        content.figures.compactMap { f in f.key.map { .init(figure: f.id, key: $0) } }
    }

    /// 作った音声のファイル名（拡張子なし）。読む文か声が変われば、別の名前になる。再生の速さには依らない。
    public func cacheName(_ reading: Reading) -> String {
        var text = "rs-tts/1\n\(reading.voice)\n"
        for s in script(reading) { text += "\(s.key.map { "\($0.seq)-\($0.idx)" } ?? "")\t\(s.pause)\t\(s.spoken)\n" }
        return Digest.sha256Hex(Data(text.utf8)).prefix(32).lowercased()
    }

    /// 配送された音声と時刻対応。どちらかが無ければ nil（端末内 TTS で作る）。
    public func delivered() -> (URL, CueTable)? {
        guard let audio = content.audio, let timing = content.timing, let data = try? Data(contentsOf: timing),
              let json = try? JSONValue(parsing: data), let table = try? CueTable(json: json, figures: anchors), !table.cues.isEmpty
        else { return nil }
        return (audio, table)
    }

    // MARK: 拾う

    public func block(_ key: SpeechSegment.Key) -> SpeechBlock? { content.blocks.first { $0.key == key } }

    /// - Parameters:
    ///   - text: 用語として拾う語。文を拾うときは、ブロックの全文を使うので nil でよい
    ///   - figure: 図の ID
    public func pick(_ kind: PickDraft.Kind, at key: SpeechSegment.Key?, text: String? = nil, figure: String? = nil) -> PickDraft? {
        switch kind {
        case .figure:
            guard let figure, let f = content.figures.first(where: { $0.id == figure }) else { return nil }
            return PickDraft(kind: .figure, source: f.uri, text: f.caption, figure: f.uri, figureSHA256: f.sha256, rid: rid)
        case .term, .passage:
            guard let key, let block = block(key) else { return nil }
            let word = (kind == .term ? text ?? "" : text ?? block.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { return nil }
            return PickDraft(kind: kind, source: "kocr://\(bookID)/b/\(key.seq)-\(key.idx)", text: word, rid: rid)
        }
    }

    /// 前の区間・次の区間の始まり。戻るとき、区間の頭から 2 秒以上たっていれば、今の区間の頭に戻る。
    public static func step(_ table: CueTable, from time: Double, forward: Bool) -> Double {
        if forward { return table.cues.first { $0.start > time + 0.05 }?.start ?? table.duration }
        guard let now = table.cues.lastIndex(where: { $0.start <= time }) else { return 0 }
        return time - table.cues[now].start > 2 || now == 0 ? table.cues[now].start : table.cues[now - 1].start
    }
}
