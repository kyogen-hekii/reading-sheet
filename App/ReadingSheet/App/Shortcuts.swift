import AppIntents

/// Siri とショートカットに、はじめから出しておくもの。
struct ReadingSheetShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PickIntent(), phrases: ["\(.applicationName)で拾って", "\(.applicationName)に拾う"], shortTitle: "拾う", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: AskIntent(), phrases: ["\(.applicationName)で問う", "\(.applicationName)に聞く"], shortTitle: "問う", systemImageName: "mic")
    }
}
