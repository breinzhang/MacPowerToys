import AppKit
import MacPowerToysCore
import SwiftUI

@MainActor @Observable public final class PomodoroModel {
  public private(set) var display: PomodoroDisplay
  public private(set) var showCountdown: Bool
  public let session: PomodoroSession
  public private(set) var notificationUnavailable = false
  public private(set) var settingsError = false
  private var hudVisible = false
  private let defaults: UserDefaults
  private static let key = "MacPowerToys.pomodoro.showCountdown"
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []

  public var menuSeconds: Int? {
    display.enabled && showCountdown && display.snapshot.state != .ready ? display.seconds : nil
  }

  public init(session: PomodoroSession, defaults: UserDefaults = .standard) async {
    self.session = session
    self.defaults = defaults
    showCountdown = defaults.object(forKey: Self.key) as? Bool ?? true
    display = await session.display
    tasks.append(
      Task { [weak self] in
        for await update in await session.updates() {
          guard let self else { return }
          let before = self.menuSeconds != nil
          self.display = update
          if before != (self.menuSeconds != nil) { self.refreshVisibility() }
        }
      })
    for name in [
      Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
      NSApplication.didBecomeActiveNotification,
    ] {
      tasks.append(
        Task { [weak self] in
          for await _ in NotificationCenter.default.notifications(named: name).map({ _ in true }) {
            await session.refreshDay()
            if name == NSApplication.didBecomeActiveNotification { await self?.checkPermission() }
          }
        })
    }
    refreshVisibility()
    await checkPermission()
  }

  deinit { for task in tasks { task.cancel() } }

  func checkPermission() async {
    guard display.preferences.notificationsEnabled else {
      notificationUnavailable = false
      return
    }
    notificationUnavailable = !(await PomodoroNotifications.authorized(request: false))
  }

  func setHUD(_ visible: Bool) {
    hudVisible = visible
    refreshVisibility()
  }

  private func refreshVisibility() {
    let visible = hudVisible || menuSeconds != nil
    Task { await session.setVisible(visible) }
  }

  func setCountdown(_ flag: Bool) {
    defaults.set(flag, forKey: Self.key)
    showCountdown = flag
    refreshVisibility()
  }

  func act(_ action: PomodoroAction, _ id: PomodoroCommandID) {
    let instant = SuspendingClock.now
    Task { await session.perform(action, seen: id, at: instant) }
  }

  func update(
    _ record: PomodoroPreferencesRecord,
    save: @MainActor (PomodoroPreferencesRecord) async throws -> Void
  ) async {
    guard record.valid else { return }
    let request = !display.preferences.notificationsEnabled && record.notificationsEnabled
    do {
      try await save(record)
      settingsError = false
      await session.configure(record)
      display = await session.display
      if request {
        notificationUnavailable = !(await PomodoroNotifications.authorized(request: true))
      } else if !record.notificationsEnabled {
        notificationUnavailable = false
      }
    } catch { settingsError = true }
  }
}

public struct PomodoroSettingsView: View {
  let model: PomodoroModel
  let save: @MainActor (PomodoroPreferencesRecord) async throws -> Void
  @State private var confirming = false
  @State private var saving = false
  public init(
    model: PomodoroModel,
    save: @escaping @MainActor (PomodoroPreferencesRecord) async throws -> Void
  ) {
    self.model = model
    self.save = save
  }

  private func binding<T>(_ path: WritableKeyPath<PomodoroPreferencesRecord, T>) -> Binding<T> {
    Binding(
      get: { model.display.preferences[keyPath: path] },
      set: { new in
        guard !saving else { return }
        var record = model.display.preferences
        record[keyPath: path] = new
        saving = true
        Task {
          await model.update(record, save: save)
          saving = false
        }
      })
  }

  public var body: some View {
    let p = model.display.preferences
    Form {
      Section("计时") {
        Stepper("专注  \(p.focusMinutes) 分钟", value: binding(\.focusMinutes), in: 1...120)
        Stepper("短休  \(p.shortBreakMinutes) 分钟", value: binding(\.shortBreakMinutes), in: 1...120)
        Stepper("长休  \(p.longBreakMinutes) 分钟", value: binding(\.longBreakMinutes), in: 1...120)
        Stepper(
          "每完成 \(p.longBreakInterval) 次专注后长休", value: binding(\.longBreakInterval), in: 1...12)
      }.disabled(saving)
      Section("显示与提醒") {
        Toggle("显示菜单栏倒计时", isOn: Binding(get: { model.showCountdown }, set: { model.setCountdown($0) }))
        Toggle("系统提醒", isOn: binding(\.notificationsEnabled)).disabled(saving)
        if model.notificationUnavailable {
          Link(
            "系统提醒不可用，前往通知设置",
            destination: URL(
              string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        }
        if model.settingsError { Text("设置保存失败，已保留原值") }
      }
      Section("进度") {
        Text("今日已完成 \(model.display.snapshot.todayCompleted) 次专注，仅保留当天统计")
        if let message = model.display.message { Text(message) }
        if model.display.needsRetry { Button("重试保存") { Task { await model.session.retry() } } }
        if model.display.readOnly {
          Button("备份原文件并重置…") { confirming = true }
            .alert("备份并重置番茄钟进度？", isPresented: $confirming) {
              Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
              Button("备份并重置", role: .destructive) { Task { await model.session.backupAndReset() } }
            }
        }
      }
    }.formStyle(.grouped).task { await model.checkPermission() }
  }
}

public struct PomodoroMenuButton: View {
  let model: PomodoroModel
  let openHUD: () -> Void
  public init(model: PomodoroModel, openHUD: @escaping () -> Void) {
    self.model = model
    self.openHUD = openHUD
  }
  public var body: some View {
    if model.menuSeconds != nil {
      Button(action: openHUD) {
        HStack(spacing: 3) {
          ZStack {
            Circle().fill(Color(red: 0.94, green: 0.25, blue: 0.20)).frame(width: 14, height: 14)
              .offset(y: 2)
            Capsule().fill(Color(red: 0.24, green: 0.74, blue: 0.34)).frame(width: 7, height: 4)
              .rotationEffect(.degrees(-24)).offset(x: 2, y: -5.5)
          }.frame(width: 18, height: 19)
          Text(model.display.time).monospacedDigit()
        }
      }.buttonStyle(.borderless).help("打开番茄钟")
    }
  }
}
