import Foundation

/// API キー。表示・記録しようとしても中身は出ない（§4.14「API キーはログにもファイルにも書かない」）。
public struct APIKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    public init?(_ value: String?) {
        let v = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !v.isEmpty else { return nil }
        self.value = v
    }
    public var description: String { "APIKey(…)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// キーの出どころ。送る直前に毎回読むので、設定で入れ替えればすぐ効く。
///
/// - iPad では、設定画面が Keychain に入れたものを `APIKeySource { … }` で渡す。
/// - コマンドラインや CI では `.environment()` を使う。
/// コードにも、Vault のファイルにも書かない。
public struct APIKeySource: Sendable {
    private let load: @Sendable () async throws -> String?
    public init(_ load: @escaping @Sendable () async throws -> String?) { self.load = load }

    public static func environment(_ name: String = "ANTHROPIC_API_KEY") -> APIKeySource {
        APIKeySource { ProcessInfo.processInfo.environment[name] }
    }

    func key() async throws -> APIKey {
        guard let key = APIKey(try await load()) else {
            throw LLMError(.missingKey, "API キーが設定されていない")
        }
        return key
    }
}
