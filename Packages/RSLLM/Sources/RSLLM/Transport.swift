import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 1 回の HTTP の要求。
public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [(name: String, value: String)]
    public var body: Data?

    public init(method: String, url: URL, headers: [(name: String, value: String)] = [], body: Data? = nil) {
        self.method = method; self.url = url; self.headers = headers; self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// 要求には API キーが入る。ログやデバッグ表示に出ないように、表示にはヘッダの名前だけを出す（§4.14）。
extension HTTPRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "\(method) \(url.path) headers=[\(headers.map(\.name).joined(separator: ", "))] body=\(body?.count ?? 0) bytes"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["request": description]) }
}

/// 応答。本文は届いた順の断片で渡す。断片の切れ目に意味は無い。
public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String] = [:], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, b in b })
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// 本文を最後まで読む（ストリームでない応答用）。
    public func data() async throws -> Data {
        var out = Data()
        for try await chunk in body { out.append(chunk) }
        return out
    }
}

/// 通信の差し込み口。試験ではモックに差し替えるので、実 API には触れない。
public protocol HTTPTransport: Sendable {
    /// ヘッダが届いたら返す。本文は `HTTPResponse.body` で受け取る。`body` の消費をやめたら通信も止める。
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// URLSession を使う本物の通信。
///
/// Linux の Foundation には `URLSession.bytes` が無いので、デリゲートで受けて断片の列に直す。
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    private struct Exchange {
        var head: CheckedContinuation<HTTPResponse, any Error>?
        var body: AsyncThrowingStream<Data, any Error>.Continuation
        let stream: AsyncThrowingStream<Data, any Error>
    }
    private let lock = NSLock()
    private var exchanges: [Int: Exchange] = [:]
    private var session: URLSession!

    /// - Parameter configuration: 既定はキャッシュも Cookie も残さない `ephemeral`。
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        super.init()
        // 無音の監視は AnthropicProvider（60 秒）が受け持つ。ここは、それが働かないときの保険。
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3600
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// 使い終わったら呼ぶ（URLSession はデリゲートを強く持ち続ける）。
    public func invalidate() { session.finishTasksAndInvalidate() }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var r = URLRequest(url: request.url)
        r.httpMethod = request.method
        for h in request.headers { r.setValue(h.value, forHTTPHeaderField: h.name) }
        r.httpBody = request.body
        let task = session.dataTask(with: r)
        let (stream, body) = AsyncThrowingStream<Data, any Error>.makeStream()
        body.onTermination = { reason in if case .cancelled = reason { task.cancel() } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { head in
                lock.withLock { exchanges[task.taskIdentifier] = Exchange(head: head, body: body, stream: stream) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    public func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let taken = lock.withLock { () -> Exchange? in
            let e = exchanges[dataTask.taskIdentifier]
            exchanges[dataTask.taskIdentifier]?.head = nil
            return e
        }
        if let taken, let head = taken.head {
            if let http = response as? HTTPURLResponse {
                var headers: [String: String] = [:]
                for (k, v) in http.allHeaderFields { headers["\(k)"] = "\(v)" }
                head.resume(returning: HTTPResponse(status: http.statusCode, headers: headers, body: taken.stream))
            } else {
                head.resume(throwing: LLMError(.badResponse, "HTTP の応答ではない"))
            }
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        _ = lock.withLock { exchanges[dataTask.taskIdentifier] }?.body.yield(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let e = lock.withLock({ exchanges.removeValue(forKey: task.taskIdentifier) }) else { return }
        let failure = error.map(LLMError.init(transport:))
        e.head?.resume(throwing: failure ?? LLMError(.connection, "応答が来ないまま接続が閉じた"))
        e.body.finish(throwing: failure)
    }

    /// 転送には従わない。URLSession は独自のヘッダ（API キー）を付けたまま転送先へ送るため。
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
