// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacPowerToys",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MacPowerToysCore", targets: ["MacPowerToysCore"]),
        .library(name: "MacPowerToysInputMethod", targets: ["MacPowerToysInputMethod"]),
        .library(name: "MacPowerToysMonitor", targets: ["MacPowerToysMonitor"]),
        .library(name: "MacPowerToysTranslation", targets: ["MacPowerToysTranslation"]),
        .library(name: "MacPowerToysDictation", targets: ["MacPowerToysDictation"]),
        .library(name: "MacPowerToysPomodoro", targets: ["MacPowerToysPomodoro"]),
        .library(name: "MacPowerToysRecording", targets: ["MacPowerToysRecording"]),
        .library(name: "MacPowerToysScreenCapture", targets: ["MacPowerToysScreenCapture"])
    ],
    targets: [
        .target(name: "MacPowerToysCore", path: "Sources/Core"),
        .target(name: "MacPowerToysInputMethod", dependencies: ["MacPowerToysCore"], path: "Sources/InputMethod"),
        .target(name: "MacPowerToysMonitor", dependencies: ["MacPowerToysCore"], path: "Sources/Monitor"),
        .target(name: "MacPowerToysTranslation", dependencies: ["MacPowerToysCore"], path: "Sources/Translation"),
        .target(name: "MacPowerToysDictation", dependencies: ["MacPowerToysCore"], path: "Sources/Dictation"),
        .target(name: "MacPowerToysPomodoro", dependencies: ["MacPowerToysCore"], path: "Sources/Pomodoro"),
        .target(name: "MacPowerToysRecording", dependencies: ["MacPowerToysCore"], path: "Sources/Recording"),
        .target(name: "MacPowerToysScreenCapture", dependencies: ["MacPowerToysCore"], path: "Sources/ScreenCapture"),
        .executableTarget(
            name: "AppShell",
            dependencies: [
                "MacPowerToysCore",
                "MacPowerToysInputMethod",
                "MacPowerToysMonitor",
                "MacPowerToysTranslation",
                "MacPowerToysDictation",
                "MacPowerToysPomodoro",
                "MacPowerToysRecording",
                "MacPowerToysScreenCapture"
            ],
            path: "Sources/AppShell"
        ),
        .testTarget(name: "CoreTests", dependencies: ["MacPowerToysCore"], path: "Tests/CoreTests"),
        .testTarget(name: "AppShellTests", dependencies: ["AppShell"]),
        .testTarget(name: "InputMethodTests", dependencies: ["MacPowerToysInputMethod", "MacPowerToysCore"],
                    path: "Tests/InputMethodTests"),
        .testTarget(name: "MonitorTests", dependencies: ["MacPowerToysMonitor", "MacPowerToysCore"],
                    path: "Tests/MonitorTests"),
        .testTarget(name: "TranslationTests", dependencies: ["MacPowerToysTranslation", "MacPowerToysCore"],
                    path: "Tests/TranslationTests"),
        .testTarget(name: "DictationTests", dependencies: ["MacPowerToysDictation", "MacPowerToysCore"],
                    path: "Tests/DictationTests"),
        .testTarget(name: "PomodoroTests", dependencies: ["MacPowerToysPomodoro", "MacPowerToysCore"],
                    path: "Tests/PomodoroTests"),
        .testTarget(name: "RecordingTests", dependencies: ["MacPowerToysRecording", "MacPowerToysCore"],
                    path: "Tests/RecordingTests"),
        .testTarget(name: "ScreenCaptureTests", dependencies: ["MacPowerToysScreenCapture", "MacPowerToysCore"],
                    path: "Tests/ScreenCaptureTests")
    ],
    swiftLanguageModes: [.v6]
)
