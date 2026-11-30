// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Screeaner",
    platforms: [.macOS(.v13)],
    targets: [
        // Declarations for the private CGVirtualDisplay API that lives in CoreGraphics.
        .target(name: "CVirtualDisplay", path: "Sources/CVirtualDisplay"),
        // Pure logic (wire format, FEC, rate control) kept apart so it can be unit tested.
        .target(name: "ScreeanerCore", path: "Sources/ScreeanerCore"),
        // PyroWave's Metal port (vendored, MIT): the wavelet codec Steam uses for low-latency streaming.
        .target(
            name: "PyroWaveMetal",
            path: "Sources/PyroWaveMetal",
            exclude: ["LICENSE", "README.md"],
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            cxxSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("Metal"), .linkedFramework("IOSurface"), .linkedFramework("Foundation")]
        ),
        .executableTarget(
            name: "Screeaner",
            dependencies: ["CVirtualDisplay", "ScreeanerCore", "PyroWaveMetal"],
            path: "Sources/Screeaner"
        ),
        .testTarget(
            name: "ScreeanerCoreTests",
            dependencies: ["ScreeanerCore"],
            path: "Tests/ScreeanerCoreTests"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
