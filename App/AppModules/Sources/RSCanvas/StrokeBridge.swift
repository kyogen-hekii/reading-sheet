import Foundation
import PencilKit
import RSCanvasCore
import RSFormat

/// PKStroke と rs-inkc/1 のレコードの変換（§4.6）。スパイク S1 で確かめる所は、ここと `StrokeIdentity` に集めてある。
public enum StrokeBridge {
    /// 書かれた線を、保存する形と、リージョンのローカル座標での原点 `O` に分ける。
    /// - Parameter stroke: 座標はリージョンのローカル座標（キャンバスの中身がそうなっている）
    public static func record(_ stroke: PKStroke, sid: UUID) -> (record: StrokeRecord, origin: Point2D) {
        let points = Array(stroke.path)
        let local = Ink.localize(x: points.map { Double($0.location.x) }, y: points.map { Double($0.location.y) }, transform: stroke.transform.core)
        let back = Point2D(-local.pointsOrigin.x, -local.pointsOrigin.y)
        // `mask` は、transform を掛ける前の座標（点列と同じ座標系）。ドキュメントの記述による。
        let mask = stroke.mask.map { SVGPath.format(SVGPath.offset(SVGPath.elements($0.cgPath), by: back)) }
        // 既定と違う列だけを書く（どの点でも同じ値なら、読むときに補える）。
        func optional(_ value: (PKStrokePoint) -> CGFloat, _ standard: Float) -> [Float]? {
            let all = points.map { Float(value($0)) }
            return all.contains { $0 != standard } ? all : nil
        }
        var state: [CBORValue.Pair]?
        if let grain = stroke.renderState?.grainOffset {
            // 点列をずらした分だけ、粒の位置もずらす。【要Mac確認 S1】: grainOffset の座標系はドキュメントに書かれていない。
            // 鉛筆などの、公開されていない描画の状態は保存できない（NOTES の「要判断」）。
            state = [.init(.text("grain"), .array([.float(Float(grain.x)), .float(Float(grain.y))]))]
        }
        let record = StrokeRecord(
            sid: sid, inkType: name(stroke.ink.inkType), color: stroke.ink.color.rgba, xf: local.xf, mask: mask, seed: UInt64(stroke.randomSeed),
            createdAt: stroke.path.creationDate.timeIntervalSince1970, contentVersion: UInt64(max(1, stroke.requiredContentVersion.rawValue)),
            renderGroupID: stroke.renderGroupID, renderState: state,
            x: local.x, y: local.y, time: points.map { Float($0.timeOffset) }, width: points.map { Float($0.size.width) }, height: points.map { Float($0.size.height) },
            opacity: points.map { Float($0.opacity) }, force: points.map { Float($0.force) }, azimuth: points.map { Float($0.azimuth) },
            altitude: points.map { Float($0.altitude) }, secondaryScale: optional({ $0.secondaryScale }, 1), threshold: optional({ $0.threshold }, 0),
            lateralJitter: optional({ $0.lateralJitter }, 0))
        return (record, local.origin)
    }

    /// 保存した線を、キャンバスに入れる形に戻す。点列はローカル座標のまま、置き場所は `transform` だけで決める。
    public static func stroke(_ r: StrokeRecord, _ placed: PlacedStroke) -> PKStroke {
        stroke(r, inkType: placed.inkType, color: placed.color, transform: placed.transform)
    }

    /// - Parameter isDashed: 破線・点線を区切って見せるか。手書きの読み取りと部分消去には、区切らない線を渡す
    public static func stroke(_ r: StrokeRecord, inkType: String? = nil, color: [Double]? = nil, transform: Affine2D, isDashed: Bool = true) -> PKStroke {
        func value(_ column: [Float]?, _ n: Int, _ standard: CGFloat) -> CGFloat { column.map { n < $0.count ? CGFloat($0[n]) : standard } ?? standard }
        let points = r.x.indices.map { n in
            PKStrokePoint(
                location: CGPoint(x: CGFloat(r.x[n]), y: CGFloat(r.y[n])), timeOffset: TimeInterval(r.time[n]),
                size: CGSize(width: CGFloat(r.width[n]), height: CGFloat(r.height[n])), opacity: CGFloat(r.opacity[n]), force: CGFloat(r.force[n]),
                azimuth: CGFloat(r.azimuth[n]), altitude: CGFloat(r.altitude[n]), secondaryScale: value(r.secondaryScale, n, 1),
                threshold: value(r.threshold, n, 0), lateralJitter: value(r.lateralJitter, n, 0))
        }
        let ink = PKInk(Self.inkType(inkType ?? r.inkType), color: color.map(UIColor.init(rgba:)) ?? UIColor(rgba: r.color.map(Double.init)))
        let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: r.createdAt))
        // iOS 27: 決まった ID を持つ PKStroke を作れる（S1 (a) の、紙の上での答え。端末での確認は残る）。
        let whole = PKStroke(ink: ink, path: path, transform: CGAffineTransform(transform), mask: mask(r), randomSeed: UInt32(truncatingIfNeeded: r.seed), id: r.sid,
                             renderGroupID: r.renderGroupID, renderState: renderState(r))
        return isDashed ? dashed(whole, r.dash) : whole
    }

    /// 部分消去で残った形。点列と同じローカル座標。
    private static func mask(_ r: StrokeRecord) -> UIBezierPath? { r.mask.flatMap(SVGPath.parse).map { UIBezierPath(cgPath: SVGPath.path($0)) } }

    // MARK: 破線・点線（U-28）

    /// 線を、破線・点線に見せる。
    ///
    /// PencilKit には線種が無いので、1 本の線のまま `mask`（iOS 14 からある、描いた結果を切り抜く窓）で、描く所だけを見せる。
    /// 点列・`id`・`renderGroupID` は変わらないので、差分の検出・選択・undo は実線と同じに動く。保存するのは `ink.dash` で、この窓は保存しない。
    /// 要Mac確認 S1 (c): 窓の内側だけが見えるか（非ゼロ規則か）、8 種のインクでの見え方、窓の付いた線が多いときの速さ。
    public static func dashed(_ stroke: PKStroke, _ dash: InkDash?) -> PKStroke {
        guard let dash else { return stroke }
        let points = Array(stroke.path)
        guard let window = InkOutline.dashMask(points.map { $0.location.core }, widths: points.map { Double(max($0.size.width, $0.size.height)) }, dash: dash)
            .map(SVGPath.path) else { return stroke }
        var out = stroke
        // 部分消去で残った形があれば、両方に入る所だけを見せる。
        out.mask = UIBezierPath(cgPath: stroke.mask.map { window.intersection($0.cgPath, using: .winding) } ?? window)
        return out
    }

    /// キャンバスの線を、区切る前に戻す。窓が付いたまま消去パスを掛けると、区切りの数だけの切れ端に分かれかねない。
    static func undashed(_ stroke: PKStroke, _ r: StrokeRecord?) -> PKStroke {
        guard let r, r.dash != nil else { return stroke }
        var out = stroke
        out.mask = mask(r)
        return out
    }

    /// 部分消去で残った線の区切り方。元の線と同じ所で区切れるように、始まりをずらす。
    static func dash(of piece: PKStroke, cutFrom whole: PKStroke, _ dash: InkDash?) -> InkDash? {
        guard let dash, let start = piece.path.first?.location.applying(piece.transform).applying(whole.transform.inverted()) else { return nil }
        return dash.advanced(by: InkOutline.length(of: whole.path.map { $0.location.core }, near: start.core))
    }

    private static func renderState(_ r: StrokeRecord) -> PKStroke.RenderState? {
        guard let pair = r.renderState?.first(where: { $0.key == .text("grain") }), case .array(let v) = pair.value, v.count == 2,
              case .float32(let x) = v[0], case .float32(let y) = v[1] else { return nil }
        return PKStroke.RenderState(grainOffset: CGPoint(x: CGFloat(Float(bitPattern: x)), y: CGFloat(Float(bitPattern: y))))
    }

    static func face(_ stroke: PKStroke) -> StrokeFace {
        StrokeFace(id: stroke.id, createdAt: stroke.path.creationDate.timeIntervalSince1970, seed: stroke.randomSeed, pointCount: stroke.path.count)
    }

    // MARK: インクの種類

    private static var kinds: [(PKInkingTool.InkType, String)] { [
        (.pen, "pen"), (.pencil, "pencil"), (.marker, "marker"), (.monoline, "monoline"), (.fountainPen, "fountainPen"), (.watercolor, "watercolor"),
        (.crayon, "crayon"), (.reed, "reed"),
    ] }
    static func name(_ t: PKInkingTool.InkType) -> String { kinds.first { $0.0 == t }?.1 ?? "pen" }
    /// 知らない種類（新しい OS で増えたもの）は、ペンで描く。保存した名前は変えない。
    static func inkType(_ name: String) -> PKInkingTool.InkType { kinds.first { $0.1 == name }?.0 ?? .pen }

    public static func tool(_ preset: PenPreset) -> PKInkingTool {
        let type = inkType(preset.ink), range = type.validWidthRange
        return PKInkingTool(type, color: UIColor(rgba: preset.color), width: min(range.upperBound, max(range.lowerBound, CGFloat(preset.width))))
    }
}
