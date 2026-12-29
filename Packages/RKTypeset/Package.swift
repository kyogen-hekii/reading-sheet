// swift-tools-version:6.0
import PackageDescription

// ライブラリの依存は Foundation だけ（DESIGN.md §3.3「Xcode 不要 ○」）。
// RSFormat（レーン C）は RKBible の試験だけが使う（出所の PDF のハッシュと、rs-pattern/1 の形の検証）。
// ライブラリからも要るようになったら Packages/NOTES-lane-b.md「RSFormat との継ぎ目」を見る。
let package = Package(
    name: "RKTypeset",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "RKTypeset", targets: ["RKTypeset"]),
        .library(name: "RKBible", targets: ["RKBible"]),
    ],
    dependencies: [.package(path: "../RSFormat")],
    targets: [
        .target(name: "RKTypeset"),
        .target(name: "RKBible", dependencies: ["RKTypeset"], resources: [.copy("Inventory")]),
        .testTarget(name: "RKTypesetTests", dependencies: ["RKTypeset"], resources: [.copy("Fixtures")]),
        .testTarget(name: "RKBibleTests", dependencies: ["RKBible", .product(name: "RSFormat", package: "RSFormat")]),
    ]
)
