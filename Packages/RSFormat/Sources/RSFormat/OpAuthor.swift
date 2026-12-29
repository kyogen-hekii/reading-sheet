import Foundation

/// 1 つのセグメントに書く op に、ID・時刻・グループを振る。
///
/// 書き先を切り替えるとき（Vault ⇄ 退避箱）は、新しい `session` で作り直す（§4.20）。
public struct OpAuthor: Sendable {
    public let device: String
    public let session: String
    public let clock: HLC
    private var opNumber = 0
    private var groupNumber = 0
    private var automaticNumber = 0

    public init(clock: HLC, session: String = RSID.session()) {
        device = clock.device
        self.session = session
        self.clock = clock
    }

    /// ユーザーの 1 回の行為を始める。
    public mutating func beginGroup() -> String {
        groupNumber += 1
        return ScopedID(device: device, session: session, kind: .userGroup, number: groupNumber).string
    }

    /// アプリが自動で出す op のグループ（合流のときのアンカーの付け替えなど）。undo のスタックには積まれない。
    public mutating func beginAutomaticGroup() -> String {
        automaticNumber += 1
        return ScopedID(device: device, session: session, kind: .automaticGroup, number: automaticNumber).string
    }

    public mutating func op(_ body: OpBody, grp: String? = nil, lap: Int? = nil) -> Op {
        opNumber += 1
        var lap = lap
        // `lap.start` の `lap` は始める周回そのもの（封筒と同じキー）。
        if case .lapStart(let number, _) = body { lap = number }
        var grp = grp
        switch body {
        case .undo, .redo: grp = nil
        default: break
        }
        return Op(
            id: ScopedID(device: device, session: session, kind: .op, number: opNumber).string, hlc: clock.next(), grp: grp,
            lap: lap, body: body)
    }

    /// inkc の置き場所。`ink.add` の `chunk` に入れる。
    public var chunk: String { "ink/\(device)/\(session).inkc" }
}
