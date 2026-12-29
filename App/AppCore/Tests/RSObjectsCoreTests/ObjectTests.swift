import Foundation
import RSCanvasCore
import RSFormat
import Testing

@testable import RSObjectsCore

/// 1 文字 10pt、1 行 14pt で折り返すだけの組版。
private struct Mono: TextLayouting {
    func layout(smd: String, width: Double, style: TextStyle, paint: Paint) -> LaidText {
        let plain = smd.replacingOccurrences(of: "\\", with: ""), n = plain.count, per = max(1, Int(width / 10)), rows = max(1, (n + per - 1) / per)
        return LaidText(width: Double(min(n, per)) * 10, height: Double(rows) * 14,
                        items: [.glyphs(GlyphSpan(text: plain, origin: Point2D(0, 11), width: Double(min(n, per)) * 10, size: 10, paint: paint))])
    }
}
private let art = ObjectArt(text: Mono())
private func region(_ eid: String? = "e1", objects: [RegionScene.Object] = []) -> RegionScene {
    RegionScene(rid: "r-ch01", eid: eid, width: 595, height: 600,
                bands: [.head: Rect2D(0, 0, 595, 20), .picks: Rect2D(0, 200, 595, 50), .margin: Rect2D(0, 250, 595, 0), .free: Rect2D(0, 250, 595, 350)],
                blocks: eid == nil ? [] : [
                    .init(bid: "b1", kind: "p", frame: Rect2D(28, 20, 539, 40)), .init(bid: "b2", kind: "cases", frame: Rect2D(28, 70, 539, 80)),
                    .init(bid: "b2a", kind: "cases.items", parent: "b2", frame: Rect2D(28, 70, 539, 40)),
                ], objects: objects)
}
/// op を実際に再生して、できたオブジェクトを返す。
private func replay(_ bodies: [OpBody]) -> SheetState {
    var author = OpAuthor(clock: HLC(device: "ipad-00000001"))
    let grp = author.beginGroup()
    return Replay.apply(SheetState(), bodies.map { author.op($0, grp: grp, lap: 1) })
}
private func asset(_ w: Double, _ h: Double, _ source: String? = nil) -> AssetInfo {
    AssetInfo(sha256: String(repeating: "a", count: 64), ext: "png", bytes: 10, source: source, pixelWidth: w, pixelHeight: h)
}

@Suite struct オブジェクトの描き方 {
    @Test(arguments: ObjectKind.allCases) func どの種類も_記録して読み戻して描ける(_ kind: ObjectKind) throws {
        let props: JSONObject = switch kind {
        case .text: ["smd": "覚え書き", "style": "note"]
        case .qa: ["q": ["text": "これなんだっけ"], "a": ["state": "done", "smd": "蒸気圧です"]]
        case .concl: ["smd": "蒸気圧は温度だけで決まる", "state": "ghost"]
        case .pick: ["pk": "term", "text": "蒸気圧"]
        case .mindmap: ["nodes": [["nid": "a", "label": "本"], ["nid": "b", "label": "章"]], "edges": [["a", "b"]]]
        case .link: ["to": "https://example.com", "label": "参考"]
        case .audio: ["ak": "commentary", "dur": 75.2]
        case .fill: ["path": "M0 0L10 10Z", "color": [1, 0, 0, 0.3]]
        default: [:]
        }
        let add = ObjectAdd(oid: UUID(), kind: kind.rawValue, rid: "r", anchor: Anchor(.region(rid: "r", band: .free, x: 0, y: 0, eid: nil)), size: [120, 60], z: "a0", props: props)
        let state = replay([.objAdd(add)])
        let piece = art.draw(try #require(state.object(add.oid)), width: 539)
        #expect(piece.width > 0 && piece.height > 0)
        #expect(!(piece.planes.under + piece.planes.glyph + piece.planes.overlay).isEmpty)
        // テープは最前面にだけ、手書きを隠さないものは最前面に出さない（§3.6）
        #expect(piece.planes.overlay.isEmpty == (kind != .tape))
    }

    @Test func 問答カードの押す所は状態で変わる() throws {
        func spots(_ state: String) throws -> [Hotspot.Action] {
            let ops = replay([.objAdd(ObjectAdd(oid: UUID(), kind: "qa", rid: "r", anchor: Anchor(.region(rid: "r", band: .picks, x: 0, y: 0, eid: nil)), size: [539, 0], z: "a0",
                                                props: ["q": ["text": "問い"], "a": ["state": .string(state), "smd": "答え"]]))])
            return art.draw(try #require(ops.objects.first), width: 539).hotspots.map(\.action)
        }
        #expect(try spots("done") == [.speak, .retry, .more] && spots("queued") == [.send, .cancel] && spots("streaming") == [.cancel] && spots("error") == [.send, .cancel])
    }
    @Test func 書き出しでは押す印を描かない() throws {
        let state = replay([.objAdd(ObjectAdd(oid: UUID(), kind: "qa", rid: "r", anchor: Anchor(.region(rid: "r", band: .picks, x: 0, y: 0, eid: nil)), size: [539, 0], z: "a0", props: ["q": ["text": "問い"], "a": ["state": "done", "smd": "答え"]]))])
        let piece = ObjectArt(text: Mono(), showsControls: false, showsCost: false).draw(try #require(state.objects.first), width: 539)
        #expect(piece.hotspots.isEmpty)
        #expect(!piece.planes.glyph.contains { if case .glyphs(let g) = $0 { g.text == "▶" } else { false } })
    }
    @Test func 隣り合う印は_近い方が押される() {
        let spots = [Hotspot(frame: Rect2D(0, 0, 10, 10), action: .speak), Hotspot(frame: Rect2D(24, 0, 10, 10), action: .retry)]
        #expect(Hotspot.hit(spots, at: Point2D(14, 5), scale: 1)?.action == .speak && Hotspot.hit(spots, at: Point2D(20, 5), scale: 1)?.action == .retry)
        #expect(Hotspot.hit(spots, at: Point2D(5, 60), scale: 1) == nil)
    }
    @Test func 問いの文の記号は_そのまま出る() { #expect(Smd.escape("[[box:x]] $a$") == "\\[\\[box:x]] \\$a\\$") }
}

@Suite struct マインドマップ {
    private func map(_ edges: [[String]], _ ids: String) -> Mindmap {
        Mindmap(["nodes": .array(ids.map { ["nid": .string(String($0)), "label": .string(String($0))] }), "edges": .array(edges.map { JSONValue(strings: $0) })])
    }
    @Test func 親は子の真ん中で_枠は重ならない() throws {
        let p = map([["a", "b"], ["a", "c"], ["b", "d"], ["b", "e"], ["c", "f"]], "abcdef").place { _ in (40, 14) }
        let f = p.frames
        #expect(f.count == 6 && f["b"]!.x == 66 && f["d"]!.x == 132)
        #expect(f["b"]!.center.y == (f["d"]!.center.y + f["e"]!.center.y) / 2)
        let boxes = Array(f.values)
        for i in boxes.indices { for j in boxes.indices where j > i { #expect(!boxes[i].insetBy(0.5).intersects(boxes[j].insetBy(0.5))) } }
        #expect(p.links.count == 5)
    }
    @Test func 輪や行き先の無い線でも止まる() {
        #expect(map([["a", "b"], ["b", "a"], ["b", "b"], ["b", "zz"]], "ab").place { _ in (10, 10) }.frames.count == 2)
        #expect(map([], "").place { _ in (10, 10) }.width == 0)
    }
}

@Suite struct オブジェクトを作る {
    @Test func 貼った画像は_点を中心に_紙の中に収まる() throws {
        let state = replay(ObjectFactory.image(asset(2000, 1000), at: Point2D(560, 400), in: region(nil), origin: "paste"))
        let o = try #require(state.objects.first)
        #expect(o.kind == "image" && state.assets.count == 1 && o.size[0] == 2 * o.size[1] && o.size[0] <= 539 * 0.6 + 0.001)
        let placed = try #require(Placement.resolve(o.anchors[0].anchor, SheetScene(regions: [region(nil)])))
        #expect(placed.origin.x + o.size[0] <= 595 && abs(placed.origin.y + o.size[1] / 2 - 400) < 1e-9)
        // 本の図は出典を持つ
        #expect(try #require(replay(ObjectFactory.image(asset(100, 100, "kocr://b/fig/f1"), at: .zero, in: region(nil), origin: "")).objects.first).kind == "figure")
    }
    @Test func 重なり順は上へ積まれる() {
        var objects: [RegionScene.Object] = []
        for _ in 0..<50 { objects.append(.init(oid: UUID(), kind: "image", frame: Rect2D(0, 0, 1, 1), z: ObjectFactory.topZ(objects))) }
        #expect(zip(objects, objects.dropFirst()).allSatisfy { ObjectFactory.utf8Less($0.z, $1.z) })
        #expect(ObjectFactory.utf8Less(ObjectFactory.bottomZ(objects), objects[0].z))
    }
    @Test func 空いている所に置く() {
        let busy = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(0, 300, 595, 100))
        let spot = ObjectFactory.freeSpot(width: 100, height: 80, near: Point2D(300, 350), in: region(nil, objects: [busy]))
        #expect(!spot.intersects(busy.frame.insetBy(1)))
    }
    @Test func 切り抜きを重ねると_元の画像の範囲になる() throws {
        let state = replay(ObjectFactory.image(asset(400, 400), at: Point2D(200, 400), in: region(nil), origin: "paste"))
        let o = try #require(state.objects.first), frame = Rect2D(100, 300, 200, 200)
        guard case .objSet(_, let set)? = ObjectFactory.crop(o, frame: frame, to: Rect2D(0.5, 0, 0.5, 0.5), in: region(nil)) else { Issue.record(); return }
        #expect(set["props.crop"]?.arrayValue?.compactMap(\.doubleValue) == [0.5, 0, 0.5, 0.5] && set["size"]?.arrayValue?.compactMap(\.doubleValue) == [100, 100])
        var cropped = o; cropped.props["crop"] = set["props.crop"]
        guard case .objSet(_, let again)? = ObjectFactory.crop(cropped, frame: frame, to: Rect2D(0, 0.5, 1, 0.5), in: region(nil)) else { Issue.record(); return }
        #expect(again["props.crop"]?.arrayValue?.compactMap(\.doubleValue) == [0.5, 0.25, 0.5, 0.25])
        #expect(ObjectFactory.crop(o, frame: frame, to: Rect2D(0.2, 0.2, 0.001, 0.5), in: region(nil)) == nil)
    }
    @Test func 余白は版のあるリージョンにだけ開ける() {
        #expect(ObjectFactory.openSpace(after: "b1", in: region(nil)) == nil)
        guard case .edInsert(let e)? = ObjectFactory.openSpace(after: "b1", in: region()) else { Issue.record(); return }
        #expect(e.kind == "space" && e.height == 48 && e.eid == "e1" && e.after == "b1")
    }
}

@Suite struct 問いのカードの場所 {
    private func place(_ targets: [AskCard.Target], _ region: RegionScene) -> (ObjectAdd?, EditionInsert?) {
        var add: ObjectAdd?, insert: EditionInsert?
        for op in AskCard.begin(question: "何？", engine: "test", confidence: 0.9, targets: targets, thread: "th-1", sheetID: "s", in: region) {
            if case .objAdd(let a) = op { add = a }
            if case .edInsert(let e) = op { insert = e }
        }
        return (add, insert)
    }
    @Test func ブロックの直後_要素なら親の直後() {
        #expect(place([.block(rid: "r-ch01", bid: "b1", uri: "u")], region()).1?.after == "b1")
        let (add, insert) = place([.block(rid: "r-ch01", bid: "b2a", uri: "u")], region())
        #expect(insert?.after == "b2" && insert?.ref == add?.oid && insert?.kind == "qa")
    }
    @Test func 対象なしは流れの末尾_版が無ければ拾い帯() {
        #expect(place([], region()).1?.after == "b2")
        let (add, insert) = place([], region(nil))
        #expect(insert == nil && add?.anchor.target == .region(rid: "r-ch01", band: .picks, x: 0, y: 0, eid: nil))
        #expect(place([.block(rid: "r-ch01", bid: "b1", uri: "u")], region(nil)).1 == nil)
    }
    @Test func 自由に置いたものには_その下() throws {
        let image = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(50, 300, 100, 100))
        let r = region(objects: [image]), add = try #require(place([.object(rid: r.rid, oid: image.oid)], r).0)
        #expect(Placement.resolve(add.anchor, SheetScene(regions: [r]))?.origin == Point2D(28, 406))
    }
    @Test func 予算の確認待ちは_ファイルには待ちとして書く() {
        guard case .objSet(_, let set) = AskCard.set(UUID(), state: .confirm) else { return }
        #expect(set["props.a.state"] == "queued")
    }
}
