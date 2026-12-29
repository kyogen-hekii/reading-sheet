import Foundation

/// ハイブリッド論理時刻の値。
///
/// 文字列の形は `2026-12-30T00:15:41.212Z~0003~ipad-3fa1c2d0`（§4.5）。
/// 桁が固定なので、文字列の辞書順と、この型の大小は一致する。
public struct HLCTime: Hashable, Sendable {
    /// UNIX 時刻（ミリ秒）。0000〜9999 年の範囲に収める。
    public let wallMS: Int64
    /// 同じミリ秒の中の順番（10 進 4 桁）。
    public let counter: Int
    public let device: String

    public static let maxCounter = 9999
    static let wallRange: ClosedRange<Int64> = -62_167_219_200_000...253_402_300_799_999

    public init(wallMS: Int64, counter: Int, device: String) {
        self.wallMS = min(max(wallMS, Self.wallRange.lowerBound), Self.wallRange.upperBound)
        self.counter = min(max(counter, 0), Self.maxCounter)
        self.device = device
    }

    public init?(_ text: String) {
        // 「日時 24 文字」「~」「連番 4 桁」「~」「デバイス ID」
        let parsed: (Int64, Int, String)? = text.utf8.withContiguousStorageIfAvailable(Self.parse) ?? Self.parse(Array(text.utf8))
        guard let (ms, counter, device) = parsed else { return nil }
        self.wallMS = ms
        self.counter = counter
        self.device = device
    }

    private static func parse(_ array: [UInt8]) -> (Int64, Int, String)? {
        array.withUnsafeBufferPointer(parse)
    }

    private static func parse(_ u: UnsafeBufferPointer<UInt8>) -> (Int64, Int, String)? {
        guard u.count > 30, u[24] == UInt8(ascii: "~"), u[29] == UInt8(ascii: "~") else { return nil }
        guard let ms = Timestamp.parseUTCMilliseconds(UnsafeBufferPointer(rebasing: u[0..<24])),
            let counter = Timestamp.digits(u, 25, 4)
        else { return nil }
        let device = String(decoding: UnsafeBufferPointer(rebasing: u[30...]), as: UTF8.self)
        guard !device.contains("~") else { return nil }
        return (ms, counter, device)
    }
}

extension HLCTime: Comparable {
    public static func < (lhs: HLCTime, rhs: HLCTime) -> Bool {
        if lhs.wallMS != rhs.wallMS { return lhs.wallMS < rhs.wallMS }
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return utf8Less(lhs.device, rhs.device)
    }
}

extension HLCTime: CustomStringConvertible {
    public var description: String {
        let c = String(counter)
        return Timestamp.utcMilliseconds(wallMS) + "~" + String(repeating: "0", count: 4 - c.count) + c + "~" + device
    }
}

/// 文字列を UTF-8 のバイト列として比べる。Python 側（notectl）の比較と同じ順番になる。
func utf8Less(_ a: String, _ b: String) -> Bool {
    a.utf8.lexicographicallyPrecedes(b.utf8)
}

/// 単調増加するハイブリッド論理時刻を作る時計（§3.4 の `HLC.next()`）。
public final class HLC: @unchecked Sendable {
    public let device: String
    private let lock = NSLock()
    private var wallMS: Int64
    private var counter: Int
    private let now: @Sendable () -> Int64

    /// - Parameters:
    ///   - last: そのデバイスが知っている最後の時刻。再生した状態の `latestHLC` を渡すと、
    ///     端末の時計が戻っていても、前の起動より後の時刻が出る。
    ///   - now: 現在時刻（UNIX ミリ秒）。試験で差し替える。
    public init(device: String, last: HLCTime? = nil, now: @escaping @Sendable () -> Int64 = HLC.systemNow) {
        self.device = device
        self.now = now
        self.wallMS = last?.wallMS ?? HLCTime.wallRange.lowerBound
        self.counter = last?.counter ?? -1
    }

    public static let systemNow: @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }

    /// 前に出したもの・受け取ったもののどれよりも後の時刻を返す。
    public func next() -> HLCTime {
        lock.withLock {
            let current = now()
            if current > wallMS {
                wallMS = current
                counter = 0
            } else {
                counter += 1
                if counter > HLCTime.maxCounter {
                    wallMS += 1
                    counter = 0
                }
            }
            return HLCTime(wallMS: wallMS, counter: counter, device: device)
        }
    }

    /// ほかのデバイスの op を受け取ったときに呼ぶ。以後の `next()` はその時刻より後になる。
    public func observe(_ time: HLCTime) {
        lock.withLock {
            if (time.wallMS, time.counter) > (wallMS, counter) {
                wallMS = time.wallMS
                counter = time.counter
            }
        }
    }
}

/// 時刻の文字列。Foundation の日付フォーマッタは 10 万行の読み込みには遅いので、固定の形だけを自前で扱う。
public enum Timestamp {
    /// `2026-12-30T00:15:41.212Z`
    public static func utcMilliseconds(_ ms: Int64) -> String {
        let days = floorDiv(ms, 86_400_000)
        let rest = Int(ms - days * 86_400_000)
        let (y, m, d) = civil(fromDays: days)
        var out: [UInt8] = []
        out.reserveCapacity(24)
        append(y, 4, &out); out.append(UInt8(ascii: "-"))
        append(m, 2, &out); out.append(UInt8(ascii: "-"))
        append(d, 2, &out); out.append(UInt8(ascii: "T"))
        append(rest / 3_600_000, 2, &out); out.append(UInt8(ascii: ":"))
        append(rest / 60_000 % 60, 2, &out); out.append(UInt8(ascii: ":"))
        append(rest / 1000 % 60, 2, &out); out.append(UInt8(ascii: "."))
        append(rest % 1000, 3, &out); out.append(UInt8(ascii: "Z"))
        return String(decoding: out, as: UTF8.self)
    }

    /// `2026-12-30T09:12:03+09:00`（edition.json や flow.json の日時の形）
    public static func local(_ date: Date, timeZone: TimeZone = .current) -> String {
        let offset = timeZone.secondsFromGMT(for: date)
        let shifted = Int64(date.timeIntervalSince1970.rounded(.down)) * 1000 + Int64(offset) * 1000
        let base = utcMilliseconds(shifted).prefix(19)
        let sign = offset < 0 ? "-" : "+"
        var tail: [UInt8] = []
        append(abs(offset) / 3600, 2, &tail); tail.append(UInt8(ascii: ":")); append(abs(offset) / 60 % 60, 2, &tail)
        return base + sign + String(decoding: tail, as: UTF8.self)
    }

    /// その土地の日付 `2026-12-30`（期間ごとの割り当ての判定に使う）
    public static func localDay(_ date: Date, timeZone: TimeZone = .current) -> String {
        String(local(date, timeZone: timeZone).prefix(10))
    }

    /// ISO 8601（秒まで、または小数秒付き。`Z` か `±hh:mm`）を UNIX ミリ秒にする。
    public static func parse(_ text: String) -> Int64? {
        let u = Array(text.utf8)
        return u.withUnsafeBufferPointer { p in
            guard p.count >= 20, let base = dateTime(p) else { return nil }
            var i = 19
            var ms: Int64 = 0
            if p[i] == UInt8(ascii: ".") {
                i += 1
                var scale: Int64 = 100
                let start = i
                while i < p.count, p[i] >= 0x30, p[i] <= 0x39 {
                    ms += Int64(p[i] - 0x30) * scale
                    scale /= 10
                    i += 1
                }
                guard i > start else { return nil }
            }
            guard i < p.count else { return nil }
            if p[i] == UInt8(ascii: "Z") { return i == p.count - 1 ? base + ms : nil }
            guard p[i] == UInt8(ascii: "+") || p[i] == UInt8(ascii: "-"), p.count == i + 6, p[i + 3] == UInt8(ascii: ":"),
                let h = digits(p, i + 1, 2), let m = digits(p, i + 4, 2), h < 24, m < 60
            else { return nil }
            let offset = Int64(h * 60 + m) * 60_000
            return base + ms - (p[i] == UInt8(ascii: "+") ? offset : -offset)
        }
    }

    static func parseUTCMilliseconds(_ p: UnsafeBufferPointer<UInt8>) -> Int64? {
        guard p.count == 24, p[19] == UInt8(ascii: "."), p[23] == UInt8(ascii: "Z"), let base = dateTime(p),
            let ms = digits(p, 20, 3)
        else { return nil }
        return base + Int64(ms)
    }

    /// 先頭 19 文字 `yyyy-mm-ddThh:mm:ss`
    private static func dateTime(_ p: UnsafeBufferPointer<UInt8>) -> Int64? {
        guard p[4] == UInt8(ascii: "-"), p[7] == UInt8(ascii: "-"), p[10] == UInt8(ascii: "T"), p[13] == UInt8(ascii: ":"),
            p[16] == UInt8(ascii: ":"), let y = digits(p, 0, 4), let mo = digits(p, 5, 2), let d = digits(p, 8, 2),
            let h = digits(p, 11, 2), let mi = digits(p, 14, 2), let s = digits(p, 17, 2),
            (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 60
        else { return nil }
        let days = daysFromCivil(y, mo, d)
        guard civil(fromDays: days) == (y, mo, d) else { return nil }
        return days * 86_400_000 + Int64(h * 3600 + mi * 60 + s) * 1000
    }

    /// 実在する日付 `yyyy-mm-dd` か。
    public static func isDay(_ text: String) -> Bool {
        text.utf8.count == 10 && parse(text + "T00:00:00Z") != nil
    }

    static func digits(_ p: UnsafeBufferPointer<UInt8>, _ start: Int, _ count: Int) -> Int? {
        var value = 0
        for i in start..<(start + count) {
            let c = p[i]
            guard c >= 0x30, c <= 0x39 else { return nil }
            value = value * 10 + Int(c - 0x30)
        }
        return value
    }

    static func append(_ value: Int, _ width: Int, _ out: inout [UInt8]) {
        var divisor = 1
        for _ in 1..<width { divisor *= 10 }
        var rest = value
        while divisor > 0 {
            out.append(UInt8(0x30 + rest / divisor % 10))
            rest %= divisor
            divisor /= 10
        }
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        a >= 0 ? a / b : -((-a + b - 1) / b)
    }

    // グレゴリオ暦と通日の変換（400 年周期の標準的な式）。
    private static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Int64(era * 146097 + doe - 719468)
    }

    private static func civil(fromDays days: Int64) -> (Int, Int, Int) {
        let z = Int(days) + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
    }
}
