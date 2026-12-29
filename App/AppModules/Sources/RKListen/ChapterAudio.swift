import Foundation
import RSAppCore
import RSFormat
import RSSpeech
import RSSpeechCore

/// 再生できる形になった章（音声ファイル＋時刻対応）。
public struct Playable: Equatable, Sendable {
    public var chapter: ListenChapter
    public var audio: URL
    public var table: CueTable
}

/// 章の音声の用意（§8.4）。配送の音声と時刻対応があればそれを使い、無ければ端末内 TTS で作って残しておく。
@MainActor
public final class ChapterAudio {
    /// 残しておく章の数。古いものから消す（作り直せるので、消しても失うものは無い）
    public var keeps = 12
    public var reading = ListenChapter.Reading()
    public var onProgress: @MainActor (_ chapterID: String, Double) -> Void = { _, _ in }

    private let folder: URL
    private let speaker = Speaker()
    private var making: (name: String, task: Task<CueTable, any Error>)?

    /// - Parameter caches: `Caches/` の場所
    public init(caches: URL) { folder = caches.appending(path: "tts", directoryHint: .isDirectory) }

    /// 音声を用意する。同じ章を続けて頼まれたら、作っている途中のものを待つ。
    public func prepare(_ chapter: ListenChapter) async throws -> Playable {
        if let (audio, table) = chapter.delivered() { return Playable(chapter: chapter, audio: audio, table: table) }
        let name = chapter.cacheName(voiced)
        let audio = folder.appending(path: name + ".m4a"), timing = folder.appending(path: name + ".json")
        if let data = try? Data(contentsOf: timing), let json = try? JSONValue(parsing: data), let table = try? CueTable(json: json, figures: chapter.anchors),
           FileManager.default.fileExists(atPath: audio.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: audio.path)
            return Playable(chapter: chapter, audio: audio, table: table)
        }
        let task: Task<CueTable, any Error>
        if let making, making.name == name {
            task = making.task
        } else {
            making?.task.cancel()
            task = Task { [reading = voiced] in try await render(chapter, reading, to: audio, timing: timing) }
            making = (name, task)
        }
        defer { if making?.name == name { making = nil } }
        return Playable(chapter: chapter, audio: audio, table: try await task.value)
    }

    /// 作りかけをやめる（アプリが裏に回って時間が無いときなど）。
    public func cancel() { making?.task.cancel(); making = nil }

    private var voiced: ListenChapter.Reading {
        var r = reading
        if r.voice.isEmpty { r.voice = Speaker.voices.first?.id ?? "" }
        return r
    }

    private func render(_ chapter: ListenChapter, _ reading: ListenChapter.Reading, to audio: URL, timing: URL) async throws -> CueTable {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let table = try await speaker.render(
            chapter.script(reading), to: audio, chapterID: chapter.chapter.id, figures: chapter.anchors,
            settings: .init(voice: reading.voice.isEmpty ? nil : reading.voice), progress: { onProgress(chapter.chapter.id, $0) })
        // 時刻対応を後に書く。これがあれば、音声も揃っている。
        try table.json.serialized().write(to: timing, options: .atomic)
        sweep()
        return table
    }

    private func sweep() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let audio = files.filter { $0.pathExtension == "m4a" }
            .sorted { modified($0) > modified($1) }
        for old in audio.dropFirst(keeps) {
            try? FileManager.default.removeItem(at: old.deletingPathExtension().appendingPathExtension("json"))
            try? FileManager.default.removeItem(at: old)
        }
    }
    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}
