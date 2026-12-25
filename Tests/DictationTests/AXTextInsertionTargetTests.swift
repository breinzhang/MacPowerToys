import AppKit
import MacPowerToysCore
@testable import MacPowerToysDictation
import Testing

@MainActor @Test(.enabled(if: !AXIsProcessTrusted()))
func deniedAXBinding() {
    #expect(throws: AXInsertionError.permissionDenied) { try AXTextInsertionTarget.bindFocused() }
}

@MainActor @Test func insertionGuards() throws {
    _ = NSApplication.shared
    func allowed(trusted: Bool = true, secure: Bool = false, bundle: String = "com.apple.TextEdit",
                 role: String = kAXTextAreaRole, subrole: String? = nil,
                 text: Bool = true, marked: Int = 0) -> Bool {
        AXInsertionGuard.allows(trusted: trusted, secure: secure, bundle: bundle, role: role, subrole: subrole,
                                textWritable: text, markedLength: marked)
    }
    #expect(allowed())
    #expect(!allowed(trusted: false))
    #expect(!allowed(secure: true))
    #expect(!allowed(bundle: AppIdentity.bundleIdentifier))
    #expect(!allowed(role: kAXStaticTextRole))
    #expect(!allowed(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole))
    #expect(!allowed(role: kAXTextFieldRole, subrole: "AXPasswordField"))
    #expect(allowed(role: "AXComboBox"))
    #expect(!allowed(role: "AXWebArea", text: false))
    #expect(!allowed(text: false))
    #expect(!allowed(marked: 1))
    let range = NSRange(location: 2, length: 1)
    #expect(AXInsertionGuard.matches(total: 4, selection: range, expectedTotal: 4, expectedSelection: range))
    #expect(!AXInsertionGuard.matches(total: 5, selection: range, expectedTotal: 4, expectedSelection: range))
    #expect(!AXInsertionGuard.matches(total: 4, selection: .init(), expectedTotal: 4, expectedSelection: range))
    #expect(!AXInsertionGuard.contains(NSRange(location: 1, length: Int.max), total: 4))
    let digest = AXInsertionGuard.digest(before: "前", after: "后")
    #expect(digest != AXInsertionGuard.digest(before: "后", after: "前"))
    #expect(digest != AXInsertionGuard.digest(before: "前后", after: ""))
}

@MainActor @Test func controlledTextView() throws {
    _ = NSApplication.shared
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
    view.string = "前👩🏽‍💻旧后"
    view.setSelectedRange(NSRange(location: 8, length: 1))
    func read(_ revision: UInt64, _ range: NSRange, _ id: UUID) -> InputSnapshot {
        let text = view.string as NSString
        return InputSnapshot(identity: id, revision: revision, selection: view.selectedRange(),
            controlledText: text.substring(with: range),
            surroundings: AXInsertionGuard.digest(before: text.substring(to: range.location),
                                                   after: text.substring(from: NSMaxRange(range))),
            writableAndFocusedWithoutComposition: view.isEditable && !view.hasMarkedText())
    }
    let id = UUID()
    var state = try #require(InputRangeStateMachine(read(0, view.selectedRange(), id)))
    let before = read(0, state.range, id)
    #expect(state.change(to: "", observing: before) == nil)
    let candidate = state.change(to: "中😀", observing: before)
    let change = try #require(candidate)
    view.insertText(change.replacement, replacementRange: change.range)
    state.confirm("中😀", readback: read(1, NSRange(location: 8, length: 3), id))
    #expect(!state.isInvalidated)
    #expect(view.string == "前👩🏽‍💻中😀后")
    view.insertText("改", replacementRange: NSRange(location: 0, length: 1))
    view.setSelectedRange(NSRange(location: 11, length: 0))
    #expect(state.change(to: "中文", observing: read(1, state.range, id)) == nil)
    #expect(state.isInvalidated)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MPT_V05_EXTERNAL_TEST"] == "1"))
func externalAXHost() async throws {
    try #require(AXIsProcessTrusted())
    let safari = ProcessInfo.processInfo.environment["MPT_V05_HOST"] == "safari"
    let bundle = safari ? "com.apple.Safari" : "com.apple.TextEdit"
    if safari { try #require(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty) }
    let workspace = NSWorkspace.shared
    let app = try #require(workspace.urlForApplication(withBundleIdentifier: bundle))
    let marker = UUID().uuidString
    let url = URL.temporaryDirectory.appending(path: marker + (safari ? ".html" : ".txt"))
    let sample = safari
        ? "<meta charset=utf-8><title>\(marker)</title><textarea autofocus>旧后</textarea><script>onload=()=>document.querySelector('textarea').setSelectionRange(0,1)</script>"
        : "后"
    try sample.write(to: url, atomically: true, encoding: .utf8)
    print("V05 样本", url.path)
    let host = try await workspace.open([url], withApplicationAt: app, configuration: .init())
    try #require(host.bundleIdentifier == bundle)
    try await Task.sleep(for: .seconds(2))
    try #require(workspace.frontmostApplication?.processIdentifier == host.processIdentifier)
    let target = try AXTextInsertionTarget.bindFocused()
    let initial = try target.snapshot(controlledRange: nil)
    try #require(initial.selection == NSRange(location: 0, length: safari ? 1 : 0))
    try #require(initial.controlledText == (safari ? "旧" : ""))
    try #require(initial.surroundings == AXInsertionGuard.digest(before: "", after: "后"))
    var state = try #require(InputRangeStateMachine(initial))
    for text in ["中A", "中A🧑‍💻", "中A🧑‍🔬好", "中文B"] {
        try #require(try target.matchesWindow(pid: host.processIdentifier, titleFragment: marker))
        let prior = try target.snapshot(controlledRange: state.range)
        let candidate = state.change(to: text, observing: prior, polish: text == "中文B")
        let change = try #require(candidate)
        try target.replace(change, expecting: prior)
        let after = try target.snapshot(controlledRange: NSRange(location: 0, length: text.utf16.count))
        state.confirm(text, readback: after)
        try #require(!state.isInvalidated)
    }
}
