import Foundation

public enum StoreError: Error, Equatable, Sendable {
    // Vault を開く（§3.4）
    /// 保存場所がまだ選ばれていない。
    case needsPick
    /// ブックマークが失効した。選び直してもらう。
    case stale
    /// iCloud にサインインしていない、フォルダに届かない、など。
    case unavailable
    /// シートや設定があるのに `vault.json` が無い。同期の途中かもしれないので、黙って新しい目印を作らない。
    case markerMissing
    case unsupportedVault(String)
    /// 選ばれたフォルダは、いま使っている Vault ではない。黙って移さず確かめる（§4.20）。
    case differentVault(expected: UUID, found: UUID)
    /// シートを開いたまま Vault を切り替えようとした。
    case sheetsOpen

    // 移し替え
    case lockTimeout
    /// 前に移したパッケージが見つからない。ユーザーが消したのかもしれないので、自動では戻さない（§4.20）。
    case packageMissing(UUID)
    case interrupted

    // シート
    case unknownSheet(UUID)
    /// 知らない op か、知らない形式を含むので読み取り専用（§4.18）。
    case readOnly
    /// このセッションが作っていない op。
    case foreignOp(String)
    case closed
    /// ログの一部にいま届かないので、そこまで戻れない。
    case historyUnavailable
    case missingEdition(String)

    // `_system/`
    /// 読んだ後に、ほかの書き手が変えていた。
    case conflict(String)
    case unsafePath(String)
}
