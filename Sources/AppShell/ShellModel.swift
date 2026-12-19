import SwiftUI
import UserNotifications
import MacPowerToysCore

extension HotkeyAction {
    var title: String {
        switch self {
        case .selectionTranslate: "选文翻译"
        case .ocrTranslate: "区域 OCR 翻译"
        case .dictation: "语音输入"
        case .recording: "保存录音"
        }
    }
}

@MainActor @Observable
final class ShellModel {
    private(set) var state: AppShellState {
        didSet { onChange?(state.menu) }
    }
    var onChange: ((MainMenuPresentationState) -> Void)?
    var recordingKey: HotkeyAction?
    var error: String?
    private let manager: any HotkeyRegistering

    private var document: AppSettingsDocument?
    private(set) var readOnlyMessage: String?
    private(set) var permissions: PermissionSnapshot?
    private(set) var suppressWrites = false
    private(set) var cleaning = false
    private(set) var cleaner: LocalDataCleaner?
    private let permissionsAdapter = SystemPermissionsAdapter()
    let lifecycle: LifecycleCoordinator
    private(set) var observer: SystemLifecycleObserver?
    private var store: SettingsStore?
    @ObservationIgnored private var subscription: Task<Void, Never>?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var cleanup: Task<[String], Never>?

    static func launch(store: SettingsStore, manager: CarbonHotkeyManager) async -> ShellModel {
        let start = ContinuousClock.now
        var state = AppShellState()
        let document: AppSettingsDocument?
        let message: String?
        switch await store.load() {
        case .loaded(let value), .migrated(let value, _):
            document = value
            message = nil
            state.enabled = Set(value.modules.filter(\.value).keys)
            state.hotkeys = value.hotkeys
        case .readOnlyCorrupted:
            document = nil
            message = "配置损坏或无法访问，当前为只读模式。"
        case .readOnlyUnsupportedSchema(let version, _):
            document = nil
            message = "不支持配置版本 \(version)，当前为只读模式。"
        }
        if document == nil {
            state.enabled.removeAll()
            AppLogger(.settings, .load, .readOnly, since: start).record()
        }
        let model = ShellModel(state: state, manager: manager)
        model.document = document
        model.store = store
        model.readOnlyMessage = message
        model.cleaner = LocalDataCleaner(store: store) {
            guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
            let center = UNUserNotificationCenter.current()
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
        }
        let coordinator = model.lifecycle
        model.observer = SystemLifecycleObserver(coordinator: coordinator)
        let states = await coordinator.states()
        model.subscription = Task { [weak model] in
            for await state in states {
                guard let model, !Task.isCancelled else { return }
                if state.suspensionReasons == [.uncertain], state.pendingMicrophoneInvalidations == 0 {
                    await model.verifySession()
                }
            }
        }
        return model
    }

    func verifySession() async {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session[kCGSessionLoginDoneKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return }
        await lifecycle.markVerifiedActive()
    }

    func refreshPermissions() async {
        await verifySession()
        permissions = await permissionsAdapter.refreshSnapshot()
    }

    func clean(_ plan: CleanupPlan) async -> [String] {
        guard let cleaner, !cleaning else { return ["无法开始清理。"] }
        cleaning = true
        defer { cleaning = false }
        if plan.selected.contains(.settings) {
            suppressWrites = true
            readOnlyMessage = "已停止配置写入，请在清理完成后退出应用。"
        }
        let task = Task { [pending, lifecycle] in
            await pending?.value
            if plan.selected.contains(.settings) { await lifecycle.enterSuspension(.terminating) }
            return await cleaner.execute(plan, confirmed: true)
        }
        cleanup = task
        return await task.value
    }

    func terminate() async {
        suppressWrites = true
        subscription?.cancel()
        observer?.stop()
        await observer?.drain()
        await lifecycle.enterSuspension(.terminating)
        await pending?.value
        _ = await cleanup?.value
    }

    private func persist(module: ModuleID? = nil) {
        guard let store, var value = document, !suppressWrites else { return }
        if let module { value.modules[module] = state.enabled.contains(module) }
        if module == nil { value.hotkeys = state.hotkeys }
        document = value
        pending = Task { [weak self, pending, lifecycle, value] in
            await pending?.value
            if let module { await lifecycle.setModuleEnabled(module, enabled: value.modules[module] == true) }
            let start = ContinuousClock.now
            do { try await store.save(value) }
            catch {
                AppLogger(.settings, .save, .storage, since: start).record()
                self?.error = "配置保存失败，请检查目录写入权限。"
            }
        }
    }

    isolated deinit { subscription?.cancel() }

    init(state: AppShellState, manager: any HotkeyRegistering) {
        self.state = state
        self.manager = manager
        lifecycle = LifecycleCoordinator(enabled: state.enabled)
        for action in HotkeyAction.allCases where state.enabled.contains(action.module) {
            do {
                try manager.replace(action, with: state.hotkeys[action])
            } catch {
                self.error = action.title + "快捷键不可用，请重新录制。"
            }
        }
    }

    func preview(_ visible: Bool) {
        state.remainingSeconds = visible ? 1500 : nil
    }

    func setModule(_ module: ModuleID, enabled: Bool) {
        guard readOnlyMessage == nil, !suppressWrites else { return }
        let actions = HotkeyAction.allCases.filter { $0.module == module }
        do {
            for action in actions {
                try manager.replace(action, with: enabled ? state.hotkeys[action] : nil)
            }
        } catch {
            for action in actions {
                try? manager.replace(action, with: enabled ? nil : state.hotkeys[action])
            }
            self.error = "快捷键注册失败，请检查快捷键。模块状态未更改。"
            return
        }
        if enabled {
            state.enabled.insert(module)
        } else {
            state.enabled.remove(module)
        }
        error = nil
        persist(module: module)
    }

    func bind(_ action: HotkeyAction, to combo: KeyCombo) {
        guard readOnlyMessage == nil, !suppressWrites else { return }
        recordingKey = nil
        do {
            try HotkeyConflictValidator.validate(combo, for: action, in: state.hotkeys)
            if state.enabled.contains(action.module) {
                try manager.replace(action, with: combo)
            }
            state.hotkeys[action] = combo
            persist()
            error = nil
        } catch HotkeyError.conflict(let other) {
            error = "与“\(other.title)”冲突，已保留原快捷键。"
        } catch {
            self.error = "快捷键不可用，已保留原快捷键。"
        }
    }
}
