import Carbon
import MacPowerToysCore

enum HotkeyHoldValidator {
    static func modifiersHeld(_ current: UInt32, required: UInt32) -> Bool {
        let pairs: [(UInt32, UInt32)] = [
            (UInt32(controlKey), UInt32(controlKey | rightControlKey)),
            (UInt32(optionKey), UInt32(optionKey | rightOptionKey)),
            (UInt32(shiftKey), UInt32(shiftKey | rightShiftKey)),
            (UInt32(cmdKey), UInt32(cmdKey))
        ]
        for (flag, mask) in pairs where required & flag != 0 {
            if current & mask == 0 { return false }
        }
        return true
    }
}

@MainActor
final class CarbonHotkeyManager: HotkeyRegistering {
    private struct Registration {
        let combo: KeyCombo
        let id: UInt32
        let ref: EventHotKeyRef
    }

    private var handler: EventHandlerRef?
    private var registrations: [HotkeyAction: Registration] = [:]
    private var presses = HotkeyPressStateMachine()
    private var nextID: UInt32 = 0
    private let signature: UInt32 = 0x4D505459
    var onTransition: (HotkeyAction, Bool) -> Void = { _, _ in }

    isolated deinit {
        if let handler { RemoveEventHandler(handler) }
        for registration in registrations.values { UnregisterEventHotKey(registration.ref) }
    }

    private func install() throws {
        guard handler == nil else { return }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<CarbonHotkeyManager>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { manager.handle(event) }
        }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw HotkeyError.unavailable }
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var key = EventHotKeyID()
        guard GetEventParameter(event, UInt32(kEventParamDirectObject), UInt32(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
              key.signature == signature else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == kEventHotKeyPressed
        if let action = registrations.first(where: { $0.value.id == key.id })?.key,
           presses.transition(action, down: down) {
            onTransition(action, down)
        }
        return noErr
    }

    func replace(_ action: HotkeyAction, with combo: KeyCombo?) throws {
        let old = registrations[action]
        var replacement: Registration?
        if let combo, combo.enabled {
            if old?.combo.matches(combo) == true { return }
            try install()
            repeat {
                nextID &+= 1
            } while nextID == 0 || registrations.values.contains(where: { $0.id == nextID })
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers,
                EventHotKeyID(signature: signature, id: nextID), GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { throw HotkeyError.unavailable }
            replacement = Registration(combo: combo, id: nextID, ref: ref)
        }
        if let old {
            guard UnregisterEventHotKey(old.ref) == noErr else {
                if let replacement { UnregisterEventHotKey(replacement.ref) }
                throw HotkeyError.unavailable
            }
        }
        registrations[action] = replacement
        if presses.transition(action, down: false) { onTransition(action, false) }
    }

    func shutdown() {
        for action in HotkeyAction.allCases { try? replace(action, with: nil) }
        presses.reset()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
