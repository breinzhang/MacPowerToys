import AppKit
import Carbon
import MacPowerToysCore
import Observation

struct AppInstanceIdentity: Equatable, Sendable {
    let pid: pid_t
    let launchTimestamp: Date
    let bundleID: String

    init?(pid: pid_t, launchTimestamp: Date, bundleID: String, policy: NSApplication.ActivationPolicy) {
        guard policy == .regular, pid > 0, (try? validateApplicationID(bundleID)) != nil else { return nil }
        self.pid = pid
        self.launchTimestamp = launchTimestamp
        self.bundleID = bundleID
    }

    @MainActor static func identify(_ app: NSRunningApplication?) -> Self? {
        guard let app, let date = app.launchDate, let id = app.bundleIdentifier else { return nil }
        return Self(pid: app.processIdentifier, launchTimestamp: date, bundleID: id, policy: app.activationPolicy)
    }

    @MainActor static var frontmost: Self? { identify(NSWorkspace.shared.frontmostApplication) }
}

struct ActivationSequence {
    private(set) var sequence: UInt64 = 0
    private(set) var revision: UInt64 = 0
    private var last: AppInstanceIdentity?

    mutating func accept(_ app: AppInstanceIdentity, force: Bool) -> Bool {
        guard force || last != app else { return false }
        last = app
        sequence += 1
        return true
    }

    mutating func clearLast() { last = nil }
    mutating func invalidate() { revision += 1 }
}

public enum InputMethodSwitchOutcome: Equatable, Sendable {
    case alreadyMatched, switched(elapsedMs: Int), skippedNoRule, skippedSameInstance
    case skippedSecureInput, skippedSuspendedOrDisabled, sourceNotFound, sourceNotSelectable
    case selectionRejected(OSStatus), readbackMismatch, superseded

    public enum Category: Hashable, Sendable {
        case alreadyMatched, switched, skippedNoRule, skippedSameInstance, skippedSecureInput
        case skippedSuspendedOrDisabled, sourceNotFound, sourceNotSelectable
        case selectionRejected, readbackMismatch, superseded
    }

    public var category: Category {
        switch self {
        case .alreadyMatched: .alreadyMatched
        case .switched: .switched
        case .skippedNoRule: .skippedNoRule
        case .skippedSameInstance: .skippedSameInstance
        case .skippedSecureInput: .skippedSecureInput
        case .skippedSuspendedOrDisabled: .skippedSuspendedOrDisabled
        case .sourceNotFound: .sourceNotFound
        case .sourceNotSelectable: .sourceNotSelectable
        case .selectionRejected: .selectionRejected
        case .readbackMismatch: .readbackMismatch
        case .superseded: .superseded
        }
    }
}

public struct InputMethodSwitchDiagnostic: Sendable {
    public fileprivate(set) var counts: [InputMethodSwitchOutcome.Category: Int] = [:]
    public fileprivate(set) var elapsedMs: [Int] = []
    public fileprivate(set) var lastStatus: OSStatus?
    public var successes: Int { counts[.alreadyMatched, default: 0] + counts[.switched, default: 0] }
}

@MainActor
enum KeyboardSource {
    static var current: InputSourceKey? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return TISInputSourceCatalog.key(source)
    }

    static func select(_ key: InputSourceKey, catalog: TISInputSourceCatalog,
                       stillCurrent: () -> Bool) -> InputMethodSwitchOutcome? {
        if current == key { return .alreadyMatched }
        if IsSecureEventInputEnabled() { return .skippedSecureInput }
        catalog.enumerate()
        guard let source = catalog.lookup(key) else {
            return catalog.containsInstalled(key) ? .sourceNotSelectable : .sourceNotFound
        }
        guard stillCurrent() else { return .superseded }
        let status = TISSelectInputSource(source)
        return status == noErr ? nil : .selectionRejected(status)
    }
}

@MainActor @Observable
public final class InputMethodSwitchingService: NSObject {
    public private(set) var recentDiagnostics = InputMethodSwitchDiagnostic()
    public private(set) var latestOutcome: InputMethodSwitchOutcome?
    public private(set) var currentSource: InputSourceKey?
    private let controller: InputMethodRulesController
    private let lifecycle: LifecycleCoordinator
    private let center: NotificationCenter
    private let catalog = TISInputSourceCatalog()
    private var events = ActivationSequence()
    private var enabled = false
    private var active = false
    private var lifecycleRevision: UInt64 = 0
    private var observation: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var readback: AsyncStream<InputSourceKey?>.Continuation?

    public init(controller: InputMethodRulesController, lifecycle: LifecycleCoordinator,
                notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.controller = controller
        self.lifecycle = lifecycle
        center = notificationCenter
        super.init()
    }

    isolated deinit { stop() }

    public func start() {
        guard observation == nil else { return }
        enabled = controller.moduleEnabled
        controller.onChange = { [weak self] in
            guard let self else { return }
            if enabled != controller.moduleEnabled {
                handleModuleEnabledChanged(controller.moduleEnabled)
            } else {
                handleRulesChanged()
            }
        }
        center.addObserver(self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(selected),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        distributed.addObserver(self, selector: #selector(sourcesChanged),
            name: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object: nil)
        observation = Task { [weak self, lifecycle] in
            for await state in await lifecycle.states() {
                guard !Task.isCancelled else { return }
                self?.update(state)
            }
        }
    }

    public func stop() {
        guard let observation else { return }
        observation.cancel()
        self.observation = nil
        controller.onChange = nil
        center.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        active = false
        events.clearLast()
        invalidate(.skippedSuspendedOrDisabled)
    }

    private func update(_ state: LifecycleState) {
        let available = state.suspensionReasons.isEmpty && state.enabled.contains(.inputMethod)
            && !state.revoked.contains(.inputMethod)
        let revision = state.configRevisions[.inputMethod, default: 0]
        if revision != lifecycleRevision {
            lifecycleRevision = revision
            handleRulesChanged()
        }
        guard active != available else { return }
        active = available
        if active {
            handleSystemWake()
        } else {
            events.clearLast()
            invalidate(.skippedSuspendedOrDisabled)
        }
    }

    public func handleModuleEnabledChanged(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if !enabled { events.clearLast() }
        invalidate(.skippedSuspendedOrDisabled)
        if enabled { handleSystemWake() }
    }

    public func handleRulesChanged() { invalidate(.superseded) }

    public func handleSystemWake() {
        resume(frontmost: AppInstanceIdentity.frontmost)
    }

    func resume(frontmost: AppInstanceIdentity?) {
        guard active && enabled else { return }
        guard let front = frontmost else {
            events.clearLast()
            cancel(.superseded)
            return
        }
        activate(front, force: true)
    }

    @objc private func woke(_ notification: Notification) { handleSystemWake() }
    @objc private func sourcesChanged(_ notification: Notification) { handleRulesChanged() }
    @objc private func selected(_ notification: Notification) {
        guard enabled && active else { return }
        currentSource = KeyboardSource.current
        readback?.yield(currentSource)
    }

    @objc private func activated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        activate(AppInstanceIdentity.identify(app), force: false)
    }

    private func invalidate(_ outcome: InputMethodSwitchOutcome) {
        events.invalidate()
        cancel(outcome)
    }

    private func cancel(_ outcome: InputMethodSwitchOutcome) {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        readback?.finish()
        readback = nil
        record(outcome)
    }

    private func record(_ outcome: InputMethodSwitchOutcome) {
        latestOutcome = outcome
        recentDiagnostics.counts[outcome.category, default: 0] += 1
        if case let .selectionRejected(status) = outcome { recentDiagnostics.lastStatus = status }
    }

    private func activate(_ app: AppInstanceIdentity?, force: Bool) {
        guard let app else { return }
        guard active && enabled else { return record(.skippedSuspendedOrDisabled) }
        guard events.accept(app, force: force) else { return record(.skippedSameInstance) }
        cancel(.superseded)
        let start = ContinuousClock.now
        let sequence = events.sequence
        let revision = events.revision
        pending = Task { [weak self, lifecycle, lifecycleRevision] in
            guard let token = await lifecycle.beginOperation(module: .inputMethod, configRevision: lifecycleRevision)
            else {
                guard !Task.isCancelled, self?.events.sequence == sequence,
                      self?.events.revision == revision else { return }
                self?.complete(.skippedSuspendedOrDisabled, start: start)
                return
            }
            defer { Task { await lifecycle.finishOperation(token: token) } }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(120)), clock: .continuous)
            let allowed = await lifecycle.validateCommit(token: token)
            guard !Task.isCancelled, self?.events.sequence == sequence, self?.events.revision == revision else { return }
            guard allowed, self?.active == true, self?.enabled == true else {
                self?.complete(.skippedSuspendedOrDisabled, start: start)
                return
            }
            guard app == .frontmost else { self?.complete(.superseded, start: start); return }
            guard let key = self?.controller.rules.first(where: { $0.bundleID == app.bundleID && $0.enabled })?.sourceKey,
                  let catalog = self?.catalog else {
                self?.complete(.skippedNoRule, start: start)
                return
            }
            let (notifications, signal) = AsyncStream<InputSourceKey?>.makeStream(bufferingPolicy: .bufferingOldest(1))
            self?.readback = signal
            let outcome = KeyboardSource.select(key, catalog: catalog, stillCurrent: {
                self?.events.sequence == sequence && self?.events.revision == revision && app == .frontmost
            })
            guard !Task.isCancelled, self?.events.sequence == sequence, self?.events.revision == revision else { return }
            if let outcome {
                self?.complete(outcome, start: start)
                return
            }
            self?.recentDiagnostics.lastStatus = noErr
            let timeout = Task {
                try? await Task.sleep(for: .milliseconds(250))
                signal.finish()
            }
            defer { timeout.cancel() }
            var iterator = notifications.makeAsyncIterator()
            let sample = await iterator.next()
            guard !Task.isCancelled else { return }
            let current = sample ?? KeyboardSource.current
            let elapsed = Self.elapsed(start)
            let valid = await lifecycle.validateCommit(token: token)
            guard !Task.isCancelled, self?.events.sequence == sequence, self?.events.revision == revision else { return }
            guard valid else {
                self?.complete(.skippedSuspendedOrDisabled, start: start)
                return
            }
            if sample == nil { self?.currentSource = current }
            self?.complete(current == key ? .switched(elapsedMs: elapsed) : .readbackMismatch, start: start)
        }
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    private func complete(_ outcome: InputMethodSwitchOutcome, start: ContinuousClock.Instant) {
        pending = nil
        readback?.finish()
        readback = nil
        switch outcome {
        case .alreadyMatched:
            currentSource = KeyboardSource.current
            recentDiagnostics.elapsedMs.append(Self.elapsed(start))
        case .switched(let elapsed):
            recentDiagnostics.elapsedMs.append(elapsed)
        default: break
        }
        if recentDiagnostics.elapsedMs.count > 50 { recentDiagnostics.elapsedMs.removeFirst() }
        record(outcome)
    }
}
