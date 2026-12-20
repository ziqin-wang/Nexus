// swift-tools-version: 6.0
import PackageDescription

// Command Line Tools ship Swift Testing outside the default search path.
// Xcode users do not need this; the path is only a compiler search location.
let testingFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let testingLibs = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"

let package = Package(
    name: "Nexus",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NEXUS", targets: ["NexusApp"]),
        .library(name: "NexusCore", targets: ["NexusCore"]),
    ],
    targets: [
        .target(
            name: "NexusCore",
            path: "Sources/NexusCore",
            resources: [.copy("Prices.json")],
            linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "NexusApp",
            dependencies: ["NexusCore"],
            path: "Sources/NexusApp"
        ),
        .testTarget(
            name: "NexusCoreTests",
            dependencies: ["NexusCore"],
            path: "Tests/NexusCoreTests",
            swiftSettings: [.unsafeFlags(["-F", testingFrameworks])],
            linkerSettings: [.unsafeFlags(["-F", testingFrameworks, "-framework", "Testing", "-Xlinker", "-rpath", "-Xlinker", testingFrameworks, "-Xlinker", "-rpath", "-Xlinker", testingLibs])]
        ),
    ]
)
