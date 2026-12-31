import Foundation
import Testing
@testable import RSGit

private func shell(_ arguments: [String], at cwd: URL? = nil) throws -> String {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(filePath: "/usr/bin/env"); p.arguments = arguments; p.standardOutput = out; p.standardError = err
    if let cwd { p.currentDirectoryURL = cwd }
    try p.run(); p.waitUntilExit()
    let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard p.terminationStatus == 0 else { throw GitError.libgit2(operation: arguments.joined(separator: " "), message: String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "command failed") }
    return text
}

private func temp(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "rsgit-\(UUID().uuidString)/\(name)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func write(_ root: URL, _ path: String, _ text: String) throws {
    let url = root.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
}
private func append(_ root: URL, _ path: String, _ text: String) throws {
    let url = root.appending(path: path)
    var data = (try? Data(contentsOf: url)) ?? Data()
    data.append(Data(text.utf8))
    try data.write(to: url, options: .atomic)
}

@Suite struct アプリ内git {
    @Test func 変化をcommitして本は外す() throws {
        let root = try temp("vault")
        try write(root, "vault.json", #"{"format":"rs-vault/1"}"# + "\n")
        try write(root, "library/a.sheet/sheet.json", "{}\n")
        try write(root, "books/b001/blocks.jsonl", "本は入れない\n")
        try write(root, "library/books/note.txt", "ユーザーの books は残す\n")
        try write(root, ".gitignore", "books/\r\n")
        let git = try GitRepository(root: root)
        #expect(try git.commitAll() != nil)
        #expect(try git.commitAll() == nil)
        let files = try shell(["git", "-C", root.path, "ls-tree", "-r", "--name-only", "HEAD"])
        #expect(files.contains("library/a.sheet/sheet.json") && files.contains("vault.json") && files.contains("library/books/note.txt") && !files.contains("books/b001/blocks.jsonl"))
        let ignore = try String(contentsOf: root.appending(path: ".gitignore"), encoding: .utf8)
        #expect(ignore.contains("/books/") && !ignore.split(separator: "\n").contains("books/"))
    }

    @Test func 追記ログの競合はop_idで両方残す() throws {
        let bare = try temp("remote.git"), a = try temp("ipad"), b = try temp("clone")
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", bare.path])
        let ops = "library/s.sheet/ops/dev/session.jsonl"
        let baseLine = #"{"id":"dev.session.1","body":{}"# + "\n"
        try write(a, "vault.json", #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n")
        try write(a, ops, baseLine)
        let first = try GitRepository(root: a)
        let initial = try first.synchronize(remoteURL: bare.path, token: nil)
        #expect(initial.pushed && !initial.pendingPush)

        _ = try shell(["git", "clone", bare.path, b.path])
        let localLine = #"{"id":"dev.session.2","body":{}"# + "\n", remoteLine = #"{"id":"dev.session.3","body":{}"# + "\n"
        try append(a, ops, localLine)
        try append(b, ops, remoteLine)
        let second = try GitRepository(root: b).synchronize(remoteURL: bare.path, token: nil)
        #expect(second.pushed)
        let third = try GitRepository(root: a).synchronize(remoteURL: bare.path, token: nil)
        #expect(third.merged && third.pushed && !third.pendingPush)
        let merged = try String(contentsOf: a.appending(path: ops), encoding: .utf8)
        #expect(merged.contains(#""dev.session.1""#) && merged.contains(#""dev.session.2""#) && merged.contains(#""dev.session.3""#))
        #expect(merged.components(separatedBy: #""dev.session.1""#).count == 2)
    }

    @Test func 届かないときはcommitを残し_次回に送る() throws {
        let bare = try temp("remote.git"), root = try temp("vault"), missing = root.deletingLastPathComponent().appending(path: "missing.git")
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", bare.path])
        try write(root, "vault.json", #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n")
        try write(root, "library/a.sheet/sheet.json", "{}\n")
        let first = try GitRepository(root: root).synchronize(remoteURL: bare.path, token: nil)
        #expect(first.pushed)

        try write(root, "library/a.sheet/ops/dev/session.jsonl", #"{"id":"dev.session.1"}"# + "\n")
        let offline = try GitRepository(root: root).synchronize(remoteURL: missing.path, token: nil)
        #expect(offline.committed && offline.pendingPush && !offline.pushed)
        #expect(try shell(["git", "-C", root.path, "status", "--short"]).isEmpty)

        let retry = try GitRepository(root: root).synchronize(remoteURL: bare.path, token: nil)
        #expect(retry.pushed && !retry.pendingPush)
        #expect(try shell(["git", "--git-dir", bare.path, "log", "--format=%s", "-1"]).contains("ノートを保存"))
    }
    @Test func 既にあるリモートへ新しい端末が足す() throws {
        let bare = try temp("remote.git"), a = try temp("ipad-a"), b = try temp("ipad-b")
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", bare.path])
        let marker = #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n"
        try write(a, "vault.json", marker)
        try write(a, "library/s.sheet/ops/ipad-a/session.jsonl", #"{"id":"a.session.1"}"# + "\n")
        #expect(try GitRepository(root: a).synchronize(remoteURL: bare.path, token: nil).pushed)

        try write(b, "vault.json", marker)
        try write(b, "library/s.sheet/ops/ipad-b/session.jsonl", #"{"id":"b.session.1"}"# + "\n")
        let report = try GitRepository(root: b).synchronize(remoteURL: bare.path, token: nil)
        #expect(report.pushed && !report.pendingPush)
        #expect(FileManager.default.fileExists(atPath: b.appending(path: "library/s.sheet/ops/ipad-a/session.jsonl").path))
        #expect(FileManager.default.fileExists(atPath: b.appending(path: "library/s.sheet/ops/ipad-b/session.jsonl").path))
    }

    @Test func 別のVaultのリモートには送らない() throws {
        let bare = try temp("remote.git"), a = try temp("ipad-a"), b = try temp("ipad-b")
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", bare.path])
        try write(a, "vault.json", #"{"format":"rs-vault/1","vault_id":"a"}"# + "\n")
        #expect(try GitRepository(root: a).synchronize(remoteURL: bare.path, token: nil).pushed)

        try write(b, "vault.json", #"{"format":"rs-vault/1","vault_id":"b"}"# + "\n")
        let report = try GitRepository(root: b).synchronize(remoteURL: bare.path, token: nil)
        #expect(!report.pushed && report.pendingPush)
        let remoteHead = try shell(["git", "--git-dir", bare.path, "rev-parse", "refs/heads/main"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let aHead = try shell(["git", "-C", a.path, "rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(remoteHead == aHead)
    }

    @Test func 退避されたiCloudファイルは削除としてcommitしない() throws {
        let root = try temp("vault")
        try write(root, "vault.json", #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n")
        try write(root, "library/a.sheet/sheet.json", "{}\n")
        #expect(try GitRepository(root: root).commitAll() != nil)
        try FileManager.default.removeItem(at: root.appending(path: "library/a.sheet/sheet.json"))
        try write(root, "library/a.sheet/.sheet.json.icloud", "")
        #expect(throws: GitError.cloudFileEvicted) { try GitRepository(root: root).commitAll() }
        let headFile = try shell(["git", "-C", root.path, "show", "HEAD:library/a.sheet/sheet.json"])
        #expect(headFile == "{}\n")
    }

    @Test func git対象外の本の退避では止まらない() throws {
        let root = try temp("vault")
        try write(root, "vault.json", #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n")
        try write(root, "library/a.sheet/sheet.json", "{}\n")
        #expect(try GitRepository(root: root).commitAll() != nil)
        try write(root, "books/b001/.blocks.jsonl.icloud", "")
        try write(root, "library/a.sheet/ops/dev/session.jsonl", #"{"id":"dev.session.1"}"# + "\n")
        #expect(try GitRepository(root: root).commitAll() != nil)
    }

    @Test func main以外のbranchがあるリポジトリには送らない() throws {
        let bare = try temp("shared.git"), seed = try temp("seed"), root = try temp("vault")
        _ = try shell(["git", "init", "--bare", "--initial-branch=develop", bare.path])
        _ = try shell(["git", "init", "--initial-branch=develop", seed.path])
        try write(seed, "README.md", "shared\n")
        _ = try shell(["git", "add", "README.md"], at: seed)
        _ = try shell(["git", "-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "-m", "seed"], at: seed)
        _ = try shell(["git", "remote", "add", "origin", bare.path], at: seed)
        _ = try shell(["git", "push", "origin", "develop"], at: seed)

        try write(root, "vault.json", #"{"format":"rs-vault/1","vault_id":"v"}"# + "\n")
        let report = try GitRepository(root: root).synchronize(remoteURL: bare.path, token: nil)
        #expect(!report.pushed && report.pendingPush)
        #expect(throws: GitError.self) { _ = try shell(["git", "--git-dir", bare.path, "rev-parse", "refs/heads/main"]) }
    }

    @Test func 間違った送信先をやめて空のリポジトリにすると送れる() throws {
        let wrong = try temp("wrong.git"), empty = try temp("empty.git"), other = try temp("other"), root = try temp("vault")
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", wrong.path])
        _ = try shell(["git", "init", "--bare", "--initial-branch=main", empty.path])
        try write(other, "vault.json", #"{"format":"rs-vault/1","vault_id":"other"}"# + "\n")
        #expect(try GitRepository(root: other).synchronize(remoteURL: wrong.path, token: nil).pushed)

        try write(root, "vault.json", #"{"format":"rs-vault/1","vault_id":"mine"}"# + "\n")
        let incompatible = try GitRepository(root: root).synchronize(remoteURL: wrong.path, token: nil)
        #expect(!incompatible.pushed && incompatible.pendingPush)
        let retry = try GitRepository(root: root).synchronize(remoteURL: empty.path, token: nil)
        #expect(retry.pushed && !retry.pendingPush)
    }

}
