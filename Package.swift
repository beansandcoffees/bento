// swift-tools-version:5.9
// bentō – local-first music player for macOS
// M5 Phase 6: the Plugin-path unsafeFlags were REMOVED from the manifest.
// Verification showed plain `swift test` is intermittently affected by the
// known TestingMacros load race, while the documented explicit
// -load-plugin-library command (README.md) runs the full suite reliably; a
// toolchain path therefore stays OUT of the manifest (portability).
// The test target links the app-scoped `bento` module so the shared
// application-state container (`AppModel`) is regression-testable.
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
        // M7 Build 1: bundled resources — IBM Plex Mono fonts (+ OFL license)
        // and the bentō wordmark SVGs. `.copy` preserves the Fonts/ and
        // Branding/ subdirectory layout inside the generated resource bundle
        // (bento_bento.bundle), which the M7 theme loads via explicit
        // subdirectory lookups.
        .executableTarget(
            name: "bento",
            dependencies: ["BentoCore"],
            path: "Sources/bento",
            resources: [
                .copy("Fonts"),
                .copy("Branding")
            ]
        ),
        .testTarget(
            name: "bentoTests",
            dependencies: ["BentoCore", "bento"],
            path: "Tests/bentoTests"
        )
    ]
)
