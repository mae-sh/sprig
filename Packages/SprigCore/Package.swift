// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "SprigCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SprigCore", targets: ["SprigCore"]),
        .executable(name: "capture-fixture", targets: ["CaptureFixture"]),
    ],
    targets: [
        .target(name: "SprigCore", swiftSettings: strict),
        // Records the real CLI's output as test fixtures; run through scripts/capture-fixture.sh.
        .executableTarget(name: "CaptureFixture", dependencies: ["SprigCore"], swiftSettings: strict),
        .testTarget(
            name: "SprigCoreTests",
            dependencies: ["SprigCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: strict
        ),
    ]
)
