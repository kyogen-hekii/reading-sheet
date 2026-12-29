import Foundation
import RSFlow
import RSFormat
import RSLLM
import RSStore

/// `_system/`（型・スキル・設定・運び方）を、待たずに読み書きする口。画面の一覧と、運び方の置き場所に渡す。
///
/// 協調ロックを待つことがあるので、メインでは呼ばない。Vault に届かない間は、前に読んだ写しを返し、書いた分は後で移す。
public struct VaultFolder: FlowFiles {
    let store: Store
    /// `_system/` の下のフォルダ（`flows/` など）。`_system/` そのものなら空
    let prefix: String
    public init(_ storage: Storage, _ prefix: String = "") { store = storage.store; self.prefix = prefix }

    public func read(_ path: String) throws -> Data? { try store.system().read(prefix + path) }
    public func write(_ path: String, _ data: Data, expectedHash: String?) throws {
        do { try store.system().write(prefix + path, data, expectedHash: expectedHash) } catch StoreError.conflict { throw FlowError.conflict(path) }
    }
    public func append(_ path: String, _ data: Data) throws { try store.system().append(prefix + path, data) }
    public func list(_ path: String) throws -> [String] {
        let at = prefix + path
        return try store.system().list(at.hasSuffix("/") ? String(at.dropLast()) : at)
    }
}

/// 同じものを、LLM の側（RSLLM・RKBible）に渡す口。パスは Vault の根から。
public struct VaultSystemFiles: SystemFiles {
    let store: Store
    public init(_ storage: Storage) { store = storage.store }

    private func path(_ path: String) throws -> String {
        guard path.hasPrefix("_system/") else { throw SystemFileError.unsafePath(path) }
        return String(path.dropFirst("_system/".count))
    }
    public func read(_ path: String) async throws -> Data? { try store.system().read(self.path(path)) }
    public func write(_ path: String, _ data: Data, expectedHash: String?) async throws {
        do { try store.system().write(self.path(path), data, expectedHash: expectedHash) } catch StoreError.conflict { throw SystemFileError.conflict(path) }
    }
    public func append(_ path: String, _ data: Data) async throws { try store.system().append(self.path(path), data) }
    public func list(_ path: String) async throws -> [String] { try store.system().list(self.path(path)) }
}
