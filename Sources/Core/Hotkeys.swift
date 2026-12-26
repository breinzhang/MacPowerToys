public enum HotkeyAction: String, CaseIterable, Codable, Sendable {
    case ocrTranslate, dictation, recording, screenCapture, scrollingCapture

    public var module: ModuleID {
        switch self {
        case .ocrTranslate: .translation
        case .dictation: .dictation
        case .recording: .recording
        case .screenCapture, .scrollingCapture: .screenCapture
        }
    }

    public var defaultCombo: KeyCombo {
        switch self {
        case .ocrTranslate:
            KeyCombo(keyCode: 31, carbonModifiers: 0x1800, display: "⌃⌥O", enabled: true)
        case .dictation:
            KeyCombo(keyCode: 2, carbonModifiers: 0x1800, display: "⌃⌥D", enabled: true)
        case .recording:
            KeyCombo(keyCode: 15, carbonModifiers: 0x1800, display: "⌃⌥R", enabled: true)
        case .screenCapture:
            KeyCombo(keyCode: 1, carbonModifiers: 0x1800, display: "⌃⌥S", enabled: true)
        case .scrollingCapture:
            KeyCombo(keyCode: 37, carbonModifiers: 0x1800, display: "⌃⌥L", enabled: false)
        }
    }
}

public struct KeyCombo: Equatable, Codable, Sendable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let display: String
    public var enabled: Bool

    public init(keyCode: UInt32, carbonModifiers: UInt32, display: String, enabled: Bool) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
        self.enabled = enabled
    }

    public func matches(_ other: Self) -> Bool {
        keyCode == other.keyCode && carbonModifiers == other.carbonModifiers
    }
}

public enum HotkeyError: Error, Equatable {
    case conflict(HotkeyAction)
    case unavailable
}

public enum HotkeyConflictValidator {
    public static func validate(_ combo: KeyCombo, for action: HotkeyAction,
                                in bindings: [HotkeyAction: KeyCombo]) throws {
        guard combo.enabled else { return }
        if let conflict = bindings.first(where: {
            $0.key != action && $0.value.enabled && $0.value.matches(combo)
        }) {
            throw HotkeyError.conflict(conflict.key)
        }
    }
}

public struct HotkeyPressStateMachine: Sendable {
    public private(set) var pressed: Set<HotkeyAction> = []
    public init() {}

    public mutating func transition(_ action: HotkeyAction, down: Bool) -> Bool {
        down ? pressed.insert(action).inserted : pressed.remove(action) != nil
    }

    public mutating func reset() { pressed.removeAll() }
}

@MainActor public protocol HotkeyRegistering {
    func replace(_ action: HotkeyAction, with combo: KeyCombo?) throws
    func shutdown()
}
