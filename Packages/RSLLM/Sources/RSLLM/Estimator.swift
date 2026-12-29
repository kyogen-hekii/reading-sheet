import Foundation
import RSFormat

/// 送る前の見込み（§6.10）。入力は `countTokens`、出力は役割ごとの実績の平均。無ければ設計の表。
public actor Estimator {
    /// 入力（キャッシュなし）・キャッシュ読み・出力（本文＋思考）
    static let table: [String: LLMUsage] = [
        "ask": LLMUsage(input: 5_300, cacheRead: 37_000, output: 1_600),
        // 表に無いので「ask・重い」を当てた
        "ask.deep": LLMUsage(input: 10_000, cacheRead: 80_000, output: 3_500),
        "typeset": LLMUsage(input: 45_000, output: 16_000),
        "akapen": LLMUsage(input: 20_000, output: 5_000),
        "nominate": LLMUsage(input: 2_500, output: 1_200),
        "mindmap": LLMUsage(input: 20_000, output: 4_000),
        "commentary": LLMUsage(input: 8_000, output: 4_000),
        "transcribe": LLMUsage(input: 2_500, output: 500),
        "conclude": LLMUsage(input: 4_000, output: 1_000),
        "flow_edit": LLMUsage(input: 6_000, output: 1_500),
        "pattern_extract": LLMUsage(input: 78_000, output: 40_000),
    ]
    private var outputs: [String: (sum: Int, count: Int)] = [:]
    private var seen: Set<String> = []
    /// 区切りまでの接頭辞（中身のハッシュ）→ トークン数と、キャッシュが残っているはずの時刻
    private var prefixes: [String: (tokens: Int, warmUntil: Date)] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// 実績を足す。最後まで答えたものだけを平均に入れる。
    public func learn(_ exchanges: [Exchange]) {
        for e in exchanges where e.stop == "end_turn" && e.usage.output > 0 && seen.insert(e.xid).inserted {
            let o = outputs[e.role] ?? (0, 0)
            outputs[e.role] = (o.sum + e.usage.output, o.count + 1)
        }
    }

    public func output(_ role: String) -> Int {
        if let o = outputs[role] { return Int((Double(o.sum) / Double(o.count)).rounded()) }
        return (Self.table[role] ?? Self.table[String(role.prefix { $0 != "." })])?.output ?? 4_000
    }

    /// まだ要求を組み立てていないとき（チップに出す見込み額など）の概算。
    public func rough(_ role: String) -> LLMUsage {
        var u = Self.table[role] ?? Self.table[String(role.prefix { $0 != "." })] ?? LLMUsage(input: 20_000, output: 4_000)
        u.output = output(role)
        return u
    }

    /// 要求の見込み。キャッシュに書く分と読む分は、単価が 80 倍違うので分けて数える。
    func estimate(_ r: LLMRequest, count: @Sendable (LLMRequest) async throws -> Int) async throws -> LLMUsage {
        let total = try await count(r)
        var usage = LLMUsage(input: total, output: min(output(r.role), r.maxTokens))
        var warm = 0, cached = 0, ttl = CacheTTL.oneHour
        for (key, prefix, cache) in Self.breakpoints(r) {
            let tokens: Int
            if let known = prefixes[key] { tokens = known.tokens } else {
                tokens = try await count(prefix)
                prefixes[key] = (tokens, .distantPast)
            }
            if prefixes[key]!.warmUntil > now() { warm = tokens }
            cached = tokens
            ttl = cache
        }
        cached = min(cached, total)
        warm = min(warm, cached)
        usage.input = total - cached
        usage.cacheRead = warm
        if ttl == .oneHour { usage.cacheWrite1h = cached - warm } else { usage.cacheWrite5m = cached - warm }
        return usage
    }

    /// 送った後に呼ぶ。読んでも書いても、寿命はそこから数え直しになる。
    func sent(_ r: LLMRequest) {
        for (key, _, cache) in Self.breakpoints(r) {
            prefixes[key]?.warmUntil = now().addingTimeInterval(cache == .oneHour ? 3600 : 300)
        }
    }

    /// キャッシュの区切りごとの、そこまでだけの要求。モデルや全体の effort が違えば別のキャッシュになる。
    static func breakpoints(_ r: LLMRequest) -> [(key: String, prefix: LLMRequest, ttl: CacheTTL)] {
        r.system.indices.compactMap { i in
            guard let ttl = r.system[i].cache else { return nil }
            var p = r
            p.system = Array(r.system[...i])
            p.messages = [.user("。")]
            p.turnEffort = nil
            p.outputSchema = r.outputSchema
            p.maxTokens = 1
            let data = (try? JSONValue.object(AnthropicProvider.body(p)).serialized()) ?? Data()
            return (Digest.sha256Hex(data), p, ttl)
        }
    }
}
