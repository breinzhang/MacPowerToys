import Foundation
import MacPowerToysCore
import Testing

@Test func applicationMetadata() throws {
    let url = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Info.plist")
    let data = try Data(contentsOf: url)
    let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(plist["CFBundleIdentifier"] as? String == AppIdentity.bundleIdentifier)
    #expect(plist["LSMinimumSystemVersion"] as? String == AppIdentity.minimumSystemVersion)
    #expect(plist["LSUIElement"] as? Bool == true)
}

@Test func runtimePlatform() {
    var system = utsname()
    #expect(uname(&system) == 0)
    let machine = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    #expect(machine == AppIdentity.architecture)
    #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26)
}
