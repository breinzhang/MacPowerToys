import AppKit
import AVFoundation
import MacPowerToysCore
import Synchronization
import Testing
@testable import AppShell

@MainActor @Test func lifecycleNotifications() async throws {
    let workspace = NotificationCenter()
    let screen = NotificationCenter()
    let coordinator = LifecycleCoordinator()
    let observer = SystemLifecycleObserver(coordinator: coordinator, workspace: workspace, screen: screen)
    let events: [(NotificationCenter, Notification.Name, Notification.Name, SystemSuspensionReason)] = [
        (workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .sleep),
        (screen, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), .screenLocked),
        (workspace, NSWorkspace.sessionDidResignActiveNotification,
         NSWorkspace.sessionDidBecomeActiveNotification, .sessionResigned)
    ]
    await coordinator.markVerifiedActive()
    for (center, enter, leave, reason) in events {
        let token = try #require(await coordinator.beginOperation(module: .recording, configRevision: 0))
        let work = Task { try await Task.sleep(for: .seconds(30)) }
        defer { work.cancel() }
        await coordinator.registerInFlight(token: token) { work.cancel() }
        let stopped = Mutex<MicrophoneReleaseReason?>(nil)
        _ = try await coordinator.microphone.acquire(owner: .recording, generation: token.generation) { event in
            stopped.withLock { $0 = event }
        }.get()
        center.post(name: enter, object: nil)
        #expect(await !coordinator.validateCommit(token: token))
        await observer.drain()
        #expect(work.isCancelled)
        #expect(await coordinator.state.suspensionReasons.contains(reason))
        #expect(await coordinator.microphone.currentLease == nil)
        #expect(stopped.withLock { $0 } == .suspension(reason))
        center.post(name: leave, object: nil)
        await observer.drain()
        #expect(await coordinator.state.suspensionReasons == [.uncertain])
        await coordinator.markVerifiedActive()
        #expect(await !coordinator.validateCommit(token: token))
    }
    observer.stop()
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    await observer.drain()
    #expect(await coordinator.state.suspensionReasons.isEmpty)
}

@Test func readOnlySystemPermissions() async throws {
    let before = AVCaptureDevice.authorizationStatus(for: .audio)
    let bookmark = try FileManager.default.temporaryDirectory.bookmarkData(options: .withSecurityScope)
    let adapter = SystemPermissionsAdapter(bookmarks: [.audioDirectory: bookmark, .textDirectory: Data()])
    let snapshot = await adapter.refreshSnapshot()
    #expect(snapshot.statuses.count == PermissionKind.allCases.count)
    #expect(snapshot[.accessibility] == (AXIsProcessTrusted() ? .granted : .denied))
    #expect(snapshot[.screenRecording] == (CGPreflightScreenCaptureAccess() ? .granted : .denied))
    #expect(AVCaptureDevice.authorizationStatus(for: .audio) == before)
    #expect(snapshot[.audioDirectory] == .granted)
    #expect(snapshot[.textDirectory] != .granted)
    if Bundle.main.bundleURL.pathExtension != "app" {
        guard case .unavailable = snapshot[.notifications] else {
            Issue.record("非应用包不应查询通知中心")
            return
        }
    }
    for kind in PermissionKind.allCases {
        #expect((snapshot.missingHint(for: kind) == nil) == (snapshot[kind] == .granted))
    }
}

@MainActor @Test func orderedEventsAndObserverLifetime() async {
    let coordinator = LifecycleCoordinator()
    await coordinator.markVerifiedActive()
    let center = NotificationCenter()
    weak var released: SystemLifecycleObserver?
    do {
        let observer = SystemLifecycleObserver(coordinator: coordinator, workspace: center, screen: center)
        released = observer
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: .init("com.apple.screenIsLocked"), object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await observer.drain()
        #expect(await coordinator.state.suspensionReasons == [.screenLocked, .uncertain])
    }
    #expect(released == nil)
    let systemObserver = SystemLifecycleObserver(coordinator: coordinator)
    systemObserver.stop()
}

@MainActor @Test func terminationStopsCaptureAndClosesGate() async throws {
    let application = NotificationCenter()
    let coordinator = LifecycleCoordinator()
    let observer = SystemLifecycleObserver(coordinator: coordinator, application: application)
    await coordinator.markVerifiedActive()
    let token = try #require(await coordinator.beginOperation(module: .recording, configRevision: 0))
    let work = Task { try await Task.sleep(for: .seconds(30)) }
    defer { work.cancel() }
    await coordinator.registerInFlight(token: token) { work.cancel() }
    let stopped = Mutex<MicrophoneReleaseReason?>(nil)
    _ = try await coordinator.microphone.acquire(owner: .recording, generation: token.generation) { reason in
        stopped.withLock { $0 = reason }
    }.get()
    application.post(name: NSApplication.willTerminateNotification, object: nil)
    #expect(await !coordinator.validateCommit(token: token))
    await observer.drain()
    #expect(work.isCancelled)
    #expect(stopped.withLock { $0 } == .suspension(.terminating))
    #expect(await coordinator.microphone.currentLease == nil)
    await coordinator.markVerifiedActive()
    #expect(await coordinator.state.suspensionReasons.contains(.terminating))
    #expect(await coordinator.beginOperation(module: .recording, configRevision: 0) == nil)
    observer.stop()
}

@Test func readOnlyCredentialScopes() async {
    let prefix = AppIdentity.bundleIdentifier + ".tests." + UUID().uuidString
    let services = ["translate", "dictation.asr", "dictation.polish", "recording.asr", "recording.polish"]
        .map { prefix + "." + $0 }
    let adapter = SystemPermissionsAdapter(credentialServices: services)
    let metadata = await adapter.credentialMetadata()
    #expect(Set(metadata.keys) == Set(services))
    #expect(metadata.values.allSatisfy { $0 != .present })
    let snapshot = await adapter.refreshSnapshot()
    #expect(snapshot[.keychain] != .granted)
    if metadata.values.allSatisfy({ $0 == .missing }) {
        #expect(snapshot[.keychain] == .notDetermined)
    }
}

@Test func permissionRequestsOutsideApplication() async {
    guard Bundle.main.bundleURL.pathExtension != "app" || Bundle.main.bundleIdentifier == nil else { return }
    let adapter = SystemPermissionsAdapter()
    for kind in [PermissionKind.notifications, .microphone] {
        guard case .unavailable = await adapter.requestPermission(kind) else {
            Issue.record("非应用包应拒绝请求权限")
            continue
        }
    }
}
