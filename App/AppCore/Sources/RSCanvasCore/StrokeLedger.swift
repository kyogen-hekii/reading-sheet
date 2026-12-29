import Foundation
import RSFormat

/// PencilKit のストロークの、同一性の見分けに要る部分だけ。
public struct StrokeFace: Equatable, Sendable {
    /// PKStroke の `id`（iOS 27）
    public var id: UUID
    /// `path.creationDate`（UNIX 秒）
    public var createdAt: Double
    public var seed: UInt32
    public var pointCount: Int
    public init(id: UUID, createdAt: Double, seed: UInt32, pointCount: Int) {
        self.id = id; self.createdAt = createdAt; self.seed = seed; self.pointCount = pointCount
    }
}

/// ストロークの同一性をどう判定するか（スパイク S1 の切り替え点）。
public enum StrokeIdentity: String, Sendable, CaseIterable {
    /// S1 が合格のとき: `sid` をそのまま PKStroke の `id` に入れ、`id` で突き合わせる。
    case stableID
    /// だめなときの代わり: 作成時刻・乱数の種・点の数で突き合わせる。
    case fingerprint
}

/// キャンバス 1 枚に入れたストロークの控え（§3.6「差分の検出」）。
///
/// 変化は、RSCanvas が最後に入れた内容とだけ比べる。消す操作の最中でないのに減っていたら、
/// 消去とはみなさず「描き直し」を求める。だから、割り当ての切り替えで `ink.del` が出ることは無い。
public struct StrokeLedger: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var sid: UUID
        public var face: StrokeFace
        public init(sid: UUID, face: StrokeFace) { self.sid = sid; self.face = face }
    }

    public struct Delta: Equatable, Sendable {
        /// 新しく書かれたストロークの、キャンバスの中の番号
        public var added: [Int] = []
        /// 消えたストローク。消す操作の最中にだけ入る
        public var removed: [UUID] = []
        /// 状態から描き直すこと
        public var needsRestore = false
        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && !needsRestore }
    }

    public let identity: StrokeIdentity
    public private(set) var entries: [Entry] = []

    public init(identity: StrokeIdentity = .stableID) { self.identity = identity }

    private struct Fingerprint: Hashable {
        var createdAt: UInt64
        var seed: UInt32
        var pointCount: Int
        init(_ f: StrokeFace) {
            // 保存は float64 の UNIX 秒、PencilKit は Date（2001 年からの秒）なので、往復で最後の桁がずれうる。0.1ms に丸める。
            createdAt = UInt64(max(0, (f.createdAt * 10_000).rounded())); seed = f.seed; pointCount = f.pointCount
        }
    }

    /// キャンバスの中身を入れ替えた。`sids` は入れた順。
    public mutating func reset(_ entries: [Entry]) { self.entries = entries }

    /// 自分で足した・消した分を控えに写す（op にした後に呼ぶ）。
    public mutating func add(_ entry: Entry) { entries.append(entry) }
    public mutating func remove(_ sids: Set<UUID>) { entries.removeAll { sids.contains($0.sid) } }

    /// 今のキャンバスの中身と比べる。控えは変えない。
    public func diff(_ current: [StrokeFace], isErasing: Bool) -> Delta {
        var delta = Delta()
        var matched = [Bool](repeating: false, count: entries.count)
        switch identity {
        case .stableID:
            let known = Dictionary(entries.enumerated().map { ($1.face.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (n, face) in current.enumerated() {
                if let k = known[face.id], !matched[k] { matched[k] = true } else { delta.added.append(n) }
            }
        case .fingerprint:
            // 同じ指紋のものが複数あれば、入れた順に対応させる。
            var known: [Fingerprint: [Int]] = [:]
            for (k, entry) in entries.enumerated().reversed() { known[Fingerprint(entry.face), default: []].append(k) }
            for (n, face) in current.enumerated() {
                if let k = known[Fingerprint(face)]?.popLast() { matched[k] = true } else { delta.added.append(n) }
            }
        }
        let missing = entries.indices.filter { !matched[$0] }.map { entries[$0].sid }
        if !missing.isEmpty {
            if isErasing { delta.removed = missing } else { delta.needsRestore = true }
        }
        return delta
    }
}
