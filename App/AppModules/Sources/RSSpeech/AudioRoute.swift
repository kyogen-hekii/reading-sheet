import AVFAudio

/// 音の入り口と出口の使い分け。カテゴリの切り替えは、ここだけで行う。
@MainActor
public enum AudioRoute {
    public enum Use: Equatable, Sendable {
        /// 章の再生（ロック中も続ける。Info.plist の audio が要る）
        case listening
        /// 声の入力。終わったら元に戻す
        case dictation
        /// 録音メモ
        case recording
    }
    public private(set) static var use: Use?

    public static func activate(_ next: Use) throws {
        let session = AVAudioSession.sharedInstance()
        switch next {
        case .listening: try session.setCategory(.playback, mode: .spokenAudio, options: [])
        // 再生しながらでも録れるように playAndRecord にする。声の入力の間、再生は RKListen が止める。
        case .dictation: try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
        case .recording: try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        }
        try session.setActive(true, options: [])
        use = next
    }

    public static func release(_ finished: Use) {
        guard use == finished else { return }
        use = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// マイクの許可。まだ聞いていなければ聞く。
    public static func allowMicrophone() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: await AVAudioApplication.requestRecordPermission()
        }
    }
}
