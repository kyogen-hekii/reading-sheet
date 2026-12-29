import Foundation

/// 識別子の作り方（§4.3）。
public enum RSID {
    /// UUIDv5 の名前空間「RS」。
    ///
    /// DESIGN.md は値を決めていないので、`rs://` を URL 名前空間で UUIDv5 にした値に固定した（NOTES の要判断）。
    /// notectl も同じ値を使う。変えると、すでにあるシートの sheet_id と合わなくなる。
    public static let namespace = uuidV5(namespace: UUID(uuidString: "6ba7b811-9dad-11d1-80b4-00c04fd430c8")!, name: "rs://")

    /// 本のシートの ID。2 台で同時に作っても同じ値になる。
    public static func sheet(bookID: String) -> UUID { uuidV5(namespace: namespace, name: "sheet:" + bookID) }

    public static func uuidV5(namespace: UUID, name: String) -> UUID {
        var input = Data(withUnsafeBytes(of: namespace.uuid) { Array($0) })
        input.append(contentsOf: name.utf8)
        var b = Array(Digest.sha1(input).prefix(16))
        b[6] = b[6] & 0x0F | 0x50
        b[8] = b[8] & 0x3F | 0x80
        return UUID(bytes: b)!
    }

    /// 章のリージョンは `r-<chapter_id>`。
    public static func region(chapterID: String) -> String { "r-" + chapterID }
    public static let headerRegion = "r-header"
    public static let appendixRegion = "r-appendix"

    /// `ipad-<8桁>` など。
    public static func device(prefix: String) -> String { prefix + "-" + random(8, alphabet: hexAlphabet) }

    /// `<yyyymmddThhmmss>-<4桁>`。起動ごとと、書き先を切り替えたとき（§4.20）に新しく作る。
    public static func session(at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let t = Timestamp.local(date, timeZone: timeZone).prefix(19)
        return t.filter { $0 != "-" && $0 != ":" } + "-" + random(4)
    }

    /// `e-<yyyymmdd-hhmmss>-<region>-<4桁>`。region はリージョン ID から `r-` を除いたもの。
    public static func edition(region rid: String, at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let name = rid.hasPrefix("r-") ? String(rid.dropFirst(2)) : rid
        return "e-" + compactDateTime(date, timeZone) + "-" + name + "-" + random(4)
    }

    /// `<接頭辞>-<yyyymmdd>-<4桁>`（型 `pt`、運び方 `wf`、差し込み `fp`、割り当て `fb`）。
    public static func dated(_ prefix: String, at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let day = Timestamp.localDay(date, timeZone: timeZone).filter { $0 != "-" }
        return prefix + "-" + day + "-" + random(4)
    }

    private static func compactDateTime(_ date: Date, _ timeZone: TimeZone) -> String {
        let t = Timestamp.local(date, timeZone: timeZone).prefix(19).filter { $0 != "-" && $0 != ":" }
        return t.replacingOccurrences(of: "T", with: "-")
    }

    static let hexAlphabet = Array("0123456789abcdef")
    static let base36 = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    public static func random(_ count: Int) -> String { random(count, alphabet: base36) }
    static func random(_ count: Int, alphabet: [Character]) -> String {
        String((0..<count).map { _ in alphabet.randomElement()! })
    }
}

extension UUID {
    /// ファイルに書くときの形（小文字）。
    public var rsString: String { Digest.hex(rsBytes).grouped8_4_4_4_12 }

    public var rsBytes: [UInt8] { withUnsafeBytes(of: uuid) { Array($0) } }

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 16 else { return nil }
        var value: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: bytes) }
        self.init(uuid: value)
    }

    /// `8-4-4-4-12` の 16 進（大文字も受ける）。10 万行の読み込みのために自前で読む。
    public init?(rsString text: String) {
        var value: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        var high: UInt8? = nil
        var position = 0
        let ok = withUnsafeMutableBytes(of: &value) { out -> Bool in
            for c in text.utf8 {
                defer { position += 1 }
                if position == 8 || position == 13 || position == 18 || position == 23 {
                    guard c == UInt8(ascii: "-") else { return false }
                    continue
                }
                guard let digit = hexDigit(c), count < 16 else { return false }
                if let h = high {
                    out[count] = h << 4 | digit
                    count += 1
                    high = nil
                } else {
                    high = digit
                }
            }
            return position == 36 && count == 16
        }
        guard ok else { return nil }
        self.init(uuid: value)
    }
}

extension String {
    fileprivate var grouped8_4_4_4_12: String {
        var out: [UInt8] = []
        out.reserveCapacity(36)
        for (i, c) in utf8.enumerated() {
            if i == 8 || i == 12 || i == 16 || i == 20 { out.append(UInt8(ascii: "-")) }
            out.append(c)
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// `<device_id>.<session_id>.<連番>` と、グループの `.g<連番>`・`.a<連番>`（§4.3・§4.5）。
public struct ScopedID: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case op
        /// ユーザーの 1 回の行為。undo の単位。
        case userGroup
        /// アプリが自動で出す op のグループ。undo のスタックに積まない。
        case automaticGroup
    }
    public let device: String
    public let session: String
    public let kind: Kind
    public let number: Int

    public init(device: String, session: String, kind: Kind, number: Int) {
        self.device = device
        self.session = session
        self.kind = kind
        self.number = number
    }

    public init?(_ text: String) {
        guard let last = text.lastIndex(of: "."), let middle = text[..<last].lastIndex(of: ".") else { return nil }
        var tail = text[text.index(after: last)...]
        switch tail.first {
        case "g": kind = .userGroup; tail = tail.dropFirst()
        case "a": kind = .automaticGroup; tail = tail.dropFirst()
        default: kind = .op
        }
        guard !tail.isEmpty, tail.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let n = Int(tail) else { return nil }
        device = String(text[..<middle])
        session = String(text[text.index(after: middle)..<last])
        guard !device.isEmpty, !session.isEmpty else { return nil }
        number = n
    }

    public var string: String {
        let prefix: String
        switch kind {
        case .op: prefix = ""
        case .userGroup: prefix = "g"
        case .automaticGroup: prefix = "a"
        }
        return "\(device).\(session).\(prefix)\(number)"
    }

    /// セグメントの名前 `<device_id>/<session_id>`（チェックポイントの `upto` のキー）。
    public var segment: String { device + "/" + session }
}
