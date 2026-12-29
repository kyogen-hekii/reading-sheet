import Foundation
import RSFormat

/// 読み上げる 1 区間（本のブロック 1 つ、またはカードの答え）。
public struct SpeechSegment: Equatable, Sendable {
    /// 本のブロック（`seq`-`idx`）。カードの読み上げでは nil
    public struct Key: Hashable, Comparable, Sendable, Codable {
        public var seq: Int
        public var idx: Int
        public init(seq: Int, idx: Int) { self.seq = seq; self.idx = idx }
        public static func < (a: Key, b: Key) -> Bool { (a.seq, a.idx) < (b.seq, b.idx) }
    }
    public var key: Key?
    /// 読む文。空なら読まない
    public var spoken: String
    /// 読み終えた後の間（秒）
    public var pause: Double
    public init(key: Key? = nil, spoken: String, pause: Double = 0.25) { self.key = key; self.spoken = spoken; self.pause = pause }
}

/// 本のブロック（kocr-note/1。§8.3）のうち、読み上げに要る項目。
public struct SpeechBlock: Equatable, Sendable {
    public var key: SpeechSegment.Key
    /// kocr のブロックの種類
    public var type: String
    public var text: String
    public init(key: SpeechSegment.Key, type: String, text: String) { self.key = key; self.type = type; self.text = text }
}

/// 何をどう読むか（§8.4 の「読み上げの規則」。v3 の TTS 契約と同じ）。
public enum SpeechScript {
    /// 図の扱い（設定）
    public enum FigureReading: String, Sendable, CaseIterable { case skip, cue, caption }
    /// 注の扱い（設定）
    public enum NoteReading: String, Sendable, CaseIterable { case skip, chapterEnd }

    static let silent: Set<String> = ["table", "code", "formula", "equation", "toc", "index"]
    static let figures: Set<String> = ["figure", "fig"]
    static let notes: Set<String> = ["note", "footnote"]
    static let headings: Set<String> = ["heading", "title", "h1", "h2", "h3"]

    public static func chapter(_ blocks: [SpeechBlock], figures reading: FigureReading = .skip, notes: NoteReading = .chapterEnd) -> [SpeechSegment] {
        var body: [SpeechSegment] = [], tail: [SpeechSegment] = []
        for block in blocks {
            let type = block.type.lowercased()
            if silent.contains(type) { continue }
            if figures.contains(type) {
                switch reading {
                case .skip: continue
                case .cue: body.append(.init(key: block.key, spoken: "図があります。"))
                case .caption: body.append(.init(key: block.key, spoken: plain(block.text)))
                }
                continue
            }
            let isNote = Self.notes.contains(type)
            if isNote, notes == .skip { continue }
            let spoken = plain(block.text)
            guard spoken.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let segment = SpeechSegment(key: block.key, spoken: spoken, pause: headings.contains(type) ? 0.7 : 0.25)
            if isNote { tail.append(segment) } else { body.append(segment) }
        }
        return body + tail
    }

    /// 答え（SMD）を文ごとに分ける。
    public static func answer(_ smd: String) -> [SpeechSegment] {
        plain(smd).split(whereSeparator: \.isNewline).flatMap(sentences).map { SpeechSegment(spoken: $0) }
    }

    static func sentences(_ line: Substring) -> [String] {
        var out: [String] = [], current = ""
        for c in line {
            current.append(c)
            if "。！？".contains(c) { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// SMD（§4.10）の記号を落とす。ルビは読みを使い、式は「式」と読み、〔判読不能〕と出典は読まない。
    public static func plain(_ smd: String) -> String { strip(smd, isSpoken: true) }
    /// 画面に出す文。記号は落とし、ルビは元の字を、式は式のまま残す。
    public static func shown(_ smd: String) -> String { strip(smd, isSpoken: false).trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func strip(_ smd: String, isSpoken: Bool) -> String {
        let s = Array(smd)
        var out = "", i = 0
        /// `from` から後で、逃がされていない `mark` が始まる位置。
        func find(_ mark: String, from: Int) -> Int? {
            let m = Array(mark)
            var k = from
            while k + m.count <= s.count {
                if s[k] == "\\" { k += 2; continue }
                if Array(s[k..<(k + m.count)]) == m { return k }
                k += 1
            }
            return nil
        }
        func starts(_ mark: String) -> Bool {
            let m = Array(mark)
            return i + m.count <= s.count && Array(s[i..<(i + m.count)]) == m
        }
        while i < s.count {
            if s[i] == "\\", i + 1 < s.count { out.append(s[i + 1]); i += 2; continue }
            if isSpoken, starts("〔判読不能〕") { i += 6; continue }
            if starts("[^"), let end = find("]", from: i) { i = end + 1; continue }
            if starts("[[box:"), let end = find("]]", from: i) { out += strip(String(s[(i + 6)..<end]), isSpoken: isSpoken); i = end + 2; continue }
            if starts("{{v:"), let end = find("}}", from: i) { out += strip(String(s[(i + 4)..<end]), isSpoken: isSpoken); i = end + 2; continue }
            if starts("**") || starts("__") { i += 2; continue }
            if s[i] == "$", let end = find("$", from: i + 1) { out += isSpoken ? "式" : String(s[(i + 1)..<end]); i = end + 1; continue }
            if s[i] == "｜", let open = find("《", from: i), let close = find("》", from: open) {
                out += String(isSpoken ? s[(open + 1)..<close] : s[(i + 1)..<open]); i = close + 1; continue
            }
            // ｜の無いルビは、直前の漢字の並びに付く。
            if s[i] == "《", let close = find("》", from: i), let last = out.last, isKanji(last) {
                if !isSpoken { i = close + 1; continue }
                while let c = out.last, isKanji(c) { out.removeLast() }
                out += String(s[(i + 1)..<close]); i = close + 1; continue
            }
            out.append(s[i]); i += 1
        }
        return out
    }

    private static func isKanji(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || $0 == "々" }
    }
}

/// STT に渡す語彙のヒント（§6.6。最大 100 語）。
public enum SpeechHints {
    public static let limit = 100
    /// 拾った用語を先に、次に章の見出し語。
    public static func make(picks: [String], headings: [String]) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for raw in picks + headings {
            let word = SpeechScript.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...30).contains(word.count), seen.insert(word).inserted else { continue }
            out.append(word)
            if out.count == limit { break }
        }
        return out
    }
}
