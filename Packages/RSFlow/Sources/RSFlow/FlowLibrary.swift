import Foundation
import RSFormat

/// 初期在庫 WS1〜WS7（§15.5）。中身は Seeds/ の JSON で、コードには運び方を書かない。
public enum FlowSeeds {
    /// 元の JSON（番号順）。どの端末が登録しても同じバイト列になるので、同期でぶつからない。
    public static let files: [Data] = [
        Data(PackageResources.WS1_json), Data(PackageResources.WS2_json), Data(PackageResources.WS3_json),
        Data(PackageResources.WS4_json), Data(PackageResources.WS5_json), Data(PackageResources.WS6_json),
        Data(PackageResources.WS7_json),
    ]

    public static let patterns: [FlowPattern] = files.map { data in
        do { return try FlowPattern(json: JSONValue(parsing: data)) } catch { fatalError("初期在庫を読めない: \(error)") }
    }

    /// 割り当てが何も無いときに使う版。
    public static func standard(for slot: FlowSlot) -> FlowPattern? { patterns.first { $0.slot == slot && $0.status == .active } }
}

/// 読み込み済みのパターンの集まり。検証を通った版だけが入る。
public struct FlowLibrary: Sendable {
    private var revisions: [String: [Int: FlowPattern]] = [:]
    /// 使えなかったパターンと、その理由（バナーで知らせる）
    public var issues: [String: [Issue]] = [:]

    public init() {}

    /// 初期在庫だけの一覧。
    public static let seeds: FlowLibrary = {
        var library = FlowLibrary()
        for pattern in FlowSeeds.patterns { library.add(pattern) }
        return library
    }()

    public mutating func add(_ pattern: FlowPattern) { revisions[pattern.id, default: [:]][pattern.rev] = pattern }

    public func pattern(_ reference: FlowReference) -> FlowPattern? {
        revisions[reference.flow]?[reference.rev] ?? FlowSeeds.patterns.first { $0.reference == reference }
    }
    public func latest(_ id: String) -> FlowPattern? { revisions[id]?.max { $0.key < $1.key }?.value }

    /// 区分ごとの、いちばん新しい版（ID 順）。
    public func patterns(_ slot: FlowSlot? = nil) -> [FlowPattern] {
        revisions.keys.sorted().compactMap(latest).filter { slot == nil || $0.slot == slot }
    }

    /// 割り当てて動かせるか。候補は、有効にするまで使えない。知らない大版の語彙のものは読み取り専用。
    public static func isUsable(_ pattern: FlowPattern) -> Bool {
        pattern.status == .active && FlowVocab.supports(pattern.vocab)
    }
}

/// どの区分に、どのパターンのどの版を使うか（§15.4.5）。
public struct FlowResolution: Equatable, Sendable {
    public static let seedBinding = "seed"
    public var pattern: FlowReference
    /// `fb-…` か `seed`
    public var binding: String
    public var rev: FlowBinding.Revision
}

public struct FlowResolver: Sendable {
    /// 書いた時刻順
    public var bindings: [FlowRun.Stamped<FlowBinding>]
    public var library: FlowLibrary

    /// - Parameters:
    ///   - sheet: 本のシートの op に書いた割り当て（周回・本）
    ///   - system: `_system/flows/bindings/` の割り当て（期間・いつも）
    public init(sheet: [FlowRun.Stamped<FlowBinding>], system: [FlowRun.Stamped<FlowBinding>], library: FlowLibrary) {
        bindings = (sheet.filter { $0.value.belongsToSheet } + system.filter { !$0.value.belongsToSheet }).sorted { $0.stamp < $1.stamp }
        self.library = library
    }

    /// 周回 → 本 → 期間 → いつも → 初期在庫の既定。同じ範囲の中では新しいもの。
    ///
    /// 使えないパターン（止めてある・候補のまま・読めない）を指す割り当ては飛ばして、次の範囲を見る。
    public func resolve(slot: FlowSlot, lap: Int, today: String) -> FlowResolution? {
        let newestFirst: [FlowBinding] = bindings.reversed().map(\.value).filter { $0.slot == slot }
        search: for scope in 0..<4 {
            for binding in newestFirst where rank(binding.scope, lap: lap, today: today) == scope {
                if let found = resolution(of: binding) { return found }
                // 知らない大版の語彙で書かれていたら、その区分は初期在庫の既定で運ぶ（§15.4.10）。
                if let pattern = pattern(of: binding), !FlowVocab.supports(pattern.vocab) { break search }
            }
        }
        return FlowSeeds.standard(for: slot).map { seed in
            // ユーザーが初期在庫を直していれば、その最新の版を使う。
            let latest = library.latest(seed.id).flatMap { FlowLibrary.isUsable($0) ? $0 : nil } ?? seed
            return FlowResolution(pattern: latest.reference, binding: FlowResolution.seedBinding, rev: .latest)
        }
    }

    /// `extra` は、当てはまる割り当てがすべて同時に働く。
    public func extras(lap: Int, today: String) -> [FlowResolution] {
        bindings.filter { $0.value.slot == .extra && rank($0.value.scope, lap: lap, today: today) != nil }
            .compactMap { resolution(of: $0.value) }
    }

    private func pattern(of binding: FlowBinding) -> FlowPattern? {
        switch binding.rev {
        case .latest: library.latest(binding.flow)
        case .fixed(let rev): library.pattern(FlowReference(flow: binding.flow, rev: rev))
        }
    }

    private func resolution(of binding: FlowBinding) -> FlowResolution? {
        guard let pattern = pattern(of: binding), pattern.slot == binding.slot, FlowLibrary.isUsable(pattern) else { return nil }
        return FlowResolution(pattern: pattern.reference, binding: binding.id, rev: binding.rev)
    }

    private func rank(_ scope: FlowBinding.Scope, lap: Int, today: String) -> Int? {
        switch scope {
        case .lap(let n): n == lap ? 0 : nil
        case .book: 1
        case let .period(from, to): from <= today && today <= to ? 2 : nil
        case .always: 3
        }
    }
}

/// 実行の、ある時点で有効なステップと引数。パターンの版に差し込みを重ねたもの。
public struct FlowDefinition: Sendable {
    /// 差し込みを重ねた後の中身
    public var pattern: FlowPattern
    /// 差し込みで変えた引数
    public var overrides: JSONObject
    /// 止めているステップと理由
    public var suspended: [String: String]
    /// 重ねられなかった差し込みの編集（対象が無くなったものなど。運び方のシートで知らせる）
    public var inactive: [Issue]

    public init(_ base: FlowPattern, patches: [FlowPatch] = []) {
        var overlay = FlowOverlay(base)
        inactive = []
        var known = patches.isEmpty ? [] : Set(FlowValidate.errors(of: overlay).map(\.description))
        for patch in patches {
            var trial = overlay
            for (i, edit) in patch.edits.enumerated() {
                do { try trial.apply(edit) } catch {
                    inactive.append(Issue(.warning, path: "\(patch.id).edits[\(i)]", message: error.message))
                }
            }
            // 検証を通らない差し込み（Windows から足したものなど）は採用しない（§15.4.10）。
            let errors = FlowValidate.errors(of: trial)
            let added = errors.filter { !known.contains($0.description) }
            if added.isEmpty {
                overlay = trial
                known = Set(errors.map(\.description))
            } else {
                inactive += added.map { Issue(path: "\(patch.id): \($0.path)", message: $0.message) }
            }
        }
        pattern = overlay.pattern
        overrides = overlay.parameters
        suspended = FlowValidate.suspendedSteps(of: pattern)
    }

    public var steps: [FlowStep] { pattern.steps }
    public func step(_ sid: String) -> FlowStep? { pattern.step(sid) }

    /// 差し込み → 段 → パターン、の順に効かせた引数。
    public func parameters(phase: String?) -> JSONObject {
        var out = pattern.params
        for member in pattern.phases.first(where: { $0.id == phase })?.params.members ?? [] { out[member.key] = member.value }
        for member in overrides.members { out[member.key] = member.value }
        return out
    }

    /// 今の段がこのパターンに無く、ユーザーに選んでもらう必要があるか（§15.4.8）。
    public func needsPhase(_ phase: String?) -> Bool {
        !pattern.phases.isEmpty && !pattern.phases.contains { $0.id == phase }
    }

    func isLive(_ sid: String) -> Bool { step(sid)?.isEnabled == true && suspended[sid] == nil }
}
