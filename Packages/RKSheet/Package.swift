// swift-tools-version: 6.0
import PackageDescription

// シートの構造と、継ぎ目の実装（DESIGN.md §3.2・§3.3・§4.11・§5.6・§6.4）。Foundation と RSFormat・RSStore だけに依存する。
// 運び方（RSFlow）・問い（RSLLM）・本（RKBooks）は import しない。つなぎ方は NOTES-lane-e.md と、試験の Glue.swift にある。
let package = Package(
    name: "RKSheet",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RKSheet", targets: ["RKSheet"])
    ],
    dependencies: [
        .package(path: "../RSFormat"),
        .package(path: "../RSStore"),
        .package(path: "../RSFlow"),
    ],
    targets: [
        .target(name: "RKSheet", dependencies: ["RSFormat", "RSStore"]),
        .testTarget(name: "RKSheetTests", dependencies: ["RKSheet", "RSFormat", "RSStore", "RSFlow"]),
    ]
)
