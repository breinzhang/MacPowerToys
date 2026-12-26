import Carbon
import MacPowerToysDictation
import OSLog
import SwiftUI
import UserNotifications
import MacPowerToysCore
import MacPowerToysInputMethod
import MacPowerToysMonitor
import MacPowerToysPomodoro
import MacPowerToysRecording
import MacPowerToysScreenCapture
import MacPowerToysTranslation
import Synchronization

// PomodoroModel accepts UserDefaults. Keep its switch in memory with settings.json as the sole persistent store.
private final class CountdownDefaults: UserDefaults {
    private let flag: Mutex<Bool>

    init(visible: Bool) {
        flag = Mutex(visible)
        super.init(suiteName: nil)!
    }

    override func object(forKey key: String) -> Any? { flag.withLock { $0 } }
    override func set(_ value: Bool, forKey key: String) { flag.withLock { $0 = value } }
}

private extension SettingsStore {
    func updatePreferences(_ edit: @Sendable (inout AppSettingsDocument) -> Void) throws -> AppSettingsDocument {
        guard case .loaded(var document) = load() else { throw SettingsError.readOnly }
        edit(&document)
        try save(document)
        return document
    }

    func saveShellChange(module: ModuleID?, state: AppShellState) throws {
        var document: AppSettingsDocument
        switch load() {
        case .loaded(let value), .migrated(let value, _): document = value
        case .readOnlyCorrupted, .readOnlyUnsupportedSchema: throw SettingsError.readOnly
        }
        if let module {
            document.modules[module] = state.enabled.contains(module)
        } else {
            document.hotkeys = state.hotkeys
        }
        try save(document)
    }
}

extension HotkeyAction {
    var title: String {
        switch self {
        case .ocrTranslate: "区域 OCR 翻译"
        case .dictation: "语音输入"
        case .recording: "保存录音"
        case .screenCapture: "区域截图"
        case .scrollingCapture: "滚动截图"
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

    let inputMethodRulesController: InputMethodRulesController
    let switchingService: InputMethodSwitchingService
    @ObservationIgnored private var inputSubscription: Task<Void, Never>?
    private(set) var readOnlyMessage: String?
    private(set) var permissions: PermissionSnapshot?
    private(set) var suppressWrites = false
    private(set) var cleaning = false
    private(set) var cleaner: LocalDataCleaner?
    private let permissionsAdapter = SystemPermissionsAdapter()
    let lifecycle: LifecycleCoordinator
    private(set) var observer: SystemLifecycleObserver?
    let settingsStore: SettingsStore
    let credentialStore: any CredentialStoreProtocol
    let translationCoordinator: TranslationCoordinator
    private(set) var screenCaptureCoordinator: ScreenCaptureCoordinator!
    let monitorModel: MonitorModel
    private(set) var pomodoroModel: PomodoroModel?
    private(set) var document = AppSettingsDocument()
    var section: SettingsSection? = .general
    @ObservationIgnored private var dictationSuspended = true
    @ObservationIgnored private var dictationMonitors: [Any] = []
    @ObservationIgnored private var heldKeys: Task<Void, Never>?
    var dictationActive: Bool { dictationStart != nil || dictationSession != nil }
    @ObservationIgnored private var dictationStart: Task<Void, Never>?
    @ObservationIgnored private var dictationSession: DictationSession?
    var openRecordingSettings: (() -> Void)?
    @ObservationIgnored lazy var recordingController = RecordingController(
        lifecycle: lifecycle, credentials: credentialStore,
        settings: { [weak self] in self?.document ?? AppSettingsDocument() },
        openSettings: { [weak self] in self?.openRecordingSettings?() })
    @ObservationIgnored private var timerUpdates: Task<Void, Never>?
    @ObservationIgnored private var settingsEvents: DispatchSourceFileSystemObject?
    private var savedCountdown = true
    @ObservationIgnored private var openingTimer: Task<Void, Never>?
    private(set) var shutdownFailure: String?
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
        let model = ShellModel(state: state, manager: manager, store: store)
        model.readOnlyMessage = message
        if let document {
            model.document = document
            model.watchSettings()
            if state.enabled.contains(.translation) { model.translationCoordinator.start() }
            if state.enabled.contains(.screenCapture) { model.screenCaptureCoordinator.start() }
            await model.openPomodoro()
            if state.enabled.contains(.recording) { await model.recordingController.discoverRecovery() }
        }
        model.cleaner = LocalDataCleaner(store: store) {
            guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
            let center = UNUserNotificationCenter.current()
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
        }
        let controller = model.inputMethodRulesController
        do {
            try await controller.reload()
        } catch {
            model.readOnlyMessage = message ?? "无法读取输入法配置，当前为只读模式。"
        }
        await model.enqueueInputMethodSync(requested: nil).value
        model.switchingService.start()
        model.inputSubscription = Task { [weak model] in
            for await _ in Observations({ controller.moduleEnabled }) {
                guard !Task.isCancelled else { return }
                await model?.enqueueInputMethodSync(requested: nil).value
            }
        }
        let coordinator = model.lifecycle
        model.observer = SystemLifecycleObserver(coordinator: coordinator)
        let states = await coordinator.states()
        model.subscription = Task { [weak model] in
            for await state in states {
                guard let model, !Task.isCancelled else { return }
                model.dictationSuspended = !state.suspensionReasons.isEmpty || state.revoked.contains(.dictation)
                if model.dictationSuspended {
                    model.cancelDictation()
                }
                if state.suspensionReasons == [.uncertain], state.pendingMicrophoneInvalidations == 0 {
                    await model.verifySession()
                }
            }
        }
        return model
    }

    @discardableResult
    private func enqueueInputMethodSync(requested: Bool?) -> Task<Void, Never> {
        let task = Task { [weak self, pending, inputMethodRulesController, lifecycle] in
            await pending?.value
            if let requested {
                do {
                    try await inputMethodRulesController.setModuleEnabled(requested)
                } catch {
                    self?.error = "输入法配置保存失败，请检查目录写入权限。"
                }
            }
            while let self {
                let enabled = inputMethodRulesController.moduleEnabled
                switchingService.handleModuleEnabledChanged(enabled)
                await lifecycle.setModuleEnabled(.inputMethod, enabled: enabled)
                guard enabled == inputMethodRulesController.moduleEnabled else { continue }
                if state.enabled.contains(.inputMethod) != enabled {
                    if enabled { state.enabled.insert(.inputMethod) }
                    else { state.enabled.remove(.inputMethod) }
                }
                return
            }
        }
        pending = task
        return task
    }

    func drainSettingsChanges() async {
        await pending?.value
    }

    private func stopInputMethod() {
        inputSubscription?.cancel()
        switchingService.stop()
    }

    func verifySession() async {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session[kCGSessionLoginDoneKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return }
        await lifecycle.markVerifiedActive()
        let current = await lifecycle.state
        dictationSuspended = !current.suspensionReasons.isEmpty || current.revoked.contains(.dictation)
    }

    func refreshPermissions() async {
        await verifySession()
        permissions = await permissionsAdapter.refreshSnapshot()
    }

    func clean(_ plan: CleanupPlan) async -> [String] {
        guard let cleaner, !cleaning else { return ["无法开始清理。"] }
        cleaning = true
        cancelDictation()
        translationCoordinator.stop()
        screenCaptureCoordinator.stop()
        switchingService.stop()
        defer {
            cleaning = false
            if !suppressWrites {
                switchingService.start()
                if state.enabled.contains(.translation) { translationCoordinator.start() }
                if state.enabled.contains(.screenCapture) { screenCaptureCoordinator.start() }
            }
        }
        if plan.selected.contains(.settings) {
            inputSubscription?.cancel()
            enqueueInputMethodSync(requested: nil)
            suppressWrites = true
            readOnlyMessage = "已停止配置写入，请在清理完成后退出应用。"
        }
        let task = Task { [pending, lifecycle] in
            await pending?.value
            await openingTimer?.value
            if plan.selected.contains(.settings) { await lifecycle.enterSuspension(.terminating) }
            if plan.selected.contains(.pomodoro) {
                timerUpdates?.cancel()
                _ = await pomodoroModel?.session.shutdown()
                pomodoroModel = nil
                state.remainingSeconds = nil
            }
            return await cleaner.execute(plan, confirmed: true)
        }
        cleanup = task
        return await task.value
    }

    func terminate() async {
        cancelDictation()
        suppressWrites = true
        translationCoordinator.stop()
        screenCaptureCoordinator.stop()
        stopInputMethod()
        subscription?.cancel()
        observer?.stop()
        await observer?.drain()
        await lifecycle.enterSuspension(.terminating)
        if inputSubscription != nil { enqueueInputMethodSync(requested: nil) }
        await drainSettingsChanges()
        _ = await cleanup?.value
        await openingTimer?.value
        settingsEvents?.cancel()
        timerUpdates?.cancel()
        if let pomodoroModel {
            if savedCountdown != pomodoroModel.showCountdown && readOnlyMessage == nil {
                await saveCountdown(pomodoroModel.showCountdown)
            }
            if !(await pomodoroModel.session.shutdown()) {
                shutdownFailure = "番茄钟进度保存失败，重启后可能回退到最近存档。"
            }
        }
        await recordingController.stop(interrupted: true)
    }

    private func persist(module: ModuleID? = nil) {
        guard readOnlyMessage == nil, !suppressWrites else { return }
        pending = Task { [weak self, pending, lifecycle, state, store = settingsStore] in
            await pending?.value
            if let module { await lifecycle.setModuleEnabled(module, enabled: state.enabled.contains(module)) }
            if module == .recording, state.enabled.contains(.recording) {
                await self?.recordingController.discoverRecovery()
            }
            let start = ContinuousClock.now
            do { try await store.saveShellChange(module: module, state: state) }
            catch {
                AppLogger(.settings, .save, .storage, since: start).record()
                self?.error = "配置保存失败，请检查目录写入权限。"
            }
        }
    }

    isolated deinit {
        cancelDictation()
        translationCoordinator.stop()
        screenCaptureCoordinator?.stop()
        settingsEvents?.cancel()
        timerUpdates?.cancel()
        subscription?.cancel()
        stopInputMethod()
    }

    init(state: AppShellState, manager: any HotkeyRegistering, store: SettingsStore) {
        self.settingsStore = store
        credentialStore = store.credentials ?? LocalAPIKeyStore(root: store.fileURL.deletingLastPathComponent())
        inputMethodRulesController = InputMethodRulesController(store: store)
        self.state = state
        self.manager = manager
        lifecycle = LifecycleCoordinator(enabled: state.enabled)
        translationCoordinator = TranslationCoordinator(lifecycle: lifecycle, store: store, credentials: credentialStore)
        monitorModel = MonitorModel(lifecycle: lifecycle)
        switchingService = InputMethodSwitchingService(controller: inputMethodRulesController, lifecycle: lifecycle)
        screenCaptureCoordinator = ScreenCaptureCoordinator(lifecycle: lifecycle) { [weak self] in
            self?.document.screenCapturePreferences ?? ScreenCapturePreferencesRecord()
        }
        for action in HotkeyAction.allCases where state.enabled.contains(action.module) {
            do {
                try manager.replace(action, with: state.hotkeys[action])
            } catch {
                self.error = action.title + "快捷键不可用，请重新录制。"
            }
        }
    }

    func openPomodoro() async {
        if let openingTimer { return await openingTimer.value }
        guard pomodoroModel == nil, !cleaning, !suppressWrites, readOnlyMessage == nil else { return }
        let task = Task { await attachTimer() }
        openingTimer = task
        await task.value
        openingTimer = nil
    }

    private func attachTimer() async {
        let preferences = document.pomodoroPreferences
        let session = await PomodoroSession.open(lifecycle: lifecycle, preferences: preferences,
                                                 directory: settingsStore.fileURL.deletingLastPathComponent())
        let defaults = CountdownDefaults(visible: preferences.showCountdown)
        let timer = await PomodoroModel(session: session, defaults: defaults)
        pomodoroModel = timer
        savedCountdown = timer.showCountdown
        state.remainingSeconds = timer.menuSeconds
        timerUpdates = Task { [weak self] in
            for await (seconds, countdown) in Observations({ (timer.menuSeconds, timer.showCountdown) }) {
                guard let self, !Task.isCancelled else { return }
                if state.remainingSeconds != seconds { state.remainingSeconds = seconds }
                if savedCountdown != countdown && !suppressWrites { await saveCountdown(countdown) }
            }
        }
    }

    private func saveCountdown(_ flag: Bool) async {
        do {
            _ = try await settingsStore.updatePreferences { $0.pomodoroPreferences.showCountdown = flag }
            savedCountdown = flag
            document.pomodoroPreferences.showCountdown = flag
        } catch { self.error = "倒计时显示设置保存失败。" }
    }

    func savePomodoro(_ record: PomodoroPreferencesRecord) async throws {
        guard !suppressWrites, !cleaning else { throw SettingsError.readOnly }
        let updated = try await settingsStore.updatePreferences {
            let countdown = $0.pomodoroPreferences.showCountdown
            $0.pomodoroPreferences = record
            $0.pomodoroPreferences.showCountdown = countdown
        }
        document.pomodoroPreferences = updated.pomodoroPreferences
    }

    func saveDictationPolish(_ enabled: Bool) {
        guard !suppressWrites, !cleaning, readOnlyMessage == nil else { return }
        pending = Task { [weak self, pending, settingsStore] in
            await pending?.value
            do {
                let latest = try await settingsStore.updatePreferences {
                    $0.dictationPreferences.polishEnabled = enabled
                }
                await self?.applyServiceSettings(latest)
            } catch {
                self?.error = "语音输入设置保存失败。"
            }
        }
    }

    func saveRecording(_ preferences: RecordingPreferencesRecord) {
        guard !suppressWrites, !cleaning, readOnlyMessage == nil else { return }
        document.recordingPreferences = preferences
        pending = Task { [weak self, pending, settingsStore, lifecycle] in
            await pending?.value
            _ = await lifecycle.bumpConfigRevision(for: .recording)
            do {
                _ = try await settingsStore.updatePreferences { $0.recordingPreferences = preferences }
            } catch {
                self?.error = "录音设置保存失败。"
                await self?.refreshServiceSettings()
            }
        }
    }

    func saveScreenCapture(_ preferences: ScreenCapturePreferencesRecord) {
        guard !suppressWrites, !cleaning, readOnlyMessage == nil else { return }
        document.screenCapturePreferences = preferences
        pending = Task { [weak self, pending, settingsStore, lifecycle] in
            await pending?.value
            _ = await lifecycle.bumpConfigRevision(for: .screenCapture)
            do {
                _ = try await settingsStore.updatePreferences { $0.screenCapturePreferences = preferences }
            } catch {
                self?.error = "屏幕截图设置保存失败。"
                await self?.refreshServiceSettings()
            }
        }
    }

    private func watchSettings() {
        let fd = open(settingsStore.fileURL.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let events = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        events.setCancelHandler { close(fd) }
        events.setEventHandler { [weak self] in
            Task { @MainActor in await self?.refreshServiceSettings() }
        }
        settingsEvents = events
        events.resume()
    }

    func refreshServiceSettings() async {
        guard !suppressWrites, case .loaded(let latest) = await settingsStore.load() else { return }
        await applyServiceSettings(latest)
    }

    private func applyServiceSettings(_ latest: AppSettingsDocument) async {
        let translationChanged = latest.translationPreferences != document.translationPreferences
            || latest.aiServices[.translate] != document.aiServices[.translate]
        let dictationChanged = latest.dictationPreferences != document.dictationPreferences
            || latest.aiServices[.dictationASR] != document.aiServices[.dictationASR]
            || latest.aiServices[.dictationPolish] != document.aiServices[.dictationPolish]
        let recordingChanged = [AIServiceRole.recordingASR, .recordingPolish].contains {
            latest.aiServices[$0] != document.aiServices[$0]
        }
        let screenCaptureChanged = latest.screenCapturePreferences != document.screenCapturePreferences
        document = latest
        if dictationChanged { _ = await lifecycle.bumpConfigRevision(for: .dictation) }
        if translationChanged { _ = await lifecycle.bumpConfigRevision(for: .translation) }
        if recordingChanged { _ = await lifecycle.bumpConfigRevision(for: .recording) }
        if screenCaptureChanged { _ = await lifecycle.bumpConfigRevision(for: .screenCapture) }
    }

    @ObservationIgnored private var dictationNotice: NonActivatingPanel?
    @ObservationIgnored private var noticeTimeout: Task<Void, Never>?

    private func showDictationResult(_ text: String) {
        guard let screen = NSScreen.main else { return }
        noticeTimeout?.cancel()
        dictationNotice?.orderOut(nil)
        let panel = NonActivatingPanel(interactive: true)
        dictationNotice = panel
        let content = VStack(alignment: .leading, spacing: 10) {
            Text("未能确认写入，请检查输入框").font(.headline)
            ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 130)
            HStack {
                Spacer()
                Button("关闭") { [weak panel] in panel?.orderOut(nil); panel?.contentView = nil }
                Button("复制识别结果") { [weak panel] in
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(text, forType: .string) {
                        panel?.orderOut(nil)
                        panel?.contentView = nil
                    }
                }
            }
        }.padding().frame(width: 380).background(.regularMaterial, in: .rect(cornerRadius: 16))
        let host = NSHostingView(rootView: content)
        panel.contentView = host
        let bounds = screen.visibleFrame
        let size = host.fittingSize
        panel.setFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.minY + 30,
                              width: size.width, height: size.height), display: false)
        panel.orderFrontRegardless()
    }

    private func showDictationNotice(_ text: String) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        noticeTimeout?.cancel()
        let panel = dictationNotice ?? NonActivatingPanel()
        dictationNotice = panel
        panel.ignoresMouseEvents = true
        let host = NSHostingView(rootView: Text(text).padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule()).fixedSize())
        panel.contentView = host
        let size = host.fittingSize
        let bounds = screen.visibleFrame
        panel.setFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.minY + 30,
                              width: size.width, height: size.height), display: false)
        panel.orderFrontRegardless()
        noticeTimeout = Task { [weak panel] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            panel?.orderOut(nil)
        }
    }

    func startDictation() {
        guard state.enabled.contains(.dictation), !cleaning, !suppressWrites, readOnlyMessage == nil,
              dictationStart == nil, dictationSession == nil else { return }
        let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "dictation")
        guard let combo = state.hotkeys[.dictation], combo.enabled else { return }
        guard !dictationSuspended else { return }
        dictationNotice?.orderOut(nil)
        translationCoordinator.dismiss()
        screenCaptureCoordinator.dismiss()
        let destination: AXTextInsertionTarget
        do {
            destination = try AXTextInsertionTarget.bindFocused()
        } catch AXInsertionError.permissionDenied {
            error = "语音输入需要辅助功能权限，请在系统设置的隐私与安全性中授权。"
            showDictationNotice("请在系统设置中允许 MacPowerToys 使用辅助功能")
            logger.notice("eventCode=accessibilityPermissionDenied")
            return
        } catch {
            showDictationNotice("无法写入当前位置，请点入可编辑的文本框后按住快捷键")
            logger.notice("eventCode=targetUnavailable")
            return
        }
        monitorDictation(combo)
        dictationStart = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    dictationStart = nil
                    if dictationSession == nil { stopDictationMonitors() }
                }
            }
            let initial = await lifecycle.state
            guard !Task.isCancelled, initial.suspensionReasons.isEmpty, initial.enabled.contains(.dictation),
                  !initial.revoked.contains(.dictation) else { return }
            await drainSettingsChanges()
            guard !Task.isCancelled, !suppressWrites, case .loaded(let latest) = await settingsStore.load() else {
                return
            }
            await applyServiceSettings(latest)
            let current = await lifecycle.state
            guard current.generation == initial.generation, current.suspensionReasons.isEmpty else { return }
            let revision = current.configRevisions[.dictation, default: 0]
            guard !Task.isCancelled, state.enabled.contains(.dictation), !cleaning, !suppressWrites else { return }
            do {
                let session = try DictationSession(
                    lifecycle: lifecycle, target: destination, settings: document,
                    credentials: credentialStore, configRevision: revision,
                    polish: document.dictationPreferences.polishEnabled)
                dictationSession = session
                session.onFinish = { [weak self] failure in
                    guard let self else { return }
                    dictationSession = nil
                    stopDictationMonitors()
                    guard let failure, !dictationSuspended else { return }
                    switch failure {
                    case .permission: showDictationNotice("请允许麦克风访问后重新按住快捷键")
                    case .manual(let text): showDictationResult(text)
                    case .target: showDictationNotice("输入位置已变化或不支持写入，语音输入已停止")
                    case .device: showDictationNotice("无法使用当前麦克风，请检查输入设备")
                    case .conflict: showDictationNotice("麦克风正在使用中")
                    case .unavailable: showDictationNotice("语音识别未完成，请检查识别服务")
                    }
                }
                await session.keyDown(screen: destination.screen)
            } catch let failure as AIServiceError {
                showDictationNotice(failure.rawValue)
                logger.notice("eventCode=dictationServiceUnavailable")
            } catch {
                showDictationNotice("无法启动语音输入，请检查输入框和语音服务配置")
                logger.notice("eventCode=sessionUnavailable")
            }
        }
    }

    private func monitorDictation(_ combo: KeyCombo) {
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == kVK_Escape, let self, dictationActive else { return event }
            cancelDictation()
            return nil
        }) { dictationMonitors.append(local) }
        let edits: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let external = NSEvent.addGlobalMonitorForEvents(matching: edits, handler: { [weak self] event in
            guard let self, dictationActive else { return }
            if event.type == .keyDown, event.keyCode == combo.keyCode, event.isARepeat { return }
            if event.type == .keyDown,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) == AXTextInsertionTarget.syntheticEventTag
                || (AXTextInsertionTarget.isSynthesizingPaste
                    && event.keyCode == kVK_ANSI_V
                    && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command) {
                return
            }
            cancelDictation()
        }) { dictationMonitors.append(external) }
        heldKeys = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(truncatingIfNeeded: combo.keyCode)),
                      GetCurrentKeyModifiers() & combo.carbonModifiers == combo.carbonModifiers else {
                    self?.releaseDictation()
                    return
                }
            }
        }
    }

    private func stopDictationMonitors() {
        heldKeys?.cancel()
        heldKeys = nil
        dictationMonitors.forEach(NSEvent.removeMonitor)
        dictationMonitors.removeAll()
    }

    func cancelDictation() {
        dictationNotice?.orderOut(nil)
        dictationNotice?.contentView = nil
        stopDictationMonitors()
        dictationStart?.cancel()
        dictationStart = nil
        dictationSession?.cancel()
    }

    func releaseDictation() {
        heldKeys?.cancel()
        heldKeys = nil
        if dictationSession == nil { stopDictationMonitors() }
        dictationStart?.cancel()
        dictationStart = nil
        dictationSession?.keyUp()
    }

    func toggleRecording() async {
        guard state.enabled.contains(.recording), !suppressWrites else { return }
        await drainSettingsChanges()
        await refreshServiceSettings()
        await recordingController.toggle()
    }

    func setModule(_ module: ModuleID, enabled: Bool) {
        guard readOnlyMessage == nil, !suppressWrites else { return }
        if module == .inputMethod {
            enqueueInputMethodSync(requested: enabled)
            return
        }
        if module == .dictation && !enabled { cancelDictation() }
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
        if module == .translation {
            if enabled && !cleaning { translationCoordinator.start() }
            else { translationCoordinator.stop() }
        }
        if module == .screenCapture {
            if enabled && !cleaning { screenCaptureCoordinator.start() }
            else { screenCaptureCoordinator.stop() }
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
