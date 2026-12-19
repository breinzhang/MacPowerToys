import AppKit
import AVFoundation
import Testing
import MacPowerToysCore
@testable import AppShell

@MainActor @Test(arguments: ["normal", "corrupt", "future"])
func shellCleanup(_ mode: String) async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let credentials = KeychainCredentialStore(servicePrefix: AppIdentity.bundleIdentifier + ".test." + UUID().uuidString)
    let manager = CarbonHotkeyManager()
    let store = SettingsStore(directory: root, credentials: credentials)
    defer {
        manager.shutdown()
        for role in AIServiceRole.allCases { try? credentials.removeAll(role: role) }
        try? FileManager.default.removeItem(at: root)
    }
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    try await store.save(document)
    for role in AIServiceRole.allCases {
        for _ in 0..<2 {
            try await store.upsertProfile(.localTemplate(), role: role, newCredential: Data(UUID().uuidString.utf8))
        }
    }
    if mode != "normal" {
        let payload = mode == "future" ? #"{"schemaVersion":99}"# : "{"
        try Data(payload.utf8).write(to: store.fileURL)
    }
    let original = try Data(contentsOf: store.fileURL)
    let model = await ShellModel.launch(store: store, manager: manager)
    #expect(model.state.enabled.isEmpty)
    #expect((model.readOnlyMessage == nil) == (mode == "normal"))
    #expect(model.state.hotkeys == document.hotkeys)
    let before = AVCaptureDevice.authorizationStatus(for: .audio)
    await model.refreshPermissions()
    #expect(model.permissions?[.accessibility] == (AXIsProcessTrusted() ? .granted : .denied))
    #expect(before == AVCaptureDevice.authorizationStatus(for: .audio))
    model.setModule(.monitor, enabled: true)
    let cleaner = try #require(model.cleaner)
    let plan = try await cleaner.plan(mode == "normal" ? Set(CleanupTarget.allCases) : [.settings])
    #expect(plan.credentialCount == 10)
    #expect(await cleaner.execute(plan, confirmed: false).isEmpty)
    if mode != "normal" { #expect(try Data(contentsOf: store.fileURL) == original) }
    #expect(await model.clean(plan).isEmpty)
    #expect(model.suppressWrites)
    await model.terminate()
    #expect(await model.lifecycle.state.suspensionReasons.contains(.terminating))
    #expect(await model.lifecycle.state.enabled.contains(.monitor) == (mode == "normal"))
    #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    for role in AIServiceRole.allCases { #expect(try credentials.count(role: role) == 0) }
}

@MainActor @Test func shellPersistsAndDrains() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let manager = CarbonHotkeyManager()
    defer {
        manager.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    let store = SettingsStore(directory: root)
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    var custom = HotkeyAction.dictation.defaultCombo
    custom.enabled = false
    document.hotkeys[.dictation] = custom
    try await store.save(document)
    let model = await ShellModel.launch(store: store, manager: manager)
    #expect(model.state.hotkeys[.dictation] == custom)
    let observer = try #require(model.observer)
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    await observer.drain()
    #expect(await model.lifecycle.state.suspensionReasons.contains(.sleep))
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    await observer.drain()
    #expect(await !model.lifecycle.state.suspensionReasons.contains(.sleep))
    model.setModule(.monitor, enabled: true)
    model.bind(.dictation, to: HotkeyAction.dictation.defaultCombo)
    await model.terminate()
    guard case .loaded(let result) = await store.load() else { Issue.record("读取失败"); return }
    #expect(result.modules[.monitor] == true)
    #expect(result.hotkeys[.dictation] == HotkeyAction.dictation.defaultCombo)
}
