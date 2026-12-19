import AppKit
import Carbon
import Testing
import MacPowerToysCore
@testable import AppShell

@MainActor @Test func registerReplaceRelease() throws {
    _ = NSApplication.shared
    let manager = CarbonHotkeyManager()
    defer { manager.shutdown() }
    let first = KeyCombo(keyCode: UInt32(kVK_F18), carbonModifiers: UInt32(controlKey | optionKey),
                         display: "⌃⌥F18", enabled: true)
    let second = KeyCombo(keyCode: UInt32(kVK_F19), carbonModifiers: first.carbonModifiers,
                          display: "⌃⌥F19", enabled: true)
    try manager.replace(.dictation, with: first)
    try manager.replace(.recording, with: second)
    #expect(throws: HotkeyError.unavailable) { try manager.replace(.dictation, with: second) }
    #expect(throws: HotkeyError.unavailable) { try manager.replace(.ocrTranslate, with: first) }
    try manager.replace(.recording, with: nil)
    try manager.replace(.dictation, with: second)
    try manager.replace(.recording, with: first)
    manager.shutdown()
    try manager.replace(.dictation, with: first)
}

@MainActor @Test func brandRendering() throws {
    _ = NSApplication.shared
    for (source, size, template) in [(BrandImages.mark, NSSize(width: 22, height: 22), true),
                                     (BrandImages.dock, NSSize(width: 512, height: 512), false),
                                     (BrandImages.tomato, NSSize(width: 18, height: 19), false)] {
        let image = try #require(source)
        #expect(image.isTemplate == template)
        #expect(image.size == size)
        let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(bitmap.width == Int(size.width * 2))
        #expect(bitmap.height == Int(size.height * 2))
        let rep = NSBitmapImageRep(cgImage: bitmap)
        #expect((rep.colorAt(x: bitmap.width / 2, y: bitmap.height / 2)?.alphaComponent ?? 0) > 0)
    }
}

@MainActor @Test func nonActivating() {
    _ = NSApplication.shared
    let panel = NonActivatingPanel()
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(!panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
}

@MainActor @Test func statusItemsAndPanels() async throws {
    _ = NSApplication.shared
    let keys = CarbonHotkeyManager()
    var state = AppShellState()
    state.enabled = [.monitor, .pomodoro]
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = ShellModel(state: state, manager: keys, store: SettingsStore(directory: root))
    let status = StatusBarController(model: model, keys: keys)
    defer { status.shutdown() }
    let button = try #require(status.primary.button)
    #expect(button.image?.isTemplate == true)
    #expect(status.timeItem == nil)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    button.performClick(nil)
    #expect(status.panel.isVisible)
    #expect(status.panel.frame.width > 300)
    #expect(!status.panel.isKeyWindow)
    let runningHeight = status.panel.frame.height
    button.performClick(nil)
    #expect(!status.panel.isVisible)
    model.setModule(.monitor, enabled: false)
    model.preview(true)
    let timer = try #require(status.timeItem?.button)
    #expect(timer.title == "25:00")
    button.performClick(nil)
    #expect(status.panel.frame.height < runningHeight)
    timer.performClick(nil)
    #expect(status.panel.isVisible)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
    model.setModule(.pomodoro, enabled: false)
    #expect(status.timeItem == nil)
    #expect(!status.panel.isVisible)
    #expect(status.primary.button === button)
    #expect(model.state.remainingSeconds == 1500)
    model.setModule(.pomodoro, enabled: true)
    #expect(status.timeItem?.button?.title == "25:00")
    await model.terminate()
}

@MainActor @Test func panelTracksContentSize() async throws {
    _ = NSApplication.shared
    let keys = CarbonHotkeyManager()
    var state = AppShellState()
    state.enabled = [.monitor, .pomodoro]
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = ShellModel(state: state, manager: keys, store: SettingsStore(directory: root))
    let status = StatusBarController(model: model, keys: keys)
    defer { status.shutdown() }
    let button = try #require(status.primary.button)
    button.performClick(nil)
    let panel = status.panel
    let expanded = panel.frame
    let bounds = try #require(panel.screen?.visibleFrame)
    for enabled in [false, true] {
        let previous = panel.frame.height
        model.setModule(.monitor, enabled: enabled)
        let deadline = ContinuousClock.now + .seconds(2)
        while panel.frame.height == previous && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(panel.isVisible)
        #expect(panel.frame.maxY == expanded.maxY, "原始 \(expanded) 当前 \(panel.frame) 屏幕 \(bounds)")
        #expect(bounds.contains(panel.frame))
        if enabled {
            #expect(panel.frame.height == expanded.height)
        } else {
            #expect(panel.frame.height < expanded.height)
        }
    }
    await model.terminate()
}

@MainActor @Test func lastWindowRestoresAccessoryPolicy() {
    let application = NSApplication.shared
    let original = application.activationPolicy()
    defer {
        if application.activationPolicy() != original { application.setActivationPolicy(original) }
    }
    let coordinator = AccessoryDockCoordinator()
    let windows = (0..<2).map { _ in
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
    for window in windows { coordinator.present(window) }
    #expect(application.activationPolicy() == .regular)
    windows[0].close()
    #expect(application.activationPolicy() == .regular)
    windows[1].close()
    #expect(application.activationPolicy() == .accessory)
}

@MainActor @Test func deinitReleasesHotkey() throws {
    _ = NSApplication.shared
    let combo = KeyCombo(keyCode: UInt32(kVK_F17), carbonModifiers: UInt32(controlKey | optionKey),
                         display: "⌃⌥F17", enabled: true)
    var manager: CarbonHotkeyManager? = CarbonHotkeyManager()
    try manager?.replace(.recording, with: combo)
    weak let reference = manager
    manager = nil
    #expect(reference == nil)
    let replacement = CarbonHotkeyManager()
    defer { replacement.shutdown() }
    try replacement.replace(.recording, with: combo)
}
