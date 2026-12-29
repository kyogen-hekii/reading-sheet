import Foundation
import RKTypeset

// 適用の記録（`applications/<device_id>.jsonl`。§7.4）と、そこから出す統計（§7.6・§7.9）。
//
// 端末ごとに追記するだけなので、2 台で使っても衝突しない。`pattern.json` の `stats` は、全端末の記録から作り直した写し。

/// 型を当てた節 1 つの結果（1 行）。
public struct Application: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case auto, explicit }
    public enum Outcome: String, Codable, Sendable { case adopted, discarded, edited }
    public var at: String, patternId: String, rev: Int
    public var sheetId: String, rid: String, eid: String, sid: String
    public var mode: Mode, outcome: Outcome, akapenCase: String?
    /// その節のこの型の部分に入った赤ペンの数。赤ペンを反映したときだけ書く。
    public var marks: Int?
    public init(at: String, pattern: PatternRef, sheetID: String, rid: String, eid: String, sid: String, mode: Mode, outcome: Outcome, akapenCase: String? = nil, marks: Int? = nil) {
        self.at = at; patternId = pattern.id; rev = pattern.rev; sheetId = sheetID; self.rid = rid; self.eid = eid; self.sid = sid
        self.mode = mode; self.outcome = outcome; self.akapenCase = akapenCase; self.marks = marks
    }
}

/// 清書 1 回に渡した型の一覧（1 行）。設計の行には「渡した回数」と周回の種類を数える材料が無いので足した。
public struct Offer: Codable, Equatable, Sendable {
    public var at: String, sheetId: String, rid: String, eid: String
    public var lap: Int, lapKind: String, mode: Application.Mode
    public var patterns: [PatternRef]
}

/// 清書 1 回（リージョン 1 つ）の結果。採用かやめるかが決まったときに記録する。
public struct TypesetResult: Sendable {
    public struct Use: Sendable {
        public var sid: String, pattern: PatternRef, isAdopted: Bool
        public init(sid: String, pattern: PatternRef, isAdopted: Bool) { self.sid = sid; self.pattern = pattern; self.isAdopted = isAdopted }
    }
    public var sheetID: String, rid: String, eid: String, lap: Int, lapKind: String
    public var mode: Application.Mode
    /// 渡した型（`PatternCatalog.revs`）。型を当てたときは、その型だけ。
    public var offered: [PatternRef]
    /// 型を当てて組まれた節。節ごとに採用できるので、節ごとに書く
    public var uses: [Use]
    public init(sheetID: String, rid: String, eid: String, lap: Int, lapKind: String, mode: Application.Mode = .auto, offered: [PatternRef], uses: [Use]) {
        self.sheetID = sheetID; self.rid = rid; self.eid = eid; self.lap = lap; self.lapKind = lapKind; self.mode = mode; self.offered = offered; self.uses = uses
    }
    /// 版から作る。
    /// - Parameter adopted: 採用した節。nil なら全部
    public init(_ doc: PrintDoc, sheetID: String, lap: Int, lapKind: String, mode: Application.Mode = .auto, offered: [PatternRef], adopted: Set<String>? = nil) {
        self.init(sheetID: sheetID, rid: doc.rid, eid: doc.eid, lap: lap, lapKind: lapKind, mode: mode, offered: offered, uses: doc.sections.compactMap { s in
            s.pattern.map { Use(sid: s.sid, pattern: $0, isAdopted: adopted?.contains(s.sid) ?? true) }
        })
    }
}

/// 全端末の記録をまとめたもの。
public struct Usage: Equatable, Sendable {
    public private(set) var offers: [Offer] = []
    public private(set) var applications: [Application] = []
    public init() {}

    /// JSON Lines を足す。壊れた行（書きかけの最後の行など）は飛ばして知らせる。
    @discardableResult
    public mutating func add(_ data: Data) -> [Issue] {
        struct Kind: Decodable { var patterns: [PatternRef]? }
        var issues: [Issue] = []
        for (n, line) in data.split(separator: UInt8(ascii: "\n")).enumerated() {
            do {
                if try PatternJSON.decode(Kind.self, line).patterns != nil { offers.append(try PatternJSON.decode(Offer.self, line)) } else {
                    applications.append(try PatternJSON.decode(Application.self, line))
                }
            } catch { issues.append(Issue(.warning, "application.line", "適用の記録の \(n + 1) 行目を読めない")) }
        }
        return issues
    }

    /// ある型が、ある版（edition）でどうなったか。
    struct Outcome { var at: String, eid: String, lapKind: String?, rev: Int, mode: Application.Mode, isUsed = false, isAdopted = false }

    /// 型ごとに、渡された版を 1 つずつ並べる。同じ版の記録が重なっていても 1 回と数える。
    func outcomes(_ id: String) -> [Outcome] {
        var out: [String: Outcome] = [:]
        for o in offers { if let p = o.patterns.first(where: { $0.id == id }) { out[o.eid] = Outcome(at: o.at, eid: o.eid, lapKind: o.lapKind, rev: p.rev, mode: o.mode) } }
        // 赤ペンの行は、元の清書の行に印の数を足すだけ。使った回数には入れない
        for a in applications where a.patternId == id && a.akapenCase == nil {
            var o = out[a.eid] ?? Outcome(at: a.at, eid: a.eid, lapKind: nil, rev: a.rev, mode: a.mode)
            o.isUsed = true
            o.isAdopted = o.isAdopted || a.outcome != .discarded
            o.at = max(o.at, a.at)
            out[a.eid] = o
        }
        return out.values.sorted { ($0.at, $0.eid) < ($1.at, $1.eid) }
    }

    public func stats(_ id: String) -> Pattern.Stats {
        let list = outcomes(id)
        var s = Pattern.Stats()
        s.offered = list.count
        s.used = list.count(where: \.isUsed)
        s.adopted = list.count(where: \.isAdopted)
        s.akapenMarks = applications.reduce(0) { $0 + ($1.patternId == id ? $1.marks ?? 0 : 0) }
        s.lastUsedAt = list.last(where: \.isUsed)?.at
        return s
    }
}

/// 効き目の指標（§7.8）。
public struct BibleMetrics: Equatable, Sendable {
    /// 清書の回数（リージョンごと）と、赤ペンの印の数
    public var typesets = 0, marks = 0
    /// 清書 1 回あたりの赤ペンの数。減っていくのが良い
    public var marksPerTypeset: Double? { typesets == 0 ? nil : Double(marks) / Double(typesets) }
    /// 型ごとの採用率（渡した回数のうち採用された割合）
    public var adoption: [String: Double] = [:]
    /// リージョン（`<sheet_id>/<rid>`）ごとの、清書し直しの回数
    public var retypesets: [String: Int] = [:]
    public init() {}
}
