import AppKit
import Carbon
import MacPowerToysCore

@MainActor enum SelectionReader {
    enum Failure: Error { case permission, unsafe, unavailable }
    struct Snapshot: Equatable {
        let pid: pid_t
        let window: AXUIElement
        let element: AXUIElement
        let range: NSRange
        let bounds: CGRect
    }

    private static func attribute(_ element: AXUIElement, _ key: String) throws -> CFTypeRef {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success, let result else {
            throw Failure.unavailable
        }
        return result
    }

    private static func child(_ element: AXUIElement, _ key: String, pid: pid_t) throws -> AXUIElement {
        let value = try attribute(element, key)
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.unsafe }
        let child = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementSetMessagingTimeout(child, 0.5) == .success,
            AXUIElementGetPid(child, &owner) == .success, owner == pid
        else { throw Failure.unsafe }
        return child
    }

    static func permitsSubrole(_ status: AXError, _ name: String?) -> Bool {
        switch status {
        case .attributeUnsupported, .noValue: return name == nil
        case .success:
            guard let name, !name.isEmpty else { return false }
            return name != kAXSecureTextFieldSubrole && !name.localizedCaseInsensitiveContains("password")
        default: return false
        }
    }

    static func probe() throws -> Snapshot {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        guard !IsSecureEventInputEnabled(), let front = NSWorkspace.shared.frontmostApplication,
            front.activationPolicy == .regular, let id = front.bundleIdentifier,
            id != AppIdentity.bundleIdentifier,
            front.processIdentifier != getpid(), let primary = NSScreen.screens.first
        else { throw Failure.unsafe }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.5) == .success else { throw Failure.unavailable }
        let window = try child(app, kAXFocusedWindowAttribute, pid: pid)
        let field = try child(app, kAXFocusedUIElementAttribute, pid: pid)
        guard try child(field, kAXWindowAttribute, pid: pid) == window,
            let role = try attribute(field, kAXRoleAttribute) as? String,
            [kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, "AXWebArea", "AXDocument", "AXComboBox"]
                .contains(role)
        else { throw Failure.unsafe }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard permitsSubrole(status, subrole as? String) else { throw Failure.unsafe }
        let value = try attribute(field, kAXSelectedTextRangeAttribute)
        var range = CFRange()
        var box = CGRect.zero
        var bounds: CFTypeRef?
        guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range),
            range.location >= 0, range.length > 0,
            AXUIElementCopyParameterizedAttributeValue(
                field, kAXBoundsForRangeParameterizedAttribute as CFString, value, &bounds) == .success,
            let bounds, CFGetTypeID(bounds) == AXValueGetTypeID(),
            AXValueGetValue(bounds as! AXValue, .cgRect, &box), !box.isEmpty, !box.isInfinite,
            !IsSecureEventInputEnabled()
        else { throw Failure.unavailable }
        let rect = SelectionGeometry.appKit(box, primaryHeight: primary.frame.height)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else { throw Failure.unavailable }
        return Snapshot(
            pid: pid, window: window, element: field,
            range: NSRange(location: range.location, length: range.length), bounds: rect)
    }

    static func read(_ expected: Snapshot) throws -> String {
        guard expected.pid != getpid(), try probe() == expected, !IsSecureEventInputEnabled() else {
            throw Failure.unsafe
        }
        var range = CFRange(location: expected.range.location, length: expected.range.length)
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range) else { throw Failure.unavailable }
        if AXUIElementCopyParameterizedAttributeValue(
            expected.element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) != .success
        {
            guard try probe() == expected else { throw Failure.unsafe }
            value = try attribute(expected.element, kAXSelectedTextAttribute)
        }
        guard let text = value as? String, text.utf16.count == range.length, try probe() == expected else {
            throw Failure.unavailable
        }
        return text
    }
}
