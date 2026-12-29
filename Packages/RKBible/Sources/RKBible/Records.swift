import Foundation
import RKTypeset
import enum RSFormat.JSONValue

/// 赤ペン 1 回の記録（`cases/<case_id>/case.json`。§7.8）。
public struct AkapenCase: Codable, Equatable, Sendable {
    /// 実際に効いた直し 1 つ。型かブロックの種類ごとに、同じ直しが何度あったかを数える
    public struct Fix: Codable, Equatable, Sendable {
        public var markId: String, `as`: AkapenFix
        /// 直した所のブロックの種類（`fig`、`cases.items` など）
        public var kind: String
        public var pattern: PatternRef?
    }
    public var format: String
    public var id: String, at: String
    public var sheetId: String, bookId: String, rid: String
    public var beforeEid: String, afterEid: String, lap: Int, lapKind: String
    public var marks: [AkapenMark], voice: String?
    public var interpretations: [AkapenInterpretation]
    /// 確度の低い解釈への答え
    public var answers: [String: Bool]
    public var patch: [AkapenOp]
    public var fixes: [Fix]
    /// このケースから出た提案
    public var proposals: [String]
    /// 交換ログの id
    public var xid: String
    public static let formatID = "rs-akapen-case/1"
}

/// 改訂の提案（`proposals/<proposal_id>.json`。§7.8）。
public struct Proposal: Codable, Equatable, Sendable {
    public enum Target: String, Codable, CaseIterable, Sendable { case pattern, skill, marks }
    public enum Status: String, Codable, Sendable { case open, approved, rejected }
    /// 赤ペンのジョブか、採用率の集計（§7.9）か、アプリの中での手の編集か
    public enum Source: String, Codable, Sendable { case akapen, adoption, user }
    public struct Change: Codable, Equatable, Sendable {
        public enum Field: String, Codable, Sendable {
            case name, description, signals, lapKinds = "lap_kinds", skeleton, status
            /// スキルの「学んだ規則」に足す
            case rule
            /// スキルの本文を手で直した記録
            case text
            /// 印の意味
            case meaning
            /// 赤ペンのジョブが出してよいもの
            static let proposable: [Field] = [.name, .description, .signals, .lapKinds, .skeleton, .rule, .meaning]
        }
        public var field: Field
        /// 新しい値
        public var texts: [String]
        /// 骨格への差分（番号を振った骨格に当てる）
        public var patch: [AkapenOp]
        public init(_ field: Field, texts: [String] = [], patch: [AkapenOp] = []) { self.field = field; self.texts = texts; self.patch = patch }
    }

    public var format: String
    public var id: String, at: String, source: Source
    public var target: Target, targetId: String
    /// 提案のもとにした型の版
    public var baseRev: Int?
    public var change: Change
    public var reason: String
    public var evidence: [String]
    public var status: Status
    public var decidedAt: String?
    public static let formatID = "rs-proposal/1"
}
