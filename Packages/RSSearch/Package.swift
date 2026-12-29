// swift-tools-version: 6.0
import PackageDescription

// 全文索引（DESIGN.md §3.3・§5.10）。Foundation と SQLite（FTS5）だけに依存する。
//
// Apple の端末ではシステムの `SQLite3` モジュールを使う。Linux にはそのモジュールが無いので、
// システムの sqlite3 を指すだけのターゲット `CSQLite` を足す。
#if os(Linux)
let sqliteTargets: [Target] = [
    .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])])
]
let sqliteDependencies: [Target.Dependency] = ["CSQLite"]
#else
let sqliteTargets: [Target] = []
let sqliteDependencies: [Target.Dependency] = []
#endif

let package = Package(
    name: "RSSearch",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RSSearch", targets: ["RSSearch"])
    ],
    targets: sqliteTargets + [
        .target(name: "RSSearch", dependencies: sqliteDependencies),
        .testTarget(name: "RSSearchTests", dependencies: ["RSSearch"]),
    ]
)
