import Foundation
import RSFormat
import Testing
@testable import RSLLM

/// 1 つずつ応える、手元だけの HTTP サーバー。`URLSession` の実際の動き（少しずつ届く、転送、切断）を確かめる。
final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let socketFD: Int32
    private let lock = NSLock()
    private var received: [String] = []
    var requests: [String] { lock.withLock { received } }

    /// `pieces` を `gap` 秒ずつ空けて書き、閉じる。
    init(_ replies: [[String]], gap: Double = 0.02) throws {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let fd = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &size) == 0 }
        }
        guard ok else { throw URLError(.cannotConnectToHost) }
        socketFD = fd
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            for pieces in replies {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                while !Self.isComplete(data) {
                    let n = read(c, &buffer, buffer.count)
                    if n <= 0 { break }
                    data.append(contentsOf: buffer[0..<n])
                }
                lock.withLock { received.append(String(decoding: data, as: UTF8.self)) }
                for p in pieces {
                    let bytes = Array(p.utf8)
                    _ = bytes.withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
                    Thread.sleep(forTimeInterval: gap)
                }
                close(c)
            }
        }
    }
    deinit { close(socketFD) }

    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private static func isComplete(_ d: Data) -> Bool {
        let text = String(decoding: d, as: UTF8.self)
        guard let head = text.range(of: "\r\n\r\n") else { return false }
        let length = text[..<head.lowerBound].split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        return text[head.upperBound...].utf8.count >= length
    }
}

@Suite("URLSession の口", .serialized)
struct TransportTests {
    private func request(_ s: LoopbackServer) -> HTTPRequest {
        HTTPRequest(method: "POST", url: s.url.appendingPathComponent("v1/messages"), headers: [("x-api-key", "secret"), ("content-type", "application/json")], body: Data("{\"a\":1}".utf8))
    }

    @Test func 届いた順に渡す() async throws {
        func chunk(_ s: String) -> String { String(s.utf8.count, radix: 16) + "\r\n" + s + "\r\n" }
        let server = try LoopbackServer([["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nRequest-Id: req_9\r\n\r\n", chunk("event: ping\ndata: {\"n\":1}\n\n"), chunk("data: {\"n\""), chunk(":2}\n\n"), "0\r\n\r\n"]], gap: 0.05)
        let r = try await URLSessionTransport().send(request(server))
        #expect(r.status == 200 && r.header("request-id") == "req_9")
        var parser = SSEParser(), events: [SSEEvent] = [], pieces = 0
        for try await d in r.body { pieces += 1; events += parser.push(d) }
        #expect(events.map(\.data) == ["{\"n\":1}", "{\"n\":2}"])
        #expect(pieces > 1)  // 終わるまで溜め込んでいない
        let sent = try #require(server.requests.first)
        #expect(sent.hasPrefix("POST /v1/messages ") && sent.hasSuffix("{\"a\":1}") && sent.contains("secret"))
    }

    /// 転送には従わない。別の宛先にキーが渡るのを防ぐ。
    @Test func 転送に従わない() async throws {
        let other = try LoopbackServer([["HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"]])
        let server = try LoopbackServer([["HTTP/1.1 307 Temporary Redirect\r\nLocation: \(other.url)/v1/messages\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"]])
        let r = try await URLSessionTransport().send(request(server))
        #expect(r.status == 307)
        for try await _ in r.body {}
        #expect(other.requests.isEmpty)
    }

    @Test func つながらない() async throws {
        // 1 番は誰も待っていない
        let e = await #expect(throws: LLMError.self) { try await URLSessionTransport().send(HTTPRequest(method: "GET", url: URL(string: "http://127.0.0.1:1/")!)) }
        #expect(e?.kind == .connection || e?.kind == .offline)
    }

    @Test func 途中で切れたら失敗にする() async throws {
        // 種類が無いと、macOS の URLSession は中身を見て決めるまで応答を渡さず、切れたことが `send` の失敗になる。
        let server = try LoopbackServer([["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: 100\r\n\r\n", "short"]], gap: 0.05)
        let r = try await URLSessionTransport().send(request(server))
        await #expect(throws: (any Error).self) { for try await _ in r.body {} }
    }
}
