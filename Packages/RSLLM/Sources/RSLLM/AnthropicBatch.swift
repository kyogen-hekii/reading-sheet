import Foundation
import RSFormat

/// Message Batches（半額。急がない一括の清書に使う。§6.2）。
extension AnthropicProvider {
    public struct BatchStatus: Equatable, Sendable {
        public var id: String
        /// `processing_status` が `ended`
        public var isEnded: Bool
    }

    public enum BatchResult: Equatable, Sendable {
        case succeeded(LLMStop, LLMUsage)
        case failed(LLMError)
    }

    /// まとめて送る。結果は送った順に返るとは限らないので、`id` で突き合わせる。
    public func submitBatch(_ items: [(id: String, request: LLMRequest)]) async throws -> BatchStatus {
        let requests = items.map { item -> JSONValue in
            var r = item.request
            // メッセージ単位の effort はベータなので、一括では使わず全体の effort にする
            if let e = r.turnEffort { r.effort = e; r.turnEffort = nil }
            return ["custom_id": .string(item.id), "params": .object(Self.batchBody(r))]
        }
        let body = JSONValue.object(["requests": .array(requests)])
        return try Self.status(await json(request("POST", "v1/messages/batches", contentType: "application/json", body: body.serialized())))
    }

    /// `eager_input_streaming` はストリームのときだけのもの。
    static func batchBody(_ r: LLMRequest) -> JSONObject {
        var o = body(r)
        if let tools = o["tools"]?.arrayValue {
            o["tools"] = .array(tools.map { t in
                var t = t.objectValue ?? JSONObject()
                t["eager_input_streaming"] = nil
                return .object(t)
            })
        }
        return o
    }

    public func batchStatus(_ id: String) async throws -> BatchStatus {
        try Self.status(await json(request("GET", "v1/messages/batches/\(id)")))
    }

    public func cancelBatch(_ id: String) async throws -> BatchStatus {
        try Self.status(await json(request("POST", "v1/messages/batches/\(id)/cancel")))
    }

    public func batchResults(_ id: String) async throws -> [String: BatchResult] {
        let data = try await data(request("GET", "v1/messages/batches/\(id)/results"))
        var out: [String: BatchResult] = [:]
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            guard let v = try? JSONValue(parsing: Data(line)), let key = v["custom_id"]?.stringValue else {
                throw LLMError(.badResponse, "一括の結果の行が読めない")
            }
            switch v["result"]?["type"]?.stringValue {
            case "succeeded":
                guard let message = v["result"]?["message"] else { throw LLMError(.badResponse, "一括の結果にメッセージが無い") }
                let (stop, usage) = try MessageAssembler.whole(message)
                out[key] = .succeeded(stop, usage)
            case "errored":
                let e = v["result"]?["error"]
                out[key] = .failed(Self.error(e?["error"] ?? e, status: nil))
            case "canceled": out[key] = .failed(LLMError(.cancelled, "一括が取り消された"))
            case "expired": out[key] = .failed(LLMError(.server, "一括の期限（24 時間）が切れた"))
            default: throw LLMError(.badResponse, "一括の結果の種類が分からない")
            }
        }
        return out
    }

    private static func status(_ v: JSONValue) throws -> BatchStatus {
        guard let id = v["id"]?.stringValue, let s = v["processing_status"]?.stringValue else { throw LLMError(.badResponse, "一括の状態が読めない") }
        return BatchStatus(id: id, isEnded: s == "ended")
    }
}

extension MessageAssembler {
    /// ストリームでない 1 つのメッセージを、ストリームと同じ道筋で読む。
    static func whole(_ message: JSONValue) throws -> (LLMStop, LLMUsage) {
        var a = MessageAssembler(requestID: nil)
        func event(_ v: JSONValue) throws -> [LLMEvent] { try a.handle(SSEEvent(name: "", data: String(decoding: v.serialized(), as: UTF8.self))) }
        _ = try event(["type": "message_start", "message": message])
        for (i, block) in (message["content"]?.arrayValue ?? []).enumerated() {
            _ = try event(["type": "content_block_start", "index": JSONValue(i), "content_block": block])
        }
        _ = try event(["type": "message_delta", "delta": ["stop_reason": message["stop_reason"] ?? .null], "usage": message["usage"] ?? [:]])
        guard case .stop(let stop)? = try event(["type": "message_stop"]).first else { throw LLMError(.badResponse, "停止理由が無い") }
        return (stop, a.usage)
    }
}
