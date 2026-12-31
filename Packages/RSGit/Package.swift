// swift-tools-version: 6.0
import PackageDescription

// アプリ内 git（Issue #1 ステップ3）。libgit2 を薄く包み、Vault の commit・fetch・merge・push だけを提供する。
let package = Package(
    name: "RSGit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RSGit", targets: ["RSGit"])],
    dependencies: [.package(url: "https://github.com/ibrahimcetin/libgit2.git", exact: "1.9.2")],
    targets: [
        .target(name: "RSGit", dependencies: [.product(name: "libgit2", package: "libgit2")]),
        .testTarget(name: "RSGitTests", dependencies: ["RSGit"]),
    ]
)
