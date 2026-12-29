import Foundation
import RSStore
import UIKit

/// iCloud Drive のフォルダへの読み書きを、同期の仕組みと譲り合いながらする（§4.20）。RSStore が裏の列から呼ぶ。
struct FileCoordination: VaultCoordinator {
    func write(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws { try access(url, writes: true, timeout, body) }
    func read(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws { try access(url, writes: false, timeout, body) }

    private func access(_ url: URL, writes: Bool, _ timeout: Int64, _ body: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        // `cancel()` は、ほかのスレッドから呼んでよいただ 1 つの操作。
        nonisolated(unsafe) let waiting = coordinator
        let limit = DispatchWorkItem { waiting.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(Int(timeout)), execute: limit)
        defer { limit.cancel() }
        var refused: NSError?, failure: (any Error)?
        // 待つのは始まるまで。始まったら、時間が来ても途中では止めない。
        if writes {
            // 前の中身を読んで足すことがあるので、置き換えではなく「変更」として頼む。退避されていれば、先に取り寄せられる。
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &refused) { url in
                limit.cancel()
                do { try body(url) } catch { failure = error }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &refused) { url in
                limit.cancel()
                do { try body(url) } catch { failure = error }
            }
        }
        if let failure { throw failure }
        if let refused { throw refused.domain == NSCocoaErrorDomain && refused.code == CocoaError.Code.userCancelled.rawValue ? StoreError.lockTimeout : refused }
    }
}

/// 選んだフォルダのしるし（ブックマーク）を URL に戻す。許しは、アプリが動いている間ずっと持っておく。
final class BookmarkResolver: VaultResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [Data: URL] = [:]
    private var fresh: Data?

    func resolve(_ location: VaultLocation) throws -> URL {
        switch location {
        case .folder: return try FolderResolver().resolve(location)
        case .container: throw StoreError.unavailable
        case .bookmark(let mark):
            return try lock.withLock {
                if let url = opened[mark] { return url }
                var isStale = false
                guard let url = try? URL(resolvingBookmarkData: mark, bookmarkDataIsStale: &isStale) else { throw StoreError.stale }
                // 前の場所の許しは、返さずに持っておく。切り替えに失敗したら、前の場所を使い続ける。
                guard url.startAccessingSecurityScopedResource() else { throw StoreError.unavailable }
                opened[mark] = url
                if isStale { fresh = try? url.bookmarkData() }
                return url
            }
        }
    }
    /// 名前が変わったなどで作り直したしるし。覚え直してもらう。
    func renewed() -> Data? { lock.withLock { defer { fresh = nil }; return fresh } }
}
