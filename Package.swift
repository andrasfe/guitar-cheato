// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "GuitarCheato",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SoloCore"),
        .executableTarget(name: "GuitarCheato", dependencies: ["SoloCore"]),
        .executableTarget(name: "cheato", dependencies: ["SoloCore"]),
        .testTarget(name: "SoloCoreTests", dependencies: ["SoloCore"]),
    ]
)
