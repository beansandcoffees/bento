// swift-tools-version:5.9
// bentō – local-first music player for macOS
// M1: app foundation. M2: music sources & discovery (BentoCore + tests).
import PackageDescription

let package = Package(
    name: "bento",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // Testable core: models, source access, discovery, metadata, scan orchestration.
        .target(
            name: "BentoCore",
            path: "Sources/BentoCore"
        ),
        // Thin executable: app entry point + SwiftUI views.
        .executableTarget(
            name: "bento",
            dependencies: ["BentoCore"],
            path: "Sources/bento"
        ),
        .testTarget(
            name: "bentoTests",
            dependencies: ["BentoCore"],
            path: "Tests/bentoTests"
        )
    ]
)
