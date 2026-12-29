import Foundation
import RSFormat

/// レイアウトの済んだリージョン 1 つ。座標はリージョンのローカル座標（pt）。
///
/// 印刷層の組み方（RKTypeset）を知らない形にしてある。作るのはアプリ層の `SheetComposer`。
public struct RegionScene: Equatable, Sendable {
    /// 文字 1 つ（結合文字を含むひとまとまり。数式は全体で 1 つ）。
    /// `index`..<`end` は表示の文字列の中の範囲（Unicode スカラ値。NOTES-lane-b §3 の 2）。
    public struct Cell: Equatable, Sendable {
        public var index: Int
        public var end: Int
        public var x: Double
        public var width: Double
        public init(index: Int, end: Int, x: Double, width: Double) { self.index = index; self.end = end; self.x = x; self.width = width }
    }
    public struct Line: Equatable, Sendable {
        public var frame: Rect2D
        public var cells: [Cell]
        public init(frame: Rect2D, cells: [Cell]) { self.frame = frame; self.cells = cells }
    }
    public struct Block: Equatable, Sendable {
        public var bid: String
        public var kind: String
        public var parent: String?
        public var frame: Rect2D
        /// 図の枠（図を持つものだけ）
        public var figure: Rect2D?
        public var text: String
        public var lines: [Line]
        public init(bid: String, kind: String, parent: String? = nil, frame: Rect2D, figure: Rect2D? = nil, text: String = "", lines: [Line] = []) {
            self.bid = bid; self.kind = kind; self.parent = parent; self.frame = frame; self.figure = figure
            self.text = text; self.lines = lines
        }
    }
    public struct Object: Equatable, Sendable {
        public var oid: UUID
        public var kind: String
        /// 回転する前の枠
        public var frame: Rect2D
        /// 度
        public var rotation: Double
        public var z: String
        public init(oid: UUID, kind: String, frame: Rect2D, rotation: Double = 0, z: String = "a0") {
            self.oid = oid; self.kind = kind; self.frame = frame; self.rotation = rotation; self.z = z
        }
        /// 手書きが、図の中の位置（`u`・`v`・`fw`）で付くもの（§4.8 の付き先の 2）。
        public var isPicture: Bool { kind == "figure" || kind == "image" }
        /// 回転も含めた外接矩形。
        public var bounds: Rect2D {
            rotation == 0 ? frame : Affine2D.about(frame.center, .rotation(rotation * .pi / 180)).bounds(of: frame)
        }
        public func contains(_ p: Point2D) -> Bool {
            rotation == 0 ? frame.contains(p) : frame.contains(Affine2D.about(frame.center, .rotation(-rotation * .pi / 180)).apply(p))
        }
    }

    public var rid: String
    /// 現在の版。無ければ素材だけの段
    public var eid: String?
    public var width: Double
    public var height: Double
    /// 帯の枠。空の帯も高さ 0 で持つ
    public var bands: [Anchor.Band: Rect2D]
    /// 読む順。親は子より先
    public var blocks: [Block]
    /// 重なりの下から順
    public var objects: [Object]

    public init(
        rid: String, eid: String? = nil, width: Double, height: Double, bands: [Anchor.Band: Rect2D] = [:],
        blocks: [Block] = [], objects: [Object] = []
    ) {
        self.rid = rid; self.eid = eid; self.width = width; self.height = height
        self.bands = bands; self.blocks = blocks; self.objects = objects
    }

    public func block(_ bid: String) -> Block? { blocks.first { $0.bid == bid } }
    public func object(_ oid: UUID) -> Object? { objects.first { $0.oid == oid } }
    /// その点でいちばん上のオブジェクト。
    public func topObject(at p: Point2D) -> Object? { objects.last { $0.contains(p) } }
}

/// シート全体。リージョンを縦に積んだもの。
public struct SheetScene: Equatable, Sendable {
    public private(set) var regions: [RegionScene]
    /// リージョンの上端の、シートの上での y
    public private(set) var tops: [Double]
    public var width: Double
    public private(set) var height: Double
    /// リージョンの間（§4.11）
    public let gap: Double
    private var index: [String: Int]
    private var objectRegion: [UUID: Int]

    public init(regions: [RegionScene] = [], width: Double = 595, gap: Double = 24) {
        self.regions = regions; self.width = width; self.gap = gap
        tops = []; height = 0; index = [:]; objectRegion = [:]
        rebuild()
    }

    private mutating func rebuild() {
        var y = 0.0
        tops = regions.enumerated().map { n, region in
            if n > 0 { y += gap }
            defer { y += region.height }
            return y
        }
        height = y
        index = Dictionary(regions.enumerated().map { ($1.rid, $0) }, uniquingKeysWith: { first, _ in first })
        objectRegion = [:]
        for (n, region) in regions.enumerated() { for o in region.objects { objectRegion[o.oid] = n } }
    }

    /// リージョンを差し替える。下のリージョンの位置も直る。
    public mutating func replace(_ region: RegionScene) {
        if let n = index[region.rid] { regions[n] = region } else { regions.append(region) }
        rebuild()
    }

    public func position(of rid: String) -> Int? { index[rid] }
    public func region(_ rid: String) -> RegionScene? { index[rid].map { regions[$0] } }
    public func top(of rid: String) -> Double? { index[rid].map { tops[$0] } }
    public func frame(of rid: String) -> Rect2D? {
        index[rid].map { Rect2D(0, tops[$0], regions[$0].width, regions[$0].height) }
    }

    /// シートの y にあるリージョン。間の隙間は上のリージョンに、端の外はいちばん近いものに入れる。
    public func region(atY y: Double) -> RegionScene? {
        guard !regions.isEmpty else { return nil }
        // tops は昇順なので二分探索する。スクロールのたびに呼ばれる。
        var low = 0, high = regions.count
        while low < high {
            let mid = (low + high) / 2
            if tops[mid] <= y { low = mid + 1 } else { high = mid }
        }
        return regions[max(0, low - 1)]
    }

    /// シートの点を、リージョンとその中の点に直す。
    public func locate(_ p: Point2D) -> (region: RegionScene, local: Point2D)? {
        guard let region = region(atY: p.y), let top = top(of: region.rid) else { return nil }
        return (region, Point2D(p.x, p.y - top))
    }
}

extension SheetScene: FrameSource {
    public func bandOrigin(rid: String, band: Anchor.Band?) -> Point2D? {
        guard let region = region(rid) else { return nil }
        guard let band else { return .zero }
        return region.bands[band]?.origin
    }
    private func block(_ rid: String, _ eid: String, _ bid: String) -> RegionScene.Block? {
        guard let region = region(rid), region.eid == eid else { return nil }
        return region.block(bid)
    }
    public func blockFrame(rid: String, eid: String, bid: String) -> Rect2D? { block(rid, eid, bid)?.frame }
    public func figureFrame(rid: String, eid: String, bid: String) -> Rect2D? { block(rid, eid, bid)?.figure }
    public func glyphOrigin(rid: String, eid: String, bid: String, range: Range<Int>, quote: String) -> Point2D? {
        block(rid, eid, bid)?.cellOrigin(at: range.lowerBound)
    }
    public func objectFrame(oid: UUID) -> (rid: String, frame: Rect2D)? {
        guard let n = objectRegion[oid], let object = regions[n].object(oid) else { return nil }
        return (regions[n].rid, object.frame)
    }
}

extension RegionScene.Block {
    /// 番号の文字の矩形の左上。
    public func cellOrigin(at index: Int) -> Point2D? {
        for line in lines {
            if let cell = line.cells.first(where: { $0.index == index }) { return Point2D(cell.x, line.frame.y) }
        }
        return nil
    }
}

/// 点にある印刷のもの（§3.2 の PrintLayerProvider のヒットテスト）。
public struct PrintHit: Equatable, Sendable {
    public var bid: String
    /// 文字の上なら、その 1 文字の番号
    public var character: Int?
    public var isFigure: Bool
    public init(bid: String, character: Int?, isFigure: Bool) { self.bid = bid; self.character = character; self.isFigure = isFigure }
}

extension RegionScene {
    public func hitTest(_ p: Point2D) -> PrintHit? {
        // 子は親より後にあるので、最後に当たったものがいちばん内側。
        guard let block = blocks.last(where: { $0.frame.contains(p) || $0.figure?.contains(p) == true }) else { return nil }
        let cell = block.lines.first { $0.frame.contains(p) }?.cells.last { $0.x <= p.x && p.x <= $0.x + $0.width }
        return PrintHit(bid: block.bid, character: cell?.index, isFigure: block.figure?.contains(p) ?? false)
    }
}
