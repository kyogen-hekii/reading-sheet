#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import libgit2

public enum GitError: Error, Equatable, Sendable {
    case libgit2(operation: String, message: String)
    case invalidRepository
    case incompatibleVault
    case cloudFileEvicted
}

public struct GitSyncReport: Equatable, Sendable {
    public var committed: Bool
    public var merged: Bool
    public var pushed: Bool
    public var pendingPush: Bool
    public var head: String?
    public var problem: String?
    public init(committed: Bool, merged: Bool, pushed: Bool, pendingPush: Bool, head: String?, problem: String? = nil) {
        self.committed = committed; self.merged = merged; self.pushed = pushed; self.pendingPush = pendingPush; self.head = head; self.problem = problem
    }
}

private final class AuthBox: @unchecked Sendable {
    let token: String?
    private let lock = NSLock()
    private var rejected: [String] = []
    init(_ token: String?) { self.token = token }
    func reject(_ reference: String, _ status: String) { lock.withLock { rejected.append(reference + ": " + status) } }
    var rejections: [String] { lock.withLock { rejected } }
}

private let credentialCallback: git_credential_acquire_cb = { out, _, usernameFromURL, allowedTypes, payload in
    guard let payload, let out else { return 1 }
    let auth = Unmanaged<AuthBox>.fromOpaque(payload).takeUnretainedValue()
    guard allowedTypes & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0, let token = auth.token, !token.isEmpty else { return 1 }
    let username = usernameFromURL.map { String(cString: $0) } ?? "x-access-token"
    return git_credential_userpass_plaintext_new(out, username, token)
}

private let pushUpdateCallback: git_push_update_reference_cb = { reference, status, payload in
    guard let payload, let status, let reference else { return 0 }
    let auth = Unmanaged<AuthBox>.fromOpaque(payload).takeUnretainedValue()
    auth.reject(String(cString: reference), String(cString: status))
    return 0
}

/// Vault の見えるフォルダを、その中の `.git` で管理する薄い包み。呼び出しは同時に 1 つに絞る。
public final class GitRepository {
    private let repo: OpaquePointer
    public let root: URL

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        git_libgit2_init()
        var opened: OpaquePointer?
        if git_repository_open(&opened, root.path) != 0 {
            try GitRepository.check("repository init", git_repository_init(&opened, root.path, 0))
        }
        guard let opened else { git_libgit2_shutdown(); throw GitError.invalidRepository }
        repo = opened
    }
    deinit {
        git_repository_free(repo)
        git_libgit2_shutdown()
    }

    public var headID: String? {
        var oid = git_oid()
        guard git_reference_name_to_id(&oid, repo, "HEAD") == 0 else { return nil }
        return Self.hex(oid)
    }

    /// `.gitignore` を用意し、ブランチ `main` を指す。空でなければブランチは変えない。
    public func prepare() throws {
        let ignore = root.appending(path: ".gitignore")
        let wanted = ["/books/", ".DS_Store", "*.icloud"]
        let text = (try? String(contentsOf: ignore, encoding: .utf8)) ?? ""
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        // 初期版が書いた `books/` は Vault の下のすべての books を外す。配送物は根だけなので、既存の利用でも置き換える。
        lines.removeAll { $0 == "books/" }
        for line in wanted where !lines.contains(line) { lines.append(line) }
        if lines.map({ $0 + "\n" }).joined() != text {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: ignore, options: .atomic)
        }
        if git_repository_head_unborn(repo) == 1 {
            var ref: OpaquePointer?
            defer { if let ref { git_reference_free(ref) } }
            try Self.check("set main branch", git_reference_symbolic_create(&ref, repo, "HEAD", "refs/heads/main", 1, "Reading Sheet"))
        }
    }

    /// 作業木の変化を全部 commit する。変化が無ければ nil。
    @discardableResult public func commitAll(message: String = "ノートを保存") throws -> String? {
        try prepare()
        try ensureNoCloudPlaceholders()
        var treeID = try stageAll()
        var head: OpaquePointer?
        var hasHead = false
        var oid = git_oid()
        if git_reference_name_to_id(&oid, repo, "HEAD") == 0 {
            try Self.check("lookup HEAD commit", git_commit_lookup(&head, repo, &oid))
            hasHead = true
        }
        defer { if let head { git_commit_free(head) } }
        if let head {
            guard let headTreePointer = git_commit_tree_id(head) else { throw GitError.invalidRepository }
            var headTreeID = headTreePointer.pointee
            if git_oid_equal(&treeID, &headTreeID) != 0 { return nil }
        }
        return try createCommit(treeID: treeID, parents: hasHead ? [head!] : [], message: message)
    }

    /// commit → fetch → merge → push。通信できなければ commit だけ残し、次回に回す。
    public func synchronize(remoteURL: String, token: String?) throws -> GitSyncReport {
        let commitID = try commitAll()
        let auth = AuthBox(token)
        do {
            let remote = try configureRemote(url: remoteURL)
            defer { git_remote_free(remote) }
            try fetch(remote: remote, auth: auth)
            try ensureDedicatedRemote(remote: remote, branch: "main")
            try ensureCompatibleVault(branch: "main")
            let merged = try mergeRemote(branch: "main")
            do {
                try push(remote: remote, branch: "main", auth: auth)
                return GitSyncReport(committed: commitID != nil, merged: merged, pushed: true, pendingPush: false, head: headID)
            } catch {
                return GitSyncReport(committed: commitID != nil, merged: merged, pushed: false, pendingPush: true, head: headID, problem: Self.describe(error))
            }
        } catch {
            return GitSyncReport(committed: commitID != nil, merged: false, pushed: false, pendingPush: true, head: headID, problem: Self.describe(error))
        }
    }

    private func stageAll() throws -> git_oid {
        var index: OpaquePointer?
        try Self.check("open index", git_repository_index(&index, repo))
        guard let index else { throw GitError.invalidRepository }
        defer { git_index_free(index) }
        try Self.check("stage files", git_index_add_all(index, nil, GIT_INDEX_ADD_DEFAULT.rawValue, nil, nil))
        try Self.check("write index", git_index_write(index))
        var tree = git_oid()
        try Self.check("write tree", git_index_write_tree(&tree, index))
        return tree
    }

    private func createCommit(treeID: git_oid, parents: [OpaquePointer], message: String) throws -> String {
        var treeIDCopy = treeID
        var tree: OpaquePointer?
        try Self.check("lookup tree", git_tree_lookup(&tree, repo, &treeIDCopy))
        guard let tree else { throw GitError.invalidRepository }
        defer { git_tree_free(tree) }
        var sig: UnsafeMutablePointer<git_signature>?
        let seconds = Int32(TimeZone.current.secondsFromGMT() / 60)
        try Self.check("signature", git_signature_new(&sig, "Reading Sheet", "reading-sheet@local", git_time_t(time(nil)), seconds))
        guard let sig else { throw GitError.invalidRepository }
        defer { git_signature_free(sig) }
        var out = git_oid()
        var commitError: Int32 = 0
        if parents.isEmpty {
            commitError = message.withCString { text in
                git_commit_create(&out, repo, "HEAD", sig, sig, nil, text, tree, 0, nil)
            }
        } else {
            var ptrs: [OpaquePointer?] = parents.map(Optional.some)
            commitError = ptrs.withUnsafeMutableBufferPointer { buffer in
                message.withCString { text in
                    git_commit_create(&out, repo, "HEAD", sig, sig, nil, text, tree, parents.count, buffer.baseAddress)
                }
            }
        }
        try Self.check("commit", commitError)
        return Self.hex(out)
    }

    private func configureRemote(url: String) throws -> OpaquePointer {
        var remote: OpaquePointer?
        if git_remote_lookup(&remote, repo, "origin") != 0 {
            try Self.check("create remote", git_remote_create(&remote, repo, "origin", url))
        } else if let existing = remote, let now = git_remote_url(existing), String(cString: now) != url {
            try Self.check("set remote url", git_remote_set_url(repo, "origin", url))
            git_remote_free(existing)
            remote = nil
            try Self.check("reload remote", git_remote_lookup(&remote, repo, "origin"))
        }
        guard let remote else { throw GitError.invalidRepository }
        return remote
    }

    private func withCallbacks<T>(auth: AuthBox, _ body: (inout git_remote_callbacks) throws -> T) throws -> T {
        var callbacks = git_remote_callbacks()
        try Self.check("remote callbacks", git_remote_init_callbacks(&callbacks, UInt32(GIT_REMOTE_CALLBACKS_VERSION)))
        callbacks.credentials = credentialCallback
        callbacks.payload = Unmanaged.passUnretained(auth).toOpaque()
        return try body(&callbacks)
    }

    private func fetch(remote: OpaquePointer, auth: AuthBox) throws {
        try withCallbacks(auth: auth) { callbacks in
            var options = git_fetch_options()
            try Self.check("fetch options", git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION)))
            options.callbacks = callbacks
            options.prune = GIT_FETCH_PRUNE
            try Self.check("fetch", git_remote_fetch(remote, nil, &options, "Reading Sheet"))
        }
    }

    private func push(remote: OpaquePointer, branch: String, auth: AuthBox) throws {
        try withCallbacks(auth: auth) { callbacks in
            var options = git_push_options()
            try Self.check("push options", git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION)))
            options.callbacks = callbacks
            options.callbacks.push_update_reference = pushUpdateCallback
            let spec = "refs/heads/\(branch):refs/heads/\(branch)"
            try spec.withGitArray { refs in
                try Self.check("push", git_remote_push(remote, &refs, &options))
            }
        }
        let rejected = auth.rejections
        if !rejected.isEmpty { throw GitError.libgit2(operation: "push", message: rejected.joined(separator: "; ")) }
    }


    /// `.名前.icloud` があるときは実体が端末から退避されている。git には実体の削除に見えるので、そのまま commit しない。
    private func ensureNoCloudPlaceholders() throws {
        let scanRoot = URL(fileURLWithPath: Self.realPath(root), isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: scanRoot, includingPropertiesForKeys: nil) else { return }
        let booksRoot = scanRoot.appending(path: "books").path
        for case let url as URL in enumerator {
            if url.lastPathComponent == ".git" {
                enumerator.skipDescendants()
                continue
            }
            if url.path == booksRoot { enumerator.skipDescendants(); continue }
            if url.path.hasPrefix(booksRoot + "/") { continue }
            if url.lastPathComponent.hasSuffix(".icloud") { throw GitError.cloudFileEvicted }
        }
    }

    /// ノート専用の送り先だけを使う。履歴が無いか、`main` だけを持つリポジトリならよい。
    /// それ以外の branch がある共有リポジトリへは、新しく `main` を作ってノートを見せない。
    /// fetch は prune するので、ここに残る追跡参照はいまの remote のものである。
    private func ensureDedicatedRemote(remote: OpaquePointer, branch: String) throws {
        let names = try remoteTrackingNames()
        let prefix = "refs/remotes/origin/"
        for name in names {
            guard name.hasPrefix(prefix) else { continue }
            let short = String(name.dropFirst(prefix.count))
            if short != "HEAD", short != branch { throw GitError.incompatibleVault }
        }
    }

    private func remoteTrackingNames() throws -> [String] {
        var iterator: UnsafeMutablePointer<git_reference_iterator>?
        try Self.check("remote ref iterator", git_reference_iterator_glob_new(&iterator, repo, "refs/remotes/origin/*"))
        defer { if let iterator { git_reference_iterator_free(iterator) } }
        var names: [String] = []
        while true {
            var name: UnsafePointer<CChar>?
            let status = git_reference_next_name(&name, iterator)
            if status == GIT_ITEROVER.rawValue { break }
            try Self.check("read remote ref", status)
            if let name { names.append(String(cString: name)) }
        }
        return names
    }

    /// ほかの Vault や、ノート用でないリポジトリへは送らない。remote に履歴があれば `vault.json` の `vault_id` が同じことを確かめる。
    private func ensureCompatibleVault(branch: String) throws {
        var ref: OpaquePointer?
        guard git_reference_lookup(&ref, repo, "refs/remotes/origin/\(branch)") == 0, let ref else { return }
        defer { git_reference_free(ref) }
        var oid = git_reference_target(ref).pointee
        var commit: OpaquePointer?
        try Self.check("lookup remote commit", git_commit_lookup(&commit, repo, &oid))
        guard let commit else { throw GitError.invalidRepository }
        defer { git_commit_free(commit) }
        guard let localData = try? Data(contentsOf: root.appending(path: "vault.json")), let local = Self.vaultID(localData) else { throw GitError.incompatibleVault }
        var object: OpaquePointer?
        guard git_object_lookup_bypath(&object, commit, "vault.json", GIT_OBJECT_BLOB) == 0, let object,
              let bytes = git_blob_rawcontent(object)
        else { throw GitError.incompatibleVault }
        defer { git_object_free(object) }
        let remoteData = Data(bytes: bytes, count: Int(git_blob_rawsize(object)))
        guard let remote = Self.vaultID(remoteData), remote == local else { throw GitError.incompatibleVault }
    }

    private static func vaultID(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["vault_id"] as? String
    }

    /// `refs/remotes/origin/main` を取り込む。取り込んだなら true。
    private func mergeRemote(branch: String) throws -> Bool {
        let remoteRef = "refs/remotes/origin/\(branch)"
        var ref: OpaquePointer?
        guard git_reference_lookup(&ref, repo, remoteRef) == 0, let ref else { return false }
        defer { git_reference_free(ref) }
        var annotated: OpaquePointer?
        try Self.check("annotated remote", git_annotated_commit_from_ref(&annotated, repo, ref))
        guard let annotated else { throw GitError.invalidRepository }
        defer { git_annotated_commit_free(annotated) }
        var analysis = git_merge_analysis_t(rawValue: 0), preference = git_merge_preference_t(rawValue: 0)
        var heads: [OpaquePointer?] = [annotated]
        try heads.withUnsafeMutableBufferPointer { buffer in
            try Self.check("merge analysis", git_merge_analysis(&analysis, &preference, repo, buffer.baseAddress, 1))
        }
        if analysis.rawValue & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 { return false }

        let targetID = git_annotated_commit_id(annotated).pointee
        if analysis.rawValue & (GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue | GIT_MERGE_ANALYSIS_UNBORN.rawValue) != 0 {
            try checkoutRemote(targetID)
            return true
        }
        guard analysis.rawValue & GIT_MERGE_ANALYSIS_NORMAL.rawValue != 0 else { return false }

        var mergeOptions = git_merge_options()
        try Self.check("merge options", git_merge_options_init(&mergeOptions, UInt32(GIT_MERGE_OPTIONS_VERSION)))
        var checkout = git_checkout_options()
        try Self.check("checkout options", git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        checkout.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        var mergeHeads: [OpaquePointer?] = [annotated]
        try mergeHeads.withUnsafeMutableBufferPointer { buffer in
            try Self.check("merge", git_merge(repo, buffer.baseAddress, 1, &mergeOptions, &checkout))
        }
        try resolveConflicts()
        let treeID = try writeMergedIndex()
        var parents: [OpaquePointer] = []
        if let local = try lookupCommit(reference: "HEAD") { parents.append(local) }
        if let remote = try lookupCommit(oid: targetID) { parents.append(remote) }
        defer { for p in parents { git_commit_free(p) } }
        _ = try createCommit(treeID: treeID, parents: parents, message: "リモートのノートを合わせる")
        git_repository_state_cleanup(repo)
        return true
    }

    private func checkoutRemote(_ oid: git_oid) throws {
        var id = oid
        var object: OpaquePointer?
        try Self.check("lookup remote commit", git_object_lookup(&object, repo, &id, GIT_OBJECT_COMMIT))
        guard let object else { throw GitError.invalidRepository }
        defer { git_object_free(object) }
        var options = git_checkout_options()
        try Self.check("checkout options", git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try Self.check("checkout remote", git_checkout_tree(repo, object, &options))
        var updated: OpaquePointer?
        defer { if let updated { git_reference_free(updated) } }
        try Self.check("move main", git_reference_create(&updated, repo, "refs/heads/main", &id, 1, "Reading Sheet merge"))
    }

    private func lookupCommit(reference: String) throws -> OpaquePointer? {
        var oid = git_oid()
        guard git_reference_name_to_id(&oid, repo, reference) == 0 else { return nil }
        return try lookupCommit(oid: oid)
    }
    private func lookupCommit(oid: git_oid) throws -> OpaquePointer? {
        var id = oid, commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo, &id) == 0 else { return nil }
        return commit
    }

    private func writeMergedIndex() throws -> git_oid {
        var index: OpaquePointer?
        try Self.check("open merged index", git_repository_index(&index, repo))
        guard let index else { throw GitError.invalidRepository }
        defer { git_index_free(index) }
        try Self.check("write merged index", git_index_write(index))
        var tree = git_oid()
        try Self.check("write merged tree", git_index_write_tree(&tree, index))
        return tree
    }

    /// 競合は、追記ログなら op id / 行で両方を残し、それ以外は手元を残して相手側を横に保存する。
    private func resolveConflicts() throws {
        var index: OpaquePointer?
        try Self.check("open conflict index", git_repository_index(&index, repo))
        guard let index else { throw GitError.invalidRepository }
        defer { git_index_free(index) }
        guard git_index_has_conflicts(index) != 0 else { return }
        var paths: [String] = [], extra: [String] = []
        var iterator: OpaquePointer?
        try Self.check("conflict iterator", git_index_conflict_iterator_new(&iterator, index))
        defer { if let iterator { git_index_conflict_iterator_free(iterator) } }
        while true {
            var ancestor: UnsafePointer<git_index_entry>?, ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?
            let status = git_index_conflict_next(&ancestor, &ours, &theirs, iterator)
            if status == GIT_ITEROVER.rawValue { break }
            try Self.check("read conflict", status)
            guard let entry = ours ?? theirs ?? ancestor else { continue }
            paths.append(String(cString: entry.pointee.path))
            if let copied = try resolveConflict(path: paths.last!, ours: ours, theirs: theirs) { extra.append(copied) }
        }
        for path in paths + extra {
            if FileManager.default.fileExists(atPath: root.appending(path: path).path) {
                try Self.check("stage resolved \(path)", git_index_add_bypath(index, path))
            } else {
                try Self.check("remove resolved \(path)", git_index_remove_bypath(index, path))
            }
        }
        if git_index_has_conflicts(index) != 0 { throw GitError.libgit2(operation: "resolve conflicts", message: "まだ競合が残っています") }
    }

    /// - Returns: 相手側を横に保存したときのパス。merge commit に入れる
    private func resolveConflict(path: String, ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?) throws -> String? {
        if path.hasSuffix(".jsonl"), let merged = try mergedJSONL(ours: ours, theirs: theirs) {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try merged.write(to: file, options: .atomic)
            return nil
        }
        let file = root.appending(path: path)
        var copied: String?
        if let theirs, let data = try blobData(theirs.pointee.id) {
            let copy = path + ".remote-" + Self.hex(theirs.pointee.id).prefix(8)
            let sidecar = root.appending(path: copy)
            try FileManager.default.createDirectory(at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: sidecar, options: .atomic)
            copied = copy
        }
        if let ours, let data = try blobData(ours.pointee.id) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        return copied
    }

    private func mergedJSONL(ours: UnsafePointer<git_index_entry>?, theirs: UnsafePointer<git_index_entry>?) throws -> Data? {
        guard let ours, let theirs, let localData = try blobData(ours.pointee.id), let remoteData = try blobData(theirs.pointee.id),
              let local = String(data: localData, encoding: .utf8), let remote = String(data: remoteData, encoding: .utf8) else { return nil }
        var seen: Set<String> = [], lines: [String] = []
        for line in (local + "\n" + remote).split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            let key = Self.opID(line) ?? line
            if seen.insert(key).inserted { lines.append(line) }
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private static func opID(_ line: String) -> String? {
        guard let range = line.range(of: "\"id\""), let colon = line[range.upperBound...].firstIndex(of: ":"),
              let quote = line[colon...].dropFirst().firstIndex(of: "\"") else { return nil }
        let rest = line[quote...].dropFirst()
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private func blobData(_ oid: git_oid) throws -> Data? {
        var id = oid, blob: OpaquePointer?
        guard git_blob_lookup(&blob, repo, &id) == 0, let blob else { return nil }
        defer { git_blob_free(blob) }
        guard let bytes = git_blob_rawcontent(blob) else { return Data() }
        return Data(bytes: bytes, count: Int(git_blob_rawsize(blob)))
    }


    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func hex(_ oid: git_oid) -> String {
        var copy = oid
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: 41)
        defer { buffer.deallocate() }
        git_oid_fmt(buffer, &copy)
        buffer[40] = 0
        return String(cString: buffer)
    }

    private static func check(_ operation: String, _ status: Int32) throws {
        guard status < 0 else { return }
        throw GitError.libgit2(operation: operation, message: errorMessage())
    }
    private static func errorMessage() -> String {
        guard let error = git_error_last(), let text = error.pointee.message else { return "unknown" }
        return String(cString: text)
    }
    private static func describe(_ error: Error) -> String {
        if case .libgit2(let operation, let message) = error as? GitError { operation + ": " + message } else { "\(error)" }
    }
}

private extension String {
    func withGitArray<T>(_ body: (inout git_strarray) throws -> T) throws -> T {
        try [self].withGitArray(body)
    }
}
private extension [String] {
    func withGitArray<T>(_ body: (inout git_strarray) throws -> T) throws -> T {
        var cStrings = map { strdup($0) }
        let pointer = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: count)
        pointer.initialize(from: &cStrings, count: count)
        var array = git_strarray(strings: pointer, count: count)
        defer { git_strarray_free(&array) }
        return try body(&array)
    }
}
