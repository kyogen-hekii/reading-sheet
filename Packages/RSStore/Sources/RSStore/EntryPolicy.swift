import Foundation

/// 起動したときに開く所。
public struct LaunchTarget: Equatable, Sendable {
    public var sheet: SheetRef
    public var region: String?
    /// 前に見ていた場所。nil ならリージョンの頭
    public var viewport: Viewport?
    /// 道具の状態（`LaunchState.tool`）
    public var tool: String?
    public init(sheet: SheetRef, region: String? = nil, viewport: Viewport? = nil, tool: String? = nil) {
        self.sheet = sheet; self.region = region; self.viewport = viewport; self.tool = tool
    }
}

/// 継ぎ目の 1 つ（§3.2）: 起動時に何を開くか。シートをいつ、どこに作るか。
///
/// コアは本を知らない。読書パックでは RKSheet の `ReadingEntry` が実装する。
public protocol EntryPolicy: Sendable {
    /// 開くものが無ければ nil（「本がまだ届いていません」）。起動の最初に呼ぶので、端末の中だけを見てすぐ返すこと。
    func launchTarget() -> LaunchTarget?
    /// 届いたもののシートを用意する。何度呼んでも同じシートを返す。裏から呼ぶ。
    func onDelivery(_ delivery: DeliveryNotice) throws -> SheetRef
}
