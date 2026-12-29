import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 録音と、その間に書いた線の対応（§5.9 の「音声の録音とストロークの同期」）。
public struct RecordingInk: Equatable, Sendable {
    public struct Span: Equatable, Sendable {
        public var sid: UUID
        /// 録音の頭からの秒
        public var start: Double
        public var end: Double
    }
    public var recording: UUID
    /// 書いた順
    public var spans: [Span]

    /// - Returns: 録り始めた時刻が残っていないか、その間に何も書いていなければ nil
    public init?(_ object: SheetObject, strokes: [UUID], record: (UUID) -> StrokeRecord?) {
        guard object.objectKind == .audio, let t0 = object.prop("t0")?.doubleValue, let length = object.prop("dur")?.doubleValue else { return nil }
        let found = strokes.compactMap { sid -> Span? in
            guard let f = record(sid).map(InkFacts.init), f.end >= t0, f.start <= t0 + length else { return nil }
            return Span(sid: sid, start: max(0, f.start - t0), end: min(length, f.end - t0))
        }
        guard !found.isEmpty else { return nil }
        recording = object.oid
        spans = found.sorted { ($0.start, $0.sid.uuidString) < ($1.start, $1.sid.uuidString) }
    }

    /// その時刻に光らせる線。書き終えた後も、少しの間は残す（短い線が、一瞬で消えないように）。
    public func lit(at t: Double, tail: Double = 1.5) -> Set<UUID> { Set(spans.filter { $0.start <= t && t <= $0.end + tail }.map(\.sid)) }
    /// その線を書いた所から聞くときの、始める時刻。話し始めを聞き逃さないように、少し前から。
    public func time(of sid: UUID, lead: Double = 2) -> Double? { spans.first { $0.sid == sid }.map { max(0, $0.start - lead) } }
}
