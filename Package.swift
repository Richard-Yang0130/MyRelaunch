// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "MyRelaunch",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "MyRelaunch",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Relaunch",
            // Ship compiled strings on SwiftPM toolchains that only copy string catalogs.
            exclude: ["Resources/Localizable.xcstrings"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Carbon"),
                // scripts/build.sh copies Sparkle.framework into Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "MyRelaunchTests",
            dependencies: ["MyRelaunch"],
            path: "Tests/MyRelaunchTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
