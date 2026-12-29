import RSFormat
import UIKit
import UserNotifications

/// 画面に出ていないときの知らせ（章を聞き終えた、清書ができた。§5.4 B）。
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// 知らせを押した。開くシート
    var onOpen: @MainActor (UUID) -> Void = { _ in }
    private var asked = false

    func connect() { UNUserNotificationCenter.current().delegate = self }

    /// 許しを求めるのは、初めて章を聞くとき。起動のときには何も聞かない（§5.4 A）。
    func askOnce() {
        guard !asked else { return }
        asked = true
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }
    /// アプリが前に出ていなければ、通知を出す。前に出ていれば、画面の動きで分かるので出さない。
    func tellIfHidden(_ text: String, sheet: UUID) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.body = text
        content.sound = .default
        content.userInfo = ["sheet": sheet.rsString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { @Sendable _ in }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["sheet"] as? String).flatMap(UUID.init(rsString:))
        if let id { await MainActor.run { onOpen(id) } }
    }
}
