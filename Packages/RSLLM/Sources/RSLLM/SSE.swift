import Foundation

/// Server-Sent Events の 1 件。
public struct SSEEvent: Equatable, Sendable {
    /// `event:` の値。無ければ `message`。
    public var name: String
    public var data: String
    public init(name: String, data: String) { self.name = name; self.data = data }
}

/// バイト列の断片から事象を組み立てる。
///
/// 断片は、行の途中・UTF-8 の 1 文字の途中・CR と LF の間のどこで切れてもよい。行がそろうまで
/// 文字にしないので、日本語が途中で割れて化けることは無い。
public struct SSEParser: Sendable {
    private var line: [UInt8] = []
    private var skipLF = false
    private var atStart = true
    private var name = ""
    private var data: [String] = []

    public init() {}

    public mutating func push(_ chunk: Data) -> [SSEEvent] {
        var out: [SSEEvent] = []
        for byte in chunk {
            if skipLF {
                skipLF = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0A: endLine(&out)
            case 0x0D: skipLF = true; endLine(&out)
            default: line.append(byte)
            }
        }
        return out
    }

    private mutating func endLine(_ out: inout [SSEEvent]) {
        if atStart {
            atStart = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard !line.isEmpty else {
            // 空行で 1 件が終わる。data が無ければ捨てる。
            if !data.isEmpty { out.append(SSEEvent(name: name.isEmpty ? "message" : name, data: data.joined(separator: "\n"))) }
            name = ""
            data = []
            return
        }
        let colon = line.firstIndex(of: UInt8(ascii: ":"))
        if colon == 0 { return }  // コメント
        let field = String(decoding: line[..<(colon ?? line.endIndex)], as: UTF8.self)
        var value = colon.map { line[($0 + 1)...] } ?? []
        if value.first == 0x20 { value = value.dropFirst() }
        switch field {
        case "event": name = String(decoding: value, as: UTF8.self)
        case "data": data.append(String(decoding: value, as: UTF8.self))
        default: break  // id・retry は使わない
        }
    }
}
