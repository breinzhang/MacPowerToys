// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacPowerToys",
    platforms: [.macOS(.v26)],
    products: [.library(name: "MacPowerToysCore", targets: ["MacPowerToysCore"])],
    targets: [
        .target(name: "MacPowerToysCore", path: "Sources/Core"),
        .executableTarget(name: "AppShell", dependencies: ["MacPowerToysCore"], path: "Sources/AppShell"),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell"]),
        .testTarget(name: "CoreTests", dependencies: ["MacPowerToysCore"], path: "Tests/CoreTests")
    ],
    swiftLanguageModes: [.v6]
)
