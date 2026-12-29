// swift-tools-version: 6.0
import PackageDescription

// 読書の運び方（DESIGN.md §15）の判定の本体。Foundation と RSFormat だけに依存する。
let package = Package(
    name: "RSFlow",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RSFlow", targets: ["RSFlow"])
    ],
    dependencies: [
        .package(path: "../RSFormat")
    ],
    targets: [
        .target(name: "RSFlow", dependencies: ["RSFormat"], resources: [.embedInCode("Seeds")]),
        .testTarget(name: "RSFlowTests", dependencies: ["RSFlow", "RSFormat"]),
    ]
)
