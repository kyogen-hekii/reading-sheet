import Foundation
import RSFormat
import RSObjectsCore
import RSSpeechCore

/// 音声解説（§5.11）。声は端末で作り、章の見出し帯の印（♪）から聞く。
public struct Commentary: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var bid: String
        public var text: String
        public init(bid: String, text: String) { self.bid = bid; self.text = text }
    }
    /// 話した相手の版
    public var eid: String
    public var segments: [Segment]
    public init(eid: String, segments: [Segment]) { self.eid = eid; self.segments = segments }

    public static func isOne(_ o: SheetObject) -> Bool { o.objectKind == .audio && o.text("ak") == "commentary" }
    /// その後で版が変わったか。変わっていたら、作り直しを促す
    public static func isStale(_ o: SheetObject, now eid: String?) -> Bool { let mine = o.text("eid"); return !mine.isEmpty && mine != eid }
    public static func all(in state: SheetState, _ rid: String) -> [SheetObject] { state.objects.filter { isOne($0) && state.effectiveAnchor(ofObject: $0.oid)?.rid == rid } }

    // MARK: 声にする

    /// 読み上げに渡す形。`seq` は、何番目の区間か。
    public var speech: [SpeechSegment] {
        segments.enumerated().map { n, s in
            // ブロックが変わる所では、少し長く間を置く。
            SpeechSegment(key: .init(seq: n, idx: 0), spoken: SpeechScript.plain(s.text), pause: n + 1 < segments.count && segments[n + 1].bid != s.bid ? 0.6 : 0.3)
        }
    }
    public func ops(_ asset: AssetInfo, _ table: CueTable, rid: String, state: SheetState) -> [OpBody] {
        let cues = table.cues.compactMap { c in segments.indices.contains(c.key.seq) ? (time: c.start, bid: segments[c.key.seq].bid) : nil }
        return ObjectFactory.commentary(asset, seconds: table.duration, cues: cues, script: segments.map { Smd.escape($0.text) }.joined(separator: "\n"), rid: rid, eid: eid, replacing: Self.all(in: state, rid).map(\.oid))
    }

    /// 再生しているとき、いま話しているブロック。
    public static func block(_ o: SheetObject, at time: Double) -> String? {
        (o.prop("cues")?.arrayValue ?? []).last { ($0["t"]?.doubleValue ?? .infinity) <= time }?["bid"]?.stringValue
    }
}
