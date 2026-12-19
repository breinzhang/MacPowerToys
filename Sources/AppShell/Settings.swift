import SwiftUI
import AVFoundation
import Carbon
import UserNotifications
import MacPowerToysCore

@MainActor
final class AccessoryDockCoordinator: NSObject {
    private var windows = Set<ObjectIdentifier>()

    func present(_ window: NSWindow) {
        if windows.insert(ObjectIdentifier(window)).inserted {
            NotificationCenter.default.addObserver(self, selector: #selector(closing),
                name: NSWindow.willCloseNotification, object: window)
        }
        NSApp.applicationIconImage = BrandImages.dock
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func closing(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: note.name, object: window)
        windows.remove(ObjectIdentifier(window))
        if windows.isEmpty, NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: ShellModel
    private var monitor: Any?

    init(model: ShellModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsRootView(model: model)))
        window.title = "MacPowerToys 设置"
        window.setContentSize(NSSize(width: 790, height: 640))
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func windowDidBecomeKey(_ notification: Notification) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let model = self?.model, let action = model.recordingKey else { return event }
            if event.keyCode == kVK_Escape {
                model.recordingKey = nil
                return nil
            }
            let flags = event.modifierFlags
            var modifiers: UInt32 = 0
            var display = ""
            for (flag, value, glyph) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                         (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
                where flags.contains(flag) {
                modifiers |= UInt32(value)
                display += glyph
            }
            guard modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else {
                model.error = "请同时按下 Control、Option 或 Command。"
                return nil
            }
            guard let key = event.charactersIgnoringModifiers?.uppercased(),
                  let first = key.unicodeScalars.first else {
                model.error = "无法识别按键，请换一个按键。"
                return nil
            }
            let code = Int(event.keyCode)
            let special = [kVK_Space: "空格", kVK_Return: "↩", kVK_Delete: "⌫", kVK_Tab: "⇥",
                           kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
            let scalar = Int(first.value)
            let name = (0xF704...0xF726).contains(scalar) ? "F\(scalar - 0xF703)" : special[code] ?? key
            model.bind(action, to: KeyCombo(keyCode: UInt32(code), carbonModifiers: modifiers,
                                             display: display + name, enabled: true))
            return nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        model.recordingKey = nil
    }
}

struct SettingsRootView: View {
    let model: ShellModel
    @State private var section: SettingsSection? = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, id: \.self, selection: $section) { item in
                Text(item.title).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            let current = section ?? .general
            Form {
                if let module = current.module {
                    Section {
                        Toggle("启用" + current.title, isOn: Binding(
                            get: { model.state.enabled.contains(module) },
                            set: { model.setModule(module, enabled: $0) }))
                        LabeledContent("配置", value: "暂未提供")
                    }
                } else {
                    Section("全局快捷键") {
                        ForEach(HotkeyAction.allCases, id: \.self) { action in
                            if let combo = model.state.hotkeys[action] {
                                let listening = model.recordingKey == action
                                LabeledContent(action.title) {
                                    Button(listening ? "请按组合键" : combo.enabled ? combo.display : "录制快捷键") {
                                        model.error = nil
                                        model.recordingKey = listening ? nil : action
                                    }
                                    .accessibilityLabel(action.title + (listening ? "，请按组合键，Esc 取消" : "，录制快捷键"))
                                    .accessibilityValue(combo.enabled ? combo.display : "已关闭")
                                    Button("清除") {
                                        var disabled = combo
                                        disabled.enabled = false
                                        model.bind(action, to: disabled)
                                    }
                                    .disabled(!combo.enabled)
                                    .accessibilityLabel("清除" + action.title + "快捷键")
                                }
                            }
                        }
                    }
                    PermissionOverview()
                    Section("本机数据") {
                        Button("清理本机数据…") {}.disabled(true)
                    }
                }
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(current.title)
        }
        .frame(minWidth: 670, minHeight: 540)
        .onChange(of: section) { model.recordingKey = nil }
    }
}

private struct PermissionOverview: View {
    @State private var notifications = "待查询"
    @State private var microphone = "待查询"
    @State private var accessibility = false
    @State private var screen = false
    @State private var revision = 0

    var body: some View {
        Section("系统权限") {
            LabeledContent("辅助功能", value: accessibility ? "已允许" : "未授权")
            LabeledContent("屏幕录制", value: screen ? "已允许" : "未授权")
            LabeledContent("麦克风", value: microphone)
            LabeledContent("通知", value: notifications)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            revision += 1
        }
        .task(id: revision) {
            accessibility = AXIsProcessTrusted()
            screen = CGPreflightScreenCaptureAccess()
            microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: "已允许"
            case .notDetermined: "未请求"
            default: "未授权"
            }
            guard Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notifications = switch settings.authorizationStatus {
            case .authorized, .provisional: "已允许"
            case .notDetermined: "未请求"
            default: "未授权"
            }
        }
    }
}
