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
        var selectedText: String?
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

    private static func checkField(_ field: AXUIElement) throws {
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard permitsSubrole(status, subrole as? String), !IsSecureEventInputEnabled() else { throw Failure.unsafe }
    }

    private static func selection(in field: AXUIElement, pid: pid_t, window: AXUIElement,
                                  anchor: CGRect, height: CGFloat) -> Snapshot? {
        var rect = anchor
        var range = CFRange(location: NSNotFound, length: 0)
        var text = (try? attribute(field, kAXSelectedTextAttribute)) as? String
        var result: CFTypeRef?
        if let value = try? attribute(field, kAXSelectedTextRangeAttribute),
           CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range),
           range.location >= 0, range.length > 0 {
            var box = CGRect.zero
            if AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                           value, &result) == .success,
               let result, CFGetTypeID(result) == AXValueGetTypeID(),
               AXValueGetValue(result as! AXValue, .cgRect, &box), !box.isEmpty, !box.isInfinite {
                let candidate = SelectionGeometry.appKit(box, primaryHeight: height)
                if NSScreen.screens.contains(where: { $0.frame.intersects(candidate) }) { rect = candidate }
            }
            if text?.isEmpty != false, AXUIElementCopyParameterizedAttributeValue(
                field, kAXStringForRangeParameterizedAttribute as CFString, value, &result) == .success {
                text = result as? String
            }
        }
        // Chromium 和 WebKit 的网页选区可能只提供文本标记范围。
        if let markers = try? attribute(field, "AXSelectedTextMarkerRange") {
            if text?.isEmpty != false,
               AXUIElementCopyParameterizedAttributeValue(field, "AXStringForTextMarkerRange" as CFString,
                                                          markers, &result) == .success {
                text = result as? String
            }
            if rect == anchor,
               AXUIElementCopyParameterizedAttributeValue(field, "AXBoundsForTextMarkerRange" as CFString,
                                                          markers, &result) == .success,
               let result, CFGetTypeID(result) == AXValueGetTypeID() {
                var box = CGRect.zero
                if AXValueGetValue(result as! AXValue, .cgRect, &box), !box.isEmpty, !box.isInfinite {
                    let candidate = SelectionGeometry.appKit(box, primaryHeight: height)
                    if NSScreen.screens.contains(where: { $0.frame.intersects(candidate) }) { rect = candidate }
                }
            }
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Snapshot(pid: pid, window: window, element: field,
                        range: NSRange(location: range.location, length: text.utf16.count),
                        bounds: rect, selectedText: text)
    }

    static func probe(anchor: CGRect? = nil) throws -> Snapshot {
        guard AXIsProcessTrusted() else { throw Failure.permission }
        guard !IsSecureEventInputEnabled(), let front = NSWorkspace.shared.frontmostApplication,
              front.activationPolicy == .regular, let id = front.bundleIdentifier,
              id != AppIdentity.bundleIdentifier, front.processIdentifier != getpid(),
              let primary = NSScreen.screens.first else { throw Failure.unsafe }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.35) == .success else { throw Failure.unavailable }
        var manual = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(app, "AXManualAccessibility" as CFString, &manual) == .success,
           manual.boolValue, (try? attribute(app, "AXManualAccessibility") as? Bool) != true {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let window = try child(app, kAXFocusedWindowAttribute, pid: pid)
        let focused = try child(app, kAXFocusedUIElementAttribute, pid: pid)
        try checkField(focused)
        let point = NSEvent.mouseLocation
        let fallback = anchor ?? CGRect(origin: point, size: CGSize(width: 1, height: 1))
        var candidates = [focused]
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(primary.frame.maxY - point.y), &hit) == .success,
           let hit, hit != focused, (try? child(hit, kAXWindowAttribute, pid: pid)) == window {
            candidates.append(hit)
        }
        var visited = [AXUIElement]()
        for start in candidates {
            var field = start
            for _ in 0..<10 {
                guard field != window, !visited.contains(field) else { break }
                visited.append(field)
                try checkField(field)
                let role = try? attribute(field, kAXRoleAttribute) as? String
                if let role, [kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, "AXWebArea",
                              "AXDocument", "AXComboBox", "AXGroup", "AXLink"].contains(role),
                   let result = selection(in: field, pid: pid, window: window, anchor: fallback,
                                          height: primary.frame.height) { return result }
                guard let parent = try? child(field, kAXParentAttribute, pid: pid) else { break }
                field = parent
            }
        }
        throw Failure.unavailable
    }

    static func read(_ expected: Snapshot) throws -> String {
        guard expected.pid != getpid(), let text = expected.selectedText,
              AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == expected.pid,
              try child(AXUIElementCreateApplication(expected.pid), kAXFocusedWindowAttribute,
                        pid: expected.pid) == expected.window else { throw Failure.unsafe }
        try checkField(expected.element)
        return text
    }
}
