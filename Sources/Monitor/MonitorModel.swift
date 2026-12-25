import AppKit
import MacPowerToysCore
import Observation

struct Confirmation: Identifiable {
    let id = UUID()
    let target: Target
    let force: Bool
    let deadline = ContinuousClock.now + .seconds(30)
}

@Observable @MainActor
public final class MonitorModel {
    public private(set) var snapshot: MonitorSnapshot?
    public private(set) var active = false
    public private(set) var stale = true
    public private(set) var selected: ProcessRow?
    public private(set) var status = ""
    private(set) var confirmation: Confirmation?
    private(set) var forceCandidate: Target?
    private(set) var observing: Target?
    private var trackedKey: ProcessKey?
    private var menu = false
    private var window = false
    private var expanded: Bool { menu || window }
    private var period: Duration { .seconds(expanded ? 1 : 5) }
    private let lifecycle: LifecycleCoordinator
    private let sampler = MonitorSampler()
    private var revision: UInt64?
    private var token: OperationToken?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var notifications: Task<Void, Never>?

    public init(lifecycle: LifecycleCoordinator) {
        self.lifecycle = lifecycle
        listener = Task { [weak self] in
            for await state in await lifecycle.states() {
                guard let self, !Task.isCancelled else { return }
                let enabled = state.enabled.contains(.monitor) && state.suspensionReasons.isEmpty
                    && !state.revoked.contains(.monitor)
                let revision = state.configRevisions[.monitor, default: 0]
                if enabled && active && revision == self.revision { continue }
                sampling?.cancel()
                watchdog?.cancel()
                active = false
                stale = true
                snapshot = nil
                select(nil)
                if let token { await lifecycle.finishOperation(token: token) }
                token = nil
                await sampler.reset()
                guard enabled else { continue }
                self.revision = revision
                token = await lifecycle.beginOperation(module: .monitor, configRevision: revision)
                active = token != nil
                restart()
            }
        }
        notifications = Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(
                named: NSWorkspace.didTerminateApplicationNotification
            ).map({ _ in true }) {
                self?.checkExit()
            }
        }
    }

    isolated deinit {
        listener?.cancel()
        notifications?.cancel()
        sampling?.cancel()
        watchdog?.cancel()
        timer?.cancel()
        if let token { Task { [lifecycle] in await lifecycle.finishOperation(token: token) } }
    }

    public func setMenuVisible(_ visible: Bool) {
        let old = expanded
        menu = visible
        if old != expanded { restart() }
    }

    public func setWindowVisible(_ visible: Bool) {
        let old = expanded
        window = visible
        if !visible { cancel() }
        if old != expanded { restart() }
    }

    private func restart() {
        sampling?.cancel()
        guard active, let token else { return }
        sampling = Task { [weak self, lifecycle, sampler, period, expanded] in
            var due = ContinuousClock.now
            while !Task.isCancelled, self != nil {
                if await lifecycle.validateCommit(token: token) {
                    let key = self?.trackedKey
                    if let sample = await sampler.sample(expanded: expanded, selected: key,
                                                         lifecycle: lifecycle, token: token),
                       await lifecycle.validateCommit(token: token), !Task.isCancelled,
                       expanded || key == self?.trackedKey {
                        self?.publish(sample)
                    }
                }
                repeat { due += period } while due <= .now
                try? await Task.sleep(until: due, clock: .continuous)
            }
        }
    }

    private func publish(_ sample: MonitorSnapshot) {
        snapshot = sample
        watchdog?.cancel()
        let expiry = sample.system.instant + period * 2
        stale = expiry <= .now
        watchdog = Task { [weak self] in
            try? await Task.sleep(until: expiry, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.stale = true
            self?.cancel("数据已过期")
        }
        if selected == nil, let trackedKey {
            selected = sample.rows.first { $0.id == .stable(trackedKey) }
        }
        guard let selected else { return }
        checkExit()
        if let row = sample.rows.first(where: { $0.id == selected.id }) {
            if selected.target != row.target { cancel("身份或权限已变化") }
            self.selected = row
        } else if status != "已退出" {
            cancel("无法复核进程身份")
        }
    }

    private func checkExit() {
        guard let selected, case .stable(let key) = selected.id else { return }
        errno = 0
        let current = Identity.read(key.pid)
        let missing = current == nil && errno == ESRCH
        if selected.target?.app?.isTerminated == true || (current != nil && current?.key != key)
            || missing {
            cancel("已退出")
        }
    }

    func select(_ id: ProcessID?) {
        guard id != selected?.id || (id == nil && trackedKey != nil) else { return }
        trackedKey = if case .stable(let key) = id { key } else { nil }
        cancel("")
        selected = snapshot?.rows.first { $0.id == id }
    }

    private func valid(_ target: Target) -> Bool {
        active && window && !stale && target == selected?.target && target.app?.isTerminated != true
            && snapshot.map { ContinuousClock.now - $0.system.instant <= period * 2
                && $0.rows.contains { $0.target == target } } == true
    }

    var canRequest: Bool {
        guard let target = selected?.target else { return false }
        return valid(target) && observing == nil && confirmation == nil
    }

    func cancel(_ message: String = "已取消") {
        timer?.cancel()
        observing = nil
        confirmation = nil
        forceCandidate = nil
        status = message
    }

    func request() {
        guard canRequest, let target = forceCandidate ?? selected?.target,
              (try? ProcessTerminationPolicy.evaluate(target.identity.key, retained: target.app)) == target,
              forceCandidate == nil || forceCandidate == target else { return cancel("无法验证原实例") }
        let prompt = Confirmation(target: target, force: forceCandidate != nil)
        confirmation = prompt
        timer = Task { [weak self] in
            try? await Task.sleep(until: prompt.deadline, clock: .continuous)
            if self?.confirmation?.id == prompt.id { self?.cancel("确认已超时") }
        }
    }

    func confirm(_ prompt: Confirmation) async {
        guard confirmation?.id == prompt.id, let token else { return }
        let allowed = await lifecycle.validateCommit(token: token)
        guard confirmation?.id == prompt.id else { return }
        let target = prompt.target
        guard allowed, self.token == token, valid(target), prompt.force == (forceCandidate == target),
              (try? ProcessTerminationPolicy.evaluate(target.identity.key, retained: target.app)) == target,
              target.app?.isTerminated != true, ContinuousClock.now < prompt.deadline else {
            return cancel("确认已失效")
        }
        cancel("等待退出")
        observing = target
        let accepted = target.terminate(force: prompt.force)
        guard accepted else { return cancel("系统拒绝退出请求") }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, observing == target else { return }
            checkExit()
            guard observing == target else { return }
            guard valid(target), (try? ProcessTerminationPolicy.evaluate(target.identity.key, retained: target.app)) == target
            else { return cancel("无法验证原实例") }
            observing = nil
            if prompt.force { status = "进程仍未退出" }
            else {
                forceCandidate = target
                status = target.app == nil ? "进程仍在运行，可申请强制退出" : "请先处理应用中可能打开的保存对话框"
            }
        }
    }
}
