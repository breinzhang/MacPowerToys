import Foundation
import MacPowerToysCore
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
