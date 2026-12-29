import Foundation
import RSFormat

/// 交換ログの 1 行（§4.14）。答えの本文も API キーも持たない。
public struct Exchange: Equatable, Sendable {
    public struct Latency: Equatable, Sendable {
        public var sttFinal: Int?
        /// 送信から最初の本文まで
        public var ttft: Int?
        public var total: Int
        public init(sttFinal: Int? = nil, ttft: Int? = nil, total: Int) { self.sttFinal = sttFinal; self.ttft = ttft; self.total = total }
    }
    /// 送ったものの要約
    public struct Request: Equatable, Sendable {
        public var target: [String]
        public var ctx: [String]
        /// 送った画像の `sha256:…`
        public var images: [String]
        public var q: String?
        public var tiers: [String]
        public init(target: [String] = [], ctx: [String] = [], images: [String] = [], q: String? = nil, tiers: [String] = []) {
            self.target = target; self.ctx = ctx; self.images = images; self.q = q; self.tiers = tiers
        }
    }
    public var xid: String
    public var role: String
    public var model: String
    /// `ask@3`
    public var prompt: String?
    /// 送った時刻（日・月の集計はこの日付で行う）
    public var at: String
    public var bookID: String?
    public var request: Request
    /// 停止理由。失敗したものは `error:<種類>`
    public var stop: String
    public var oid: String?
    public var chars: Int
    public var usage: LLMUsage
    /// 単価の分からないモデルなら nil
    public var costUSD: Double?
    public var isBatch: Bool
    public var latency: Latency

    public init(
        xid: String, role: String, model: String, prompt: String?, at: String, bookID: String?, request: Request, stop: String, oid: String? = nil,
        chars: Int, usage: LLMUsage, costUSD: Double?, isBatch: Bool = false, latency: Latency
    ) {
        self.xid = xid; self.role = role; self.model = model; self.prompt = prompt; self.at = at; self.bookID = bookID; self.request = request
        self.stop = stop; self.oid = oid; self.chars = chars; self.usage = usage; self.costUSD = costUSD; self.isBatch = isBatch; self.latency = latency
    }

    public static func newID() -> String { "x-" + RSID.random(8) }

    public var json: JSONValue {
        var req: JSONObject = ["target": JSONValue(strings: request.target), "ctx": JSONValue(strings: request.ctx), "images": JSONValue(strings: request.images)]
        req.put("q", request.q.map(JSONValue.string))
        req["tiers"] = JSONValue(strings: request.tiers)
        var res: JSONObject = ["stop": .string(stop)]
        res.put("oid", oid.map(JSONValue.string))
        res["chars"] = JSONValue(chars)
        var use: JSONObject = [
            "input": JSONValue(usage.input), "cache_read": JSONValue(usage.cacheRead), "cache_write": JSONValue(usage.cacheWrite),
            "output": JSONValue(usage.output),
        ]
        // 5 分と 1 時間では単価が違うので、5 分の分があるときだけ内訳を足す
        if usage.cacheWrite5m > 0 { use["cache_write_5m"] = JSONValue(usage.cacheWrite5m) }
        var ms = JSONObject()
        ms.put("stt_final", latency.sttFinal.map { JSONValue($0) })
        ms.put("ttft", latency.ttft.map { JSONValue($0) })
        ms["total"] = JSONValue(latency.total)

        var o: JSONObject = ["xid": .string(xid), "role": .string(role), "model": .string(model)]
        o.put("prompt", prompt.map(JSONValue.string))
        o["at"] = .string(at)
        o.put("book_id", bookID.map(JSONValue.string))
        o["req"] = .object(req)
        o["res"] = .object(res)
        o["usage"] = .object(use)
        o["cost_usd"] = costUSD.map { .double(($0 * 1e6).rounded() / 1e6) } ?? .null
        if isBatch { o["batch"] = true }
        o["latency_ms"] = .object(ms)
        return .object(o)
    }

    public init(json v: JSONValue) throws(FieldError) {
        var r = try FieldReader(v)
        xid = try r.string("xid")
        role = try r.string("role")
        model = try r.string("model")
        prompt = try r.optionalString("prompt")
        at = try r.string("at")
        guard Timestamp.parse(at) != nil else { throw FieldError(path: "at", message: "日時の形ではない: \(at)") }
        bookID = try r.optionalString("book_id")
        var req = FieldReader(r.optional("req")?.objectValue ?? JSONObject(), at: "req")
        request = Request(
            target: try req.strings("target"), ctx: try req.strings("ctx"), images: try req.strings("images"), q: try req.optionalString("q"),
            tiers: try req.strings("tiers"))
        let res = r.optional("res"), use = r.optional("usage"), ms = r.optional("latency_ms")
        stop = res?["stop"]?.stringValue ?? ""
        oid = res?["oid"]?.stringValue
        chars = res?["chars"]?.intValue ?? 0
        let five = use?["cache_write_5m"]?.intValue ?? 0
        usage = LLMUsage(
            input: use?["input"]?.intValue ?? 0, cacheRead: use?["cache_read"]?.intValue ?? 0, cacheWrite5m: five,
            cacheWrite1h: max(0, (use?["cache_write"]?.intValue ?? 0) - five), output: use?["output"]?.intValue ?? 0)
        costUSD = r.optional("cost_usd")?.doubleValue
        isBatch = r.optional("batch")?.boolValue ?? false
        latency = Latency(sttFinal: ms?["stt_final"]?.intValue, ttft: ms?["ttft"]?.intValue, total: ms?["total"]?.intValue ?? 0)
    }

    /// 1 ファイルを読む。読めない行（書きかけの最後の行など）は飛ばして数を返す。
    public static func readLines(_ data: Data) -> (exchanges: [Exchange], skipped: Int) {
        var out: [Exchange] = [], skipped = 0
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            if let v = try? JSONValue(parsing: Data(line)), let e = try? Exchange(json: v) { out.append(e) } else { skipped += 1 }
        }
        return (out, skipped)
    }

    func line() throws -> Data { try json.serialized() + Data([0x0A]) }
}

/// 交換ログの書き先。アプリでは、開いているシートの `llm/<device_id>/<session_id>.jsonl` に追記する。
public protocol ExchangeSink: Sendable {
    func append(_ exchange: Exchange) async throws
}
