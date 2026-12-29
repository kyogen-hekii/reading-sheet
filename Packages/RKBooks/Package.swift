// swift-tools-version: 6.0
import PackageDescription

// kocr の配送（DESIGN.md §8）の検証・取り込み・索引と、`kocr://` の解決。
// 形式の読み書きとハッシュは RSFormat、全文索引は RSSearch を使う（読書の層からコア層への依存。§3.1）。
let package = Package(
    name: "RKBooks",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RKBooks", targets: ["RKBooks"])
    ],
    dependencies: [
        .package(path: "../RSFormat"),
        .package(path: "../RSSearch"),
    ],
    targets: [
        .target(name: "RKBooks", dependencies: ["RSFormat", "RSSearch"]),
        .testTarget(name: "RKBooksTests", dependencies: ["RKBooks", "RSFormat", "RSSearch"], resources: [.copy("Fixtures")]),
    ]
)
