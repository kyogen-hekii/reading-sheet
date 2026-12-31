import Foundation
import RSStore
import Testing
@testable import RSAppLink

private struct ShellFailure: Error {}
private func gitShell(_ arguments: [String]) throws -> String {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(filePath: "/usr/bin/env"); p.arguments = arguments; p.standardOutput = out; p.standardError = err
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        throw ShellFailure()
    }
    return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct アプリ内gitの接続 {
    @Test func 書き込みの切れ目でcommitして送る() async throws {
        let pad = Pad(), storage = try await pad.launch()
        let remote = pad.root.appending(path: "notes.git")
        _ = try gitShell(["git", "init", "--bare", remote.path])
        let sync = VaultGitSync(store: storage.store, remoteURL: { remote.path }, token: { nil })
        storage.store.onTransferFinished { status in sync.transferFinished(status) }

        let sheet = try await storage.sheet(book: "b-git", title: "git の本", chapters: [(id: "ch01", title: "一章")])
        sheet.draw()
        try await sheet.close()
        await storage.enterBackground()

        #expect(await eventually { sync.status.lastSuccessAt != nil && !sync.status.pendingPush })
        let pushed = try gitShell(["git", "--git-dir", remote.path, "rev-parse", "refs/heads/main"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(pushed == sync.status.head)
        #expect(Files.exists(storage.store.openedVault!.root.appending(path: ".git")))
    }

    @Test func privateか確かめられなくてもcommitは残す() async throws {
        let pad = Pad(), storage = try await pad.launch()
        let sync = VaultGitSync(store: storage.store, remoteURL: { "https://github.com/example/notes.git" }, token: { nil })
        let sheet = try await storage.sheet(book: "b-git-offline", title: "git の本", chapters: [(id: "ch01", title: "一章")])
        sheet.draw()
        try await sheet.close()
        sync.request()

        #expect(await eventually { !sync.status.isSyncing && sync.status.pendingPush && sync.status.head != nil })
        let head = try gitShell(["git", "-C", storage.store.openedVault!.root.path, "rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(head == sync.status.head)
    }
}
