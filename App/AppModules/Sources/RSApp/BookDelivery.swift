import Foundation
import RSAppCore
import RSAppLink

/// Files で選んだ本の配送ルート（SMB 共有の `books` フォルダ）を覚える。
///
/// ノートの Vault とは別のブックマークにする。URL のセキュリティスコープは、選んだときと起動時の解決で開き、
/// アプリが動いている間は保持する。SMB の共有が切れたときの列挙失敗は `BookLibrary` が「届かない」として扱う。
final class BookDelivery: @unchecked Sendable {
    struct Saved: Codable, Equatable, Sendable {
        var bookmark: Data
        var name: String
    }
    enum Failure: Error, Equatable {
        case cannotUseFolder
    }

    private let file: LocalFile<Saved>
    private let lock = NSLock()
    private var current: URL?
    private var name: String?

    init(file: LocalFile<Saved>) {
        self.file = file
        name = file.load()?.name
    }

    var rootState: BookDeliveryRoot {
        lock.withLock {
            if let current { return .external(current) }
            return name == nil ? .unselected : .unreachable
        }
    }
    var displayName: String? { lock.withLock { name } }
    var hasSelection: Bool { lock.withLock { name != nil } }

    /// 前に選んだフォルダを開く。ブックマークが古ければ、開けた URL から作り直して覚える。
    @discardableResult func restore() -> Bool {
        guard let saved = file.load() else { return false }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: saved.bookmark, bookmarkDataIsStale: &isStale),
            url.startAccessingSecurityScopedResource()
        else {
            lock.withLock {
                current = nil
                name = saved.name
            }
            return false
        }
        let previous = lock.withLock { current }
        if let previous, previous != url { previous.stopAccessingSecurityScopedResource() }
        lock.withLock {
            current = url
            name = saved.name
        }
        if isStale, let renewed = try? url.bookmarkData() {
            try? file.save(Saved(bookmark: renewed, name: saved.name))
        }
        return true
    }

    /// ピッカーで選ばれたフォルダを覚える。`url` はピッカー側で一度開き、ブックマークを作れたことを確かめておくこと。
    func choose(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw Failure.cannotUseFolder }
        do {
            let mark = try url.bookmarkData()
            try file.save(Saved(bookmark: mark, name: url.lastPathComponent))
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
        let previous = lock.withLock { current }
        if let previous, previous != url { previous.stopAccessingSecurityScopedResource() }
        lock.withLock {
            current = url
            name = url.lastPathComponent
        }
    }
}
