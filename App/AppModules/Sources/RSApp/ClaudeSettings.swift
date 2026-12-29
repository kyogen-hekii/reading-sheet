import Foundation
import RSAppLink
import struct RSLLM.BudgetLimits
import Security
import UIKit

/// Claude の API キーの置き場所。この iPad のキーチェーンにだけ入れ、ファイルにも iCloud にも書かない。
enum KeyStore {
    private static var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "jp.readingsheet.claude", kSecAttrAccount: "api-key"] }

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
        // 清書は裏でも続くので、画面に鍵が掛かっている間も読めるようにする。ほかの端末やバックアップには移さない。
        let value: [CFString: Any] = [kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let changed = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        guard changed == errSecItemNotFound else { return changed == errSecSuccess }
        return SecItemAdd(item.merging(value) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
}

/// 設定の「API キーと予算」。
final class ClaudeSettingsController: ListController {
    private let services: AppServices
    private var spending: Assistant.Spending?
    /// キーを確かめた結果か、設定を読めなかった理由
    private var note: String?
    private var isChecking = false

    init(_ services: AppServices) {
        self.services = services
        super.init(title: "API キーと予算")
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func reload() {
        super.reload()
        Task { [weak self, assistant = services.assistant] in
            do { let now = try await assistant.spending(); self?.spending = now } catch { self?.note = Assistant.describe(error) }
            if let self { self.list.sections = self.sections() }
        }
    }

    private func sections() -> [RowSection] {
        let isSet = KeyStore.isSet
        var keys = [Row("API キー", accessory: .value(isSet ? "入っています" : "入っていません")) { [weak self] in self?.enter() }]
        if isSet {
            keys.append(Row(isChecking ? "確かめています" : "使えるか確かめる", symbol: "checkmark.shield") { [weak self] in self?.check() })
            keys.append(Row("キーを消す", symbol: "trash") { [weak self] in
                self?.confirm("API キーを消しますか", message: "問いや清書は、次にキーを入れるまで使えません", done: "消す", isDestructive: true) { [weak self] in
                    self?.note = KeyStore.save(nil) ? nil : "消せませんでした"
                    self?.reload()
                }
            })
        }
        var out = [RowSection("Claude", footer: [note, "キーは Claude Console（platform.claude.com）で作れます。この iPad のキーチェーンにだけ入れ、ファイルにも iCloud にも書きません"].compactMap { $0 }.joined(separator: "\n"), keys)]
        guard let s = spending else { return out }
        out.append(RowSection("使った額", [
            Row("今日", accessory: .value(Self.usd(s.day) + " / " + Self.usd(s.limits.perDay))), Row("今月", accessory: .value(Self.usd(s.month) + " / " + Self.usd(s.limits.perMonth))),
        ]))
        out.append(RowSection("上限（米ドル）", footer: "見込みの額で比べます。ほかの端末にも効きます", [
            limit("問い 1 回", \.perAsk), limit("1 章の清書", \.perRegionJob), limit("全体の清書", \.perSheetJob), limit("1 日", \.perDay), limit("1 冊", \.perBook), limit("1 か月", \.perMonth),
            Row("超えそうなとき", accessory: .value(s.limits.onExceed == .confirm ? "確かめてから送る" : "送らない")) { [weak self] in
                self?.pushChoice("超えそうなとき", [(BudgetLimits.OnExceed.confirm, "確かめてから送る"), (.deny, "送らない")], current: s.limits.onExceed) { [weak self] v in self?.change { $0.onExceed = v } }
            },
        ]))
        let roles = ["ask": "問い", "conclude": "結論", "typeset": "清書", "akapen": "赤ペン", "tidy": "型の整え", "transcribe": "手書きの読み取り"]
        out.append(RowSection("使うモデル", footer: "変えるときは、保存場所の _system/llm/routing.json を書き換えます", s.models.map { Row(roles[$0.role] ?? $0.role, accessory: .value($0.model)) }))
        if !s.problems.isEmpty { out.append(RowSection("読めなかった設定", footer: "既定の値で動いています", s.problems.map { Row($0) })) }
        return out
    }
    private static func usd(_ v: Double) -> String { String(format: "$%.2f", v) }

    private func limit(_ title: String, _ path: WritableKeyPath<BudgetLimits, Double> & Sendable) -> Row {
        let now = spending?.limits[keyPath: path] ?? 0
        return Row(title, accessory: .value(Self.usd(now))) { [weak self] in
            self?.ask(title + "の上限", message: "米ドルで", text: String(format: "%g", now)) { [weak self] text in
                guard let v = Double(text.trimmingCharacters(in: .whitespaces)), v.isFinite, v >= 0 else { self?.tell("数で入れてください"); return }
                self?.change { $0[keyPath: path] = v }
            }
        }
    }
    private func change(_ edit: @escaping @Sendable (inout BudgetLimits) -> Void) {
        Task { [weak self, assistant = services.assistant] in
            do { try await assistant.setBudget(edit) } catch { self?.tell("変えられませんでした", Assistant.describe(error)) }
            self?.reload()
        }
    }

    private func enter() {
        let alert = UIAlertController(title: "API キー", message: "sk-ant- で始まる文字列を貼り付けます", preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "sk-ant-…"
            $0.isSecureTextEntry = true
            $0.autocorrectionType = .no
            $0.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: "入れる", style: .default) { [weak self, weak alert] _ in
            guard let key = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
            guard KeyStore.save(key) else { self?.tell("キーチェーンに入れられませんでした"); return }
            self?.check()
        })
        presentSoon(alert)
    }
    private func check() {
        guard !isChecking else { return }
        isChecking = true; note = nil
        list.sections = sections()
        Task { [weak self, assistant = services.assistant] in
            let problem = await assistant.checkKey()
            self?.isChecking = false
            self?.note = problem ?? "このキーで使えます"
            self?.reload()
            // 送信待ちの問いと、頼んであった清書があれば、このキーで続ける。
            if problem == nil { self?.services.onOnline.send(()) }
        }
    }
}
