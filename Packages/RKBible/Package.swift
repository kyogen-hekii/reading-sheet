// swift-tools-version:6.0
import PackageDescription

// 型コレクション・赤ペン・スキル文書（DESIGN.md §7）。Foundation だけで動き、Linux でも試験できる。
let package = Package(
    name: "RKBible",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [.library(name: "RKBible", targets: ["RKBible"])],
    dependencies: [.package(path: "../RSFormat"), .package(path: "../RSLLM"), .package(path: "../RKTypeset")],
    targets: [
        .target(
            name: "RKBible", dependencies: ["RSFormat", "RSLLM", "RKTypeset"],
            resources: [.copy("Inventory"), .embedInCode("Defaults")]),
        .testTarget(name: "RKBibleTests", dependencies: ["RKBible", .product(name: "RSLLMTestSupport", package: "RSLLM")]),
    ]
)
