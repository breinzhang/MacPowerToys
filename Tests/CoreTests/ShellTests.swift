import Foundation
import MacPowerToysCore
import Testing

@Test func dependencies() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/Core")
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    for case let file as URL in files where file.pathExtension == "swift" {
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(!source.contains(/\bimport\s+(AppKit|SwiftUI|Carbon)\b/))
    }
}

@Test func conflict() throws {
    let state = AppShellState()
    #expect(HotkeyAction.allCases.map { $0.defaultCombo.display } == ["⌃⌥O", "⌃⌥D", "⌃⌥R", "⌃⌥S", "⌃⌥L"])
    #expect(HotkeyAction.screenCapture.defaultCombo.enabled == true)
    #expect(HotkeyAction.scrollingCapture.defaultCombo.enabled == false)
    let original = HotkeyAction.recording.defaultCombo
    var combo = KeyCombo(keyCode: 31, carbonModifiers: 0x1800, display: "另一布局", enabled: true)
    #expect(throws: HotkeyError.conflict(.ocrTranslate)) {
        try HotkeyConflictValidator.validate(combo, for: .recording, in: state.hotkeys)
    }
    #expect(state.hotkeys[.recording] == original)
    combo.enabled = false
    try HotkeyConflictValidator.validate(combo, for: .recording, in: state.hotkeys)
    try HotkeyConflictValidator.validate(original, for: .recording, in: state.hotkeys)
}

@Test func presses() {
    var machine = HotkeyPressStateMachine()
    #expect(machine.transition(.dictation, down: true) == true)
    #expect(!machine.transition(.dictation, down: true) == true)
    #expect(machine.transition(.recording, down: true) == true)
    #expect(machine.transition(.dictation, down: false) == true)
    #expect(!machine.transition(.dictation, down: false) == true)
    machine.reset()
    #expect(machine.pressed.isEmpty)
    #expect(!machine.transition(.recording, down: false) == true)
}

@Test func menuStates() {
    var state = AppShellState()
    #expect(state.menu.timerSeconds == nil)
    #expect(state.menu.pomodoroEnabled)
    state.remainingSeconds = 1499
    state.processes = (0..<15).map { ProcessSummary(id: Int32($0), name: "进程", cpu: Double($0)) }
    #expect(state.menu.timerSeconds == 1499)
    #expect(state.menu.processes.map(\.id) == Array((5...14).reversed()).map(Int32.init))
    state.showTimer = false
    #expect(state.menu.timerSeconds == nil)
    state.showTimer = true
    state.enabled.remove(.monitor)
    #expect(!state.menu.monitorEnabled)
    #expect(state.menu.processes.isEmpty)
    #expect(state.menu.timerSeconds == 1499)
    state.enabled.remove(.pomodoro)
    #expect(!state.menu.pomodoroEnabled)
    #expect(state.menu.timerSeconds == nil)
}
