import Carbon
import MacPowerToysMonitor
import MacPowerToysPomodoro
import MacPowerToysRecording
@preconcurrency import UserNotifications
import SwiftUI
import MacPowerToysCore

@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    private enum Destination { case main, timer }
    let primary = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private(set) var timeItem: NSStatusItem?
    let panel = NonActivatingPanel()
    let hud = NonActivatingPanel(interactive: true)
    let recordingPanel = NonActivatingPanel(interactive: true)
    private var recordingUpdates: Task<Void, Never>?
    private var notifications: TimerNotificationRouter?
    private(set) lazy var processes: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: MonitorWindowView(model: model.monitorModel))
        window.title = "系统监控"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }()
    private var destination: Destination?
    private var monitors: [Any] = []
    private let model: ShellModel
    private let keys: CarbonHotkeyManager
    private let dock = AccessoryDockCoordinator()
    private lazy var settings = SettingsWindowController(model: model)

    init(model: ShellModel, keys: CarbonHotkeyManager) {
        self.model = model
        self.keys = keys
        super.init()
        primary.button?.image = BrandImages.mark
        primary.button?.setAccessibilityLabel("MacPowerToys")
        primary.button?.setAccessibilityHelp("打开主菜单")
        primary.button?.target = self
        primary.button?.action = #selector(mainClicked)
        model.onChange = { [weak self] menu in self?.update(menu) }
        keys.onTransition = { [weak self] action, down in
            guard let self else { return }
            guard down else {
                if action == .dictation { model.releaseDictation() }
                return
            }
            if let listening = model.recordingKey, let combo = model.state.hotkeys[action] {
                model.bind(listening, to: combo)
                return
            }
            if action.module == .translation {
                guard model.state.enabled.contains(.translation), !model.cleaning, !model.suppressWrites else { return }
            }
            if action.module == .screenCapture {
                guard model.state.enabled.contains(.screenCapture), !model.cleaning, !model.suppressWrites else { return }
            }
            switch action {
            case .ocrTranslate: model.translationCoordinator.showRegion()
            case .recording: self.showRecording()
            case .dictation: model.startDictation()
            case .screenCapture:
                self.dismiss()
                model.screenCaptureCoordinator.startAreaCapture()
            case .scrollingCapture:
                self.dismiss()
                model.screenCaptureCoordinator.startScrollingCapture()
            }
        }
        model.screenCaptureCoordinator.onPresentEditorWindow = { [weak self] window in
            self?.dock.present(window)
        }
        model.openRecordingSettings = { [weak self] in
            self?.model.section = .recording
            self?.showSettings()
        }
        recordingUpdates = Task { [weak self, controller = model.recordingController] in
            for await idle in Observations({ controller.phase == .idle }) {
                guard let self, !Task.isCancelled else { return }
                if idle {
                    recordingPanel.orderOut(nil)
                    recordingPanel.contentView = nil
                } else if !recordingPanel.isVisible, let anchor = primary.button {
                    recordingPanel.present(RecordingView(controller: controller)
                        .glassEffect(.regular, in: .rect(cornerRadius: 18)), under: anchor, bottomCenter: true)
                }
            }
        }
        installNotifications()
        update(model.state.menu)
    }

    private func installNotifications() {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil,
              let delegate = UNUserNotificationCenter.current().delegate,
              !(delegate is TimerNotificationRouter) else { return }
        notifications = TimerNotificationRouter(delegate: delegate) { [weak self] in
            guard let self, model.state.menu.pomodoroEnabled, let timer = model.pomodoroModel,
                  timer.display.canAct, timer.display.snapshot.awaitingStartNotice,
                  destination != .timer else { return }
            toggle(.timer)
        }
        UNUserNotificationCenter.current().delegate = notifications
    }

    private func update(_ menu: MainMenuPresentationState) {
        if let seconds = menu.timerSeconds {
            if timeItem == nil {
                timeItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let button = timeItem?.button
                button?.target = self
                button?.action = #selector(timerClicked)
                button?.setAccessibilityHelp("打开番茄钟")
                button?.image = BrandImages.tomato
                button?.imagePosition = .imageLeading
                button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            }
            timeItem?.button?.title = seconds.timerText
            timeItem?.button?.setAccessibilityLabel("番茄钟，剩余\(seconds / 60)分\(seconds % 60)秒")
        } else if let timeItem {
            NSStatusBar.system.removeStatusItem(timeItem)
            self.timeItem = nil
        }
        if destination == .timer && (!menu.pomodoroEnabled || model.pomodoroModel == nil) { dismiss() }
    }

    @objc private func mainClicked() {
        Task { await model.pomodoroModel?.session.refreshDay() }
        guard NSApp.currentEvent?.type == .keyDown else { toggle(.main); return }
        dismiss()
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        if model.state.menu.monitorEnabled { _ = add("查看进程", #selector(showProcesses)) }
        if model.state.menu.pomodoroEnabled { _ = add("番茄钟", #selector(timerClicked)) }
        add("独立录音", #selector(showRecording)).isEnabled = model.state.enabled.contains(.recording)
        _ = add("设置", #selector(showSettings))
        _ = add("退出", #selector(quit))
        menu.popUp(positioning: nil, at: .zero, in: primary.button)
    }

    @objc func showProcesses() {
        dismiss()
        model.monitorModel.setWindowVisible(true)
        dock.present(processes)
    }

    func windowWillClose(_ notification: Notification) {
        model.monitorModel.setWindowVisible(false)
    }

    @objc private func showRecording() {
        dismiss()
        Task { await model.toggleRecording() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func timerClicked() {
        toggle(.timer)
        if hud.isVisible, NSApp.currentEvent?.type == .keyDown {
            hud.makeKey()
            hud.selectNextKeyView(nil)
        }
    }

    private func toggle(_ next: Destination) {
        let previous = destination
        dismiss()
        guard next != previous, let anchor = primary.button else { return }
        destination = next
        switch next {
        case .main:
            model.monitorModel.setMenuVisible(true)
            panel.present(MainMenuPanelView(model: model,
                timer: { [weak self] in self?.toggle(.timer) },
                processes: { [weak self] in self?.showProcesses() },
                recording: { [weak self] in self?.showRecording() },
                settings: { [weak self] in self?.showSettings() }), under: anchor)
        case .timer:
            guard let timer = model.pomodoroModel else {
                destination = nil
                Task { [weak self] in
                    guard let self else { return }
                    await model.openPomodoro()
                    if model.pomodoroModel != nil { toggle(.timer) }
                }
                return
            }
            installNotifications()
            hud.present(PomodoroHUDView(model: timer), under: timeItem?.button ?? anchor)
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            if self?.canDismiss == true { self?.dismiss() }
        }) { monitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: mask.union(.keyDown), handler: { [weak self] event in
            guard let self, canDismiss else { return event }
            if event.type == .keyDown {
                guard self.model.recordingKey == nil,
                      event.keyCode == kVK_Escape else { return event }
                self.dismiss()
                return nil
            }
            if event.window !== self.panel, event.window !== self.hud, event.window !== self.primary.button?.window,
               event.window !== self.timeItem?.button?.window { self.dismiss() }
            return event
        }) { monitors.append(token) }
    }

    @objc func showSettings() {
        dismiss()
        if let window = settings.window { dock.present(window) }
    }

    private var canDismiss: Bool {
        hud.attachedSheet == nil && NSApp.modalWindow == nil
    }

    private func dismiss() {
        if destination == .main { model.monitorModel.setMenuVisible(false) }
        hud.orderOut(nil)
        hud.contentView = nil
        panel.contentView = nil
        destination = nil
        panel.orderOut(nil)
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    func shutdown() {
        model.cancelDictation()
        dismiss()
        model.onChange = nil
        model.openRecordingSettings = nil
        model.screenCaptureCoordinator.onPresentEditorWindow = nil
        if let timeItem { NSStatusBar.system.removeStatusItem(timeItem) }
        NSStatusBar.system.removeStatusItem(primary)
        recordingUpdates?.cancel()
        recordingPanel.orderOut(nil)
        if let notifications { UNUserNotificationCenter.current().delegate = notifications.delegate }
        keys.shutdown()
    }
}

// Reuse the module delegate’s request-ID and lifecycle validation before presenting the HUD.
private final class TimerNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    let delegate: UNUserNotificationCenterDelegate
    let open: @MainActor @Sendable () -> Void

    init(delegate: UNUserNotificationCenterDelegate, open: @escaping @MainActor @Sendable () -> Void) {
        self.delegate = delegate
        self.open = open
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        if delegate.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: completion) == nil {
            completion([])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping @Sendable () -> Void) {
        if delegate.userNotificationCenter?(center, didReceive: response, withCompletionHandler: completion) == nil {
            completion()
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        userNotificationCenter(center, willPresent: response.notification) { [open] options in
            if options.contains(.banner) { Task { @MainActor in open() } }
        }
    }
}
