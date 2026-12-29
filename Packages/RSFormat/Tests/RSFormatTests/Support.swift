import Foundation
import RSFormat

/// 再現できる乱数（SplitMix64）。
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class FakeClock: @unchecked Sendable {
    var ms: Int64
    init(_ ms: Int64 = 1_767_000_000_000) { self.ms = ms }
}

/// 試験用の書き手。1 op ごとに 1 秒進む。
final class Writer {
    var author: OpAuthor
    let clock: FakeClock
    init(_ device: String = "ipad-3fa1c2d0", session: String = "20261230T091203-k3x9", clock: FakeClock = FakeClock()) {
        self.clock = clock
        author = OpAuthor(clock: HLC(device: device, now: { clock.ms }), session: session)
    }
    func group() -> String { author.beginGroup() }
    func op(_ body: OpBody, _ grp: String? = nil, lap: Int? = 1) -> Op {
        clock.ms += 1000
        return author.op(body, grp: grp ?? author.beginGroup(), lap: lap)
    }
}

let region = "r-ch03"

func freeAnchor(_ x: Double = 0, _ y: Double = 0, rid: String = region) -> Anchor {
    Anchor(.region(rid: rid, band: .free, x: x, y: y, eid: nil))
}
func blockAnchor(_ eid: String, _ bid: String = "b1", dx: Double = 0, dy: Double = 0, rid: String = region) -> Anchor {
    Anchor(.block(rid: rid, eid: eid, bid: bid, dx: dx, dy: dy, figure: nil))
}

func inkAdd(_ sid: UUID, _ anchor: Anchor, rid: String = region, tags: [String] = []) -> OpBody {
    .inkAdd(InkAdd(sid: sid, chunk: "ink/ipad-3fa1c2d0/20261230T091203-k3x9.inkc", rid: rid, anchor: anchor, tags: tags))
}
func addObject(_ oid: UUID, _ anchor: Anchor = freeAnchor(), kind: String = "text", props: JSONObject = [:]) -> OpBody {
    .objAdd(ObjectAdd(oid: oid, kind: kind, rid: region, anchor: anchor, size: [100, 50], z: "a0", props: props))
}

func sampleStroke(_ sid: UUID = UUID(), points: Int = 5) -> StrokeRecord {
    let ramp = (0..<points).map(Float.init)
    return StrokeRecord(
        sid: sid, inkType: "pen", color: [0, 0, 0, 1], seed: 42, createdAt: 1_767_052_542.02, x: ramp, y: ramp.map { $0 / 2 },
        time: ramp.map { $0 / 128 }, width: ramp.map { _ in 2.5 }, height: ramp.map { _ in 2.5 }, opacity: ramp.map { _ in 1 },
        force: ramp.map { _ in 0.5 }, azimuth: ramp.map { _ in 0.25 }, altitude: ramp.map { _ in 1 })
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "rsformat-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func json(_ text: String) throws -> JSONValue { try JSONValue(parsing: text) }
