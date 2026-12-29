import Foundation
import RSCanvasCore
import RSSpeechCore

/// アプリの設定（画面H）。端末ごとに持ち、Vault には置かない。
public struct AppSettings: Codable, Equatable, Sendable {
    /// 初回設定（画面A）を済ませたか
    public var hasFinishedSetup = false
    /// iCloud Drive の保存場所のブックマーク
    public var vaultBookmark: Data?

    public var writeScale = 2.6
    public var isDarkPaper = false
    public var allowsFinger = false
    public var isReadOnly = false
    /// 広い画面で、パネルを横に並べて固定する（§5.1.5）
    public var docksPanel = false
    public var showsCost = true
    /// 録音中に描いた囲みを、インクとして残す（§5.6 の 2）
    public var keepsPointing = false

    /// 星を付けたシートと PDF
    public var favorites: [String] = []

    public var voice = ""
    public var speechRate = 1.0
    public var readsFigures = SpeechScript.FigureReading.skip.rawValue
    public var readsNotes = SpeechScript.NoteReading.chapterEnd.rawValue
    /// 章末で止まるか、続けるか
    public var afterChapter = PlayerModel.AfterChapter.stop.rawValue

    public init() {}

    /// 項目が足りない・増えた設定ファイルでも、読める分だけ読む。
    public init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<AppSettings, T>) { if let v = try? c.decodeIfPresent(T.self, forKey: key) { self[keyPath: path] = v } }
        read(.hasFinishedSetup, \.hasFinishedSetup); read(.isDarkPaper, \.isDarkPaper); read(.allowsFinger, \.allowsFinger); read(.isReadOnly, \.isReadOnly)
        read(.docksPanel, \.docksPanel); read(.showsCost, \.showsCost); read(.keepsPointing, \.keepsPointing)
        read(.writeScale, \.writeScale); read(.speechRate, \.speechRate)
        read(.voice, \.voice); read(.readsFigures, \.readsFigures); read(.readsNotes, \.readsNotes); read(.afterChapter, \.afterChapter)
        read(.favorites, \.favorites)
        vaultBookmark = try? c.decodeIfPresent(Data.self, forKey: .vaultBookmark)
        writeScale = min(3.2, max(2.2, writeScale))
        speechRate = min(2, max(0.5, speechRate))
    }

    public var tone: PaperTone { isDarkPaper ? .dark : .light }
    public var reading: ListenChapter.Reading {
        .init(figures: .init(rawValue: readsFigures) ?? .skip, notes: .init(rawValue: readsNotes) ?? .chapterEnd, voice: voice)
    }
}

/// 端末の中の小さな JSON ファイル 1 つ（設定、`launch_state.json`、端末の ID）。
public struct LocalFile<Value: Codable & Sendable>: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }
    public func load() -> Value? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } }
    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
