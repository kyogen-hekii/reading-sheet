// swift-tools-version:6.0
import PackageDescription

// 依存は Foundation だけ（DESIGN.md §3.3「Xcode 不要 ○」）。
// 型コレクション（RKBible）は Packages/RKBible に移した（Packages/NOTES-lane-f.md）。
let package = Package(
    name: "RKTypeset",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [.library(name: "RKTypeset", targets: ["RKTypeset"])],
    targets: [
        .target(name: "RKTypeset"),
        .testTarget(name: "RKTypesetTests", dependencies: ["RKTypeset"], resources: [.copy("Fixtures")]),
    ]
)
