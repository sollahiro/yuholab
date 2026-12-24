// swift-tools-version: 6.0
import PackageDescription

/// iOS アプリ本体は Xcode プロジェクト。このパッケージは 金額の表示単位（万・億・兆）の判定を
/// Linux / macOS で `swift test` するための切り出し。
let package = Package(
    name: "AmountScale",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "AmountScale", targets: ["AmountScale"]),
    ],
    targets: [
        .target(
            name: "AmountScale",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "AmountScaleTests",
            dependencies: ["AmountScale"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
