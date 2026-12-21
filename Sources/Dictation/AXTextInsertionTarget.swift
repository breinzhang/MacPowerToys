import AppKit
import Carbon
import CryptoKit
import MacPowerToysCore

public enum AXInsertionError: Error {
    case permissionDenied, unsupported, invalidated
}

enum AXInsertionGuard {
    static func matches(total: Int, selection: NSRange, expectedTotal: Int, expectedSelection: NSRange) -> Bool {
        total == expectedTotal && selection == expectedSelection && contains(selection, total: total)
    }

    @inline(never)
    private static func permitsSubrole(_ subrole: String?) -> Bool {
        guard let subrole else { return true }
        return !subrole.isEmpty && subrole != kAXSecureTextFieldSubrole
            && !subrole.localizedCaseInsensitiveContains("password")
    }

    static func allows(trusted: Bool, secure: Bool, bundle: String, role: String, subrole: String?,
                       rangeWritable: Bool, textWritable: Bool, markedLength: Int) -> Bool {
        trusted && !secure && !bundle.isEmpty && bundle != AppIdentity.bundleIdentifier
            && [kAXTextAreaRole, kAXTextFieldRole].contains(role)
            && permitsSubrole(subrole)
            && rangeWritable && textWritable && markedLength == 0
    }

    static func contains(_ range: NSRange, total: Int) -> Bool {
        range.location >= 0 && range.location < NSNotFound && range.location <= total
            && range.length >= 0 && range.length <= total - range.location
    }

    static func digest(before: String, after: String) -> Data {
        Data(SHA256.hash(data: Data([UInt8(clamping: before.utf16.count)]) + Data(before.utf8) + Data(after.utf8)))
    }
}

private let unsupported = AXInsertionError.unsupported

private extension AXUIElement {
    func timed() throws -> AXUIElement {
        guard AXUIElementSetMessagingTimeout(self, 0.35) == .success else { throw unsupported }
        return self
    }

    func read(_ name: String, optional: Bool = false) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(self, name as CFString, &value)
        if optional && (result == .noValue || result == .attributeUnsupported) { return nil }
        guard result == .success, let value else { throw unsupported }
        return value
    }

    func element(_ name: String, pid: pid_t) throws -> AXUIElement {
        guard let value = try read(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw unsupported }
        let item = try (value as! AXUIElement).timed()
        var owner: pid_t = 0
        guard AXUIElementGetPid(item, &owner) == .success, owner == pid else { throw unsupported }
        return item
    }

    func decode<T>(_ value: CFTypeRef?, _ type: AXValueType, into result: inout T) throws {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
              withUnsafeMutablePointer(to: &result, { AXValueGetValue(value as! AXValue, type, $0) })
        else { throw unsupported }
    }

    func writable(_ name: String) -> Bool {
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, name as CFString, &flag) == .success && flag.boolValue
    }

    func markedLength() throws -> Int? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(self, "AXMarkedTextRange" as CFString, &value) {
        case .attributeUnsupported: return nil
        case .noValue: return 0
        case .success:
            var range = CFRange()
            try decode(value, .cfRange, into: &range)
            return range.length
        default: throw unsupported
        }
    }

    func rangeValue(_ range: NSRange) throws -> AXValue {
        var value = CFRange(location: range.location, length: range.length)
        guard let result = AXValueCreate(.cfRange, &value) else { throw unsupported }
        return result
    }

    func string(_ range: NSRange) throws -> String {
        var value: CFTypeRef?
        guard try AXUIElementCopyParameterizedAttributeValue(self, kAXStringForRangeParameterizedAttribute as CFString,
                                                            rangeValue(range), &value) == .success,
              let text = value as? String, text.utf16.count == range.length else { throw unsupported }
        return text
    }

    func selectedRange() throws -> NSRange {
        var range = CFRange()
        try decode(read(kAXSelectedTextRangeAttribute), .cfRange, into: &range)
        return NSRange(location: range.location, length: range.length)
    }

    func checkSelectedText(_ expected: String) throws {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(self, kAXSelectedTextAttribute as CFString, &value)
        if status == .noValue && expected.isEmpty { return }
        guard status == .success, let string = value as? String,
              string.utf8.elementsEqual(expected.utf8) else { throw unsupported }
    }

    func write(_ name: String, _ value: CFTypeRef) throws {
        guard AXUIElementSetAttributeValue(self, name as CFString, value) == .success else { throw unsupported }
    }
}

@MainActor private struct Focus {
    let pid: pid_t
    let launch: Date
    let bundle: String
    let window: AXUIElement
    let field: AXUIElement
    let supportsMarkedRange: Bool

    static func current() throws -> Focus {
        guard AXIsProcessTrusted() else { throw AXInsertionError.permissionDenied }
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              let launch = app.launchDate, let bundle = app.bundleIdentifier, bundle != AppIdentity.bundleIdentifier,
              app.processIdentifier != getpid(), !app.isTerminated else { throw unsupported }
        let pid = app.processIdentifier
        let application = try AXUIElementCreateApplication(pid).timed()
        let window = try application.element(kAXFocusedWindowAttribute, pid: pid)
        let field = try application.element(kAXFocusedUIElementAttribute, pid: pid)
        let system = try AXUIElementCreateSystemWide().timed()
        guard try CFEqual(system.element(kAXFocusedUIElementAttribute, pid: pid), field),
              try CFEqual(field.element(kAXWindowAttribute, pid: pid), window),
              let role = try field.read(kAXRoleAttribute) as? String else { throw unsupported }
        let subrole = try field.read(kAXSubroleAttribute, optional: true)
        guard subrole == nil || subrole is String, subrole as? String != kAXSecureTextFieldSubrole else { throw unsupported }
        let marked = try field.markedLength()
        guard AXInsertionGuard.allows(trusted: AXIsProcessTrusted(), secure: IsSecureEventInputEnabled(),
            bundle: bundle, role: role, subrole: subrole as? String,
            rangeWritable: field.writable(kAXSelectedTextRangeAttribute),
            textWritable: field.writable(kAXSelectedTextAttribute), markedLength: marked ?? 0) else { throw unsupported }
        return Focus(pid: pid, launch: launch, bundle: bundle, window: window, field: field,
                     supportsMarkedRange: marked != nil)
    }

    func verify() throws {
        let now = try Self.current()
        guard now.pid == pid, now.launch == launch, now.bundle == bundle,
              CFEqual(now.window, window), CFEqual(now.field, field),
              supportsMarkedRange == now.supportsMarkedRange else { throw unsupported }
    }

    func screen() throws -> NSScreen {
        var position = CGPoint.zero
        var size = CGSize.zero
        try window.decode(window.read(kAXPositionAttribute), .cgPoint, into: &position)
        try window.decode(window.read(kAXSizeAttribute), .cgSize, into: &size)
        guard let first = NSScreen.screens.first else { throw unsupported }
        let frame = CGRect(x: position.x, y: first.frame.maxY - position.y - size.height,
                           width: size.width, height: size.height)
        func area(_ screen: NSScreen) -> CGFloat {
            let intersection = frame.intersection(screen.frame)
            return intersection.width * intersection.height
        }
        guard let screen = NSScreen.screens.max(by: { area($0) < area($1) }), area(screen) > 0 else { throw unsupported }
        return screen
    }

    func inspect(range: NSRange, selection: NSRange, total: Int) throws -> Data {
        guard AXInsertionGuard.contains(range, total: total), AXInsertionGuard.contains(selection, total: total),
              let count = try field.read(kAXNumberOfCharactersAttribute) as? Int,
              try AXInsertionGuard.matches(total: count, selection: field.selectedRange(),
                                            expectedTotal: total, expectedSelection: selection) else { throw unsupported }
        let left = min(8, range.location)
        let right = min(8, total - NSMaxRange(range))
        let before = try field.string(NSRange(location: range.location - left, length: left))
        let after = try field.string(NSRange(location: NSMaxRange(range), length: right))
        return AXInsertionGuard.digest(before: before, after: after)
    }
}

@MainActor public final class AXTextInsertionTarget: TextInsertionTargetProtocol {
    public var onInvalidation: (@MainActor () -> Void)?
    public let screen: NSScreen
    private let focus: Focus
    private var expected: InputSnapshot
    private var total: Int
    private var range: NSRange
    private var invalid = false
    private var activation: NSObjectProtocol?
    private var polling: Task<Void, Never>?

    public static func bindFocused() throws -> AXTextInsertionTarget {
        try AXTextInsertionTarget(focus: Focus.current())
    }

    func matchesWindow(pid: pid_t, titleFragment: String) throws -> Bool {
        guard focus.pid == pid, let title = try focus.window.read(kAXTitleAttribute) as? String else { return false }
        return title.contains(titleFragment)
    }

    private init(focus: Focus) throws {
        self.focus = focus
        screen = try focus.screen()
        range = try focus.field.selectedRange()
        guard let count = try focus.field.read(kAXNumberOfCharactersAttribute) as? Int,
              range.length == 0 || range.length < count else { throw unsupported }
        total = count
        let digest = try focus.inspect(range: range, selection: range, total: count)
        expected = InputSnapshot(identity: UUID(), revision: 0, selection: range,
            controlledText: try focus.field.string(range), surroundings: digest,
            writableAndFocusedWithoutComposition: true)
        try verify(selection: range)
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.invalidate() } }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !invalid else { return }
                _ = try? snapshot(controlledRange: range)
            }
        }
    }

    isolated deinit {
        polling?.cancel()
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
    }

    private func invalidate() {
        guard !invalid else { return }
        invalid = true
        polling?.cancel()
        onInvalidation?()
    }

    private func verify(selection: NSRange) throws {
        guard !invalid else { throw unsupported }
        try focus.verify()
        let digest = try focus.inspect(range: range, selection: selection, total: total)
        let actual = try focus.field.string(range)
        guard digest == expected.surroundings, actual.utf8.elementsEqual(expected.controlledText.utf8),
              selection.location >= range.location, NSMaxRange(selection) <= NSMaxRange(range) else { throw unsupported }
        let selected = (actual as NSString).substring(with: NSRange(location: selection.location - range.location,
                                                                   length: selection.length))
        try focus.field.checkSelectedText(selected)
        guard try focus.field.selectedRange() == selection, !invalid, AXIsProcessTrusted(),
              !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == focus.pid else { throw unsupported }
    }

    public func snapshot(controlledRange: NSRange?) throws -> InputSnapshot {
        do {
            guard controlledRange == range || (controlledRange == nil && expected.revision == 0) else { throw unsupported }
            try verify(selection: expected.selection)
            return expected
        } catch {
            invalidate()
            throw AXInsertionError.invalidated
        }
    }

    public func replace(_ change: InputChange, expecting prior: InputSnapshot) throws {
        do {
            let tail = change.range
            guard prior == expected, prior.controlledText.utf8.elementsEqual(expected.controlledText.utf8),
                  AXInsertionGuard.contains(tail, total: total), tail.location >= range.location,
                  NSMaxRange(tail) == NSMaxRange(range), expected.revision > 0 || tail == range,
                  change.replacement.utf16.count <= Int.max - (total - tail.length) else { throw unsupported }
            let prefix = expected.controlledText.utf16.prefix(tail.location - range.location)
            let text = String(decoding: prefix, as: UTF16.self) + change.replacement
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw unsupported }
            try verify(selection: expected.selection)
            if tail != expected.selection || tail.length > 0 {
                try focus.field.write(kAXSelectedTextRangeAttribute, focus.field.rangeValue(tail))
                try verify(selection: tail)
            }
            try focus.field.write(kAXSelectedTextAttribute, change.replacement as CFString)
            total = total - tail.length + change.replacement.utf16.count
            range.length = text.utf16.count
            expected = InputSnapshot(identity: prior.identity, revision: prior.revision &+ 1,
                selection: NSRange(location: NSMaxRange(range), length: 0), controlledText: text,
                surroundings: prior.surroundings, writableAndFocusedWithoutComposition: true)
            try verify(selection: expected.selection)
        } catch {
            invalidate()
            throw AXInsertionError.invalidated
        }
    }
}
