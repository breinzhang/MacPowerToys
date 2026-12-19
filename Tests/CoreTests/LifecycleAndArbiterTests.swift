import Foundation
@testable import MacPowerToysCore
import Synchronization
import Testing

private enum Invalidation: CaseIterable {
    case sleep, lock, resign, uncertain, disable, revoke, revision, terminate
}

@Test(arguments: Invalidation.allCases)
private func invalidationCancelsWork(_ change: Invalidation) async throws {
    let guardActor = LifecycleCoordinator()
    #expect(await guardActor.beginOperation(module: .dictation, configRevision: 0) == nil)
    await guardActor.markVerifiedActive()
    let token = try #require(await guardActor.beginOperation(module: .dictation, configRevision: 0))
    let other = try #require(await guardActor.beginOperation(module: .pomodoro, configRevision: 0))
    let work = Task { try await Task.sleep(for: .seconds(30)) }
    defer { work.cancel() }
    #expect(await guardActor.registerInFlight(token: token) { work.cancel() })
    #expect(await guardActor.validateCommit(token: token))
    var reason: SystemSuspensionReason?
    switch change {
    case .sleep: reason = .sleep
    case .lock: reason = .screenLocked
    case .resign: reason = .sessionResigned
    case .terminate: reason = .terminating
    case .uncertain: await guardActor.markUncertain()
    case .disable: await guardActor.setModuleEnabled(.dictation, enabled: false)
    case .revoke: await guardActor.revokePermission(affecting: [.dictation])
    case .revision: await guardActor.bumpConfigRevision(for: .dictation)
    }
    if let reason { await guardActor.enterSuspension(reason) }
    #expect(work.isCancelled)
    #expect(await !guardActor.validateCommit(token: token))
    #expect(await guardActor.beginOperation(module: .dictation, configRevision: 0) == nil)
    #expect(await guardActor.validateCommit(token: other) == (reason == nil && change != .uncertain))
    if let reason {
        await guardActor.markVerifiedActive()
        await guardActor.leaveSuspension(reason)
        #expect(await guardActor.beginOperation(module: .dictation, configRevision: 0) == nil)
    }
    if change == .disable { await guardActor.setModuleEnabled(.dictation, enabled: true) }
    if change == .revoke { await guardActor.restorePermission(affecting: [.dictation]) }
    await guardActor.markVerifiedActive()
    let fresh = await guardActor.beginOperation(module: .dictation, configRevision: change == .revision ? 1 : 0)
    #expect((fresh == nil) == (change == .terminate))
    #expect(await !guardActor.validateCommit(token: token))
    let late = Task { try await Task.sleep(for: .seconds(30)) }
    defer { late.cancel() }
    #expect(await !guardActor.registerInFlight(token: token) { late.cancel() })
    #expect(late.isCancelled)
}

@Test func overlappingSuspensionsRequireVerification() async throws {
    let coordinator = LifecycleCoordinator()
    var states = await coordinator.states().makeAsyncIterator()
    #expect(await states.next()?.suspensionReasons == [.uncertain])
    await coordinator.markVerifiedActive()
    #expect(await states.next()?.suspensionReasons == [])
    await coordinator.enterSuspension(.sleep)
    await coordinator.enterSuspension(.screenLocked)
    await coordinator.leaveSuspension(.sleep)
    await coordinator.markVerifiedActive()
    #expect(await coordinator.beginOperation(module: .translation, configRevision: 0) == nil)
    await coordinator.leaveSuspension(.screenLocked)
    await coordinator.markVerifiedActive()
    let token = try #require(await coordinator.beginOperation(module: .translation, configRevision: 0))
    await coordinator.finishOperation(token: token)
    #expect(await !coordinator.validateCommit(token: token))
}

@Test func exclusiveCaptureAndRevocation() async throws {
    let coordinator = LifecycleCoordinator()
    await coordinator.markVerifiedActive()
    let microphone = coordinator.microphone
    let generation = await coordinator.state.generation
    let stops = Mutex<[MicrophoneReleaseReason]>([])
    let first = try await microphone.acquire(owner: .dictation, generation: generation) { _ in
        Issue.record("主动释放不应触发止录")
    }.get()
    let conflict = await microphone.acquire(owner: .recording, generation: generation) { _ in }
    #expect(conflict == .failure(.alreadyInUse(.dictation)))
    await microphone.release(first)
    let second = try await microphone.acquire(owner: .recording, generation: generation) { reason in
        stops.withLock { $0.append(reason) }
    }.get()
    await microphone.release(first)
    #expect(await microphone.currentLease == second)
    await coordinator.revokePermission(affecting: [.dictation, .recording])
    await microphone.forceReleaseAll(reason: .permissionRevoked)
    #expect(stops.withLock { $0 } == [.permissionRevoked])
    #expect(await microphone.currentLease == nil)
    let late = await microphone.acquire(owner: .dictation, generation: generation) { _ in }
    #expect(late == .failure(.invalidGeneration))
}

@Test func delayedInvalidationPreservesNewLease() async throws {
    let microphone = MicrophoneArbiter()
    let lease = try await microphone.acquire(owner: .recording, generation: 3) { _ in
        Issue.record("迟到的作废操作不应停止新录音")
    }.get()
    await microphone.invalidate(before: 3, owners: [.recording], reason: .moduleDisabled)
    await microphone.invalidate(before: 2, owners: [.recording], reason: .permissionRevoked)
    #expect(await microphone.currentLease == lease)
    await microphone.release(lease)
    let stale = await microphone.acquire(owner: .recording, generation: 2) { _ in }
    #expect(stale == .failure(.invalidGeneration))
}

@Test func verificationWaitsForStopCallback() async throws {
    let coordinator = LifecycleCoordinator()
    await coordinator.markVerifiedActive()
    let token = try #require(await coordinator.beginOperation(module: .dictation, configRevision: 0))
    let stopped = DispatchSemaphore(value: 0)
    let (started, signal) = AsyncStream<Void>.makeStream()
    _ = try await coordinator.microphone.acquire(owner: .dictation, generation: token.generation) { _ in
        signal.yield()
        if stopped.wait(timeout: .now() + 5) == .timedOut { Issue.record("止录等待超时") }
    }.get()
    let suspension = Task {
        await coordinator.markUncertain()
        signal.finish()
    }
    var callbacks = started.makeAsyncIterator()
    try #require(await callbacks.next() != nil)
    var states = await coordinator.states().makeAsyncIterator()
    #expect(await states.next()?.pendingMicrophoneInvalidations == 1)
    await coordinator.markVerifiedActive()
    #expect(await coordinator.beginOperation(module: .dictation, configRevision: 0) == nil)
    stopped.signal()
    await suspension.value
    let ready = try #require(await states.next())
    #expect(ready.pendingMicrophoneInvalidations == 0)
    #expect(ready.suspensionReasons == [.uncertain])
    await coordinator.markVerifiedActive()
    #expect(await coordinator.beginOperation(module: .dictation, configRevision: 0) != nil)
}

@Test func restoreOnlyRevokedModules() async throws {
    let coordinator = LifecycleCoordinator()
    await coordinator.markVerifiedActive()
    let token = try #require(await coordinator.beginOperation(module: .translation, configRevision: 0))
    let work = Task { try await Task.sleep(for: .seconds(30)) }
    defer { work.cancel() }
    await coordinator.registerInFlight(token: token) { work.cancel() }
    await coordinator.restorePermission(affecting: [.translation])
    #expect(await coordinator.state.generation == token.generation)
    await coordinator.revokePermission(affecting: [.dictation])
    await coordinator.restorePermission(affecting: [.dictation, .translation])
    #expect(await coordinator.state.revoked.isEmpty)
    #expect(await coordinator.validateCommit(token: token))
    #expect(!work.isCancelled)
}

@Test(arguments: [MicrophoneOwner.dictation, .recording])
func configurationInvalidatesCapture(_ owner: MicrophoneOwner) async throws {
    let coordinator = LifecycleCoordinator()
    let module: ModuleID = owner == .dictation ? .dictation : .recording
    await coordinator.markVerifiedActive()
    let old = try #require(await coordinator.beginOperation(module: module, configRevision: 0))
    let revision = await coordinator.bumpConfigRevision(for: module)
    let stale = await coordinator.microphone.acquire(owner: owner, generation: old.generation) { _ in }
    #expect(stale == .failure(.invalidGeneration))
    let fresh = try #require(await coordinator.beginOperation(module: module, configRevision: revision))
    let stopped = Mutex<MicrophoneReleaseReason?>(nil)
    _ = try await coordinator.microphone.acquire(owner: owner, generation: fresh.generation) { event in
        stopped.withLock { $0 = event }
    }.get()
    await coordinator.bumpConfigRevision(for: module)
    #expect(stopped.withLock { $0 } == .configurationChanged)
    #expect(await coordinator.microphone.currentLease == nil)
}
