// swift-tools-version: 6.2
import PackageDescription

// iOS だけで動くモジュール。Xcode の無い機械ではビルドできない（型の検査は ../Tools/typecheck/check.sh）。
let app: Package.Dependency = .package(path: "../AppCore")
func core(_ name: String) -> Target.Dependency { .product(name: name, package: "AppCore") }
let format: Target.Dependency = .product(name: "RSFormat", package: "RSFormat")

let package = Package(
    name: "AppModules",
    platforms: [.iOS("27.0")],
    products: [.library(name: "RSApp", targets: ["RSApp"])],
    dependencies: [
        app, .package(path: "../../Packages/RSFormat"), .package(path: "../../Packages/RKTypeset"), .package(path: "../../Packages/RKBible"), .package(path: "../../Packages/RSFlow"),
        .package(path: "../../Packages/RSStore"), .package(path: "../../Packages/RSLLM"),
    ],
    targets: [
        // コア層。ReadingKit（RKTypeset など）は import しない（§3.2 の継ぎ目）。
        .target(name: "RSCanvas", dependencies: [format, core("RSCanvasCore")]),
        .target(name: "RSObjects", dependencies: ["RSCanvas", format, core("RSCanvasCore"), core("RSObjectsCore")]),
        .target(name: "RSSpeech", dependencies: [format, core("RSSpeechCore")]),
        .target(name: "RSExport", dependencies: ["RSCanvas", format, core("RSCanvasCore")]),
        .target(name: "RSPDF", dependencies: ["RSCanvas", format, core("RSCanvasCore")]),
        // 読書の層
        .target(name: "RKListen", dependencies: ["RSSpeech", format, core("RSSpeechCore"), core("RSObjectsCore"), core("RSAppCore")]),
        .target(name: "RSApp", dependencies: [
            "RSCanvas", "RSObjects", "RSSpeech", "RSExport", "RSPDF", "RKListen", format,
            core("RSCanvasCore"), core("RSObjectsCore"), core("RSSpeechCore"), core("RSAppCore"), core("RSAppLink"),
            .product(name: "RSStore", package: "RSStore"), .product(name: "RSLLM", package: "RSLLM"),
            .product(name: "RKTypeset", package: "RKTypeset"), .product(name: "RKBible", package: "RKBible"), .product(name: "RSFlow", package: "RSFlow"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
