// swift-tools-version:6.0
import PackageDescription

// 依存は Foundation だけ（DESIGN.md §3.3「Xcode 不要 ○」）。
// RSFormat（レーン C）への参照は今は要らない。要るようになったら
//   .package(path: "../RSFormat")
// を足す（Packages/NOTES-lane-b.md「RSFormat との継ぎ目」）。
let package = Package(
    name: "RKTypeset",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "RKTypeset", targets: ["RKTypeset"]),
        .library(name: "RKBible", targets: ["RKBible"]),
    ],
    targets: [
        .target(name: "RKTypeset"),
        .target(name: "RKBible", dependencies: ["RKTypeset"], resources: [.copy("Inventory")]),
        .testTarget(name: "RKTypesetTests", dependencies: ["RKTypeset"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RKBibleTests", dependencies: ["RKBible"]),
    ]
)
