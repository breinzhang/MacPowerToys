import Foundation
import Synchronization

public enum SystemSuspensionReason: Hashable, Sendable {
    case sleep, screenLocked, sessionResigned, terminating, uncertain
}

public struct OperationToken: Equatable, Sendable {
    public let generation: UInt64
    public let taskID: UUID
    public let module: ModuleID
    public let configRevision: UInt64
}

public struct LifecycleState: Sendable {
    public fileprivate(set) var generation: UInt64 = 0
    public fileprivate(set) var suspensionReasons: Set<SystemSuspensionReason> = [.uncertain]
    public fileprivate(set) var enabled: Set<ModuleID>
    public fileprivate(set) var configRevisions: [ModuleID: UInt64] = [:]
    public fileprivate(set) var pendingMicrophoneInvalidations = 0
    public fileprivate(set) var revoked: Set<ModuleID> = []
}

public actor LifecycleCoordinator {
    public private(set) var state: LifecycleState
    public nonisolated let microphone: MicrophoneArbiter
    private struct Operation {
        let token: OperationToken
        var cancel: (@Sendable () -> Void)?
    }
    private var operations: [UUID: Operation] = [:]
    private var subscribers: [UUID: AsyncStream<LifecycleState>.Continuation] = [:]
    private nonisolated let pendingEvents = Mutex(0)

    public init(enabled: Set<ModuleID> = Set(ModuleID.allCases), microphone: MicrophoneArbiter = .init()) {
        state = LifecycleState(enabled: enabled)
        self.microphone = microphone
    }

    public func states() -> AsyncStream<LifecycleState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LifecycleState>.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        subscribers[id] = continuation
        continuation.yield(state)
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    private func allows(_ module: ModuleID, revision: UInt64) -> Bool {
        !Task.isCancelled && pendingEvents.withLock { $0 == 0 } && state.suspensionReasons.isEmpty
            && state.enabled.contains(module) && !state.revoked.contains(module)
            && revision == state.configRevisions[module, default: 0]
    }

    public func beginOperation(module: ModuleID, configRevision: UInt64) -> OperationToken? {
        guard allows(module, revision: configRevision) else { return nil }
        let token = OperationToken(generation: state.generation, taskID: UUID(), module: module,
                                   configRevision: configRevision)
        operations[token.taskID] = Operation(token: token)
        return token
    }

    @discardableResult
    public func registerInFlight(token: OperationToken, cancel: @escaping @Sendable () -> Void) -> Bool {
        guard validateCommit(token: token), operations[token.taskID]?.cancel == nil else {
            cancel()
            return false
        }
        operations[token.taskID]?.cancel = cancel
        return true
    }

    public func validateCommit(token: OperationToken) -> Bool {
        operations[token.taskID]?.token == token && allows(token.module, revision: token.configRevision)
    }

    public func finishOperation(token: OperationToken) {
        guard operations[token.taskID]?.token == token else { return }
        operations[token.taskID] = nil
    }

    private func invalidate(_ modules: Set<ModuleID>) {
        state.generation += 1
        for (id, operation) in operations where modules.contains(operation.token.module) {
            operations[id] = nil
            operation.cancel?()
        }
        publish()
    }

    private func publish() {
        for subscriber in subscribers.values { subscriber.yield(state) }
    }

    // 通知回调返回前先关闭入口，避免 actor 处理通知前提交旧结果。
    public nonisolated func scheduleTransition(
        _ reason: SystemSuspensionReason, entering: Bool, after previous: Task<Void, Never>?
    ) -> Task<Void, Never> {
        pendingEvents.withLock { $0 += 1 }
        return Task {
            await previous?.value
            await consumeTransition(reason, entering: entering)
        }
    }

    private func consumeTransition(_ reason: SystemSuspensionReason, entering: Bool) async {
        pendingEvents.withLock { $0 -= 1 }
        if entering { await enterSuspension(reason) } else { leaveSuspension(reason) }
    }

    public func enterSuspension(_ reason: SystemSuspensionReason) async {
        state.suspensionReasons.insert(reason)
        state.suspensionReasons.insert(.uncertain)
        await invalidateAndStopCapture(Set(ModuleID.allCases), reason: .suspension(reason))
    }

    public func leaveSuspension(_ reason: SystemSuspensionReason) {
        guard reason != .terminating, reason != .uncertain else { return }
        state.suspensionReasons.remove(reason)
        state.suspensionReasons.insert(.uncertain)
        invalidate(Set(ModuleID.allCases))
    }

    public func markUncertain() async {
        await enterSuspension(.uncertain)
    }

    public func markVerifiedActive() {
        guard state.suspensionReasons == [.uncertain], state.pendingMicrophoneInvalidations == 0,
              pendingEvents.withLock({ $0 == 0 }) else { return }
        state.suspensionReasons.remove(.uncertain)
        invalidate(Set(ModuleID.allCases))
    }

    public func setModuleEnabled(_ module: ModuleID, enabled: Bool) async {
        guard enabled != state.enabled.contains(module) else { return }
        if enabled { state.enabled.insert(module) } else { state.enabled.remove(module) }
        if enabled {
            invalidate([module])
        } else {
            await invalidateAndStopCapture([module], reason: .moduleDisabled)
        }
    }

    @discardableResult
    public func bumpConfigRevision(for module: ModuleID) async -> UInt64 {
        let revision = state.configRevisions[module, default: 0] + 1
        state.configRevisions[module] = revision
        await invalidateAndStopCapture([module], reason: .configurationChanged)
        return revision
    }

    public func revokePermission(affecting modules: Set<ModuleID>) async {
        state.revoked.formUnion(modules)
        await invalidateAndStopCapture(modules, reason: .permissionRevoked)
    }

    public func restorePermission(affecting modules: Set<ModuleID>) {
        let restored = state.revoked.intersection(modules)
        guard !restored.isEmpty else { return }
        state.revoked.subtract(restored)
        invalidate(restored)
    }

    private func invalidateAndStopCapture(_ modules: Set<ModuleID>, reason: MicrophoneReleaseReason) async {
        var owners = Set<MicrophoneOwner>()
        if modules.contains(.dictation) { owners.insert(.dictation) }
        if modules.contains(.recording) { owners.insert(.recording) }
        guard !owners.isEmpty else {
            invalidate(modules)
            return
        }
        state.pendingMicrophoneInvalidations += 1
        invalidate(modules)
        await microphone.invalidate(before: state.generation, owners: owners, reason: reason)
        state.pendingMicrophoneInvalidations -= 1
        publish()
    }
}
