import CoreGraphics
import Foundation
import MacPowerToysCore
import Synchronization

public struct PomodoroCommandID: Sendable, Hashable {
  public let phaseID: UUID
  public let runRevision: UInt64
  public let generation: UInt64
}

public enum PomodoroAction: Sendable { case toggle, confirmReset, skipBreak }

public struct PomodoroDisplay: Sendable {
  public let snapshot: PomodoroSnapshot
  public let id: PomodoroCommandID
  public let preferences: PomodoroPreferencesRecord
  public let enabled, suspended, readOnly, needsRetry: Bool
  public let message: String?
  public let milliseconds: Int
  public var canAct: Bool { enabled && !suspended && !readOnly && !needsRetry }
  public var seconds: Int { (milliseconds + 999) / 1000 }
  public var time: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
}

private typealias Instant = SuspendingClock.Instant

public actor PomodoroSession {
  private let lifecycle: LifecycleCoordinator
  private let file: SnapshotFile
  private let notices = PomodoroNotifications()
  private var preferences: PomodoroPreferencesRecord
  private var value = PomodoroSnapshot()
  private var pending: (snapshot: PomodoroSnapshot, completed: UUID?)?
  private var readOnly = false
  private var message: String?
  private var enabled = false
  private var suspended = true
  private var generation: UInt64 = 0
  private var stopped = false
  private var deadline: Instant?
  private var lastConfirmedActiveInstant = Instant.now
  private var nextSave = Instant.now
  private var timer, expiry, observer: Task<Void, Never>?
  private var operation: OperationToken?
  private final class RunGate: Sendable { let event = Mutex<Instant?>(nil) }
  private var gate = RunGate()
  private let verifyConsole: Bool
  private var visible = false
  private var subscribers: [UUID: AsyncStream<PomodoroDisplay>.Continuation] = [:]

  init(
    lifecycle: LifecycleCoordinator, preferences: PomodoroPreferencesRecord, directory: URL,
    verifyConsole: Bool
  ) {
    self.verifyConsole = verifyConsole
    self.lifecycle = lifecycle
    self.preferences = preferences.valid ? preferences : .init()
    file = SnapshotFile(directory: directory)
  }

  public static func open(
    lifecycle: LifecycleCoordinator, preferences: PomodoroPreferencesRecord,
    directory: URL = URL.applicationSupportDirectory.appending(path: "MacPowerToys")
  ) async -> PomodoroSession {
    let session = PomodoroSession(
      lifecycle: lifecycle, preferences: preferences, directory: directory, verifyConsole: true)
    await session.restore()
    return session
  }

  func restore() async {
    let states = await lifecycle.states()
    await notices.install()
    do {
      if var saved = try file.read() {
        if saved.state == .running {
          saved.state = .paused
          saved.runRevision &+= 1
          message = "已从最近保存的进度暂停恢复"
        }
        value = saved
        refreshDay()
      } else {
        message = "暂无存档，等待开始"
      }
    } catch {
      readOnly = true
      message = "无法读取番茄钟存档，请在设置中备份并重置"
    }
    apply(await lifecycle.state)
    observer = Task { [weak self] in
      for await state in states { await self?.apply(state) }
    }
  }

  deinit {
    timer?.cancel()
    expiry?.cancel()
    observer?.cancel()
  }

  private var id: PomodoroCommandID {
    .init(phaseID: value.phaseID, runRevision: value.runRevision, generation: generation)
  }

  public var display: PomodoroDisplay {
    .init(
      snapshot: value, id: id, preferences: preferences, enabled: enabled, suspended: suspended,
      readOnly: readOnly, needsRetry: pending != nil, message: message,
      milliseconds: remaining(at: .now))
  }

  public func updates() -> AsyncStream<PomodoroDisplay> {
    let key = UUID()
    let (stream, sink) = AsyncStream<PomodoroDisplay>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    subscribers[key] = sink
    sink.onTermination = { [weak self] _ in Task { await self?.remove(key) } }
    sink.yield(display)
    return stream
  }

  private func remove(_ key: UUID) { subscribers[key] = nil }
  private func publish() { for sink in subscribers.values { sink.yield(display) } }

  public func setVisible(_ flag: Bool) {
    visible = flag
    if flag {
      refreshDay()
      publish()
    }
  }

  public func configure(_ record: PomodoroPreferencesRecord) {
    guard record.valid else { return }
    preferences = record
    if !record.notificationsEnabled { notices.clear() }
    publish()
  }

  private func remaining(at instant: Instant) -> Int {
    guard let deadline else { return value.remainingMs ?? preferences.milliseconds(value.phase) }
    let parts = instant.duration(to: deadline).components
    let ms =
      parts.seconds * 1000 + (parts.attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
    return min(value.remainingMs!, max(1, Int(ms)))
  }

  private func apply(_ state: LifecycleState) {
    guard !stopped, state.generation >= generation else { return }
    generation = state.generation
    enabled = state.enabled.contains(.pomodoro)
    suspended = !state.suspensionReasons.isEmpty || state.revoked.contains(.pomodoro)
    if suspended || !enabled {
      notices.clear()
      freeze(at: gate.event.withLock { $0 } ?? lastConfirmedActiveInstant)
    } else {
      refreshDay()
    }
    publish()
  }

  private func active() -> Bool {
    if !verifyConsole { return true }
    guard CGDisplayIsAsleep(CGMainDisplayID()) == 0,
      let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    else { return false }
    return session[kCGSessionOnConsoleKey] as? Bool == true
      && session[kCGSessionLoginDoneKey] as? Bool == true
      && session["CGSSessionScreenIsLocked"] as? Bool != true
  }

  public func perform(
    _ action: PomodoroAction, seen: PomodoroCommandID,
    at instant: SuspendingClock.Instant = .now
  ) async {
    let state = await lifecycle.state
    guard seen == id, seen.generation == state.generation, display.canAct,
      let token = await lifecycle.beginOperation(
        module: .pomodoro, configRevision: state.configRevisions[.pomodoro, default: 0])
    else { return }
    var retained = false
    defer { if !retained { Task { await lifecycle.finishOperation(token: token) } } }
    guard seen == id, token.generation == generation, display.canAct else { return }
    if let deadline, instant >= deadline {
      await check(seen.phaseID, seen.runRevision)
      return
    }
    if !active() {
      freeze(at: lastConfirmedActiveInstant)
      return
    }
    if let event = gate.event.withLock({ $0 }), deadline != nil {
      freeze(at: event)
      return
    }
    switch action {
    case .toggle:
      if deadline != nil {
        freeze(at: instant)
        return
      }
      let run = RunGate()
      guard
        await lifecycle.registerInFlight(
          token: token,
          cancel: { [weak self] in
            let time = Instant.now
            run.event.withLock { $0 = time }
            Task { await self?.interrupt(run, at: time) }
          }), seen == id, display.canAct, run.event.withLock({ $0 == nil })
      else { return }
      gate = run
      retained = true
      operation = token
      start(at: .now)
    case .confirmReset:
      guard value.state != .ready else { return }
      transition(to: value.phase, natural: false)
    case .skipBreak:
      guard value.phase != .focus else { return }
      transition(to: .focus, natural: false)
    }
  }

  private func interrupt(_ run: RunGate, at instant: Instant) {
    if gate === run { freeze(at: instant) }
  }

  private func start(at instant: Instant) {
    notices.clear()
    if value.state == .ready {
      value.durationMs = preferences.milliseconds(value.phase)
      value.remainingMs = value.durationMs
      if value.phase == .focus && value.cycleTarget == nil {
        value.cycleTarget = preferences.longBreakInterval
      }
    }
    value.state = .running
    value.awaitingStartNotice = false
    value.runRevision &+= 1
    message = nil
    lastConfirmedActiveInstant = instant
    let end = instant.advanced(by: .milliseconds(value.remainingMs!))
    deadline = end
    let key = id
    guard save(value) else { return }
    nextSave = instant + .seconds(30)
    expiry = Task { [weak self] in
      do { try await SuspendingClock().sleep(until: end) } catch { return }
      await self?.check(key.phaseID, key.runRevision)
    }
    timer = Task { [weak self] in
      var next = instant
      while !Task.isCancelled {
        next += .seconds(1)
        do { try await SuspendingClock().sleep(until: next) } catch { return }
        await self?.check(key.phaseID, key.runRevision)
      }
    }
  }

  private func check(_ phase: UUID, _ revision: UInt64) async {
    guard let operation else { return }
    let valid = await lifecycle.validateCommit(token: operation)
    guard value.phaseID == phase, value.runRevision == revision, let deadline else { return }
    let now = Instant.now
    let event = gate.event.withLock { $0 }
    guard valid, event == nil, active(),
      lastConfirmedActiveInstant.duration(to: now) < .milliseconds(1750)
    else {
      freeze(at: event ?? lastConfirmedActiveInstant)
      return
    }
    if now >= deadline {
      guard gate.event.withLock({ $0 == nil }) else {
        freeze(at: lastConfirmedActiveInstant)
        return
      }
      transition(
        to: value.phase == .focus
          ? (value.completedInCycle + 1 == value.cycleTarget ? .longBreak : .shortBreak) : .focus,
        natural: true)
      return
    }
    lastConfirmedActiveInstant = now
    if now >= nextSave {
      nextSave += .seconds(30)
      var checkpoint = value
      checkpoint.remainingMs = remaining(at: now)
      save(checkpoint)
    } else if visible {
      publish()
    }
  }

  private func cancel() {
    timer?.cancel()
    expiry?.cancel()
    deadline = nil
    if let operation { Task { await lifecycle.finishOperation(token: operation) } }
    operation = nil
  }

  private func freeze(at instant: Instant) {
    guard let deadline else { return }
    let safe =
      instant >= deadline || lastConfirmedActiveInstant.duration(to: instant) >= .milliseconds(1750)
      ? lastConfirmedActiveInstant : instant
    value.remainingMs = remaining(at: safe)
    value.state = .paused
    value.runRevision &+= 1
    cancel()
    save(value)
  }

  private func transition(to phase: PomodoroPhase, natural: Bool) {
    var next = value
    next.updateDay(.now)
    if natural && value.phase == .focus {
      next.completedInCycle += 1
      next.todayCompleted += 1
    }
    if value.phase == .longBreak && phase == .focus {
      next.completedInCycle = 0
      next.cycleTarget = nil
    }
    next.phase = phase
    next.state = .ready
    next.phaseID = UUID()
    next.runRevision &+= 1
    next.durationMs = nil
    next.remainingMs = nil
    next.awaitingStartNotice = natural
    if deadline != nil { value.remainingMs = remaining(at: .now) }
    cancel()
    notices.clear()
    save(next, completed: natural ? value.phaseID : nil)
  }

  @discardableResult private func save(_ result: PomodoroSnapshot, completed: UUID? = nil) -> Bool {
    guard !readOnly else { return false }
    do {
      try file.save(result)
      if pending != nil { message = nil }
      pending = nil
      value = result
      publish()
      if let completed, preferences.notificationsEnabled, display.canAct, active(),
        gate.event.withLock({ $0 == nil })
      {
        notices.submit(completed, next: result.phase, lifecycle: lifecycle, generation: generation)
        { [weak self] in
          await self?.refreshNotice(result.phaseID)
        }
      }
      return true
    } catch {
      var retry = result
      if deadline != nil {
        retry.remainingMs = remaining(at: .now)
        retry.state = .paused
        retry.runRevision &+= 1
        cancel()
        value = retry
      }
      pending = (retry, completed)
      message = "保存失败，请重试。退出可能回退到最近存档"
      publish()
      return false
    }
  }

  private func refreshNotice(_ phaseID: UUID) {
    guard value.phaseID == phaseID, value.awaitingStartNotice, preferences.notificationsEnabled,
      display.canAct
    else { return }
    publish()
  }

  public func retry() {
    if let pending, save(pending.snapshot, completed: pending.completed) { refreshDay() }
  }

  public func backupAndReset() {
    guard readOnly, !stopped else { return }
    do {
      try file.backup()
      let initial = PomodoroSnapshot()
      try file.save(initial)
      value = initial
      readOnly = false
      message = nil
    } catch { message = "备份或重置失败，存档仍为只读" }
    publish()
  }

  public func refreshDay(_ date: Date = .now) {
    guard !readOnly, pending == nil, !stopped else { return }
    var updated = value
    updated.updateDay(date)
    guard updated.dayKey != value.dayKey else { return }
    if deadline != nil { updated.remainingMs = remaining(at: .now) }
    save(updated)
  }

  public func shutdown() -> Bool {
    guard !stopped else { return pending == nil }
    stopped = true
    suspended = true
    observer?.cancel()
    notices.clear()
    if deadline != nil {
      freeze(at: gate.event.withLock { $0 } ?? (active() ? .now : lastConfirmedActiveInstant))
    } else if pending != nil {
      retry()
    } else if !readOnly {
      save(value)
    }
    publish()
    return pending == nil
  }
}
