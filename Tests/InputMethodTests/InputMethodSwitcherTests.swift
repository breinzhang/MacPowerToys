import AppKit
import Carbon
import Testing
import MacPowerToysCore
@testable import MacPowerToysInputMethod

@MainActor @Suite(.serialized)
struct InputMethodSwitcherTests {
    @Test func instanceEligibilityAndRelaunch() throws {
        let date = Date()
        func instance(_ pid: pid_t, _ date: Date, _ id: String, _ policy: NSApplication.ActivationPolicy)
            -> AppInstanceIdentity? {
            AppInstanceIdentity(pid: pid, launchTimestamp: date, bundleID: id, policy: policy)
        }
        let app = try #require(instance(1, date, "org.example.app", .regular))
        var events = ActivationSequence()
        #expect((events.accept(app, force: false)) == true)
        #expect(instance(2, date, AppIdentity.bundleIdentifier, .regular) == nil)
        #expect(instance(2, date, AppIdentity.bundleIdentifier, .accessory) == nil)
        #expect(instance(2, date, "org.example.helper", .accessory) == nil)
        #expect(instance(2, date, "", .regular) == nil)
        #expect((!events.accept(app, force: false)) == true)
        let restarted = try #require(instance(1, date.addingTimeInterval(1), app.bundleID, .regular))
        #expect((events.accept(restarted, force: false)) == true)
        let newPID = try #require(instance(3, restarted.launchTimestamp, app.bundleID, .regular))
        #expect((events.accept(newPID, force: false)) == true)
        #expect((events.accept(newPID, force: true)) == true)
        #expect(events.sequence == 4)
    }

    @MainActor private final class Session {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let lifecycle = LifecycleCoordinator()
        let center = NotificationCenter()
        let controller: InputMethodRulesController
        let service: InputMethodSwitchingService
        let front: NSRunningApplication
        let id: String
        let catalog = TISInputSourceCatalog()

        init() throws {
            front = try #require(NSWorkspace.shared.frontmostApplication)
            id = try #require(AppInstanceIdentity.identify(front)?.bundleID)
            controller = InputMethodRulesController(store: SettingsStore(directory: root))
            service = InputMethodSwitchingService(controller: controller, lifecycle: lifecycle, notificationCenter: center)
        }

        func start(_ key: InputSourceKey) async throws {
            try await controller.add(.init(bundleID: id, displayName: "应用", sourceID: key.sourceID,
                                           modeID: key.modeID, sourceName: "输入源"))
            try await controller.setModuleEnabled(true)
            await lifecycle.markVerifiedActive()
            service.start()
            try await Task.sleep(for: .milliseconds(30))
        }

        func post(_ app: NSRunningApplication) {
            center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                        userInfo: [NSWorkspace.applicationUserInfoKey: app])
        }

        func close() {
            service.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func resumeWithoutEligibleFrontmostMatchesOriginalInstanceOnce() async throws {
        let eligible = NSWorkspace.shared.runningApplications.filter { AppInstanceIdentity.identify($0) != nil }
        let app = try #require(eligible.first(where: { $0.isActive }) ?? eligible.first)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = InputMethodRulesController(store: SettingsStore(directory: root))
        try await controller.setModuleEnabled(true)
        let center = NotificationCenter()
        let lifecycle = LifecycleCoordinator()
        await lifecycle.markVerifiedActive()
        let service = InputMethodSwitchingService(controller: controller, lifecycle: lifecycle, notificationCenter: center)
        service.start()
        defer { service.stop() }
        try await Task.sleep(for: .milliseconds(30))

        func post() {
            center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                        userInfo: [NSWorkspace.applicationUserInfoKey: app])
        }
        post()
        service.handleRulesChanged()
        post()
        #expect(service.latestOutcome == .skippedSameInstance)

        try await controller.setModuleEnabled(false)
        try await controller.setModuleEnabled(true)
        service.resume(frontmost: nil)
        let before = service.recentDiagnostics.counts
        post()
        post()
        #expect(service.recentDiagnostics.counts[.skippedSameInstance] == before[.skippedSameInstance, default: 0] + 1)
        service.handleRulesChanged()
        #expect(service.recentDiagnostics.counts[.superseded] == before[.superseded, default: 0] + 1)

        service.resume(frontmost: nil)
        post()
        try await Task.sleep(for: .milliseconds(180))
        let stillFrontmost = AppInstanceIdentity.identify(app) == AppInstanceIdentity.frontmost
        #expect(service.latestOutcome == (stillFrontmost ? .skippedNoRule : .superseded))
        post()
        #expect(service.latestOutcome == .skippedSameInstance)
    }

    @Test func coalescesUnconfiguredAndDuplicateActivations() async throws {
        let session = try Session()
        defer { session.close() }
        let other = try #require(NSWorkspace.shared.runningApplications.first {
            guard let identity = AppInstanceIdentity.identify($0) else { return false }
            return identity.bundleID != session.id
        })
        try await session.start(try #require(KeyboardSource.current))
        session.post(other)
        try await Task.sleep(for: .milliseconds(40))
        session.post(session.front)
        session.post(session.front)
        let service = session.service
        #expect(service.latestOutcome == .skippedSameInstance)
        try await Task.sleep(for: .milliseconds(85))
        #expect(service.recentDiagnostics.successes == 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.recentDiagnostics.counts[.superseded] == 2)
        #expect(service.recentDiagnostics.counts[.alreadyMatched] == 1)
        #expect(service.recentDiagnostics.lastStatus == nil)
        #expect(try #require(service.recentDiagnostics.elapsedMs.first) >= 120)
        session.post(session.front)
        #expect(service.latestOutcome == .skippedSameInstance)
        service.stop()
        session.post(other)
        #expect(service.latestOutcome == .skippedSameInstance)
    }

    @Test func configurationSuspensionAndResume() async throws {
        let session = try Session()
        defer { session.close() }
        let service = session.service
        let controller = session.controller
        try await session.start(try #require(KeyboardSource.current))
        try await controller.setEnabled(false, bundleID: session.id)
        #expect(service.latestOutcome == .superseded)
        service.handleSystemWake()
        try await Task.sleep(for: .milliseconds(180))
        #expect(service.latestOutcome == .skippedNoRule)
        try await controller.setEnabled(true, bundleID: session.id)
        service.handleSystemWake()
        try await controller.rebind(session.id, to: try #require(session.catalog.sources.first))
        #expect(service.recentDiagnostics.counts[.superseded] == 2)
        service.handleSystemWake()
        try await controller.setModuleEnabled(false)
        try await Task.sleep(for: .milliseconds(160))
        #expect(service.recentDiagnostics.successes == 0)
        try await controller.rebind(session.id, to: try #require(session.catalog.sources.first {
            $0.id == KeyboardSource.current
        }))
        try await controller.setModuleEnabled(true)
        try await Task.sleep(for: .milliseconds(180))
        #expect(service.recentDiagnostics.successes == 1)
        session.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await session.lifecycle.enterSuspension(.sleep)
        try await Task.sleep(for: .milliseconds(160))
        #expect(service.latestOutcome == .skippedSuspendedOrDisabled)
        await session.lifecycle.leaveSuspension(.sleep)
        await session.lifecycle.markVerifiedActive()
        try await Task.sleep(for: .milliseconds(180))
        #expect(service.recentDiagnostics.successes == 2)
        session.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(180))
        #expect(service.recentDiagnostics.successes == 3)
    }

    @Test func exactMissingSourceAndSecureInput() async throws {
        let session = try Session()
        defer { session.close() }
        let key = InputSourceKey(sourceID: "org.example.absent", modeID: nil)
        try await session.start(key)
        try await Task.sleep(for: .milliseconds(160))
        #expect(session.service.latestOutcome == .sourceNotFound)
        try #require(EnableSecureEventInput() == noErr)
        defer { #expect(DisableSecureEventInput() == noErr) }
        session.service.handleSystemWake()
        try await Task.sleep(for: .milliseconds(180))
        #expect(session.service.latestOutcome == .skippedSecureInput)
        #expect(session.service.recentDiagnostics.lastStatus == nil)
    }

    @Test func installedButNotSelectable() throws {
        let catalog = TISInputSourceCatalog()
        let layouts = ["US", "British", "French", "German", "Dvorak"].map {
            InputSourceKey(sourceID: "com.apple.keylayout." + $0, modeID: nil)
        }
        let key = try #require(layouts.first {
            catalog.lookup($0) == nil && $0 != KeyboardSource.current && catalog.containsInstalled($0)
        })
        let outcome = KeyboardSource.select(key, catalog: catalog, stillCurrent: { false })
        #expect(outcome == .sourceNotSelectable)
    }

    @Test func releasesPendingService() async throws {
        let session = try Session()
        defer { session.close() }
        try await session.controller.setModuleEnabled(true)
        await session.lifecycle.markVerifiedActive()
        var service: InputMethodSwitchingService? = InputMethodSwitchingService(
            controller: session.controller, lifecycle: session.lifecycle, notificationCenter: session.center
        )
        weak let reference = service
        service?.start()
        try await Task.sleep(for: .milliseconds(30))
        service = nil
        #expect(reference == nil)
        #expect(session.controller.onChange == nil)
        session.post(session.front)
    }

    @Test func realSelectionAndManualOverride() async throws {
        let session = try Session()
        defer { session.close() }
        let original = try #require(TISCopyCurrentKeyboardInputSource()?.takeRetainedValue())
        let key = try #require(TISInputSourceCatalog.key(original))
        let sources = session.catalog.sources
        print("可切换键盘源数量 \(sources.count)")
        guard sources.count >= 2 else { return }
        let other = try #require(sources.first { $0.id != key })
        try #require(!IsSecureEventInputEnabled())
        defer {
            session.service.stop()
            #expect(TISSelectInputSource(original) == noErr)
            #expect(KeyboardSource.current == key)
        }
        try await session.start(other.id)
        try await Task.sleep(for: .milliseconds(480))
        let service = session.service
        #expect(service.latestOutcome?.category == .switched)
        #expect(KeyboardSource.current == other.id)
        try await session.controller.rebind(session.id, to: try #require(sources.first { $0.id == key }))
        service.handleSystemWake()
        try await Task.sleep(for: .milliseconds(500))
        #expect(KeyboardSource.current == key)
        #expect(service.recentDiagnostics.counts[.switched] == 2)
        print("双向切换耗时 ms \(service.recentDiagnostics.elapsedMs)")
        let manual = try #require(session.catalog.lookup(other.id))
        try #require(TISSelectInputSource(manual) == noErr)
        session.post(session.front)
        try await Task.sleep(for: .milliseconds(500))
        #expect(service.latestOutcome == .skippedSameInstance)
        #expect(KeyboardSource.current == other.id)
        #expect(service.recentDiagnostics.successes == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MPT_A1_APPS"] != nil))
    func fiftyForegroundActivations() async throws {
        let session = try Session()
        defer { session.close() }
        let ids = try #require(ProcessInfo.processInfo.environment["MPT_A1_APPS"]).split(separator: ",").map(String.init)
        try #require(ids.count == 2 && Set(ids + [session.id]).count == 3)
        let apps = try ids.map { id in
            try #require(NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                AppInstanceIdentity.identify($0) != nil
            })
        }
        let sources = session.catalog.sources
        let abc = try #require(sources.first { $0.sourceID == "com.apple.keylayout.ABC" })
        let pinyin = try #require(sources.first { $0.modeID == "com.apple.inputmethod.SCIM.ITABC" })
        let targets = [abc, pinyin]
        let original = try #require(TISCopyCurrentKeyboardInputSource()?.takeRetainedValue())
        let service = InputMethodSwitchingService(controller: session.controller, lifecycle: session.lifecycle)
        defer {
            service.stop()
            _ = session.front.activate(options: [])
            #expect(TISSelectInputSource(original) == noErr)
            #expect(KeyboardSource.current == TISInputSourceCatalog.key(original))
        }
        for (id, source) in zip(ids, targets) {
            try await session.controller.add(.init(bundleID: id, displayName: "应用", sourceID: source.sourceID,
                                                   modeID: source.modeID, sourceName: source.localizedName))
        }
        try await session.controller.setModuleEnabled(true)
        await session.lifecycle.markVerifiedActive()
        service.start()
        try await Task.sleep(for: .milliseconds(300))
        try #require(service.latestOutcome == .skippedNoRule)
        for index in 0..<50 {
            let app = apps[index % 2]
            try #require(app.activate(options: []))
            try await Task.sleep(for: .milliseconds(1100))
            try #require(app.isActive)
            #expect(KeyboardSource.current == targets[index % 2].id)
            #expect(service.recentDiagnostics.successes == index + 1)
        }
        let samples = service.recentDiagnostics.elapsedMs.sorted()
        try #require(samples.count == 50)
        print("A1 成功次数 \(samples.count)，p95 \(samples[47]) ms")
        #expect(samples[47] <= 500)
    }
}
