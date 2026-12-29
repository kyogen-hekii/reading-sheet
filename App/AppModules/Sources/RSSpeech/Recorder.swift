import AVFAudio
import Foundation

/// 録音メモ（§5.9）。AAC の m4a に録る。
@MainActor
public final class Recorder {
    public private(set) var url: URL?
    /// 録り始めた時刻（UNIX 秒）
    public private(set) var startedAt: Double?
    private var recorder: AVAudioRecorder?

    public init() {}
    public var isRecording: Bool { recorder?.isRecording ?? false }
    public var seconds: Double { recorder?.currentTime ?? 0 }
    public var level: Double {
        recorder?.updateMeters()
        return Double(recorder?.averagePower(forChannel: 0) ?? -100)
    }

    public func start(to url: URL) async throws {
        guard await AudioRoute.allowMicrophone() else { throw SpeechError.notAllowed }
        try AudioRoute.activate(.recording)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000.0, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000]
        do {
            let next = try AVAudioRecorder(url: url, settings: settings)
            next.isMeteringEnabled = true
            guard next.record() else { throw SpeechError.noMicrophone }
            recorder = next; self.url = url; startedAt = Date().timeIntervalSince1970
        } catch { AudioRoute.release(.recording); throw error }
    }

    /// 録り終える。
    /// - Returns: ファイルと長さ（秒）。録っていなければ nil
    public func stop() -> (URL, Double)? {
        guard let recorder, let url else { return nil }
        let seconds = recorder.currentTime
        recorder.stop()
        self.recorder = nil; self.url = nil
        AudioRoute.release(.recording)
        return (url, seconds)
    }
}
