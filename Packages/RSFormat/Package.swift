// swift-tools-version: 6.0
import PackageDescription

// シートのパッケージ形式（DESIGN.md §4）。Foundation だけに依存する。
let package = Package(
    name: "RSFormat",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RSFormat", targets: ["RSFormat"])
    ],
    targets: [
        .target(name: "RSFormat"),
        .testTarget(name: "RSFormatTests", dependencies: ["RSFormat"]),
    ]
)
