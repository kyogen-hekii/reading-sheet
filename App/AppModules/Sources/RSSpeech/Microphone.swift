import AVFAudio
import Foundation

/// マイクの音を、認識器の形式にそろえて渡す。
@MainActor
final class Microphone {
    struct Chunk: @unchecked Sendable {
        // AVAudioPCMBuffer は Sendable ではない。作った側はもう触らないので、渡してよい。
        let buffer: AVAudioPCMBuffer
        let level: Double
        let seconds: Double
    }

    private let engine = AVAudioEngine()
    private var isTapped = false

    /// - Parameter format: 認識器が受け取る形式。nil ならマイクの形式のまま
    func start(format: AVAudioFormat?, onChunk: @escaping @Sendable (Chunk) -> Void) throws {
        stop()
        let input = engine.inputNode
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0 else { throw SpeechError.noMicrophone }
        let sink = TapSink(to: format ?? native, onChunk: onChunk)
        // iOS 27 の新しいタップ（読み取り専用のバッファ）。要Mac確認: 100ms より小さい bufferSize が効くか
        try input.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(native.sampleRate / 20), format: native) { buffer, _ in sink.receive(buffer) }
        isTapped = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }

    func stop() {
        if isTapped { engine.inputNode.removeTap(onBus: 0); isTapped = false }
        if engine.isRunning { engine.stop() }
    }
}

/// タップの中だけで使う。呼ばれるのは音のスレッド 1 本で、重なって呼ばれることはない。
private final class TapSink: @unchecked Sendable {
    private let resampler: Resampler
    private let onChunk: @Sendable (Microphone.Chunk) -> Void

    init(to target: AVAudioFormat, onChunk: @escaping @Sendable (Microphone.Chunk) -> Void) {
        resampler = Resampler(target); self.onChunk = onChunk
    }

    func receive(_ tapped: AVReadOnlyAudioPCMBuffer) {
        let source = AVAudioPCMBuffer(copying: tapped)
        guard source.frameLength > 0, let out = resampler.convert(source) else { return }
        onChunk(.init(buffer: out, level: Loudness.decibels(source), seconds: Double(source.frameLength) / source.format.sampleRate))
    }
}

/// 形式の変換。使うのは一度に 1 本のスレッドだけ。
final class Resampler {
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    init(_ target: AVAudioFormat) { self.target = target }

    func convert(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if source.format.isEqual(target) { return source }
        if converter == nil {
            converter = AVAudioConverter(from: source.format, to: target)
            // 初めの数ミリ秒を捨てず、待ちもしない（リアルタイムの入力なので）
            converter?.primeMethod = .none
        }
        let capacity = AVAudioFrameCount((Double(source.frameLength) * target.sampleRate / source.format.sampleRate).rounded(.up)) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        let feed = OneShot(source)
        let status = converter.convert(to: out, error: nil) { _, state in
            guard let next = feed.take() else { state.pointee = .noDataNow; return nil }
            state.pointee = .haveData
            return next
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}

/// 変換器に 1 回だけ渡す。
private final class OneShot: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? { defer { buffer = nil }; return buffer }
}

enum Loudness {
    /// 平均の大きさ（dBFS）。音が無ければ -100。
    static func decibels(_ buffer: AVAudioPCMBuffer) -> Double {
        let count = Int(buffer.frameLength), step = buffer.stride
        guard count > 0 else { return -100 }
        var sum = 0.0
        if let data = buffer.floatChannelData?[0] {
            for i in 0..<count { let v = Double(data[i * step]); sum += v * v }
        } else if let data = buffer.int16ChannelData?[0] {
            for i in 0..<count { let v = Double(data[i * step]) / 32768; sum += v * v }
        } else { return -100 }
        let rms = (sum / Double(count)).squareRoot()
        return rms > 0.00001 ? 20 * log10(rms) : -100
    }
}

public enum SpeechError: Error, Equatable {
    case noMicrophone, notAllowed, languageUnavailable, notRunning, noVoice, emptyScript, writeFailed
}
