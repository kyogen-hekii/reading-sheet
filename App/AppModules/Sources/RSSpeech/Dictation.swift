import AVFAudio
import CoreMedia
import Foundation
import RSSpeechCore
import Speech

/// 声の入力（§5.6）。`SpeechAnalyzer` と `DictationTranscriber` で、端末の中だけで書き起こす。
///
/// シートを開いたら `prepare` を呼んでおく。`start` は、認識器の用意が終わっていなくても録音を始め、
/// たまった音を後から渡す（マイクを押してから 100ms 以内。P12a）。
@MainActor
public final class Dictation {
    public enum Readiness: Equatable, Sendable {
        case unprepared, preparing, ready
        /// 日本語の部品を取ってきている
        case downloading
        case unavailable
    }
    public enum Update: Equatable, Sendable {
        case partial(String)
        case level(Double)
        /// 無音が続いた。呼んだ側が `stop` する
        case silence
        /// 何も話されなかった。呼んだ側が `cancel` する
        case nothingHeard
        case failed
    }
    public struct Transcript: Equatable, Sendable {
        public var text: String
        /// 0〜1。分からなければ nil
        public var confidence: Double?
        public var seconds: Double
        public init(text: String, confidence: Double?, seconds: Double) { self.text = text; self.confidence = confidence; self.seconds = seconds }
    }

    public private(set) var readiness = Readiness.unprepared { didSet { if readiness != oldValue { onReadiness(readiness) } } }
    public var onReadiness: @MainActor (Readiness) -> Void = { _ in }
    public let locale: Locale
    public private(set) var isRunning = false

    /// 1 回分の認識器。使い終わったら作り直す（終えた `SpeechAnalyzer` は使えない）。
    private struct Engine {
        let analyzer: SpeechAnalyzer
        let transcriber: DictationTranscriber
        let format: AVAudioFormat?
    }
    private var engine: Engine?
    private var preparing: Task<Engine?, Never>?
    private let microphone = Microphone()
    private var run: Run?

    private final class Run {
        let updates: AsyncStream<Update>.Continuation
        let input: AsyncStream<Microphone.Chunk>.Continuation
        var finished: [ClosedRange<Double>: AttributedString] = [:]
        var volatile = ""
        var seconds = 0.0
        var heard = false
        var detector: EndpointDetector
        var reader: Task<Void, Never>?
        var feeder: Task<Void, Never>?
        var hasEnded = false
        init(updates: AsyncStream<Update>.Continuation, input: AsyncStream<Microphone.Chunk>.Continuation, silence: Double) {
            self.updates = updates; self.input = input; detector = EndpointDetector(silence: silence)
        }
        var text: String { finished.sorted { $0.key.lowerBound < $1.key.lowerBound }.map { String($0.value.characters) }.joined() }
    }

    public init(locale: Locale = Locale(identifier: "ja_JP")) { self.locale = locale }

    // MARK: 用意

    /// 認識器を先に読み込む。何度呼んでもよい。
    public func prepare() async {
        guard engine == nil, readiness != .unavailable else { return }
        if preparing == nil { preparing = Task { await makeEngine() } }
        let made = await preparing?.value
        preparing = nil
        if engine == nil, let made { engine = made }
        if engine != nil { readiness = .ready }
    }

    private func makeEngine() async -> Engine? {
        readiness = .preparing
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else { readiness = .unavailable; return nil }
        // progressiveShortDictation に、信頼度を足したもの
        let preset = DictationTranscriber.Preset.progressiveShortDictation
        let transcriber = DictationTranscriber(
            locale: supported, contentHints: preset.contentHints, transcriptionOptions: preset.transcriptionOptions,
            reportingOptions: preset.reportingOptions, attributeOptions: preset.attributeOptions.union([.transcriptionConfidence]))
        do {
            if await AssetInventory.status(forModules: [transcriber]) != .installed {
                readiness = .downloading
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
            }
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            // 使い終わってもモデルを残す。次の 1 回を速く始めるため（要Mac確認: 使うメモリの量）
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            try await analyzer.prepareToAnalyze(in: format)
            return Engine(analyzer: analyzer, transcriber: transcriber, format: format)
        } catch {
            // 取れなかっただけなら、次に呼ばれたときにやり直す。
            readiness = .unprepared
            return nil
        }
    }

    // MARK: 1 回の入力

    /// - Parameters:
    ///   - hints: 本の重要語。先頭の 100 語だけを使う
    ///   - silence: 話し終わりとみなす無音の長さ（秒）
    public func start(hints: [String], silence: Double = 1.2) async throws -> AsyncStream<Update> {
        if isRunning { await cancel() }
        guard await AudioRoute.allowMicrophone() else { throw SpeechError.notAllowed }
        guard readiness != .unavailable else { throw SpeechError.languageUnavailable }
        try AudioRoute.activate(.dictation)
        let (updates, updating) = AsyncStream.makeStream(of: Update.self)
        let (chunks, feeding) = AsyncStream.makeStream(of: Microphone.Chunk.self)
        let run = Run(updates: updating, input: feeding, silence: silence)
        // 形式が決まっていなければマイクの形式のまま録り、渡す直前に変える。
        let recorded = engine?.format
        do { try microphone.start(format: recorded) { feeding.yield($0) } } catch { AudioRoute.release(.dictation); throw error }
        self.run = run; isRunning = true
        run.feeder = Task { [weak self] in await self?.feed(run, chunks, recorded: recorded, hints: Array(hints.prefix(SpeechHints.limit))) }
        return updates
    }

    private func feed(_ run: Run, _ chunks: AsyncStream<Microphone.Chunk>, recorded: AVAudioFormat?, hints: [String]) async {
        if engine == nil { await prepare() }
        guard let engine else { run.updates.yield(.failed); return }
        self.engine = nil
        let (inputs, feeding) = AsyncStream.makeStream(of: AnalyzerInput.self)
        run.reader = Task { [weak self] in await self?.read(run, engine.transcriber) }
        do {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
            try await engine.analyzer.setContext(context)
            try await engine.analyzer.start(inputSequence: inputs)
        } catch {
            run.updates.yield(.failed); run.reader?.cancel(); return
        }
        let resampler = recorded == nil ? engine.format.map(Resampler.init) : nil
        for await chunk in chunks {
            run.seconds += chunk.seconds
            if let buffer = resampler.map({ $0.convert(chunk.buffer) }) ?? chunk.buffer { feeding.yield(AnalyzerInput(buffer: buffer)) }
            run.updates.yield(.level(chunk.level))
            switch run.detector.update(level: chunk.level, heardText: run.heard, time: run.seconds) {
            case .ended: if !run.hasEnded { run.hasEnded = true; run.updates.yield(.silence) }
            case .nothingHeard: if !run.hasEnded { run.hasEnded = true; run.updates.yield(.nothingHeard) }
            case .speaking, .waiting: break
            }
            run.heard = false
        }
        feeding.finish()
        if Task.isCancelled { await engine.analyzer.cancelAndFinishNow() } else { try? await engine.analyzer.finalizeAndFinishThroughEndOfInput() }
        await run.reader?.value
    }

    private func read(_ run: Run, _ transcriber: DictationTranscriber) async {
        do {
            for try await result in transcriber.results {
                let start = result.range.start.seconds, end = max(start, result.range.end.seconds)
                if result.isFinal {
                    run.finished[start...end] = result.text
                    run.volatile = ""
                } else {
                    run.volatile = String(result.text.characters)
                }
                run.heard = true
                run.updates.yield(.partial(run.text + run.volatile))
            }
        } catch { if !Task.isCancelled { run.updates.yield(.failed) } }
    }

    /// 話し終わり。確定した書き起こしを返す（P29: 500ms 以内）。
    public func stop() async throws -> Transcript {
        guard let run else { throw SpeechError.notRunning }
        end(run)
        await run.feeder?.value
        run.updates.finish()
        Task { await prepare() }
        let text = (run.text.isEmpty ? run.volatile : run.text).trimmingCharacters(in: .whitespacesAndNewlines)
        return Transcript(text: text, confidence: Self.confidence(Array(run.finished.values)), seconds: run.seconds)
    }

    public func cancel() async {
        guard let run else { return }
        run.feeder?.cancel()
        end(run)
        run.updates.finish()
        await run.feeder?.value
        Task { await prepare() }
    }

    private func end(_ run: Run) {
        microphone.stop()
        run.input.finish()
        self.run = nil; isRunning = false
        AudioRoute.release(.dictation)
    }

    /// 文字数で重みを付けた平均。
    private static func confidence(_ parts: [AttributedString]) -> Double? {
        var sum = 0.0, count = 0
        for part in parts {
            for run in part.runs {
                guard let value = run.transcriptionConfidence else { continue }
                let length = part[run.range].characters.count
                sum += value * Double(length); count += length
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }
}
