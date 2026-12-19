import Foundation
import MacPowerToysCore

public enum PomodoroPhase: String, Codable, Sendable {
  case focus, shortBreak, longBreak
  var title: String {
    switch self {
    case .focus: "专注"
    case .shortBreak: "短休"
    case .longBreak: "长休"
    }
  }
}

public enum PomodoroState: String, Codable, Sendable { case ready, running, paused }

public struct PomodoroSnapshot: Codable, Sendable, Equatable {
  public internal(set) var version = 1
  public internal(set) var phase = PomodoroPhase.focus
  public internal(set) var state = PomodoroState.ready
  public internal(set) var phaseID = UUID()
  public internal(set) var runRevision: UInt64 = 0
  public internal(set) var cycleTarget: Int?
  public internal(set) var completedInCycle = 0
  public internal(set) var dayKey = day(.now)
  public internal(set) var todayCompleted = 0
  public internal(set) var durationMs: Int?
  public internal(set) var remainingMs: Int?
  public internal(set) var awaitingStartNotice = false

  static func day(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }

  mutating func updateDay(_ date: Date) {
    let key = Self.day(date)
    if dayKey != key {
      dayKey = key
      todayCompleted = 0
    }
  }

  var valid: Bool {
    guard version == 1, todayCompleted >= 0, todayCompleted < Int.max,
      dayKey.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
      completedInCycle >= 0, (1...12).contains(cycleTarget ?? 1),
      cycleTarget != nil || (phase == .focus && state == .ready && completedInCycle == 0),
      (phase == .longBreak) == (completedInCycle == cycleTarget),
      completedInCycle <= (cycleTarget ?? 0),
      phase != .shortBreak || completedInCycle > 0
    else { return false }
    if state == .ready { return durationMs == nil && remainingMs == nil }
    guard let durationMs, let remainingMs else { return false }
    return !awaitingStartNotice && (60000...7_200_000).contains(durationMs)
      && durationMs.isMultiple(of: 60000) && (1...durationMs).contains(remainingMs)
  }
}

struct SnapshotFile: Sendable {
  let directory: URL
  var url: URL { directory.appending(path: "pomodoro.json") }

  func read() throws -> PomodoroSnapshot? {
    let data: Data
    do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
    let value = try JSONDecoder().decode(PomodoroSnapshot.self, from: data)
    guard value.valid else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }

  func backup() throws {
    try write(Data(contentsOf: url), to: directory.appending(path: "pomodoro-\(UUID()).bak"))
  }

  func save(_ value: PomodoroSnapshot) throws {
    try write(JSONEncoder().encode(value), to: url)
  }

  private func write(_ data: Data, to destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    guard manager.isWritableFile(atPath: directory.path) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    let temporary = directory.appending(path: ".pomodoro-\(UUID())")
    let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      guard rename(temporary.path, destination.path) == 0 else {
        throw CocoaError(.fileWriteUnknown)
      }
    } catch {
      try? manager.removeItem(at: temporary)
      throw error
    }
  }
}

extension PomodoroPreferencesRecord {
  var valid: Bool {
    [focusMinutes, shortBreakMinutes, longBreakMinutes].allSatisfy((1...120).contains)
      && (1...12).contains(longBreakInterval)
  }

  func milliseconds(_ phase: PomodoroPhase) -> Int {
    switch phase {
    case .focus: focusMinutes * 60000
    case .shortBreak: shortBreakMinutes * 60000
    case .longBreak: longBreakMinutes * 60000
    }
  }
}
