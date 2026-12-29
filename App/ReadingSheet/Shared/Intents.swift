import AppIntents

// アプリとコントロールの拡張の両方に入れる。中身は、アプリの側で動いたときだけある。

/// 頼みを、アプリの本体に渡す口。`AppDelegate` が起動のときに入れる。
@MainActor enum IntentDoor {
    static var pick: (@MainActor () -> String)?
    static var ask: (@MainActor () -> Void)?
}

/// 「拾う」。聞いている文を、画面を出さずに拾う（§5.5 (e)）。
// 要Mac確認（S14）: 再生中に、ロック画面から動くか。動かなければ、通知のアクション「拾う」に替える（Notifier）。
struct PickIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "拾う"
    static let description: IntentDescription? = "いま聞いている文を、読書シートに拾います"
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    // 再生しているのはアプリの本体なので、拡張の側では動かさない。
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let said = await IntentDoor.pick?() ?? "アプリを開いてから使ってください"
        return .result(dialog: IntentDialog("\(said)"))
    }
}

/// 「問う」。アプリを前に出して、録音を始める。
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "問う"
    static let description: IntentDescription? = "読書シートを開いて、声で問います"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let allowedExecutionTargets: IntentExecutionTargets = .main

    func perform() async throws -> some IntentResult {
        await IntentDoor.ask?()
        return .result()
    }
}
