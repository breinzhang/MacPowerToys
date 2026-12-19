import Carbon
import SwiftUI
import MacPowerToysCore

@MainActor
final class StatusBarController: NSObject {
    private enum Destination { case main, timer, processes, recording }
    let primary = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private(set) var timeItem: NSStatusItem?
    let panel = NonActivatingPanel()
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
        primary.button?.target = self
        primary.button?.action = #selector(mainClicked)
        model.onChange = { [weak self] menu in self?.update(menu) }
        keys.onTransition = { [weak self] action, down in
            guard down, let self, let listening = self.model.recordingKey,
                  let combo = self.model.state.hotkeys[action] else { return }
            self.model.bind(listening, to: combo)
        }
        update(model.state.menu)
    }

    private func update(_ menu: MainMenuPresentationState) {
        if let seconds = menu.timerSeconds {
            if timeItem == nil {
                timeItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let button = timeItem?.button
                button?.target = self
                button?.action = #selector(timerClicked)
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
        if destination == .timer && !menu.pomodoroEnabled { dismiss() }
    }

    @objc private func mainClicked() { toggle(.main) }
    @objc private func timerClicked() { toggle(.timer) }

    private func toggle(_ next: Destination) {
        let previous = destination
        dismiss()
        guard next != previous, let anchor = primary.button else { return }
        destination = next
        switch next {
        case .main:
            panel.present(MainMenuPanelView(model: model,
                timer: { [weak self] in self?.toggle(.timer) },
                processes: { [weak self] in self?.toggle(.processes) },
                recording: { [weak self] in self?.toggle(.recording) },
                settings: { [weak self] in self?.showSettings() }), under: anchor)
        case .timer:
            panel.present(TimerPreview(model: model), under: timeItem?.button ?? anchor)
        case .processes, .recording:
            panel.present(ContentUnavailableView(next == .processes ? "进程列表暂未接入" : "独立录音暂未接入",
                systemImage: next == .processes ? "list.bullet" : "mic").frame(width: 300, height: 150), under: anchor)
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.dismiss()
        }) { monitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: mask.union(.keyDown), handler: { [weak self] event in
            if event.type == .keyDown {
                guard let self, self.panel.isVisible, self.model.recordingKey == nil,
                      event.keyCode == kVK_Escape else { return event }
                self.dismiss()
                return nil
            }
            if let self, event.window !== self.panel, event.window !== self.primary.button?.window,
               event.window !== self.timeItem?.button?.window { self.dismiss() }
            return event
        }) { monitors.append(token) }
    }

    private func showSettings() {
        dismiss()
        if let window = settings.window { dock.present(window) }
    }

    private func dismiss() {
        destination = nil
        panel.orderOut(nil)
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    func shutdown() {
        dismiss()
        if let timeItem { NSStatusBar.system.removeStatusItem(timeItem) }
        NSStatusBar.system.removeStatusItem(primary)
        keys.shutdown()
    }
}
