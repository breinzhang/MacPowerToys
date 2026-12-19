// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacPowerToys",
    platforms: [.macOS(.v26)],
    products: [.library(name: "MacPowerToysCore", targets: ["MacPowerToysCore"])],
    targets: [
        .target(name: "MacPowerToysCore", path: "Sources/Core"),
        .testTarget(name: "CoreTests", dependencies: ["MacPowerToysCore"], path: "Tests/CoreTests")
    ],
    swiftLanguageModes: [.v6]
)
