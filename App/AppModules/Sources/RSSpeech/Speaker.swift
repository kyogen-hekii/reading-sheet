import AVFAudio
import Foundation
import RSSpeechCore

/// 読み上げ（§3.4 の TTS）。その場で読む `speak` と、ファイルに書き出す `render`。
@MainActor
public final class Speaker {
    public enum Event: Equatable, Sendable {
        case started
        case cue(SpeechSegment.Key)
        /// 読んでいる区間の番号と、その中の文字の範囲（UTF-16）
        case word(segment: Int, range: Range<Int>)
        case finished, cancelled
    }
    public struct Voice: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// 高いほど良い音
        public var quality: Int
    }
    public struct Settings: Equatable, Sendable {
        /// nil なら、入っている日本語の声のうち一番良いもの
        public var voice: String?
        /// 1 が標準の速さ
        public var rate: Double
        public init(voice: String? = nil, rate: Double = 1) { self.voice = voice; self.rate = rate }
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let relay = Relay()
    private var current: AsyncStream<Event>.Continuation?
    private var segments: [ObjectIdentifier: Int] = [:]
    private var script: [SpeechSegment] = []

    public init() {
        synthesizer.delegate = relay
        relay.onEvent = { [weak self] event, id in Task { @MainActor in self?.receive(event, id) } }
    }

    public static var voices: [Voice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "ja-JP" }
            .map { Voice(id: $0.identifier, name: $0.name, quality: $0.quality.rawValue) }
            .sorted { ($1.quality, $0.id) < ($0.quality, $1.id) }
    }

    private static func utterance(_ segment: SpeechSegment, _ settings: Settings, pauses: Bool) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: segment.spoken)
        u.voice = (settings.voice ?? voices.first?.id).flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: "ja-JP")
        let rate = AVSpeechUtteranceDefaultSpeechRate * Float(settings.rate)
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
        u.postUtteranceDelay = pauses ? segment.pause : 0
        return u
    }

    // MARK: その場で読む

    public func speak(_ segments: [SpeechSegment], settings: Settings = Settings()) -> AsyncStream<Event> {
        stop()
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        guard !segments.isEmpty else { continuation.yield(.finished); continuation.finish(); return events }
        try? AudioRoute.activate(.listening)
        current = continuation; script = segments; self.segments = [:]
        for (n, segment) in segments.enumerated() {
            let u = Self.utterance(segment, settings, pauses: true)
            // 読み終わるまで synthesizer が持っているので、番号は使い回されない。
            self.segments[ObjectIdentifier(u)] = n
            synthesizer.speak(u)
        }
        return events
    }

    public var isSpeaking: Bool { synthesizer.isSpeaking }
    public func pause() { _ = synthesizer.pauseSpeaking(at: .word) }
    public func resume() { _ = synthesizer.continueSpeaking() }
    public func stop() {
        guard let running = current else { return }
        current = nil; segments = [:]
        _ = synthesizer.stopSpeaking(at: .immediate)
        running.yield(.cancelled); running.finish()
    }

    private func receive(_ event: Relay.Event, _ id: ObjectIdentifier) {
        guard let current, let n = segments[id] else { return }
        switch event {
        case .started:
            if n == 0 { current.yield(.started) }
            if let key = script[n].key { current.yield(.cue(key)) }
        case .word(let range): current.yield(.word(segment: n, range: range))
        case .finished where n == script.count - 1:
            self.current = nil; segments = [:]
            current.yield(.finished); current.finish()
            AudioRoute.release(.listening)
        case .finished: break
        case .cancelled:
            // システムに止められたとき。こちらから止めたときは、もう current が無い。
            self.current = nil; segments = [:]
            current.yield(.cancelled); current.finish()
        }
    }

    // MARK: ファイルに書き出す

    /// 区間を順に書き出し、できた音の長さから時刻対応を作る（§8.4 の既定）。
    ///
    /// 1 区間ずつ書くので、マーカーを返さない声でも区間の境は正確になる。途中で取り消すと、書きかけのファイルは消える。
    public func render(
        _ segments: [SpeechSegment], to url: URL, chapterID: String, figures: [CueTable.FigureAnchor] = [], settings: Settings = Settings(),
        progress: @MainActor (Double) -> Void = { _ in }
    ) async throws -> CueTable {
        guard !segments.isEmpty else { throw SpeechError.emptyScript }
        guard settings.voice.flatMap({ AVSpeechSynthesisVoice(identifier: $0) }) != nil || !Self.voices.isEmpty else { throw SpeechError.noVoice }
        let part = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: part) }
        // 読み上げ中の声と混ざらないように、書き出しには別の synthesizer を使う。
        let writer = AVSpeechSynthesizer()
        let sink = FileSink(part)
        var builder = CueBuilder(), audible = 0
        for (n, segment) in segments.enumerated() {
            try Task.checkCancellation()
            let seconds = try await Self.write(Self.utterance(segment, settings, pauses: false), with: writer, into: sink)
            if seconds > 0.01 { audible += 1 }
            try sink.silence(segment.pause)
            builder.add(segment, seconds: seconds)
            progress(Double(n + 1) / Double(segments.count))
        }
        guard audible > 0, sink.close() else { throw SpeechError.writeFailed }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
        return CueTable(chapterID: chapterID, audio: url.lastPathComponent, cues: builder.cues, figures: figures)
    }

    private static func write(_ utterance: AVSpeechUtterance, with writer: AVSpeechSynthesizer, into sink: FileSink) async throws -> Double {
        // 終わりは、長さ 0 のバッファで分かる。それが来ない声や、読むものが無かったときのために、音が途切れたら終わりとみなす。
        // 要Mac確認（S9）: 終わりの合図が必ず来るか。来るなら、この見張りは働かない。
        let watchdog = Task { @concurrent in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled, sink.isStalled { sink.end() }
            }
        }
        defer { watchdog.cancel() }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Double, any Error>) in
            sink.begin(done)
            // コールバックはメインとは限らないので、@Sendable を付けてメインのアクターから外す。
            writer.write(utterance) { @Sendable buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { sink.end() } else { sink.append(pcm) }
            }
        }
    }
}

/// 書き出しの行き先。コールバックがどのスレッドで来てもよいように、鍵を掛ける。
private final class FileSink: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var format: AVAudioFormat?
    private var waiting: CheckedContinuation<Double, any Error>?
    private var frames = 0.0
    private var failure: (any Error)?
    private var touched = ContinuousClock.now

    init(_ url: URL) { self.url = url }

    func begin(_ done: CheckedContinuation<Double, any Error>) {
        lock.withLock { waiting = done; frames = 0; touched = .now }
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard waiting != nil, failure == nil else { return }
            touched = .now
            do {
                try open(buffer.format)
                try file?.write(from: buffer)
                frames += Double(buffer.frameLength)
            } catch { failure = error }
        }
    }
    var isStalled: Bool {
        lock.withLock { waiting != nil && ContinuousClock.now - touched > .seconds(frames > 0 ? 4 : 10) }
    }
    func end() {
        let (done, result): (CheckedContinuation<Double, any Error>?, Result<Double, any Error>) = lock.withLock {
            defer { waiting = nil }
            let seconds = format.map { frames / $0.sampleRate } ?? 0
            return (waiting, failure.map { .failure($0) } ?? .success(seconds))
        }
        done?.resume(with: result)
    }
    /// 間を、無音として書く。
    func silence(_ seconds: Double) throws {
        try lock.withLock {
            guard seconds > 0, let format, let file, let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * format.sampleRate)) else { return }
            quiet.frameLength = quiet.frameCapacity
            // 作ったばかりのバッファの中身が 0 とは決まっていないので、書いておく。
            let count = Int(quiet.frameLength) * quiet.stride
            for channel in 0..<(format.isInterleaved ? 1 : Int(format.channelCount)) {
                quiet.floatChannelData?[channel].update(repeating: 0, count: count)
                quiet.int16ChannelData?[channel].update(repeating: 0, count: count)
                quiet.int32ChannelData?[channel].update(repeating: 0, count: count)
            }
            try file.write(from: quiet)
        }
    }
    func close() -> Bool { lock.withLock { defer { file = nil }; return file != nil && failure == nil } }

    private func open(_ incoming: AVAudioFormat) throws {
        guard file == nil else { return }
        format = incoming
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: incoming.sampleRate, AVNumberOfChannelsKey: incoming.channelCount, AVEncoderBitRateKey: 64000,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: incoming.commonFormat, interleaved: incoming.isInterleaved)
    }
}

/// `AVSpeechSynthesizerDelegate` の合図を、値にして渡す。
private final class Relay: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    enum Event: Sendable { case started, word(Range<Int>), finished, cancelled }
    /// 作った直後に 1 回だけ入れる。
    var onEvent: @Sendable (Event, ObjectIdentifier) -> Void = { _, _ in }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { onEvent(.started, ObjectIdentifier(u)) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        onEvent(.word(r.location..<(r.location + r.length)), ObjectIdentifier(u))
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { onEvent(.finished, ObjectIdentifier(u)) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { onEvent(.cancelled, ObjectIdentifier(u)) }
}
