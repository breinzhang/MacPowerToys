// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacPowerToys",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MacPowerToysCore", targets: ["MacPowerToysCore"]),
        .library(name: "MacPowerToysInputMethod", targets: ["MacPowerToysInputMethod"])
    ],
    targets: [
        .target(name: "MacPowerToysCore", path: "Sources/Core"),
        .target(name: "MacPowerToysInputMethod", dependencies: ["MacPowerToysCore"], path: "Sources/InputMethod"),
        .testTarget(name: "InputMethodTests", dependencies: ["MacPowerToysInputMethod", "MacPowerToysCore"],
                    path: "Tests/InputMethodTests"),
        .executableTarget(name: "AppShell", dependencies: ["MacPowerToysCore", "MacPowerToysInputMethod"],
                          path: "Sources/AppShell"),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell"]),
        .testTarget(name: "CoreTests", dependencies: ["MacPowerToysCore"], path: "Tests/CoreTests")
    ],
    swiftLanguageModes: [.v6]
)
