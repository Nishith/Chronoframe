// swift-tools-version: 6.0

import PackageDescription

// Gates the fixture app states, the launch hook that selects one and the layout
// probes. Debug builds define it here (and in the Xcode project's Debug
// configuration); the optimized test run passes it by hand
// (script/swift_local.sh release-tests). No shipping build may define it
// (script/check_release_has_no_ui_fixtures.sh).
let uiFixtures: [SwiftSetting] = [
    .define("CHRONOFRAME_UI_FIXTURES", .when(configuration: .debug)),
]

// The optimized run builds only the App tests. The other test targets use
// `#if DEBUG` test seams in the engine, so they don't compile optimized.
let appTestsOnly = Context.environment["CHRONOFRAME_APP_TESTS_ONLY"] == "1"

let package = Package(
    name: "ChronoframeUI",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "ChronoframeCore", targets: ["ChronoframeCore"]),
        .library(name: "ChronoframeAppCore", targets: ["ChronoframeAppCore"]),
        .library(name: "ChronoframeCLIKit", targets: ["ChronoframeCLIKit"]),
        .library(name: "ChronoframePackaging", targets: ["ChronoframePackaging"]),
        .executable(name: "ChronoframeApp", targets: ["ChronoframeApp"]),
        .executable(name: "ChronoframeCLI", targets: ["ChronoframeCLI"]),
        .executable(name: "ChronoframePackagingTool", targets: ["ChronoframePackagingTool"]),
        .executable(name: "ChronoframeIconTool", targets: ["ChronoframeIconTool"]),
        .executable(name: "ChronoframeVideoCalibrationTool", targets: ["ChronoframeVideoCalibrationTool"]),
        .executable(name: "ChronoframeNASProbeTool", targets: ["ChronoframeNASProbeTool"]),
        .executable(name: "ChronoframeSampleLibraryTool", targets: ["ChronoframeSampleLibraryTool"]),
    ],
    targets: [
        .target(
            name: "ChronoframeCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "ChronoframeAppCore",
            dependencies: ["ChronoframeCore"],
            resources: [.process("Resources")]
        ),
        .target(
            name: "ChronoframeCLIKit",
            dependencies: ["ChronoframeAppCore", "ChronoframeCore"]
        ),
        .target(
            name: "ChronoframePackaging"
        ),
        .executableTarget(
            name: "ChronoframeApp",
            dependencies: ["ChronoframeAppCore"],
            resources: [.process("Resources")],
            swiftSettings: uiFixtures
        ),
        .executableTarget(
            name: "ChronoframeCLI",
            dependencies: ["ChronoframeCLIKit"]
        ),
        .executableTarget(
            name: "ChronoframePackagingTool",
            dependencies: ["ChronoframePackaging"]
        ),
        // Procedural renderer for the retired hexagon app icon. It does NOT
        // draw the aperture artwork the app ships, and refuses to write into
        // `Assets.xcassets/AppIcon.appiconset` for that reason — see the
        // header of `ChronoframeIconTool/main.swift`. Kept as the starting
        // point for moving the icon back into code.
        .executableTarget(
            name: "ChronoframeIconTool"
        ),
        // Offline perceptual-video calibration harness (Milestone 2c). Local
        // only — consumes an external labeled corpus manifest and prints
        // precision/recall/throughput/stability metrics. Deliberately out of
        // CI (no corpus in the repo); see docs/video-dedupe-calibration-rubric.md.
        .executableTarget(
            name: "ChronoframeVideoCalibrationTool",
            dependencies: ["ChronoframeCore"]
        ),
        // Local only; real-share qualification evidence. Not run in CI.
        .executableTarget(
            name: "ChronoframeNASProbeTool",
            dependencies: ["ChronoframeCore"]
        ),
        // Local only; writes the reviewer sample library (B13) from synthetic
        // pictures. Not bundled in the app; see docs/REVIEWER_SAMPLE_LIBRARY.md.
        .executableTarget(
            name: "ChronoframeSampleLibraryTool"
        ),
        .testTarget(
            name: "ChronoframeAppCoreTests",
            dependencies: ["ChronoframeAppCore", "ChronoframeCore"],
            path: "Tests/ChronoframeAppCoreTests",
            exclude: ["Fixtures", "mock_print.txt"]
        ),
        .testTarget(
            name: "ChronoframeAppTests",
            dependencies: ["ChronoframeApp"],
            path: "Tests/ChronoframeAppTests",
            swiftSettings: uiFixtures
        ),
        .testTarget(
            name: "ChronoframeCLIKitTests",
            // Depending on the executable target forces SwiftPM to
            // build the CLI binary as part of `swift test`, which lets
            // the subprocess-boundary regression tests exec it directly
            // (PHASE2_FINDINGS.md NEW15).
            dependencies: ["ChronoframeCLIKit", "ChronoframeCLI", "ChronoframeCore"],
            path: "Tests/ChronoframeCLIKitTests"
        ),
        .testTarget(
            name: "ChronoframePackagingTests",
            dependencies: ["ChronoframePackaging"],
            path: "Tests/ChronoframePackagingTests"
        ),
        .testTarget(
            name: "ChronoframeSampleLibraryToolTests",
            // Core is here only to check the generated files against the
            // app's own rules; the tool itself does not depend on it.
            dependencies: ["ChronoframeSampleLibraryTool", "ChronoframeCore"],
            path: "Tests/ChronoframeSampleLibraryToolTests"
        ),
    ]
)

if appTestsOnly {
    package.targets.removeAll { $0.type == .test && $0.name != "ChronoframeAppTests" }
}
