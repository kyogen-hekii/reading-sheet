import Foundation

/// 書き込みの二層化・チェックポイント・走査の数値（DESIGN.md §4.16・§4.20）。
///
/// **どれも設計の提案値で、実測ではない。** 20 秒・5 分・1MB は S3（実機の iCloud Drive）の結果で決め直す前提で、
/// 変えるときはここだけを直す。形式には影響しない（区切りの大きさが違うセグメントが混ざっても読める）。
public struct StoreTuning: Equatable, Sendable {
    public static let second: Int64 = 1000
    public static let minute: Int64 = 60 * second
    public static let hour: Int64 = 60 * minute
    public static let day: Int64 = 24 * hour

    // 層 1（ジャーナル）
    /// 書き込みをためておく時間（ms）。P23a の「1 秒以内」は、これに fsync の時間を足して満たす。
    public var flushInterval: Int64 = 500
    /// ops か inkc がこの長さ（バイト）を超えたら、両方を区切る。【S3 で見直す】
    public var segmentLimit = 1_000_000

    // 層 2（Vault への移し替え）
    /// 最後の op からこれだけ書かなければ移す。【S3 で見直す】
    public var idleDelay: Int64 = 20 * second
    /// 休まず書き続けていても、これだけたったら移す。【S3 で見直す】
    public var continuousLimit: Int64 = 5 * minute
    /// 前の移し替えから空ける時間（裏に回るときを除く）。【S3 で見直す】
    public var minimumInterval: Int64 = 20 * second
    /// 協調ロックを待つ上限。
    public var lockTimeout: Int64 = 10 * second
    /// 失敗した後の間隔。最後の値を使い続ける。
    public var retryDelays: [Int64] = [30 * second, 1 * minute, 5 * minute]
    /// 移せないままこれだけたったら知らせる。
    public var staleWarning: Int64 = 24 * hour

    // ジャーナルの片付け
    /// 移し終えてから、ジャーナルに残しておく時間。
    public var journalRetention: Int64 = 14 * day
    /// ジャーナル全体の上限（バイト）。超えたら、移し終えたものを古い順に消す。
    public var journalCapacity = 500_000_000

    // チェックポイント
    public var checkpointSegments = 500
    public var checkpointOps = 200_000
    public var checkpointsKept = 2
    /// 端末の中のチェックポイントは、反映していない自分の op がこれだけたまるまで作り直さない。
    /// 設計に無い値（レーン E）。数千 op の再生は数十 ms で済むので、畳んで書く方が高くつく。
    public var localCheckpointOps = 2_000

    // 走査とキャッシュ
    /// 前面にいる間の走査の間隔。
    public var scanInterval: Int64 = 60 * second
    /// `launch_state.json` への書き込みをまとめる時間。
    public var launchStateDelay: Int64 = 1 * second

    /// 設計の提案値。
    public static let proposed = StoreTuning()
    public init() {}
}
