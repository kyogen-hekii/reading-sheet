import Foundation
import Security
import UIKit

/// GitHub の personal access token の置き場所。この iPad のキーチェーンにだけ入れ、Vault にもファイルにも書かない。
enum GitHubKeyStore {
    private static var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "jp.readingsheet.github", kSecAttrAccount: "notes-token"] }

    static func load() -> String? {
        var query = item, found: CFTypeRef?
        query[kSecReturnData] = true; query[kSecMatchLimit] = kSecMatchLimitOne
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static var isSet: Bool { load() != nil }

    /// - Parameter key: nil なら消す
    @discardableResult static func save(_ key: String?) -> Bool {
        guard let key, !key.isEmpty else { return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(item as CFDictionary)) }
        let value: [CFString: Any] = [kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let changed = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        guard changed == errSecItemNotFound else { return changed == errSecSuccess }
        return SecItemAdd(item.merging(value) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
}

/// 設定の「ノートの履歴」。GitHub private リポジトリとトークンを入れ、いまの同期の様子を見る。
final class GitSettingsController: ListController {
    private let services: AppServices
    private var note: String?

    init(_ services: AppServices) {
        self.services = services
        super.init(title: "ノートの履歴")
        make = { [weak self] in self?.sections() ?? [] }
        services.onStorage.add(self) { [weak self] in if let self, self.isViewLoaded { self.reload() } }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func sections() -> [RowSection] {
        let status = services.gitSync.status, remote = services.settings.gitRemoteURL
        var rows = [
            Row("GitHub リポジトリ", accessory: .value(remote.isEmpty ? "決めていません" : Self.short(remote))) { [weak self] in self?.enterRemote() },
            Row("アクセストークン", accessory: .value(GitHubKeyStore.isSet ? "入っています" : "入っていません")) { [weak self] in self?.enterToken() },
            Row(status.isSyncing ? "送っています" : "いま送る", symbol: "arrow.triangle.2.circlepath") { [weak self] in self?.sync() },
        ]
        if GitHubKeyStore.isSet {
            rows.append(Row("トークンを消す", symbol: "trash") { [weak self] in
                self?.confirm("アクセストークンを消しますか", message: "履歴は iPad に残りますが、GitHub へは送れなくなります", done: "消す", isDestructive: true) { [weak self] in
                    self?.note = GitHubKeyStore.save(nil) ? nil : "消せませんでした"
                    self?.reload()
                }
            })
        }
        var footer = "書き込みの切れ目で自動的に commit し、GitHub の private リポジトリへ push します。ノート専用の空の private リポジトリを作り、トークンは Contents: Read and write のある fine-grained token を使ってください"
        if let problem = status.lastError { footer = problem + "\n" + footer }
        if let note { footer = note + "\n" + footer }
        var out = [RowSection("GitHub", footer: footer, rows)]
        var state = [Row("送り残し", accessory: .value(status.pendingPush ? "あります" : "ありません"))]
        if let at = status.lastSuccessAt { state.append(Row("最後に送った時刻", accessory: .value(at.formatted(date: .abbreviated, time: .shortened)))) }
        if let head = status.head { state.append(Row("いまの commit", accessory: .value(String(head.prefix(8))))) }
        out.append(RowSection("様子", state))
        return out
    }

    private static func short(_ remote: String) -> String {
        remote.replacingOccurrences(of: "https://github.com/", with: "").replacingOccurrences(of: ".git", with: "")
    }

    private func enterRemote() {
        let alert = UIAlertController(title: "GitHub リポジトリ", message: "private リポジトリの HTTPS URL を貼り付けます。例: https://github.com/name/notes.git", preferredStyle: .alert)
        alert.addTextField {
            $0.text = self.services.settings.gitRemoteURL
            $0.placeholder = "https://github.com/name/notes.git"
            $0.keyboardType = .URL
            $0.autocorrectionType = .no
            $0.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "決める", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            guard text.isEmpty || text.hasPrefix("https://github.com/") else { tell("HTTPS の GitHub URL を入れてください"); return }
            services.change { $0.gitRemoteURL = text }
            services.gitSync.request()
            reload()
        })
        presentSoon(alert)
    }

    private func enterToken() {
        let alert = UIAlertController(title: "アクセストークン", message: "GitHub の fine-grained personal access token を貼り付けます", preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "github_pat_…"
            $0.isSecureTextEntry = true
            $0.autocorrectionType = .no
            $0.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "入れる", style: .default) { [weak self, weak alert] _ in
            guard let token = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return }
            guard GitHubKeyStore.save(token) else { self?.tell("キーチェーンに入れられませんでした"); return }
            self?.note = nil
            self?.services.gitSync.request()
            self?.reload()
        })
        presentSoon(alert)
    }

    private func sync() {
        note = nil
        services.gitSync.request()
        reload()
    }
}
