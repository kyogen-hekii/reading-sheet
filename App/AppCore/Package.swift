// swift-tools-version: 6.0
import PackageDescription

// アプリの部品のうち、画面に触らない部分。Foundation だけに依存し、Linux でも試験できる。
// UIKit を使う側は ../AppModules にある。
let package = Package(
    name: "AppCore",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "RSCanvasCore", targets: ["RSCanvasCore"]),
        .library(name: "RSObjectsCore", targets: ["RSObjectsCore"]),
        .library(name: "RSSpeechCore", targets: ["RSSpeechCore"]),
        .library(name: "RSAppCore", targets: ["RSAppCore"]),
        .library(name: "RSAppLink", targets: ["RSAppLink"]),
    ],
    dependencies: [
        .package(path: "../../Packages/RSFormat"),
        .package(path: "../../Packages/RSFlow"),
        .package(path: "../../Packages/RKTypeset"), .package(path: "../../Packages/RKBible"),
        .package(path: "../../Packages/RSStore"), .package(path: "../../Packages/RSSearch"), .package(path: "../../Packages/RSLLM"), .package(path: "../../Packages/RSGit"),
        .package(path: "../../Packages/RKBooks"), .package(path: "../../Packages/RKSheet"),
    ],
    targets: [
        // コア層（ReadingKit を参照しない。DESIGN.md §3.2）
        .target(name: "RSCanvasCore", dependencies: ["RSFormat"]),
        .target(name: "RSObjectsCore", dependencies: ["RSFormat", "RSCanvasCore"]),
        .target(name: "RSSpeechCore", dependencies: ["RSFormat"]),
        // アプリ層
        .target(name: "RSAppCore", dependencies: ["RSCanvasCore", "RSObjectsCore", "RSSpeechCore", "RSFormat", "RSFlow", "RKTypeset", .product(name: "RKBible", package: "RKBible")]),
        // 画面と、保存・本・LLM のパッケージをつなぐ所（§3.2 の「アプリ」）。UIKit は使わないので、Linux でも試験できる。
        .target(name: "RSAppLink", dependencies: [
            "RSAppCore", "RSCanvasCore", "RSObjectsCore", "RSSpeechCore", "RSFormat", "RSFlow", "RKTypeset", "RKBible", "RSStore", "RSSearch", "RSLLM", "RKBooks", "RKSheet", "RSGit",
        ]),
        .testTarget(name: "RSCanvasCoreTests", dependencies: ["RSCanvasCore"]),
        .testTarget(name: "RSObjectsCoreTests", dependencies: ["RSObjectsCore"]),
        .testTarget(name: "RSSpeechCoreTests", dependencies: ["RSSpeechCore"]),
        .testTarget(name: "RSAppCoreTests", dependencies: ["RSAppCore"]),
        .testTarget(name: "RSAppLinkTests", dependencies: ["RSAppLink", .product(name: "RSLLMTestSupport", package: "RSLLM")]),
    ]
)
