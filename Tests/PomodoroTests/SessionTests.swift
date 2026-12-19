import CoreGraphics
import Foundation
import MacPowerToysCore
import SwiftUI
import Testing

@testable import MacPowerToysPomodoro

private final class Fixture: Sendable {
  let file = SnapshotFile(
    directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
  let lifecycle = LifecycleCoordinator()
  deinit { try? FileManager.default.removeItem(at: file.directory) }

  func open(_ record: PomodoroPreferencesRecord = .init()) async -> PomodoroSession {
    await lifecycle.markVerifiedActive()
    let session = PomodoroSession(
      lifecycle: lifecycle, preferences: record, directory: file.directory, verifyConsole: false)
    await session.restore()
    return session
  }

  func resume(_ initial: PomodoroSnapshot, ms: Int) async throws -> PomodoroSession {
    var saved = initial
    saved.state = .running
    saved.cycleTarget = saved.cycleTarget ?? 4
    saved.durationMs = 60000
    saved.remainingMs = ms
    saved.awaitingStartNotice = false
    try file.save(saved)
    let session = await open()
    let recovered = await session.display
    #expect(recovered.snapshot.state == .paused)
    #expect(recovered.milliseconds == ms)
    await session.perform(.toggle, seen: recovered.id)
    return session
  }
}

private func waitFor(_ session: PomodoroSession, _ condition: (PomodoroDisplay) -> Bool)
  async throws -> PomodoroDisplay
{
  let limit = ContinuousClock.now + .seconds(3)
  while ContinuousClock.now < limit {
    let d = await session.display
    if condition(d) { return d }
    try await Task.sleep(for: .milliseconds(10))
  }
  throw CocoaError(.executableRuntimeMismatch)
}

@Test func realClockAndFourCycles() async throws {
  let fixture = Fixture()
  var snapshot = PomodoroSnapshot()
  for i in 1...4 {
    let ms = i == 1 ? 1250 : 90
    let before = ContinuousClock.now
    let focus = try await fixture.resume(snapshot, ms: ms)
    let stale = await focus.display.id
    let result = try await waitFor(focus) { $0.snapshot.state == .ready }
    #expect(before.duration(to: .now) >= .milliseconds(ms))
    #expect(before.duration(to: .now) < .milliseconds(ms + 1000))
    #expect(result.snapshot.phase == (i == 4 ? .longBreak : .shortBreak))
    #expect(result.snapshot.completedInCycle == i)
    #expect(result.snapshot.todayCompleted == i)
    #expect(result.snapshot.awaitingStartNotice)
    await focus.perform(.toggle, seen: stale)
    #expect(await focus.display.id == result.id)
    #expect(await focus.shutdown())
    let rest = try await fixture.resume(result.snapshot, ms: 90)
    snapshot = try await waitFor(rest) { $0.snapshot.state == .ready }.snapshot
    #expect(snapshot.phase == .focus)
    #expect(snapshot.completedInCycle == (i == 4 ? 0 : i))
    #expect(snapshot.cycleTarget == (i == 4 ? nil : 4))
    #expect(await rest.shutdown())
  }
  #expect(try fixture.file.read() == snapshot)
}

@Test func parametersResetAndRevision() async throws {
  let f = Fixture()
  var p = PomodoroPreferencesRecord()
  p.focusMinutes = 120
  p.longBreakInterval = 12
  let session = await f.open(p)
  let first = await session.display
  #expect(first.time == "120:00")
  await session.perform(.toggle, seen: first.id)
  await session.perform(.toggle, seen: first.id)
  let running = await session.display
  #expect(running.snapshot.state == .running)
  p.focusMinutes = 1
  p.longBreakInterval = 1
  await session.configure(p)
  await session.perform(.toggle, seen: running.id)
  let paused = await session.display
  #expect(paused.snapshot.durationMs == 7_200_000)
  #expect(paused.snapshot.state == .paused)
  await session.perform(.confirmReset, seen: running.id)
  #expect(await session.display.id == paused.id)
  await session.perform(.confirmReset, seen: paused.id)
  let ready = await session.display
  #expect(ready.snapshot.phaseID != paused.snapshot.phaseID)
  #expect(ready.snapshot.cycleTarget == 12)
  #expect(ready.time == "01:00")
  p.focusMinutes = 0
  await session.configure(p)
  #expect(await session.display.time == "01:00")
  #expect(await session.shutdown())
}

@Test(arguments: [PomodoroState.ready, .paused, .running])
func skipLongBreak(_ state: PomodoroState) async throws {
  let f = Fixture()
  var snapshot = PomodoroSnapshot()
  snapshot.phase = .longBreak
  snapshot.cycleTarget = 1
  snapshot.completedInCycle = 1
  snapshot.todayCompleted = 1
  try f.file.save(snapshot)
  let session = await f.open()
  if state != .ready { await session.perform(.toggle, seen: await session.display.id) }
  if state == .paused { await session.perform(.toggle, seen: await session.display.id) }
  await session.perform(.skipBreak, seen: await session.display.id)
  let result = await session.display.snapshot
  #expect(result.phase == .focus && result.state == .ready)
  #expect(result.completedInCycle == 0 && result.cycleTarget == nil)
  #expect(!result.awaitingStartNotice && result.todayCompleted == 1)
}

@Test func suspensionBeforeExpiry() async throws {
  let f = Fixture()
  let session = try await f.resume(.init(), ms: 320)
  let before = await session.display.id
  try await Task.sleep(for: .milliseconds(70))
  await f.lifecycle.enterSuspension(.screenLocked)
  await f.lifecycle.enterSuspension(.sleep)
  let paused = try await waitFor(session) { $0.snapshot.state == .paused }
  await f.lifecycle.leaveSuspension(.screenLocked)
  await f.lifecycle.markVerifiedActive()
  await session.perform(.toggle, seen: paused.id)
  await f.lifecycle.leaveSuspension(.sleep)
  await f.lifecycle.markVerifiedActive()
  try await Task.sleep(for: .milliseconds(350))
  await session.perform(.confirmReset, seen: before)
  #expect(await session.display.snapshot == paused.snapshot)
  #expect(paused.snapshot.todayCompleted == 0)
  #expect(paused.milliseconds > 0 && paused.milliseconds < 320)
  await session.perform(.toggle, seen: await session.display.id)
  await f.lifecycle.setModuleEnabled(.pomodoro, enabled: false)
  let disabled = try await waitFor(session) { !$0.enabled }
  #expect(disabled.snapshot.state == .paused)
  await f.lifecycle.setModuleEnabled(.pomodoro, enabled: true)
  let restored = try await waitFor(session) { $0.enabled }
  #expect(restored.snapshot == disabled.snapshot)
}

@Test func dateChanges() async throws {
  let f = Fixture()
  var initial = PomodoroSnapshot()
  initial.todayCompleted = 3
  initial.cycleTarget = 4
  initial.completedInCycle = 3
  initial.state = .paused
  initial.durationMs = 60000
  initial.remainingMs = 51000
  try f.file.save(initial)
  let session = await f.open()
  let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(43200)
  await session.refreshDay(noon)
  await session.refreshDay(noon.addingTimeInterval(-3600))
  #expect(await session.display.snapshot == initial)
  for offset in [86400, 0, -86400] {
    let date = noon.addingTimeInterval(Double(offset))
    await session.refreshDay(date)
    initial.dayKey = PomodoroSnapshot.day(date)
    initial.todayCompleted = 0
    #expect(try f.file.read() == initial)
  }
}

@Test(arguments: [false, true])
func corruptedReadOnly(_ future: Bool) async throws {
  let f = Fixture()
  var snapshot = PomodoroSnapshot()
  snapshot.version = 2
  try f.file.save(snapshot)
  if !future { try Data("{".utf8).write(to: f.file.url) }
  let original = try Data(contentsOf: f.file.url)
  let session = await f.open()
  #expect(await session.display.readOnly)
  await session.perform(.toggle, seen: await session.display.id)
  await session.refreshDay(.distantPast)
  #expect(await session.shutdown())
  #expect(try Data(contentsOf: f.file.url) == original)
  let recovery = await f.open()
  await recovery.backupAndReset()
  #expect(!(await recovery.display.readOnly))
  let files = try FileManager.default.contentsOfDirectory(
    at: f.file.directory, includingPropertiesForKeys: nil)
  let backup = try #require(files.first { $0.pathExtension == "bak" })
  #expect(try Data(contentsOf: backup) == original)
  #expect(try f.file.read()?.version == 1)
}

@Test func atomicSettlementRetry() async throws {
  let f = Fixture()
  let session = try await f.resume(.init(), ms: 240)
  let fm = FileManager.default
  let old = try Data(contentsOf: f.file.url)
  for (url, mode) in [(f.file.directory, 0o700), (f.file.url, 0o600)] {
    let attributes = try fm.attributesOfItem(atPath: url.path)
    #expect(attributes[.posixPermissions] as? Int == mode)
  }
  try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.file.directory.path)
  defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.file.directory.path) }
  let fault = try await waitFor(session) { $0.needsRetry }
  #expect(!fault.canAct && fault.snapshot.todayCompleted == 0)
  #expect(try Data(contentsOf: f.file.url) == old)
  await session.retry()
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.file.directory.path)
  await session.retry()
  await session.retry()
  let result = try #require(try f.file.read())
  #expect(result.todayCompleted == 1 && result.completedInCycle == 1)
  #expect(result.phase == .shortBreak && result.awaitingStartNotice)
}

@Test func consoleAndNotificationGate() async throws {
  let f = Fixture()
  await f.lifecycle.markVerifiedActive()
  let session = await PomodoroSession.open(
    lifecycle: f.lifecycle, preferences: .init(), directory: f.file.directory)
  let console = CGSessionCopyCurrentDictionary() as? [String: Any]
  if console?["CGSSessionScreenIsLocked"] as? Bool == true {
    await session.perform(.toggle, seen: await session.display.id)
    #expect(await session.display.snapshot.state == .ready)
  }
  if Bundle.main.bundleURL.pathExtension != "app" {
    #expect(!(await PomodoroNotifications.authorized(request: true)))
  }
}

@Test func manualPauseAndExit() async throws {
  let f = Fixture()
  let session = await f.open()
  await session.perform(.toggle, seen: await session.display.id)
  try await Task.sleep(for: .milliseconds(60))
  await session.perform(.toggle, seen: await session.display.id)
  let paused = await session.display
  await f.lifecycle.enterSuspension(.sleep)
  _ = try await waitFor(session) { $0.suspended }
  await f.lifecycle.leaveSuspension(.sleep)
  await f.lifecycle.markVerifiedActive()
  let restored = try await waitFor(session) { $0.canAct }
  #expect(restored.snapshot == paused.snapshot)
  await session.perform(.toggle, seen: restored.id)
  try await Task.sleep(for: .milliseconds(70))
  #expect(await session.shutdown())
  let saved = try #require(try f.file.read())
  #expect(saved.state == .paused)
  #expect((saved.remainingMs ?? Int.max) < paused.milliseconds)
  let reopened = await f.open()
  #expect(await reopened.display.snapshot == saved)
}

@Test func shortBreakSkipPreservesCycle() async throws {
  let f = Fixture()
  var initial = PomodoroSnapshot()
  initial.phase = .shortBreak
  initial.cycleTarget = 4
  initial.completedInCycle = 1
  initial.awaitingStartNotice = true
  try f.file.save(initial)
  let session = await f.open()
  let key = await session.display.id
  await session.perform(.skipBreak, seen: key)
  await session.perform(.toggle, seen: key)
  let ready = await session.display.snapshot
  #expect(ready.phase == .focus && ready.state == .ready)
  #expect(ready.cycleTarget == 4 && ready.completedInCycle == 1)
  #expect(!ready.awaitingStartNotice)
}

@MainActor @Test func dashboardRendering() async throws {
  let f = Fixture()
  var p = PomodoroPreferencesRecord()
  p.focusMinutes = 120
  p.longBreakInterval = 12
  let session = await f.open(p)
  let model = await PomodoroModel(session: session)
  #expect(model.menuSeconds == nil)
  for plain in [true, false] {
    let view = PomodoroDashboard(model: model, plain: plain)
    let renderer = ImageRenderer(content: view)
    let image = try #require(renderer.cgImage)
    #expect(image.width == 344 && image.height == 178)
  }
}
