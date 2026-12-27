import SwiftUI
import AppKit
import AVFoundation
import Carbon
import Testing
import MacPowerToysCore
@testable import AppShell
@testable import MacPowerToysInputMethod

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
    #expect(model.inputMethodRulesController.onChange == nil)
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

@MainActor @Test func shellInputMethodAssembly() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = SettingsStore(directory: root)
    let manager = CarbonHotkeyManager()
    defer {
        manager.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    document.modules[.inputMethod] = true
    let rule = InputMethodRuleRecord(bundleID: "org.example.editor", displayName: "Editor",
                                     sourceID: "com.apple.keylayout.ABC", sourceName: "ABC")
    document.inputMethodRules = [rule]
    try await store.save(document)
    let model = await ShellModel.launch(store: store, manager: manager)
    let controller = model.inputMethodRulesController
    #expect(controller.onChange != nil)
    #expect(controller.rules == [rule])
    #expect(controller.moduleEnabled)
    model.observer?.stop()
    await model.observer?.drain()
    await model.lifecycle.enterSuspension(.sleep)
    #expect(await model.lifecycle.beginOperation(module: .inputMethod, configRevision: 0) == nil)

    func checkEnabled(_ enabled: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let state = await model.lifecycle.state
            if state.enabled.contains(.inputMethod) == enabled,
               model.state.enabled.contains(.inputMethod) == enabled,
               controller.moduleEnabled == enabled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.moduleEnabled == enabled)
        #expect(model.state.enabled.contains(.inputMethod) == enabled)
        #expect(await model.lifecycle.state.enabled.contains(.inputMethod) == enabled)
        guard case .loaded(let saved) = await store.load() else { Issue.record("读取失败"); return }
        #expect(saved.modules[.inputMethod] == enabled)
    }

    try await controller.setModuleEnabled(false)
    try await checkEnabled(false)
    try await controller.setEnabled(false, bundleID: rule.bundleID)
    model.setModule(.monitor, enabled: true)
    model.setModule(.inputMethod, enabled: true)
    try await checkEnabled(true)
    #expect(await model.lifecycle.state.suspensionReasons.contains(.sleep))
    let cleaner = try #require(model.cleaner)
    let plan = try await cleaner.plan([.backups])
    #expect(await model.clean(plan).isEmpty)
    #expect(controller.onChange != nil)
    await model.terminate()
    #expect(controller.onChange == nil)
    #expect(await model.lifecycle.state.suspensionReasons.contains(.terminating))
    guard case .loaded(let saved) = await store.load() else { Issue.record("读取失败"); return }
    #expect(saved.modules[.monitor] == true)
    #expect(saved.inputMethodRules == controller.rules)
    #expect(saved.inputMethodRules.first?.enabled == false)
}

@MainActor @Test func rapidInputMethodChangesDrainInOrder() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = SettingsStore(directory: root)
    let manager = CarbonHotkeyManager()
    defer {
        manager.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    try await store.save(document)
    let model = await ShellModel.launch(store: store, manager: manager)
    model.observer?.stop()
    await model.observer?.drain()
    await model.lifecycle.enterSuspension(.sleep)
    let controller = model.inputMethodRulesController

    func verify(_ expected: Bool) async throws {
        // 服务没有公开开关读接口，锁屏时也无法用前台切换结果判断。
        let service = Mirror(reflecting: model.switchingService)
        let enabled = try #require(service.descendant("_enabled") as? Bool)
        #expect(enabled == expected)
        #expect(controller.moduleEnabled == expected)
        #expect(model.state.enabled.contains(.inputMethod) == expected)
        #expect(await model.lifecycle.state.enabled.contains(.inputMethod) == expected)
        guard case .loaded(let saved) = await store.load() else { Issue.record("读取失败"); return }
        #expect(saved.modules[.inputMethod] == expected)
    }

    for target in [true, false] {
        for index in 0..<24 {
            let enabled = index.isMultiple(of: 2)
            model.setModule(.inputMethod, enabled: enabled)
            if index.isMultiple(of: 3) { try await controller.setModuleEnabled(!enabled) }
        }
        model.setModule(.inputMethod, enabled: target)
        await model.drainSettingsChanges()
        try await verify(target)

        await model.lifecycle.setModuleEnabled(.inputMethod, enabled: !target)
        model.setModule(.inputMethod, enabled: target)
        await model.drainSettingsChanges()
        try await verify(target)
    }

    for index in 0..<25 { model.setModule(.inputMethod, enabled: index.isMultiple(of: 2)) }
    await model.terminate()
    try await verify(true)
    #expect(controller.onChange == nil)
    #expect(await model.lifecycle.state.suspensionReasons.contains(.terminating))
}

@MainActor @Test func shellTranslationAssembly() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = SettingsStore(directory: root)
    let keys = CarbonHotkeyManager()
    defer {
        keys.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    document.modules[.translation] = true
    let actions: [HotkeyAction] = [.ocrTranslate]
    for action in actions { document.hotkeys[action]?.enabled = false }
    try await store.save(document)
    let model = await ShellModel.launch(store: store, manager: keys)
    let status = StatusBarController(model: model, keys: keys)
    defer { status.shutdown() }
    let coordinator = model.translationCoordinator
    func task(_ name: String) -> Task<Void, Never>? {
        Mirror(reflecting: coordinator).descendant(name) as? Task<Void, Never>
    }
    #expect(task("observer") != nil)
    // 在主线程让出执行权前取消，避免测试请求屏幕录制权限或读取真实选区。
    for action in actions {
        keys.onTransition(action, false)
        #expect(task("launch") == nil)
        keys.onTransition(action, true)
        #expect(task("launch") != nil)
        coordinator.dismiss()
    }
    model.setModule(.translation, enabled: false)
    #expect(task("observer") == nil)
    for action in actions { keys.onTransition(action, true) }
    #expect(task("launch") == nil)
    await model.drainSettingsChanges()
    #expect(await !model.lifecycle.state.enabled.contains(.translation))
    model.setModule(.translation, enabled: true)
    await model.drainSettingsChanges()
    #expect(await model.lifecycle.state.enabled.contains(.translation))
    #expect(task("observer") != nil)

    await model.lifecycle.markVerifiedActive()
    let operation = await model.lifecycle.beginOperation(module: .translation, configRevision: 0)
    let token = try #require(operation)
    document.translationPreferences.targetLanguage = "英语"
    try await store.save(document)
    func expectRevision(_ revision: UInt64) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await model.lifecycle.state.configRevisions[.translation] == revision { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("翻译配置修订号未更新至 \(revision)")
    }
    try await expectRevision(1)
    #expect(await !model.lifecycle.validateCommit(token: token))
    try await store.upsertProfile(.localTemplate(), role: .translate)
    try await expectRevision(2)
    let cleaner = try #require(model.cleaner)
    let plan = try await cleaner.plan([.backups])
    let observer = try #require(task("observer"))
    #expect(await model.clean(plan).isEmpty)
    #expect(observer.isCancelled)
    #expect(task("observer") != nil)
    keys.onTransition(.ocrTranslate, true)
    await model.terminate()
    #expect(task("launch") == nil)
    #expect(task("observer") == nil)
    keys.onTransition(.ocrTranslate, true)
    #expect(task("launch") == nil)
}

@MainActor @Test func dictationSettingsAssembly() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let manager = CarbonHotkeyManager()
    defer {
        manager.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    let store = SettingsStore(directory: root)
    var state = AppShellState()
    state.enabled = [.dictation]
    state.hotkeys[.dictation]?.enabled = false
    let model = ShellModel(state: state, manager: manager, store: store)
    model.section = .dictation
    let view = NSHostingView(rootView: SettingsRootView(model: model).detail(.dictation))
    #expect(view.fittingSize.height > 0)
    let clipboard = NSPasteboard.general.changeCount
    let window = NSApp.keyWindow
    model.startDictation()
    model.releaseDictation()
    #expect(NSPasteboard.general.changeCount == clipboard)
    #expect(NSApp.keyWindow === window)
    model.saveDictationPolish(false)
    await model.drainSettingsChanges()
    #expect(!model.document.dictationPreferences.polishEnabled)
    #expect(await SettingsStore(directory: root).load() == .loaded(model.document))
    #expect(await model.lifecycle.state.configRevisions[.dictation] == 1)
    try await store.upsertProfile(.localTemplate(), role: .dictationASR, newCredential: nil)
    await model.refreshServiceSettings()
    #expect(await model.lifecycle.state.configRevisions[.dictation] == 2)
    await model.terminate()
}

@MainActor @Test func dictationHotkeySafety() async throws {
    _ = NSApplication.shared
    let manager = CarbonHotkeyManager()
    var state = AppShellState()
    state.enabled = [.dictation]
    let store = SettingsStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let model = ShellModel(state: state, manager: manager, store: store)
    let controller = StatusBarController(model: model, keys: manager)
    defer { controller.shutdown() }
    let clipboard = NSPasteboard.general.changeCount
    let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    manager.onTransition(.dictation, true)
    #expect(!model.dictationActive)
    manager.onTransition(.dictation, false)
    if !AXIsProcessTrusted() {
        await model.verifySession()
        manager.onTransition(.dictation, true)
        #expect(model.error?.contains("辅助功能") == true)
        #expect(!model.dictationActive)
        manager.onTransition(.dictation, false)
    }
    await model.terminate()
    manager.onTransition(.dictation, true)
    #expect(!model.dictationActive)
    #expect(NSPasteboard.general.changeCount == clipboard)
    #expect(AVCaptureDevice.authorizationStatus(for: .audio) == microphone)
}

@Test func hotkeyHoldValidatorAcceptsLeftAndRightModifiers() {
    let required = UInt32(controlKey | optionKey)
    #expect(HotkeyHoldValidator.modifiersHeld(UInt32(controlKey | optionKey), required: required))
    #expect(HotkeyHoldValidator.modifiersHeld(UInt32(rightControlKey | rightOptionKey), required: required))
    #expect(HotkeyHoldValidator.modifiersHeld(UInt32(controlKey | rightOptionKey), required: required))
    #expect(HotkeyHoldValidator.modifiersHeld(UInt32(rightControlKey | optionKey), required: required))
    #expect(!HotkeyHoldValidator.modifiersHeld(UInt32(controlKey), required: required))
    #expect(!HotkeyHoldValidator.modifiersHeld(UInt32(optionKey), required: required))
    #expect(!HotkeyHoldValidator.modifiersHeld(0, required: required))
    let shiftCmd = UInt32(shiftKey | cmdKey)
    #expect(HotkeyHoldValidator.modifiersHeld(UInt32(rightShiftKey | cmdKey), required: shiftCmd))
    #expect(!HotkeyHoldValidator.modifiersHeld(UInt32(rightShiftKey), required: shiftCmd))
}

@MainActor @Test func shellScreenCaptureAssembly() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let store = SettingsStore(directory: root)
    let keys = CarbonHotkeyManager()
    defer {
        keys.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules = document.modules.mapValues { _ in false }
    document.modules[.screenCapture] = true
    document.hotkeys[.screenCapture]?.enabled = false
    document.hotkeys[.scrollingCapture]?.enabled = false
    try await store.save(document)

    let model = await ShellModel.launch(store: store, manager: keys)
    let status = StatusBarController(model: model, keys: keys)
    defer { status.shutdown() }

    let view = NSHostingView(rootView: SettingsRootView(model: model).detail(.screenCapture))
    #expect(view.fittingSize.height > 0)

    var updated = model.document.screenCapturePreferences
    updated.imageFormat = .jpeg
    updated.jpegQuality = 0.85
    updated.maxScrollHeightPixels = 30_000
    model.saveScreenCapture(updated)
    await model.drainSettingsChanges()
    #expect(model.document.screenCapturePreferences == updated)
    #expect(await model.lifecycle.state.configRevisions[.screenCapture] == 1)
    guard case .loaded(let saved) = await store.load() else { Issue.record("读取失败"); return }
    #expect(saved.screenCapturePreferences == updated)

    func task(_ name: String) -> Task<Void, Never>? {
        Mirror(reflecting: model.screenCaptureCoordinator!).descendant(name) as? Task<Void, Never>
    }
    #expect(task("lifecycleObserver") != nil)

    // Cancel before yielding so tests never trigger screen capture permission prompts.
    for action in [HotkeyAction.screenCapture, .scrollingCapture] {
        keys.onTransition(action, true)
        #expect(task("launchTask") != nil)
        model.screenCaptureCoordinator.dismiss()
        #expect(task("launchTask") == nil)
    }

    model.setModule(.screenCapture, enabled: false)
    #expect(task("lifecycleObserver") == nil)
    keys.onTransition(.screenCapture, true)
    #expect(task("launchTask") == nil)

    await model.terminate()
    #expect(task("lifecycleObserver") == nil)
}
