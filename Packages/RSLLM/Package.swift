// swift-tools-version: 6.0
import PackageDescription

// Claude クライアント・ルーティング・予算ガード・交換ログ・問いの汎用ループ（DESIGN.md §3.3・§6）。
// コア層なので、Foundation と RSFormat だけに依存する（ReadingKit は import しない。§3.2）。
let package = Package(
    name: "RSLLM",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RSLLM", targets: ["RSLLM"]),
        // 通信のモック。RSLLM を使う側のパッケージ（RKBible など）の試験でも使う。
        .library(name: "RSLLMTestSupport", targets: ["RSLLMTestSupport"]),
    ],
    dependencies: [
        .package(path: "../RSFormat")
    ],
    targets: [
        .target(name: "RSLLM", dependencies: ["RSFormat"], resources: [.embedInCode("Defaults")]),
        .target(name: "RSLLMTestSupport", dependencies: ["RSLLM", "RSFormat"]),
        .testTarget(name: "RSLLMTests", dependencies: ["RSLLM", "RSLLMTestSupport", "RSFormat"]),
    ]
)
