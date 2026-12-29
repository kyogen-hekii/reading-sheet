import Foundation

/// ブロックのキー `<seq>-<idx>`（§8.3）。並びは本文の順になる。
public struct BlockKey: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// キャプチャの連番（ページの識別子）
    public var seq: Int
    /// ページの中の順番（0 から）
    public var idx: Int
    public init(seq: Int, idx: Int) { self.seq = seq; self.idx = idx }

    /// `41-3`。`041-3` のような別の書き方は、同じものを 2 通りに指せてしまうので受けない。
    public init?(_ text: some StringProtocol) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let seq = Self.number(parts[0]), let idx = Self.number(parts[1]) else { return nil }
        self.init(seq: seq, idx: idx)
    }

    static func number(_ text: some StringProtocol) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (0x30...0x39).contains($0) }), text == "0" || !text.hasPrefix("0") else { return nil }
        return Int(text)
    }

    public var description: String { "\(seq)-\(idx)" }
    public static func < (a: BlockKey, b: BlockKey) -> Bool { (a.seq, a.idx) < (b.seq, b.idx) }
}

/// 本の中身を指す URI（§4.3）。
public struct KocrURI: Hashable, Sendable, CustomStringConvertible {
    public enum Target: Hashable, Sendable {
        /// `b/<seq>-<idx>`
        case block(BlockKey)
        /// `fig/<fig_id>`
        case figure(String)
        /// `ch/<chapter_id>`
        case chapter(String)
        /// `p/<seq>`（ページの画像）
        case page(Int)
    }
    public var bookID: String
    public var target: Target
    public init(bookID: String, _ target: Target) { self.bookID = bookID; self.target = target }

    public init?(_ text: String) {
        let scheme = "kocr://"
        guard text.hasPrefix(scheme) else { return nil }
        let parts = text.dropFirst(scheme.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, Self.isID(parts[0]) else { return nil }
        bookID = String(parts[0])
        switch parts[1] {
        case "b":
            guard let key = BlockKey(parts[2]) else { return nil }
            target = .block(key)
        case "fig":
            guard Self.isID(parts[2]) else { return nil }
            target = .figure(String(parts[2]))
        case "ch":
            guard Self.isID(parts[2]) else { return nil }
            target = .chapter(String(parts[2]))
        case "p":
            guard let seq = BlockKey.number(parts[2]) else { return nil }
            target = .page(seq)
        default: return nil
        }
    }

    public var description: String {
        let tail: String
        switch target {
        case .block(let key): tail = "b/\(key)"
        case .figure(let id): tail = "fig/" + id
        case .chapter(let id): tail = "ch/" + id
        case .page(let seq): tail = "p/\(seq)"
        }
        return "kocr://\(bookID)/\(tail)"
    }

    /// book_id・chapter_id・fig_id に使える文字（v3 L93「短い ASCII」）。フォルダ名・ファイル名・URI にそのまま使うため、
    /// 英数字と `-`・`_` だけにする。
    static func isID(_ text: some StringProtocol) -> Bool {
        !text.isEmpty && text.utf8.count <= 64
            && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
    }
}
