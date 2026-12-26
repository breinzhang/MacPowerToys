import MacPowerToysDictation
import SwiftUI
import Carbon
import MacPowerToysMonitor
import MacPowerToysPomodoro
import MacPowerToysRecording
import MacPowerToysScreenCapture
import MacPowerToysTranslation
import MacPowerToysCore
import MacPowerToysInputMethod

@MainActor
final class AccessoryDockCoordinator: NSObject {
    private var windows = Set<ObjectIdentifier>()

    func present(_ window: NSWindow) {
        if windows.insert(ObjectIdentifier(window)).inserted {
            NotificationCenter.default.addObserver(self, selector: #selector(closing),
                name: NSWindow.willCloseNotification, object: window)
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.applicationIconImage = BrandImages.dock
        NSApp.dockTile.display()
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
        Task { await model.refreshPermissions() }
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
    @Bindable var model: ShellModel
    @State private var showingAI = false

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, id: \.self, selection: $model.section) { item in
                Text(item.title).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170)
        } detail: {
            let current = model.section ?? .general
            VStack(alignment: .leading, spacing: 0) {
                if let module = current.module, module != .inputMethod, module != .dictation {
                    Toggle("启用" + current.title, isOn: Binding(
                        get: { model.state.enabled.contains(module) },
                        set: { model.setModule(module, enabled: $0) }))
                        .toggleStyle(.switch).padding()
                        .accessibilityHint("控制此模块及其快捷键")
                }
                detail(current)
                if current != .general, let error = model.error ?? model.readOnlyMessage {
                    Label(error, systemImage: "exclamationmark.triangle").padding()
                }
            }
            .disabled(current != .general && (model.suppressWrites || model.readOnlyMessage != nil || model.cleaning))
            .navigationTitle(current.title)
        }
        .frame(minWidth: 670, minHeight: 540)
        .onChange(of: model.section) { model.recordingKey = nil }
    }

    @ViewBuilder func detail(_ current: SettingsSection) -> some View {
        switch current {
        case .general: general
        case .inputMethod: InputMethodSettingsView(controller: model.inputMethodRulesController)
        case .monitor: MonitorSettingsView(model: model.monitorModel)
        case .translation: TranslationSettingsView(store: model.settingsStore, credentials: model.credentialStore)
        case .dictation:
            DictationSettingsView(
                enabled: Binding(get: { model.state.enabled.contains(.dictation) },
                                 set: { model.setModule(.dictation, enabled: $0) }),
                polish: Binding(get: { model.document.dictationPreferences.polishEnabled },
                                set: { model.saveDictationPolish($0) })
            ) {
                serviceSettings(.dictation)
            }
        case .recording:
            RecordingSettingsView(preferences: Binding(get: { model.document.recordingPreferences },
                                                       set: { model.saveRecording($0) })) {
                serviceSettings(.recording)
            }
        case .pomodoro:
            if let timer = model.pomodoroModel {
                PomodoroSettingsView(model: timer, save: model.savePomodoro)
            } else {
                ProgressView().task { await model.openPomodoro() }
            }
        case .screenCapture:
            ScreenCaptureSettingsView(preferences: Binding(
                get: { model.document.screenCapturePreferences },
                set: { model.saveScreenCapture($0) }
            ))
        }
    }

    private func serviceSettings(_ feature: DualRoleAISettingsView.Feature) -> some View {
        Section("AI 服务配置") {
            Button("配置识别与润色…") { showingAI = true }
                .sheet(isPresented: $showingAI, onDismiss: {
                    Task { await model.refreshServiceSettings() }
                }) {
                    VStack {
                        DualRoleAISettingsView(feature: feature, store: model.settingsStore,
                                               credentials: model.credentialStore)
                        Button("完成") { showingAI = false }.keyboardShortcut(.cancelAction)
                    }.padding().frame(width: 560, height: 560)
                }
        }
    }

    private var general: some View {
        Form {
            if let message = model.readOnlyMessage {
                Label(message, systemImage: "lock.fill")
            }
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
                            .accessibilityHint("按下组合键进行录制，按 Esc 取消")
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
            .disabled(model.readOnlyMessage != nil)
            PermissionOverview(snapshot: model.permissions)
            Section("本机数据") {
                if let cleaner = model.cleaner { CleanupButton(model: model, cleaner: cleaner) }
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
            }
        }
        .formStyle(.grouped)
    }
}

private struct PermissionOverview: View {
    let snapshot: PermissionSnapshot?

    private func description(_ kind: PermissionKind) -> String {
        switch snapshot?[kind] {
        case .granted: "已允许"
        case .denied: "未授权"
        case .restricted: "受限制"
        case .notDetermined: "未请求"
        case .unavailable(let reason): reason
        case nil: "待查询"
        }
    }

    private func row(_ title: String, _ kind: PermissionKind, pane: String) -> some View {
        LabeledContent(title) {
            Text(description(kind)).foregroundStyle(.secondary)
            Link(destination: URL(string: "x-apple.systempreferences:" + pane)!) {
                Label("打开系统设置", systemImage: "arrow.up.forward.square")
                    .labelStyle(.iconOnly)
            }
            .help("打开系统设置中的" + title)
            .accessibilityLabel("打开" + title + "设置")
        }
    }

    var body: some View {
        Section("系统权限") {
            row("辅助功能", .accessibility, pane: "com.apple.preference.security?Privacy_Accessibility")
            row("屏幕录制", .screenRecording, pane: "com.apple.preference.security?Privacy_ScreenCapture")
            LabeledContent("麦克风", value: description(.microphone))
            LabeledContent("通知", value: description(.notifications))
        }
    }
}

private struct CleanupButton: View {
    let model: ShellModel
    let cleaner: LocalDataCleaner
    @State private var presented = false

    var body: some View {
        Button("清理本机数据…") { presented = true }
            .accessibilityHint("选择数据并查看影响，确认后才会清理")
            .sheet(isPresented: $presented) { CleanupSheet(model: model, cleaner: cleaner) }
    }
}

private struct CleanupSheet: View {
    let model: ShellModel
    let cleaner: LocalDataCleaner
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<CleanupTarget> = []
    @State private var plan: CleanupPlan?
    @State private var confirming = false
    @State private var failures: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("清理本机数据").font(.headline)
            ForEach(CleanupTarget.allCases, id: \.self) { target in
                Toggle(target.rawValue, isOn: Binding(
                    get: { selected.contains(target) },
                    set: { if $0 { selected.insert(target) } else { selected.remove(target) } }
                ))
                .accessibilityHint("选中后将在确认时移除此项")
                if let plan {
                    Text(plan.path(target).path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if let plan, plan.selected == selected {
                ForEach(plan.impacts, id: \.self) { Text($0) }
            }
            ForEach(failures, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button(model.suppressWrites ? "退出应用" : "取消") {
                    if model.suppressWrites { NSApp.terminate(nil) } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Button("清理所选数据…", role: .destructive) { confirming = true }
                    .disabled(selected.isEmpty || plan?.selected != selected)
            }
        }
        .padding(24).frame(width: 540)
        .disabled(model.cleaning)
        .interactiveDismissDisabled(model.cleaning || model.suppressWrites)
        .task(id: selected) {
            let selection = selected
            do {
                let preview = try await cleaner.plan(selection)
                guard !Task.isCancelled else { return }
                plan = preview
                failures = []
            } catch {
                guard !Task.isCancelled else { return }
                plan = nil
                failures = ["无法核实凭证数量，请检查本机配置目录权限后重试。"]
            }
        }
        .alert("永久清理所选数据？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("确认清理", role: .destructive) {
                guard let plan, plan.selected == selected else { return }
                Task {
                    failures = await model.clean(plan)
                    guard failures.isEmpty else { return }
                    if model.suppressWrites { NSApp.terminate(nil) } else { dismiss() }
                }
            }
        } message: {
            Text("此操作无法撤销。")
        }
    }
}
