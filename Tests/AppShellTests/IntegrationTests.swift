import AppKit
import SwiftUI
import AVFoundation
@testable import MacPowerToysPomodoro
import MacPowerToysRecording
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

@Suite(.serialized) @MainActor
struct WindowIntegrationTests {
    @Observable final class Layout { var expanded = true }
    @Test func statusItemsAndPanels() async {
        _ = await #expect(processExitsWith: .exitCode(42)) {
            try await WindowIntegrationTests.checkStatusItems()
            exit(42)
        }
    }

    private static func checkStatusItems() async throws {
        _ = NSApplication.shared
        let keys = CarbonHotkeyManager()
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(directory: root)
        guard case .loaded(var document) = await store.load() else { throw SettingsError.storage }
        document.modules = document.modules.mapValues { _ in false }
        document.modules[.monitor] = true
        document.modules[.pomodoro] = true
        try await store.save(document)
        var snapshot = PomodoroSnapshot()
        snapshot.state = .paused
        snapshot.durationMs = 1_500_000
        snapshot.remainingMs = 1_500_000
        snapshot.cycleTarget = 4
        try SnapshotFile(directory: root).save(snapshot)
        let model = await ShellModel.launch(store: store, manager: keys)
        let status = StatusBarController(model: model, keys: keys)
        defer { status.shutdown() }
        let button = try #require(status.primary.button)
        try #require(button.image?.isTemplate == true)
        try #require(status.timeItem != nil)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        button.performClick(nil)
        try #require(status.panel.isVisible)
        try #require(status.panel.frame.width > 300)
        try #require(!status.panel.isKeyWindow)
        try #require(Mirror(reflecting: model.monitorModel).descendant("_menu") as? Bool == true)
        button.performClick(nil)
        try #require(!status.panel.isVisible)
        model.setModule(.monitor, enabled: false)
        try #require(Mirror(reflecting: model.monitorModel).descendant("_menu") as? Bool == false)
        let timer = try #require(status.timeItem?.button)
        try #require(timer.title == "25:00")
        button.performClick(nil)
        try #require(status.panel.isVisible)
        timer.performClick(nil)
        try #require(status.hud.isVisible)
        try #require(status.hud.canBecomeKey)
        try #require(status.hud.frame.size == CGSize(width: 344, height: 178))
        try #require(!status.panel.isVisible)
        try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        model.setModule(.pomodoro, enabled: false)
        try #require(status.timeItem == nil)
        try #require(!status.panel.isVisible)
        try #require(!status.hud.isVisible)
        try #require(status.primary.button === button)
        try #require(model.state.remainingSeconds == 1500)
        model.setModule(.pomodoro, enabled: true)
        try #require(status.timeItem?.button?.title == "25:00")
        await model.terminate()
    }

    @Test func monitorPanelKeepsFrameAcrossSamples() async throws {
        _ = NSApplication.shared
        let keys = CarbonHotkeyManager()
        var state = AppShellState()
        state.enabled = [.monitor]
        let model = ShellModel(state: state, manager: keys, store: SettingsStore(directory: .temporaryDirectory))
        defer { keys.shutdown() }
        await model.lifecycle.markVerifiedActive()
        for _ in 0..<40 where model.monitorModel.snapshot == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(model.monitorModel.snapshot?.topProcesses.count == 10)
        let view = MainMenuPanelView(model: model, timer: {}, processes: {}, recording: {}, settings: {})
        let host = NSHostingView(rootView: view.fixedSize())
        let initialSize = host.fittingSize
        model.monitorModel.setMenuVisible(true)
        try await Task.sleep(for: .milliseconds(1250))
        try #require(model.monitorModel.snapshot?.topProcesses.first?.cpu.number != nil)
        #expect(initialSize.height > 500)
        #expect(host.fittingSize == initialSize)
        await model.lifecycle.enterSuspension(.terminating)
    }

    @Test func panelTracksContentSize() async throws {
        _ = NSApplication.shared
        struct Content: View {
            let layout: Layout
            var body: some View {
                Color.clear.frame(width: 364, height: layout.expanded ? 420 : 180)
            }
        }
        let layout = Layout()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let panel = NonActivatingPanel()
        defer {
            panel.orderOut(nil)
            NSStatusBar.system.removeStatusItem(item)
        }
        panel.present(Content(layout: layout), under: try #require(item.button))
        let expanded = panel.frame
        let bounds = try #require(panel.screen?.visibleFrame)
        for enabled in [false, true] {
            let previous = panel.frame.height
            layout.expanded = enabled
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
    }

    @Test func moduleAssembly() async {
        _ = await #expect(processExitsWith: .exitCode(42)) {
            try await WindowIntegrationTests.checkAssembly()
            exit(42)
        }
    }

    private static func checkAssembly() async throws {
        _ = NSApplication.shared
        let path = try #require(realpath(URL.temporaryDirectory.path, nil))
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path)).appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(directory: root)
        guard case .loaded(var document) = await store.load() else { throw SettingsError.storage }
        document.modules = document.modules.mapValues { _ in false }
        document.modules[.recording] = true
        document.modules[.pomodoro] = true
        document.hotkeys[.recording]?.enabled = false
        document.recordingPreferences.audioDirectoryBookmarkBase64 =
            try root.bookmarkData(options: .withSecurityScope).base64EncodedString()
        document.recordingPreferences.audioDirectoryDisplayPath = root.path
        document.pomodoroPreferences.showCountdown = false
        try await store.save(document)
        let id = UUID().uuidString
        let folder = root.appending(path: ".MacPowerToys-" + id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let audio = folder.appending(path: id + "-0.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let file = try AVAudioFile(forWriting: audio, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        try file.write(from: buffer)
        file.close()
        let keys = CarbonHotkeyManager()
        defer { keys.shutdown() }
        let model = await ShellModel.launch(store: store, manager: keys)
        try #require(model.recordingController.phase == .recover)
        let status = StatusBarController(model: model, keys: keys)
        defer { status.shutdown() }
        let timer = try #require(model.pomodoroModel)
        try #require(!timer.showCountdown)
        timer.setCountdown(true)
        var preferences = timer.display.preferences
        preferences.focusMinutes = 35
        await timer.update(preferences, save: model.savePomodoro)
        var recording = document.recordingPreferences
        recording.outputMode = .clipboard
        model.saveRecording(recording)
        await model.drainSettingsChanges()
        let settings = SettingsRootView(model: model)
        for section in SettingsSection.allCases {
            model.section = section
            let host = NSHostingView(rootView: settings.detail(section))
            try #require(host.fittingSize.width.isFinite)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while (!model.document.pomodoroPreferences.showCountdown || !status.recordingPanel.isVisible)
                && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(status.recordingPanel.isVisible)
        status.primary.button?.performClick(nil)
        status.primary.button?.performClick(nil)
        try #require(status.recordingPanel.isVisible)
        guard case .loaded(let saved) = await store.load() else { throw SettingsError.storage }
        try #require(saved.pomodoroPreferences.showCountdown)
        try #require(saved.pomodoroPreferences.focusMinutes == 35)
        try #require(saved.recordingPreferences == recording)
        let revisions = await model.lifecycle.state.configRevisions
        try #require(revisions[.recording] == 1)
        try #require(revisions[.pomodoro, default: 0] == 0)
        let profile = AIServiceProfile.localTemplate()
        try await store.upsertProfile(profile, role: .recordingASR)
        let limit = ContinuousClock.now + .seconds(2)
        while await model.lifecycle.state.configRevisions[.recording] == 1, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await model.lifecycle.state.configRevisions[.recording] == 2)
        try #require(model.document.aiServices[.recordingASR]?.profiles.first?.id == profile.id)
        let cleaner = try #require(model.cleaner)
        let plan = try await cleaner.plan([.pomodoro])
        await timer.session.refreshDay(.distantPast)
        try #require(FileManager.default.fileExists(atPath: plan.path(.pomodoro).path))
        try #require(await model.clean(plan).isEmpty)
        try #require(model.pomodoroModel == nil)
        await model.terminate()
        try #require(!FileManager.default.fileExists(atPath: root.appending(path: "pomodoro.json").path))
        try #require(FileManager.default.fileExists(atPath: audio.path))
    }

    // Closing the last regular window can stop the SwiftPM helper's main run loop.
    @Test func lastWindowRestoresAccessoryPolicy() async {
        _ = await #expect(processExitsWith: .exitCode(42)) {
            await MainActor.run {
                let application = NSApplication.shared
                let keys = CarbonHotkeyManager()
                var state = AppShellState()
                state.enabled = [.monitor]
                let model = ShellModel(state: state, manager: keys, store: SettingsStore(directory: .temporaryDirectory))
                let status = StatusBarController(model: model, keys: keys)
                application.setActivationPolicy(.accessory)
                status.showSettings()
                guard let settings = application.windows.first(where: { $0.title == "MacPowerToys 设置" }),
                      settings.isVisible, application.activationPolicy() == .regular,
                      application.applicationIconImage != nil else { exit(6) }
                settings.close()
                guard application.activationPolicy() == .accessory else { exit(7) }
                status.showProcesses()
                guard status.processes.isVisible, application.activationPolicy() == .regular,
                      Mirror(reflecting: model.monitorModel).descendant("_window") as? Bool == true else { exit(1) }
                let button = status.primary.button!
                button.performClick(nil)
                guard status.panel.isVisible else { exit(2) }
                button.performClick(nil)
                status.processes.close()
                guard application.activationPolicy() == .accessory,
                      Mirror(reflecting: model.monitorModel).descendant("_window") as? Bool == false else { exit(3) }
                let coordinator = AccessoryDockCoordinator()
                let windows = (0..<2).map { _ in
                    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 100),
                                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    return window
                }
                for window in windows { coordinator.present(window) }
                windows[0].close()
                guard application.activationPolicy() == .regular else { exit(4) }
                windows[1].close()
                guard application.activationPolicy() == .accessory else { exit(5) }
                status.shutdown()
                exit(42)
            }
        }
    }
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
