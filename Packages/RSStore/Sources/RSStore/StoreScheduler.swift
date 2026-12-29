import Foundation
import RSFormat

/// 時刻と、裏の仕事の走らせ方。試験では時計を手で進める。
///
/// 渡した仕事を、`after`・`background` の中でその場で走らせてはいけない（呼び出し側がロックを持っていることがある）。
public protocol StoreScheduler: Sendable {
    /// UNIX ミリ秒
    var nowMS: Int64 { get }
    /// `ms` 後に 1 回呼ぶ。
    func after(_ ms: Int64, _ work: @escaping @Sendable () -> Void)
    /// 裏の専用の列で、頼まれた順に 1 つずつ走らせる。協調ロックを待つのはこの列だけ（§4.20）。
    func background(_ work: @escaping @Sendable () -> Void)
}

public final class SystemScheduler: StoreScheduler {
    private let timers = DispatchQueue(label: "rsstore.timer", qos: .userInitiated)
    private let vault = DispatchQueue(label: "rsstore.vault", qos: .utility)
    public init() {}
    public var nowMS: Int64 { HLC.systemNow() }
    public func after(_ ms: Int64, _ work: @escaping @Sendable () -> Void) {
        timers.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, ms))), execute: work)
    }
    public func background(_ work: @escaping @Sendable () -> Void) { vault.async(execute: work) }
}

/// 何人でも受け取れる知らせ。
final class Broadcaster<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    private var listeners: [Int: AsyncStream<Element>.Continuation] = [:]

    func stream() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        let id = lock.withLock {
            next += 1
            listeners[next] = continuation
            return next
        }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            _ = self.lock.withLock { self.listeners.removeValue(forKey: id) }
        }
        return stream
    }

    func send(_ element: Element) {
        for listener in lock.withLock({ Array(listeners.values) }) { listener.yield(element) }
    }
}
