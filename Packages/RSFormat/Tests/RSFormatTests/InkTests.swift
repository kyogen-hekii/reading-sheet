import Foundation
import RSFormat
import Testing

private func hex(_ text: String) -> Data {
    var out = Data(), high: UInt8?
    for c in text.utf8 {
        let d = c <= 0x39 ? c - 0x30 : (c | 0x20) - 0x61 + 10
        if let h = high { out.append(h << 4 | d); high = nil } else { high = d }
    }
    return out
}

@Suite struct CBORTests {
    /// RFC 8949 付録 A の例
    @Test(arguments: [
        ("00", CBORValue.unsigned(0)), ("17", .unsigned(23)), ("1818", .unsigned(24)), ("1903e8", .unsigned(1000)),
        ("1a000f4240", .unsigned(1_000_000)), ("1bffffffffffffffff", .unsigned(.max)), ("20", .negative(0)),
        ("3903e7", .negative(999)), ("f90000", .float16(0)), ("f93e00", .float16(0x3E00)), ("fa47c35000", .float(100000)),
        ("fb3ff199999999999a", .double(1.1)), ("f4", .bool(false)), ("f6", .null), ("f7", .undefined), ("f0", .simple(16)),
        ("f8ff", .simple(255)), ("4401020304", .bytes(Data([1, 2, 3, 4]))), ("6449455446", .text("IETF")),
        ("62c3bc", .text("ü")), ("83010203", .array([.unsigned(1), .unsigned(2), .unsigned(3)])),
        ("a201020304", .map([.init(.unsigned(1), .unsigned(2)), .init(.unsigned(3), .unsigned(4))])),
        ("c11a514b67b0", .tagged(1, .unsigned(1_363_896_240))),
    ])
    func RFCの例が往復する(_ text: String, _ value: CBORValue) throws {
        #expect(try CBORValue(decoding: hex(text)) == value)
        #expect(value.encoded() == hex(text))
    }

    @Test func 不定長も読める() throws {
        #expect(try CBORValue(decoding: hex("5f42010243030405ff")) == .bytes(Data([1, 2, 3, 4, 5])))
        #expect(try CBORValue(decoding: hex("9f018202039f0405ffff")) == .array([.unsigned(1), .array([.unsigned(2), .unsigned(3)]), .array([.unsigned(4), .unsigned(5)])]))
        #expect(try CBORValue(decoding: hex("bf6346756ef5ff")) == .map([.init(.text("Fun"), .bool(true))]))
    }

    @Test func 巨大な長さや輪のような入力で落ちない() {
        #expect(throws: CBORError.truncated) { try CBORValue(decoding: hex("9bffffffffffffffff")) }
        #expect(throws: CBORError.truncated) { try CBORValue(decoding: hex("5b7fffffffffffffff00")) }
        #expect(throws: CBORError.self) { try CBORValue(decoding: Data(repeating: 0x81, count: 100_000)) }
        #expect(throws: CBORError.self) { try CBORValue(decoding: hex("ff")) }
        #expect(throws: CBORError.self) { try CBORValue(decoding: hex("1c")) }
    }

    #if !(os(macOS) && arch(x86_64))
    @Test func 半精度の変換は標準のFloat16と一致する() {
        for bits in UInt16.min...UInt16.max {
            let expected = Float(Float16(bitPattern: bits))
            let actual = Half.toFloat(bits)
            #expect(expected.isNaN ? actual.isNaN : actual == expected && actual.sign == expected.sign)
            if !expected.isNaN { #expect(Half.fromFloat(actual) == bits) }
        }
        var rng = SeededRandom(3)
        for _ in 0..<200_000 {
            let value = Float(bitPattern: UInt32.random(in: .min ... .max, using: &rng))
            if !value.isNaN { #expect(Half.fromFloat(value) == Float16(value).bitPattern) }
            // 半精度の範囲に収まる値と、ちょうど中間の値
            let near = Float.random(in: -70000...70000, using: &rng)
            #expect(Half.fromFloat(near) == Float16(near).bitPattern)
            let half = UInt16.random(in: 0..<0x7BFF, using: &rng)
            let middle = (Half.toFloat(half) + Half.toFloat(half + 1)) / 2
            #expect(Half.fromFloat(middle) == Float16(middle).bitPattern)
        }
    }
    #endif
}

@Suite struct InkTests {
    /// すべての属性を持つストローク
    private func fullStroke() -> StrokeRecord {
        var s = sampleStroke(points: 100)
        s.inkType = "marker"
        s.hdr = 1.5
        s.dash = InkDash([5.5, 3.25, 0, 3.25], phase: 1.75)
        s.xf = Linear2D(0.5, 0.25, -0.25, 0.5)
        s.mask = "M0 0L10 0L10 10Z"
        s.renderGroupID = UUID()
        s.renderState = [.init(.text("phase"), .double(0.1))]
        s.secondaryScale = s.width
        s.threshold = s.force
        s.lateralJitter = s.azimuth
        s.ext = [.init(.text("future"), .array([.unsigned(1), .null]))]
        s.unknown = [.init(.text("zz"), .tagged(999, .bytes(Data([1, 2])))), .init(.unsigned(7), .bool(true))]
        return s
    }

    @Test func すべての属性が往復する() throws {
        let strokes = [fullStroke(), sampleStroke(), sampleStroke(points: 0)]
        #expect(try Ink.decode(Ink.encode(strokes)) == strokes)
    }

    // MARK: 破線・点線（U-28）

    @Test(arguments: [InkDash([5.5, 5.5]), InkDash([0, 4.4]), InkDash([0.1, 0.2, 0, 0.3], phase: 0.55)])
    func 破線と点線は往復で失われない(_ dash: InkDash) throws {
        var s = sampleStroke()
        s.dash = dash
        let once = try Ink.decode(Ink.encode([s]))
        #expect(once == [s] && once[0].dash == dash)
        // 読んだものを書き直しても、バイト列まで同じ。点列は実線のときと変わらない
        #expect(try Ink.encode(once) == Ink.encode([s]))
        #expect(once[0].x == sampleStroke().x && once[0].pointCount == 5)
    }

    @Test func 実線のバイト列は_破線を足す前と変わらない() throws {
        let ink = try #require(CBORValue(decoding: Ink.encode([sampleStroke()]))["ink"]?.mapValue)
        #expect(ink.map(\.key) == [.text("t"), .text("c")])
    }

    @Test func 破線は_ink_の中の_dash_に書く() throws {
        var s = sampleStroke()
        s.dash = InkDash([5.5, 3.25], phase: 1.75)
        let dash = try #require(CBORValue(decoding: Ink.encode([s]))["ink"]?["dash"])
        #expect(dash["p"]?.arrayValue?.compactMap(\.doubleValue) == [5.5, 3.25] && dash["o"]?.doubleValue == 1.75)
        s.dash?.phase = 0
        #expect(try CBORValue(decoding: Ink.encode([s]))["ink"]?["dash"]?["o"] == nil)
    }

    /// `ink.dash` を差し替えたレコード
    private func stroke(dash: CBORValue) throws -> Data {
        var pairs = try #require(CBORValue(decoding: Ink.encode([sampleStroke()])).mapValue)
        let n = try #require(pairs.firstIndex { $0.key == .text("ink") })
        pairs[n].value = .map(try #require(pairs[n].value.mapValue) + [.init(.text("dash"), dash)])
        return CBORValue.map(pairs).encoded()
    }

    @Test func ほかの書き手が整数や倍精度で書いた破線も読める() throws {
        let data = try stroke(dash: .map([.init(.text("p"), .array([.unsigned(6), .double(2.5)])), .init(.text("o"), .unsigned(1))]))
        #expect(try Ink.decode(data).map(\.dash) == [InkDash([6, 2.5], phase: 1)])
    }

    @Test(arguments: [
        CBORValue.text("dashed"), .map([]), .map([.init(.text("p"), .array([]))]), .map([.init(.text("p"), .array([.unsigned(3)]))]),
        .map([.init(.text("p"), .array([.unsigned(3), .unsigned(0)]))]), .map([.init(.text("p"), .array([.unsigned(3), .text("x")]))]),
        .map([.init(.text("p"), .array([.negative(2), .unsigned(3)]))]), .map([.init(.text("p"), .array([.unsigned(3), .double(.nan)]))]),
    ])
    func 区切り方が壊れていても_線は実線として残る(_ dash: CBORValue) throws {
        let segment = Ink.read(try stroke(dash: dash))
        #expect(segment.issues.isEmpty && segment.strokes.count == 1 && segment.strokes[0].record.dash == nil)
    }

    @Test(arguments: [InkDash([]), InkDash([3]), InkDash([3, 0]), InkDash([-1, 3]), InkDash([3, .infinity]), InkDash([3, 3], phase: -1), InkDash([3, 3], phase: .nan)])
    func 成り立たない区切り方は書かせない(_ dash: InkDash) {
        var s = sampleStroke()
        s.dash = dash
        #expect(throws: InkError.badDash(sid: s.sid)) { try Ink.encode([s]) }
    }

    @Test func 始まりを進めると_区切りの位置が続く() {
        let dash = InkDash([4, 2], phase: 1)
        #expect(dash.advanced(by: 0) == dash && dash.advanced(by: 3).phase == 4 && dash.advanced(by: 5).phase == 0 && dash.advanced(by: 13).phase == 2)
        #expect(dash.advanced(by: -2).phase == 5 && dash.advanced(by: 13).pattern == dash.pattern)
    }

    @Test func ヘッダーと追記() throws {
        let header = InkHeader(device: "ipad-3fa1c2d0", session: "20261230T091203-k3x9", created: "2026-12-30T09:12:03+09:00")
        let a = sampleStroke(), b = sampleStroke()
        let file = try Ink.encode(header: header) + Ink.encode([a]) + Ink.encode([b])
        let segment = Ink.read(file)
        #expect(segment.header == header && segment.strokes.map(\.record) == [a, b] && segment.validLength == file.count)
        // 索引の位置から 1 本だけ読める
        let place = segment.strokes[1]
        #expect(try Ink.decodeStroke(file, at: place.offset) == b)
        #expect(try Ink.decode(file.subdata(in: place.offset..<(place.offset + place.length))) == [b])
    }

    @Test func どこで切れても書きかけのレコードだけを読み飛ばす() throws {
        let a = try Ink.encode([sampleStroke()]), b = try Ink.encode([fullStroke()])
        for cut in stride(from: 1, to: b.count, by: 11) {
            let segment = Ink.read(a + b.prefix(cut))
            #expect(segment.strokes.count == 1 && segment.hasTruncatedTail && segment.validLength == a.count && segment.issues.isEmpty)
        }
    }

    @Test func 点列の長さが合わないレコードは読まずに次へ進む() throws {
        var bad = try CBORValue(decoding: Ink.encode([sampleStroke()])).mapValue!
        bad[bad.firstIndex { $0.key == .text("n") }!].value = .unsigned(99)
        let good = sampleStroke()
        let segment = Ink.read(try CBORValue.map(bad).encoded() + Ink.encode([good]))
        #expect(segment.strokes.map(\.record) == [good] && segment.issues.count == 1)
        #expect(throws: InkError.self) { try Ink.decode(CBORValue.map(bad).encoded()) }
    }

    @Test func 知らない大版のチャンクは読まない() {
        let segment = Ink.read(CBORValue.map([.init(.text("format"), .text("rs-inkc/2"))]).encoded())
        #expect(segment.issues == [.unsupportedFormat("rs-inkc/2")])
    }

    @Test func ローカル座標でないものは書かせない() {
        var s = sampleStroke()
        s.x = s.x.map { $0 + 3 }
        #expect(throws: InkError.notLocal(sid: s.sid)) { try Ink.encode([s]) }
        s = sampleStroke()
        s.force.removeLast()
        #expect(throws: InkError.lengthMismatch(sid: s.sid, field: "f")) { try Ink.encode([s]) }
        s = sampleStroke()
        s.y[1] = .nan
        #expect(throws: InkError.notFinite(sid: s.sid, field: "y")) { try Ink.encode([s]) }
    }

    /// §4.6 の正規化の手順: `L·(P − o) + O = L·P + t`
    @Test func 正規化しても元の位置に戻る() {
        var rng = SeededRandom(5)
        for _ in 0..<200 {
            func r(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &rng) }
            let x = (0..<50).map { _ in r(-600...600) }, y = (0..<50).map { _ in r(0...3000) }
            let t = Affine2D(r(-2...2), r(-2...2), r(-2...2), r(-2...2), r(-100...600), r(0...5000))
            let local = Ink.localize(x: x, y: y, transform: t)
            #expect(local.x.min() == 0 && local.y.min() == 0)
            // アンカーを通して置き直したのと同じ計算
            let restored = Placed(rid: region, origin: local.origin, scale: 1).transform(local.xf)
            for i in 0..<50 {
                let expected = t.apply(Point2D(x[i], y[i]))
                let actual = restored.apply(Point2D(Double(local.x[i]), Double(local.y[i])))
                #expect(abs(expected.x - actual.x) < 0.005 && abs(expected.y - actual.y) < 0.005)
            }
        }
    }

    @Test func 容量は1点およそ30バイト() throws {
        let one = try Ink.encode([sampleStroke(points: 100)]).count, two = try Ink.encode([sampleStroke(points: 1100)]).count
        #expect((24...31).contains((two - one) / 1000))
    }
}
