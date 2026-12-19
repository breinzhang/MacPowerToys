import AppKit
import MacPowerToysCore
import Synchronization

@MainActor
final class SystemLifecycleObserver {
    private let tail = Mutex<Task<Void, Never>?>(nil)
    private var registrations: [(NotificationCenter, NSObjectProtocol)] = []

    init(coordinator: LifecycleCoordinator,
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         screen: NotificationCenter = DistributedNotificationCenter.default(),
         application: NotificationCenter = .default) {
        func observe(_ center: NotificationCenter, _ name: Notification.Name,
                     _ reason: SystemSuspensionReason, entering: Bool) {
            let registration = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.tail.withLock { previous in
                    previous = coordinator.scheduleTransition(reason, entering: entering, after: previous)
                }
            }
            registrations.append((center, registration))
        }
        observe(workspace, NSWorkspace.willSleepNotification, .sleep, entering: true)
        observe(workspace, NSWorkspace.didWakeNotification, .sleep, entering: false)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResigned, entering: true)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionResigned, entering: false)
        observe(screen, .init("com.apple.screenIsLocked"), .screenLocked, entering: true)
        observe(screen, .init("com.apple.screenIsUnlocked"), .screenLocked, entering: false)
        observe(application, NSApplication.willTerminateNotification, .terminating, entering: true)
    }

    func drain() async {
        await tail.withLock { $0 }?.value
    }

    func stop() {
        for (center, registration) in registrations { center.removeObserver(registration) }
        registrations.removeAll()
    }

    isolated deinit { stop() }
}
