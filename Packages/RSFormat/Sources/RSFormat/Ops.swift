import Foundation

/// 操作ログのセグメント `ops/<device_id>/<session_id>.jsonl` の符号化と復号。
public enum Ops {
    /// JSON Lines にする。必ず改行で終わるので、そのまま追記できる。
    public static func encode(_ ops: [Op]) throws -> Data {
        var out = Data()
        for op in ops {
            out.append(try op.line())
            out.append(0x0A)
        }
        return out
    }

    /// 読む。途中の行が壊れていたら投げる。末尾の書きかけの行は、異常終了の跡なので読み飛ばす（§4.20）。
    ///
    /// 壊れた行を飛ばして読みたいとき（ほかの端末のログの救出など）は `read` を使う。
    public static func decode(_ data: Data) throws -> [Op] {
        let segment = read(data)
        if let issue = segment.issues.first { throw issue }
        return segment.ops
    }

    /// 読めた op と、読めなかった行の一覧を返す。
    public static func read(_ data: Data) -> OpsSegment {
        var segment = OpsSegment()
        var lineNumber = 0
        var start = data.startIndex
        while start < data.endIndex {
            lineNumber += 1
            let newline = data[start...].firstIndex(of: 0x0A)
            let end = newline ?? data.endIndex
            let line = data[start..<end]
            defer { start = newline.map { $0 + 1 } ?? data.endIndex }

            guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else {
                if newline != nil { segment.validLength = end + 1 - data.startIndex }
                continue
            }
            do {
                // 部分の Data を長く持つと元のファイル全体が残るので、未知の op 用の行は写しておく。
                let op = try Op(line: Data(line))
                segment.ops.append(op)
                segment.lines = lineNumber
                segment.validLength = min(end + 1, data.endIndex) - data.startIndex
                segment.endsWithoutNewline = newline == nil
            } catch {
                if newline == nil {
                    segment.hasTruncatedTail = true
                } else {
                    let reason = (error as? FieldError) ?? FieldError(path: "", message: "\(error)")
                    segment.issues.append(.init(line: lineNumber, reason: reason))
                    segment.lines = lineNumber
                    segment.validLength = end + 1 - data.startIndex
                }
            }
        }
        return segment
    }
}

public struct OpsSegment: Sendable {
    public struct Issue: Error, Equatable, Sendable {
        public var line: Int
        public var reason: FieldError
    }
    public var ops: [Op] = []
    /// 読めなかった行（末尾の書きかけは含まない）。
    public var issues: [Issue] = []
    /// 最後に読んだ行の番号。チェックポイントの `upto.lines` に使う。
    public var lines = 0
    /// 書きかけの末尾を除いた長さ。同じファイルに書き続けるときは、ここまで切り詰めてから足す。
    public var validLength = 0
    /// 末尾に書きかけの行があった。
    public var hasTruncatedTail = false
    /// 最後の行は読めたが、改行がまだ無い。続けて書くときは、先に改行を足す。
    public var endsWithoutNewline = false
}
