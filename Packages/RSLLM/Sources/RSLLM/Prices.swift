import Foundation
import RSFormat

/// prices.json（§4.14・§6.10）。手元で費用を見積もるための単価。
public struct Prices: Equatable, Sendable {
    /// 1 トークンあたりではなく、`per_tokens` あたりの USD
    public struct Rate: Equatable, Sendable {
        public var input, cacheWrite5m, cacheWrite1h, cacheRead, output: Double

        init(_ v: JSONValue, _ path: String) throws {
            func n(_ key: String) throws -> Double {
                guard let d = v[key]?.doubleValue, d >= 0 else {
                    throw ConfigError.invalid("prices.json", [Issue(path: "\(path).\(key)", message: "0 以上の数でなければならない")])
                }
                return d
            }
            input = try n("input"); cacheWrite5m = try n("cache_write_5m"); cacheWrite1h = try n("cache_write_1h")
            cacheRead = try n("cache_read"); output = try n("output")
        }
    }
    struct Model: Equatable, Sendable {
        var rate: Rate
        /// 入力の全体がこの長さを超えたら、別の単価になる
        var long: (over: Int, rate: Rate)?
        static func == (a: Model, b: Model) -> Bool { a.rate == b.rate && a.long?.over == b.long?.over && a.long?.rate == b.long?.rate }
    }
    private var models: [String: Model]
    private var perTokens: Double
    private var batchFactor: Double

    public init(json: JSONValue) throws {
        guard json["format"]?.stringValue == "rs-prices/1", json["currency"]?.stringValue == "USD", let entries = json["models"]?.objectValue,
            let per = json["per_tokens"]?.doubleValue, per > 0
        else { throw ConfigError.invalid("prices.json", [Issue(path: "", message: "rs-prices/1（USD）の形ではない")]) }
        perTokens = per
        batchFactor = json["batch_factor"]?.doubleValue ?? 1
        models = [:]
        for m in entries.members {
            let long = m.value["long_prompt"]
            models[m.key] = Model(
                rate: try Rate(m.value, m.key),
                long: try long.map { (over: $0["over"]?.intValue ?? 0, rate: try Rate($0, m.key + ".long_prompt")) })
        }
    }

    public init(data: Data) throws { try self.init(json: ConfigError.parse(data, "prices.json")) }

    public static let standard = try! Prices(data: Data(PackageResources.prices_json))

    /// 費用（USD）。単価の分からないモデルなら nil。黙って 0 にはしない。
    public func cost(_ usage: LLMUsage, model: String, batch: Bool = false) -> Double? {
        guard let m = models[model] else { return nil }
        let r = m.long.flatMap { usage.prompt > $0.over ? $0.rate : nil } ?? m.rate
        let sum =
            Double(usage.input) * r.input + Double(usage.cacheRead) * r.cacheRead + Double(usage.cacheWrite5m) * r.cacheWrite5m
            + Double(usage.cacheWrite1h) * r.cacheWrite1h + Double(usage.output) * r.output
        return sum / perTokens * (batch ? batchFactor : 1)
    }
}
