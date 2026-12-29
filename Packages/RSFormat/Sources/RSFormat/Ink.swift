import Foundation

/// インクのチャンク `ink/<device_id>/<session_id>.inkc` の先頭の要素。
public struct InkHeader: Equatable, Sendable {
    public static let format = "rs-inkc/1"
    public var device: String
    public var session: String
    /// 作った日時（RFC 3339）。
    public var created: String
    public init(device: String, session: String, created: String) {
        self.device = device; self.session = session; self.created = created
    }
}

/// 破線・点線の区切り方（§4.6 の `ink.dash`、U-28）。無ければ実線。
///
/// 点列は元の線のまま持ち、区切るのは描くときだけにする。だから破線も 1 本の線で、`sid`・選択・undo は実線と変わらない。
/// 長さは点列と同じローカル座標の pt で、線の中心に沿って測る。拡縮（`xf`）すれば、太さと同じだけ伸び縮みする。
public struct InkDash: Equatable, Sendable {
    /// 描く長さと空ける長さを、交互に並べたもの（偶数個）。描く区間の端は丸く、太さの半分だけ外に出る。
    /// 描く長さが 0 なら、丸い点になる。
    public var pattern: [Float]
    /// 線の始まりが、繰り返しの頭からどれだけ進んだ所か。部分消去で残った後ろ側の線が、元の区切りの位置を保つために使う。
    public var phase: Float

    public init(_ pattern: [Float], phase: Float = 0) { self.pattern = pattern; self.phase = phase }

    /// 繰り返しの長さ
    public var period: Double { pattern.reduce(0) { $0 + Double($1) } }
    /// 区切れる値か。描く長さと空ける長さが対になっていて、空ける所があること。
    public var isValid: Bool {
        !pattern.isEmpty && pattern.count.isMultiple(of: 2) && pattern.allSatisfy { $0.isFinite && $0 >= 0 } && phase.isFinite && phase >= 0
            && period.isFinite && stride(from: 1, to: pattern.count, by: 2).contains { pattern[$0] > 0 }
    }
    /// 線の始まりを `length` だけ先に進めたときの区切り方。
    public func advanced(by length: Double) -> InkDash {
        guard isValid, length.isFinite else { return self }
        let rest = (Double(phase) + length).truncatingRemainder(dividingBy: period)
        return InkDash(pattern, phase: Float(rest < 0 ? rest + period : rest))
    }
}

/// ストローク 1 本の実体（§4.6）。書いた後は変えない。
///
/// 点列はストロークのローカル座標（外接矩形の左上が原点）で持つ。シートのどこにあるかは、ここには無い。
public struct StrokeRecord: Equatable, Sendable {
    public var sid: UUID
    /// `pen`・`marker` など。知らない種類の名前も、そのまま保つ。
    public var inkType: String
    /// 色 RGBA（0〜1）
    public var color: [Float]
    /// HDR 露出の上限
    public var hdr: Float?
    /// 破線・点線の区切り方。実線なら nil
    public var dash: InkDash?
    /// 書いたときのローカル変形（回転と拡縮だけ）。
    public var xf: Linear2D
    /// 部分消去などのマスク。SVG のパス文字列で、点列と同じローカル座標。
    public var mask: String?
    public var seed: UInt64
    /// `path.creationDate`（UNIX 秒）
    public var createdAt: Double
    public var contentVersion: UInt64
    public var renderGroupID: UUID?
    public var renderState: [CBORValue.Pair]?

    public var x: [Float]
    public var y: [Float]
    public var time: [Float]
    public var width: [Float]
    public var height: [Float]
    public var opacity: [Float]
    public var force: [Float]
    public var azimuth: [Float]
    public var altitude: [Float]
    public var secondaryScale: [Float]?
    public var threshold: [Float]?
    public var lateralJitter: [Float]?

    /// 将来の属性（`ext`）。読めなくても保って書き戻す。
    public var ext: [CBORValue.Pair]?
    /// 知らないキー。同じく書き戻す。
    public var unknown: [CBORValue.Pair]

    public init(
        sid: UUID, inkType: String, color: [Float], hdr: Float? = nil, dash: InkDash? = nil, xf: Linear2D = .identity, mask: String? = nil,
        seed: UInt64 = 0, createdAt: Double, contentVersion: UInt64 = 1, renderGroupID: UUID? = nil,
        renderState: [CBORValue.Pair]? = nil, x: [Float], y: [Float], time: [Float], width: [Float], height: [Float],
        opacity: [Float], force: [Float], azimuth: [Float], altitude: [Float], secondaryScale: [Float]? = nil,
        threshold: [Float]? = nil, lateralJitter: [Float]? = nil, ext: [CBORValue.Pair]? = nil,
        unknown: [CBORValue.Pair] = []
    ) {
        self.sid = sid; self.inkType = inkType; self.color = color; self.hdr = hdr; self.dash = dash; self.xf = xf.float32
        self.mask = mask; self.seed = seed; self.createdAt = createdAt; self.contentVersion = contentVersion
        self.renderGroupID = renderGroupID; self.renderState = renderState
        self.x = x; self.y = y; self.time = time; self.width = width; self.height = height
        self.opacity = opacity; self.force = force; self.azimuth = azimuth; self.altitude = altitude
        self.secondaryScale = secondaryScale; self.threshold = threshold; self.lateralJitter = lateralJitter
        self.ext = ext; self.unknown = unknown
    }

    public var pointCount: Int { x.count }

    /// 書き出す前の検査。問題があれば投げる。
    public func check() throws(InkError) {
        let columns: [(String, [Float]?)] = [
            ("y", y), ("t", time), ("w", width), ("h", height), ("op", opacity), ("f", force), ("az", azimuth),
            ("al", altitude), ("ss", secondaryScale), ("th", threshold), ("lj", lateralJitter),
        ]
        for (name, column) in columns {
            if let column, column.count != x.count { throw .lengthMismatch(sid: sid, field: name) }
        }
        guard color.count == 4 else { throw .lengthMismatch(sid: sid, field: "c") }
        guard xf.isFinite else { throw .notFinite(sid: sid, field: "xf") }
        guard dash?.isValid ?? true else { throw .badDash(sid: sid) }
        for (name, column) in [("x", x), ("y", y), ("t", time)] {
            guard column.allSatisfy(\.isFinite) else { throw .notFinite(sid: sid, field: name) }
        }
        // 原点は外接矩形の左上（§4.6）。ずれたまま書くと、アンカーの位置と二重に動く。
        if let minX = x.min(), let minY = y.min(), minX != 0 || minY != 0 { throw .notLocal(sid: sid) }
    }
}

public enum InkError: Error, Equatable, Sendable {
    /// 点ごとの配列の長さが点の数と合わない。
    case lengthMismatch(sid: UUID, field: String)
    case notFinite(sid: UUID, field: String)
    /// 点列がローカル座標になっていない（`min(x) = min(y) = 0` でない）。
    case notLocal(sid: UUID)
    /// 破線・点線の区切り方が成り立たない（`InkDash.isValid`）。
    case badDash(sid: UUID)
    /// ファイルの中のレコードが読めない。
    case damaged(offset: Int, String)
    case unsupportedFormat(String)
}

/// 点列をローカル座標に直した結果（§4.6 の正規化の手順）。
public struct LocalizedStroke: Equatable, Sendable {
    public var x: [Float]
    public var y: [Float]
    /// 保存するローカル変形 `xf = L`
    public var xf: Linear2D
    /// 点列の外接矩形の左上 `o`。`mask` のパスも、この分だけずらしてから保存する。
    public var pointsOrigin: Point2D
    /// ストロークの原点のリージョン内の座標 `O = L·o + t`。これをアンカーに直す。
    public var origin: Point2D
}

/// inkc（CBOR シーケンス）の符号化と復号。
public enum Ink {
    /// PKStroke の点列 `P` と `transform`（線形部分 L と平行移動 t）を、保存する形に分ける。
    ///
    /// 元の位置は `L·(P − o) + O = L·P + t` で戻る。
    public static func localize(x: [Double], y: [Double], transform: Affine2D) -> LocalizedStroke {
        let o = Point2D(x.min() ?? 0, y.min() ?? 0)
        return LocalizedStroke(
            x: x.map { Float($0 - o.x) }, y: y.map { Float($0 - o.y) }, xf: transform.linear.float32, pointsOrigin: o,
            origin: transform.apply(o))
    }

    // MARK: 書く

    public static func encode(header: InkHeader) -> Data {
        CBORValue.map([
            .init(.text("format"), .text(InkHeader.format)),
            .init(.text("dev"), .text(header.device)),
            .init(.text("sess"), .text(header.session)),
            .init(.text("created"), .tagged(0, .text(header.created))),
        ]).encoded()
    }

    /// レコードの並び。先頭のヘッダーは含まないので、そのままチャンクに追記できる。
    public static func encode(_ strokes: [StrokeRecord]) throws -> Data {
        var e = CBOREncoder()
        e.out.reserveCapacity(strokes.reduce(0) { $0 + 200 + $1.pointCount * 30 })
        for stroke in strokes {
            try stroke.check()
            write(stroke, to: &e)
        }
        return Data(e.out)
    }

    private static func write(_ s: StrokeRecord, to e: inout CBOREncoder) {
        let optionalCount =
            [s.mask != nil, s.renderGroupID != nil, s.renderState != nil, s.secondaryScale != nil, s.threshold != nil,
                s.lateralJitter != nil, s.ext != nil].count { $0 }
        e.head(5, UInt64(16 + optionalCount + s.unknown.count))
        e.text("sid"); e.bytes(s.sid.rsBytes)
        e.text("ink"); e.head(5, 2 + (s.hdr == nil ? 0 : 1) + (s.dash == nil ? 0 : 1))
        e.text("t"); e.text(s.inkType)
        e.text("c"); e.head(4, 4); s.color.forEach { e.float($0) }
        if let hdr = s.hdr { e.text("hdr"); e.float(hdr) }
        if let dash = s.dash {
            e.text("dash"); e.head(5, dash.phase == 0 ? 1 : 2)
            e.text("p"); e.head(4, UInt64(dash.pattern.count)); dash.pattern.forEach { e.float($0) }
            if dash.phase != 0 { e.text("o"); e.float(dash.phase) }
        }
        e.text("xf"); e.head(4, 4)
        for v in [s.xf.a, s.xf.b, s.xf.c, s.xf.d] { e.float(Float(v)) }
        if let mask = s.mask { e.text("mask"); e.text(mask) }
        e.text("seed"); e.head(0, s.seed)
        e.text("ct"); e.double(s.createdAt)
        e.text("cv"); e.head(0, s.contentVersion)
        if let id = s.renderGroupID { e.text("rg"); e.bytes(id.rsBytes) }
        if let state = s.renderState { e.text("rs"); e.value(.map(state)) }
        e.text("n"); e.head(0, UInt64(s.pointCount))
        e.text("x"); e.float32Array(s.x)
        e.text("y"); e.float32Array(s.y)
        e.text("t"); e.float32Array(s.time)
        e.text("w"); e.float16Array(s.width)
        e.text("h"); e.float16Array(s.height)
        e.text("op"); e.float16Array(s.opacity)
        e.text("f"); e.float16Array(s.force)
        e.text("az"); e.float16Array(s.azimuth)
        e.text("al"); e.float16Array(s.altitude)
        if let v = s.secondaryScale { e.text("ss"); e.float16Array(v) }
        if let v = s.threshold { e.text("th"); e.float16Array(v) }
        if let v = s.lateralJitter { e.text("lj"); e.float16Array(v) }
        if let ext = s.ext { e.text("ext"); e.value(.map(ext)) }
        for pair in s.unknown { e.value(pair.key); e.value(pair.value) }
    }

    // MARK: 読む

    /// 読む。途中のレコードが壊れていたら投げる。末尾の書きかけのレコードは読み飛ばす（§4.20）。
    public static func decode(_ data: Data) throws -> [StrokeRecord] {
        let segment = read(data)
        if let issue = segment.issues.first { throw issue }
        return segment.strokes.map(\.record)
    }

    /// 読めたレコードと、その位置（ローカルの索引に使う）、読めなかったものの一覧を返す。
    public static func read(_ data: Data) -> InkSegment {
        var segment = InkSegment()
        var offset = 0
        while offset < data.count {
            let item: CBORValue, end: Int
            do {
                (item, end) = try CBORValue.decode(data, at: offset)
            } catch .truncated {
                segment.hasTruncatedTail = true
                break
            } catch {
                // CBOR シーケンスには区切りが無いので、壊れた所から先は読めない。
                segment.issues.append(.damaged(offset: offset, "\(error)"))
                break
            }
            do {
                if let format = item["format"]?.textValue {
                    guard format == InkHeader.format else {
                        segment.issues.append(.unsupportedFormat(format))
                        break
                    }
                    segment.header = InkHeader(
                        device: item["dev"]?.textValue ?? "", session: item["sess"]?.textValue ?? "",
                        created: item["created"]?.untagged.textValue ?? "")
                } else {
                    segment.strokes.append(.init(record: try stroke(from: item), offset: offset, length: end - offset))
                }
            } catch {
                segment.issues.append(.damaged(offset: offset, error.description))
            }
            offset = end
            segment.validLength = end
        }
        return segment
    }

    /// 索引で位置が分かっているレコードを 1 つだけ読む。
    public static func decodeStroke(_ data: Data, at offset: Int = 0) throws -> StrokeRecord {
        try stroke(from: CBORValue.decode(data, at: offset).0)
    }

    private static func stroke(from item: CBORValue) throws(FieldError) -> StrokeRecord {
        guard case .map(let pairs) = item else { throw FieldError(path: "", message: "マップではない") }
        var fields: [String: CBORValue] = [:]
        var unknown: [CBORValue.Pair] = []
        for pair in pairs {
            if let key = pair.key.textValue, knownKeys.contains(key), fields[key] == nil {
                fields[key] = pair.value
            } else {
                unknown.append(pair)
            }
        }
        func need(_ key: String) throws(FieldError) -> CBORValue {
            guard let v = fields[key] else { throw FieldError(path: key, message: "必須の項目が無い") }
            return v
        }
        func wrong(_ key: String) -> FieldError { FieldError(path: key, message: "型が違う") }

        guard let sid = try need("sid").bytesValue.flatMap({ UUID(bytes: $0) }) else { throw wrong("sid") }
        let ink = try need("ink")
        guard let type = ink["t"]?.textValue else { throw wrong("ink.t") }
        guard let color = ink["c"]?.arrayValue?.compactMap(\.doubleValue), color.count == 4 else { throw wrong("ink.c") }
        guard let xf = try need("xf").arrayValue?.compactMap(\.doubleValue), xf.count == 4 else { throw wrong("xf") }
        guard let seed = try need("seed").unsignedValue else { throw wrong("seed") }
        guard let created = try need("ct").doubleValue else { throw wrong("ct") }
        guard let version = try need("cv").unsignedValue else { throw wrong("cv") }
        guard let count = try need("n").unsignedValue else { throw wrong("n") }

        func optionalColumn(_ key: String) throws(FieldError) -> [Float]? {
            guard let value = fields[key] else { return nil }
            guard let column = value.floatArray else { throw wrong(key) }
            guard UInt64(column.count) == count else {
                throw FieldError(path: key, message: "長さが点の数と合わない（\(column.count) / \(count)）")
            }
            return column
        }
        func column(_ key: String) throws(FieldError) -> [Float] {
            _ = try need(key)
            return try optionalColumn(key)!
        }
        var group: UUID?
        if let rg = fields["rg"] {
            guard let id = rg.bytesValue.flatMap({ UUID(bytes: $0) }) else { throw wrong("rg") }
            group = id
        }
        return StrokeRecord(
            sid: sid, inkType: type, color: color.map(Float.init), hdr: ink["hdr"]?.doubleValue.map(Float.init),
            dash: ink["dash"].flatMap(dash(from:)), xf: Linear2D(xf[0], xf[1], xf[2], xf[3]), mask: fields["mask"]?.textValue, seed: seed, createdAt: created,
            contentVersion: version, renderGroupID: group, renderState: fields["rs"]?.mapValue,
            x: try column("x"), y: try column("y"), time: try column("t"), width: try column("w"), height: try column("h"),
            opacity: try column("op"), force: try column("f"), azimuth: try column("az"), altitude: try column("al"),
            secondaryScale: try optionalColumn("ss"), threshold: try optionalColumn("th"),
            lateralJitter: try optionalColumn("lj"), ext: fields["ext"]?.mapValue, unknown: unknown)
    }

    /// 読めない区切り方なら nil（実線で描く）。区切り方だけが壊れたときに、線ごと見えなくしないため。
    private static func dash(from value: CBORValue) -> InkDash? {
        guard let items = value["p"]?.arrayValue else { return nil }
        let pattern = items.compactMap(\.doubleValue)
        let dash = InkDash(pattern.map(Float.init), phase: Float(value["o"]?.doubleValue ?? 0))
        return pattern.count == items.count && dash.isValid ? dash : nil
    }

    private static let knownKeys: Set<String> = [
        "sid", "ink", "xf", "mask", "seed", "ct", "cv", "rg", "rs", "n", "x", "y", "t", "w", "h", "op", "f", "az", "al",
        "ss", "th", "lj", "ext",
    ]
}

public struct InkSegment: Sendable {
    public struct Located: Sendable {
        public var record: StrokeRecord
        public var offset: Int
        public var length: Int
    }
    public var header: InkHeader?
    public var strokes: [Located] = []
    public var issues: [InkError] = []
    /// 書きかけの末尾や壊れた所を除いた長さ。
    public var validLength = 0
    public var hasTruncatedTail = false
}

// MARK: - 型付き配列（RFC 8746）

private let float16LE: UInt64 = 84
private let float32LE: UInt64 = 85

extension CBOREncoder {
    fileprivate mutating func float32Array(_ values: [Float]) {
        head(6, float32LE)
        head(2, UInt64(values.count * 4))
        #if _endian(little)
        values.withUnsafeBytes { out.append(contentsOf: $0) }
        #else
        for v in values { withUnsafeBytes(of: v.bitPattern.littleEndian) { out.append(contentsOf: $0) } }
        #endif
    }

    fileprivate mutating func float16Array(_ values: [Float]) {
        head(6, float16LE)
        head(2, UInt64(values.count * 2))
        for v in values {
            let half = Half.fromFloat(v)
            out.append(UInt8(truncatingIfNeeded: half))
            out.append(UInt8(truncatingIfNeeded: half >> 8))
        }
    }
}

extension CBORValue {
    /// 文字列のキーで引く。
    public subscript(key: String) -> CBORValue? {
        guard case .map(let pairs) = self else { return nil }
        return pairs.first { $0.key == .text(key) }?.value
    }

    var untagged: CBORValue { if case .tagged(_, let v) = self { return v } else { return self } }

    /// 型付き配列か、数の普通の配列（ほかの書き手が出すことがある）。
    fileprivate var floatArray: [Float]? {
        switch self {
        case .tagged(float32LE, .bytes(let d)):
            guard d.count % 4 == 0 else { return nil }
            return d.withUnsafeBytes { raw in
                (0..<(raw.count / 4)).map {
                    Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)))
                }
            }
        case .tagged(float16LE, .bytes(let d)):
            guard d.count % 2 == 0 else { return nil }
            return d.withUnsafeBytes { raw in
                (0..<(raw.count / 2)).map {
                    Half.toFloat(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)))
                }
            }
        case .array(let items):
            let values = items.compactMap(\.doubleValue)
            return values.count == items.count ? values.map(Float.init) : nil
        default:
            return nil
        }
    }
}
