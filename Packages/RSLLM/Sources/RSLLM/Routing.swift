import Foundation
import RSFormat

/// 1 つの役割の設定（§3.4 の `RoleConfig`）。
public struct RoleConfig: Equatable, Sendable {
    public var role: String
    public var provider: String
    public var model: String
    public var maxTokens: Int
    public var effort: String?
    public var cacheTTL: CacheTTL?
    public var tools: [String]
    /// `api`（既定）か `agent_session`（§6.2 の B）
    public var path: String?
    /// 過負荷・障害のときだけ使う予備のモデル
    public var fallbacks: [String]
}

/// routing.json（§4.14・§6.1）。モデルの名前はここにだけ書き、コードには書かない。
public struct Router: Equatable, Sendable {
    public private(set) var roles: [String: RoleConfig]

    /// 形が違えば投げる。直前の有効な設定で続けるかは、呼ぶ側が決める。
    public init(json: JSONValue) throws {
        let issues = Schema.validate(json, kind: .routing).filter { $0.severity == .error }
        guard issues.isEmpty, let entries = json["roles"]?.objectValue else { throw ConfigError.invalid("routing.json", issues) }
        func fallbacks(_ role: String) -> [String]? {
            json["fallbacks"]?[role]?.arrayValue.map { $0.compactMap(\.stringValue) }
        }
        roles = [:]
        for member in entries.members {
            // `ask.deep` に書いていない項目は、`ask` のものを使う。ツールの一覧が違うとキャッシュの接頭辞も変わるため。
            let base = member.key.split(separator: ".").first.map(String.init).flatMap { $0 == member.key ? nil : $0 }
            func value(_ key: String) -> JSONValue? {
                if let v = member.value[key], !v.isNull { return v }
                return base.flatMap { entries[$0]?[key] }.flatMap { $0.isNull ? nil : $0 }
            }
            roles[member.key] = RoleConfig(
                role: member.key, provider: value("provider")!.stringValue!, model: value("model")!.stringValue!,
                maxTokens: value("max_tokens")!.intValue!, effort: value("effort")?.stringValue,
                cacheTTL: value("cache_ttl")?.stringValue.flatMap(CacheTTL.init), tools: value("tools")?.arrayValue?.compactMap(\.stringValue) ?? [],
                path: value("path")?.stringValue, fallbacks: fallbacks(member.key) ?? base.flatMap(fallbacks) ?? [])
        }
    }

    public init(data: Data) throws { try self.init(json: ConfigError.parse(data, "routing.json")) }

    /// アプリに入っている既定（§4.14 の表）。
    public static let standard = try! Router(data: Data(PackageResources.routing_json))

    public func config(_ role: String) throws -> RoleConfig {
        guard let c = roles[role] else { throw ConfigError.unknownRole(role) }
        return c
    }
}

public enum ConfigError: Error, Equatable, Sendable {
    case unknownRole(String)
    case unknownProvider(String)
    case invalid(String, [Issue])

    static func parse(_ data: Data, _ name: String) throws -> JSONValue {
        do { return try JSONValue(parsing: data) } catch {
            throw ConfigError.invalid(name, [Issue(path: "", message: "JSON として読めない: \(error)")])
        }
    }
}
