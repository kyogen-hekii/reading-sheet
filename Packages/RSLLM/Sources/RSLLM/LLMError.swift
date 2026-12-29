import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// LLM の呼び出しの失敗。文言ではなく `kind` で振る舞いを決める。
public struct LLMError: Error, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case missingKey, invalidRequest, authentication, billing, permission, notFound, conflict, tooLarge
        /// 429。月の上限に達したものは `spendLimit`（待っても直らない）
        case rateLimited, spendLimit
        /// 500 番台と、時間切れ
        case server
        /// 529
        case overloaded
        /// 60 秒、何も届かなかった（§6.9）
        case stalled
        /// ネットワークが無い。待ち行列に入れる
        case offline
        /// 接続の失敗。ストリームが途中で切れたものも含む
        case connection
        case badResponse
        /// 安全上の理由で断られた
        case refusal
        /// 出力の上限で切れた
        case outputLimit
        /// 入力が文脈の窓を超えた
        case contextLimit
        /// 検証を 2 回とも通らなかった（§6.8）
        case invalidOutput
        /// 予算の確認が済んでいない・禁止された
        case budget
        /// 文脈の材料を集められなかった
        case context
        case cancelled
    }
    public var kind: Kind
    public var message: String
    public var status: Int?
    /// 問い合わせに使う番号（`request-id`）
    public var requestID: String?
    /// 待つように言われた秒数
    public var retryAfter: Double?
    /// サーバの指示（`x-should-retry`）。無ければ種類で決める
    public var shouldRetry: Bool?

    public init(_ kind: Kind, _ message: String, status: Int? = nil, requestID: String? = nil, retryAfter: Double? = nil, shouldRetry: Bool? = nil) {
        self.kind = kind; self.message = message; self.status = status
        self.requestID = requestID; self.retryAfter = retryAfter; self.shouldRetry = shouldRetry
    }

    /// 同じ要求をもう一度送ってよいか。
    public var isRetryable: Bool {
        switch kind {
        case .spendLimit, .offline, .cancelled: return false
        case .rateLimited, .server, .overloaded, .stalled, .connection, .conflict: return shouldRetry ?? true
        default: return shouldRetry ?? false
        }
    }

    /// 予備のモデルに替えてよいか。過負荷・混雑・障害だけ（§6.1・§6.9）。
    public var allowsFallback: Bool {
        switch kind {
        case .rateLimited, .server, .overloaded, .stalled: return true
        default: return false
        }
    }

    init(transport error: any Error) {
        if let e = error as? LLMError { self = e; return }
        if error is CancellationError { self.init(.cancelled, "取り消した"); return }
        guard let e = error as? URLError else { self.init(.connection, "通信に失敗した"); return }
        switch e.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            self.init(e.code == .networkConnectionLost ? .connection : .offline, "ネットワークにつながらない（\(e.code.rawValue)）")
        case .cancelled: self.init(.cancelled, "取り消した")
        case .timedOut: self.init(.stalled, "応答が止まった")
        default: self.init(.connection, "通信に失敗した（\(e.code.rawValue)）")
        }
    }
}
