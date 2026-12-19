import Foundation
import MacPowerToysCore
import Synchronization
import UserNotifications

final class PomodoroNotifications: NSObject, UNUserNotificationCenterDelegate, Sendable {
  private static let prefix = "MacPowerToys.pomodoro."
  private struct Notice: Sendable {
    let id: String
    let lifecycle: LifecycleCoordinator
    let generation: UInt64
    let onOpen: @Sendable () async -> Void
  }
  private let current = Mutex<Notice?>(nil)

  private static var center: UNUserNotificationCenter? {
    guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
      return nil
    }
    return .current()
  }

  static func authorized(request: Bool) async -> Bool {
    guard let center else { return false }
    let settings = await center.notificationSettings()
    if request && settings.authorizationStatus == .notDetermined {
      return (try? await center.requestAuthorization(options: [.alert])) == true
    }
    return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
  }

  func install() async {
    guard let center = Self.center else { return }
    center.delegate = self
    let pending = await center.pendingNotificationRequests().map(\.identifier)
    let delivered = await center.deliveredNotifications().map(\.request.identifier)
    remove((pending + delivered).filter { $0.hasPrefix(Self.prefix) })
  }

  private func remove(_ ids: [String]) {
    guard !ids.isEmpty, let center = Self.center else { return }
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
  }

  func clear() {
    let old = current.withLock { value in
      defer { value = nil }
      return value
    }
    if let old { remove([old.id]) }
  }

  private func valid(_ id: String) async -> Bool {
    guard let notice = current.withLock({ $0 }), notice.id == id else { return false }
    let state = await notice.lifecycle.state
    guard
      let token = await notice.lifecycle.beginOperation(
        module: .pomodoro, configRevision: state.configRevisions[.pomodoro, default: 0])
    else { return false }
    await notice.lifecycle.finishOperation(token: token)
    return token.generation == notice.generation && current.withLock { $0?.id == id }
  }

  func submit(
    _ completed: UUID, next: PomodoroPhase, lifecycle: LifecycleCoordinator, generation: UInt64,
    onOpen: @escaping @Sendable () async -> Void
  ) {
    let id = Self.prefix + completed.uuidString
    current.withLock {
      $0 = Notice(id: id, lifecycle: lifecycle, generation: generation, onOpen: onOpen)
    }
    Task {
      guard let center = Self.center, await Self.authorized(request: false), await valid(id) else {
        return
      }
      let content = UNMutableNotificationContent()
      content.title = "番茄钟"
      content.body = "本段已结束，等待开始\(next.title)"
      try? await center.add(.init(identifier: id, content: content, trigger: nil))
      if !(await valid(id)) { remove([id]) }
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    await valid(notification.request.identifier) ? [.banner] : []
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let id = response.notification.request.identifier
    guard id.hasPrefix(Self.prefix) else { return }
    guard await valid(id), let notice = current.withLock({ $0 }), notice.id == id else {
      remove([id])
      return
    }
    await notice.onOpen()
  }
}
