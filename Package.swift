// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BenchScope",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "BenchScope", targets: ["BenchScope"]),
    ],
    targets: [
        // libusb from Homebrew: `brew install libusb pkgconf`
        .systemLibrary(
            name: "CLibUSB",
            path: "Sources/CLibUSB",
            pkgConfig: "libusb-1.0",
            providers: [.brew(["libusb"])]
        ),
        // Pure Swift signal processing, decoders and exporters (no hardware dependencies).
        .target(name: "BenchCore", path: "Sources/BenchCore"),
        // USB drivers for the Hantek 6022BL (scope firmware and fx2lafw logic analyser firmware).
        .target(name: "BenchUSB", dependencies: ["CLibUSB", "BenchCore"], path: "Sources/BenchUSB"),
        .executableTarget(name: "BenchScope", dependencies: ["BenchCore", "BenchUSB"], path: "Sources/BenchScope"),
        .testTarget(name: "BenchCoreTests", dependencies: ["BenchCore"], path: "Tests/BenchCoreTests"),
    ]
)
