// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tracewell",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Tracewell",
            path: "Sources/Tracewell",
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Apple Intelligence (macOS 26+) names the artwork; weak-linked so the app still opens on macOS 15.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])]
        )
    ]
)
