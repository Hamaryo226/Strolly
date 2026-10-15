// swift-tools-version: 5.9
import PackageDescription

// 判定ロジックなどUIKit/CoreLocationに依存しない純粋ロジック。
// macOS上で `swift test` だけで検証できるようにアプリ本体から分離している。
let package = Package(
    name: "SoundWalkCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SoundWalkCore", targets: ["SoundWalkCore"]),
    ],
    targets: [
        .target(name: "SoundWalkCore"),
        .testTarget(name: "SoundWalkCoreTests", dependencies: ["SoundWalkCore"]),
    ]
)
