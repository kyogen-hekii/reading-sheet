// swift-tools-version: 6.0
import PackageDescription

// 置き場所・ジャーナル・移し替え・走査（DESIGN.md §4.15・§4.16・§4.20）。Foundation と RSFormat だけに依存する。
// iOS のファイル協調・ブックマーク・取り寄せは、`VaultCoordinator`・`VaultResolver` をアプリ側で実装して渡す。
let package = Package(
    name: "RSStore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RSStore", targets: ["RSStore"])
    ],
    dependencies: [
        .package(path: "../RSFormat")
    ],
    targets: [
        .target(name: "RSStore", dependencies: ["RSFormat"]),
        .testTarget(name: "RSStoreTests", dependencies: ["RSStore", "RSFormat"]),
    ]
)
