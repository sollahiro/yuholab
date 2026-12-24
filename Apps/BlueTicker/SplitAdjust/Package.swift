// swift-tools-version: 6.0
import PackageDescription

/// iOS アプリ本体は Xcode プロジェクト。このパッケージは EPS の分割・併合補正を
/// Linux / macOS で `swift test` するための切り出し。
let package = Package(
    name: "SplitAdjust",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "SplitAdjust", targets: ["SplitAdjust"]),
    ],
    targets: [
        .target(
            name: "SplitAdjust",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "SplitAdjustTests",
            dependencies: ["SplitAdjust"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
