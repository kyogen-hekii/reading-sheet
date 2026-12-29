import Foundation
import RSFormat

/// budget.json（§4.14・§6.10）
public struct BudgetLimits: Equatable, Sendable {
    public enum OnExceed: String, Sendable { case confirm, deny }
    public var perAsk, perRegionJob, perSheetJob, perDay, perBook, perMonth: Double
    public var onExceed: OnExceed

    public init(json: JSONValue) throws {
        let issues = Schema.validate(json, kind: .budget).filter { $0.severity == .error }
        guard issues.isEmpty else { throw ConfigError.invalid("budget.json", issues) }
        func n(_ key: String) -> Double { json[key]!.doubleValue! }
        perAsk = n("per_ask"); perRegionJob = n("per_region_job"); perSheetJob = n("per_sheet_job")
        perDay = n("per_day"); perBook = n("per_book"); perMonth = n("per_month")
        onExceed = OnExceed(rawValue: json["on_exceed"]!.stringValue!)!
    }
    public init(data: Data) throws { try self.init(json: ConfigError.parse(data, "budget.json")) }

    public static let standard = try! BudgetLimits(data: Data(PackageResources.budget_json))

    func value(_ limit: BudgetLimit) -> Double? {
        switch limit {
        case .ask: return perAsk
        case .regionJob: return perRegionJob
        case .sheetJob: return perSheetJob
        case .day: return perDay
        case .book: return perBook
        case .month: return perMonth
        case .unpriced, .requested: return nil
        }
    }
}

public enum BudgetLimit: String, CaseIterable, Sendable {
    case ask = "per_ask"
    case regionJob = "per_region_job"
    case sheetJob = "per_sheet_job"
    case day = "per_day"
    case book = "per_book"
    case month = "per_month"
    /// 単価の分からないモデル。見込みが出せないので、黙って送らずに確かめる
    case unpriced
    /// 金額によらず確かめると決まっているもの（本の全体を送る問い。§6.4 の T4）
    case requested

    public var label: String {
        switch self {
        case .ask: return "1 回の問い"
        case .regionJob: return "1 回のジョブ"
        case .sheetJob: return "まとめた清書"
        case .day: return "1 日"
        case .book: return "この本"
        case .month: return "今月"
        case .unpriced: return "単価が分からないモデル"
        case .requested: return "送る前の確認"
        }
    }

    /// 1 回ぶんの上限のうち、その役割に当たるもの（§6.10 の表）。
    static func single(_ role: String) -> BudgetLimit {
        switch role.split(separator: ".").first {
        case "ask", "conclude", "flow_edit": return .ask
        default: return .regionJob
        }
    }
}

/// 何の一部として、どこまで確かめてから送るのか。
public struct BudgetScope: Equatable, Sendable {
    public var bookID: String?
    /// ユーザーがもう認めた上限。見込み額を見せたチップや画面から始めたときは `[.regionJob, .sheetJob]`
    /// （`shownEstimate`）。自動で始まる操作では空にする。
    public var confirmed: Set<BudgetLimit>
    /// 金額によらず確かめる
    public var alwaysConfirm: Bool
    public init(bookID: String? = nil, confirmed: Set<BudgetLimit> = [], alwaysConfirm: Bool = false) {
        self.bookID = bookID; self.confirmed = confirmed; self.alwaysConfirm = alwaysConfirm
    }
    public static let shownEstimate: Set<BudgetLimit> = [.regionJob, .sheetJob]
}

/// 上限を超えた（または確かめることになっている）理由と、見込み額。
public struct BudgetExcess: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var limit: BudgetLimit
        /// 上限（USD）
        public var allowed: Double?
        /// この分を足した見込み（USD）
        public var projected: Double?
    }
    public var estimateUSD: Double?
    public var items: [Item]
    public var limits: Set<BudgetLimit> { Set(items.map(\.limit)) }

    /// 確認の画面に出す文。
    public var message: String {
        func usd(_ v: Double) -> String { String(format: "$%.2f", v) }
        let head = estimateUSD.map { "見込み \(usd($0))。" } ?? ""
        return head + items.map { i in
            guard let a = i.allowed, let p = i.projected else { return i.limit.label }
            return "\(i.limit.label)の上限 \(usd(a)) を超えて \(usd(p)) になる"
        }.joined(separator: "、")
    }
}

public enum BudgetDecision: Equatable, Sendable {
    case allow
    case confirm(BudgetExcess)
    case deny(BudgetExcess)
}

/// 確認が済んでいない・禁止された。送ってはいない。
public struct BudgetStop: Error, Equatable, Sendable {
    public var excess: BudgetExcess
    public var isDenied: Bool
}

/// 複数のリージョンをまとめた清書の見込み（§6.10「一括の清書の判定」「途中の見直し」）。
public struct BulkEstimate: Equatable, Sendable {
    /// リージョンごとの見込み（USD）。一括（Batch）なら半額にした値を入れる
    public var estimates: [Double]
    /// 終わった分の実費（`estimates` の先頭から順に）
    public private(set) var actuals: [Double] = []
    /// ユーザーが見て始めた合計。これまでは、上限を超えていても確かめ直さない
    public var confirmedUSD: Double?
    public init(estimates: [Double], confirmedUSD: Double? = nil) { self.estimates = estimates; self.confirmedUSD = confirmedUSD }

    public mutating func finish(_ actualUSD: Double) { if actuals.count < estimates.count { actuals.append(actualUSD) } }

    /// 残りの見込み。終わった分が見込みより高く（安く）付いていれば、同じ割合で直す。
    public var remainingUSD: Double {
        let done = estimates.prefix(actuals.count).reduce(0, +), rest = estimates.dropFirst(actuals.count).reduce(0, +)
        return done > 0 ? rest * actuals.reduce(0, +) / done : rest
    }
    public var projectedUSD: Double { actuals.reduce(0, +) + remainingUSD }
}

/// 予算ガード（§6.10）。使った額と、送っている最中の取り置きを持つ。
///
/// 使った額の正本は交換ログで、起動したときに `load` で読み直す。専用のファイルは持たない。
public actor Budget {
    public struct Reservation: Hashable, Sendable {
        let id: UUID
        /// 数える日。Batch は、結果が届いた日ではなく送った日に数える
        public let day: String
        public let bookID: String?
        public let estimateUSD: Double
    }
    public enum Grant: Equatable, Sendable {
        case allowed(Reservation)
        case confirm(BudgetExcess)
        case deny(BudgetExcess)
    }

    public private(set) var limits: BudgetLimits
    public private(set) var prices: Prices
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private var days: [String: Double] = [:]
    private var books: [String: Double] = [:]
    private var seen: Set<String> = []
    private var reservations: Set<Reservation> = []

    public init(limits: BudgetLimits = .standard, prices: Prices = .standard, timeZone: TimeZone = .current, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limits = limits; self.prices = prices; self.timeZone = timeZone; self.now = now
    }

    public func configure(limits: BudgetLimits, prices: Prices) { self.limits = limits; self.prices = prices }

    /// 交換ログを読み込む。全部の本の、全部の端末のログを渡す。同じ行を 2 度渡しても 1 度しか数えない。
    /// - Parameter bookID: ログのあるシートの本（行に `book_id` が無いとき用）
    public func load(_ exchanges: [Exchange], bookID: String? = nil) {
        for e in exchanges where seen.insert(e.xid).inserted {
            if let usd = e.costUSD { add(usd, day: String(e.at.prefix(10)), bookID: e.bookID ?? bookID) }
        }
    }

    private func add(_ usd: Double, day: String, bookID: String?) {
        days[day, default: 0] += usd
        if let bookID { books[bookID, default: 0] += usd }
    }

    private var today: String { Timestamp.localDay(now(), timeZone: timeZone) }

    /// 使った額に、送っている最中の見込みを足したもの。
    public func total(_ limit: BudgetLimit, bookID: String? = nil) -> Double {
        let today = today, month = today.prefix(7)
        switch limit {
        case .day: return (days[today] ?? 0) + reservations.filter { $0.day == today }.reduce(0) { $0 + $1.estimateUSD }
        case .month:
            return days.filter { $0.key.hasPrefix(month) }.reduce(0) { $0 + $1.value }
                + reservations.filter { $0.day.hasPrefix(month) }.reduce(0) { $0 + $1.estimateUSD }
        case .book:
            guard let bookID else { return 0 }
            return (books[bookID] ?? 0) + reservations.filter { $0.bookID == bookID }.reduce(0) { $0 + $1.estimateUSD }
        case .ask, .regionJob, .sheetJob, .unpriced, .requested: return 0
        }
    }

    /// 送ってよいか（§3.4）。
    /// - Parameter estimateUSD: 見込み額。単価が分からなければ nil
    /// - Parameter spentUSD: 同じ 1 回の操作で、もう使った額（ツールの往復や、検証の後の再試行）
    public func check(_ role: String, estimateUSD: Double?, spentUSD: Double = 0, scope: BudgetScope) -> BudgetDecision {
        var items: [BudgetExcess.Item] = []
        if scope.alwaysConfirm { items.append(.init(limit: .requested)) }
        if let estimateUSD {
            func compare(_ limit: BudgetLimit, _ projected: Double) {
                let allowed = limits.value(limit)!
                // 足し算の丸めで、ちょうど上限のものを超えたと言わない
                if projected > allowed + 1e-9 { items.append(.init(limit: limit, allowed: allowed, projected: projected)) }
            }
            compare(.single(role), spentUSD + estimateUSD)
            accumulate(estimateUSD, scope.bookID, compare)
        } else {
            items.append(.init(limit: .unpriced))
        }
        return decide(items.filter { !scope.confirmed.contains($0.limit) }, estimateUSD)
    }

    /// まとめた清書を始めてよいか、続けてよいか。
    /// 始める前は 1 つずつと合計を、途中では実費で見直した合計を比べる。
    public func check(_ bulk: BulkEstimate, scope: BudgetScope) -> BudgetDecision {
        var items: [BudgetExcess.Item] = []
        func compare(_ limit: BudgetLimit, _ projected: Double, atLeast: Double = 0) {
            let allowed = max(limits.value(limit)!, atLeast)
            if projected > allowed + 1e-9 { items.append(.init(limit: limit, allowed: allowed, projected: projected)) }
        }
        if bulk.actuals.isEmpty {
            compare(.regionJob, bulk.estimates.max() ?? 0)
            compare(.sheetJob, bulk.projectedUSD)
            items.removeAll { scope.confirmed.contains($0.limit) }
        } else {
            // 途中で見込みが膨らんだときは、始めに見せた額を超えるかで決める
            compare(.sheetJob, bulk.projectedUSD, atLeast: bulk.confirmedUSD ?? 0)
        }
        accumulate(bulk.remainingUSD, scope.bookID) { limit, projected in
            if !scope.confirmed.contains(limit) { compare(limit, projected) }
        }
        return decide(items, bulk.projectedUSD)
    }

    private func accumulate(_ usd: Double, _ bookID: String?, _ compare: (BudgetLimit, Double) -> Void) {
        compare(.day, total(.day) + usd)
        if bookID != nil { compare(.book, total(.book, bookID: bookID) + usd) }
        compare(.month, total(.month) + usd)
    }

    private func decide(_ items: [BudgetExcess.Item], _ estimate: Double?) -> BudgetDecision {
        guard !items.isEmpty else { return .allow }
        let excess = BudgetExcess(estimateUSD: estimate, items: items)
        // `deny` が効くのは上限を超えたとき。確かめるだけのものは止めない
        return limits.onExceed == .deny && items.contains { $0.allowed != nil } ? .deny(excess) : .confirm(excess)
    }

    /// 確かめて、通れば見込み額を取り置く。確かめと取り置きの間に、ほかの要求は割り込まない。
    public func reserve(_ role: String, estimateUSD: Double?, spentUSD: Double = 0, scope: BudgetScope) -> Grant {
        switch check(role, estimateUSD: estimateUSD, spentUSD: spentUSD, scope: scope) {
        case .confirm(let e): return .confirm(e)
        case .deny(let e): return .deny(e)
        case .allow: return .allowed(hold(estimateUSD ?? 0, bookID: scope.bookID))
        }
    }

    /// 確かめずに取り置く（前の起動で送った Batch を、記録から戻すとき）。
    @discardableResult
    public func hold(_ usd: Double, bookID: String?, day: String? = nil) -> Reservation {
        let r = Reservation(id: UUID(), day: day ?? today, bookID: bookID, estimateUSD: usd)
        reservations.insert(r)
        return r
    }

    /// 取り置きを実費に置き換える（nil なら、使わなかったものとして戻す）。
    public func settle(_ r: Reservation, usd: Double?) {
        guard reservations.remove(r) != nil else { return }
        if let usd { add(usd, day: r.day, bookID: r.bookID) }
    }

    /// 実費を計算して足す（§3.4）。単価の分からないモデルなら nil。
    @discardableResult
    public func record(_ usage: LLMUsage, model: String, role: String, bookID: String?, batch: Bool = false) -> Double? {
        let usd = prices.cost(usage, model: model, batch: batch)
        if let usd { add(usd, day: today, bookID: bookID) }
        return usd
    }

    /// `load` で同じ行を読んでも、2 度数えないようにする。
    func markCounted(_ xid: String) { seen.insert(xid) }
}

extension Budget {
    /// 続けて送るものを、合計で確かめる。始めてはいけなければ `BudgetStop` を投げる。
    /// - Parameter estimates: 1 つずつの見込み（USD）。単価が分からなければ nil
    /// - Returns: 1 つずつ送るときに使う範囲。合計で見たので、1 つごとの上限はもう確かめない
    public func begin(_ estimates: [Double?], scope: BudgetScope) throws -> BudgetScope {
        let known = estimates.compactMap { $0 }
        if known.count < estimates.count, !scope.confirmed.contains(.unpriced) { throw BudgetStop(excess: BudgetExcess(estimateUSD: nil, items: [.init(limit: .unpriced)]), isDenied: false) }
        switch check(BulkEstimate(estimates: known), scope: scope) {
        case .allow: break
        case .confirm(let e): throw BudgetStop(excess: e, isDenied: false)
        case .deny(let e): throw BudgetStop(excess: e, isDenied: true)
        }
        var scope = scope
        scope.confirmed.formUnion(BudgetScope.shownEstimate)
        return scope
    }
}
