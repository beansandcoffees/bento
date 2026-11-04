// swift-tools-version:5.9
// bentō – local-first music player for macOS (Milestone M1 foundation)
import PackageDescription

let package = Package(
    name: "bento",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "bento",
            path: "Sources/bento"
        )
    ]
)
