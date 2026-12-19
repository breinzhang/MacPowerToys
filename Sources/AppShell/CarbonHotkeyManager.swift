import Carbon
import MacPowerToysCore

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
    var onEscape: (() -> Void)?
    private var escape: EventHotKeyRef?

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
        if key.id == 0 {
            if down { onEscape?() }
            return noErr
        }
        if let action = registrations.first(where: { $0.value.id == key.id })?.key,
           presses.transition(action, down: down) {
            onTransition(action, down)
        }
        return noErr
    }

    func monitorEscape(_ enabled: Bool) {
        if !enabled {
            if let escape { UnregisterEventHotKey(escape) }
            escape = nil
            return
        }
        guard escape == nil, (try? install()) != nil else { return }
        RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: signature, id: 0),
                            GetApplicationEventTarget(), 0, &escape)
    }

    func replace(_ action: HotkeyAction, with combo: KeyCombo?) throws {
        let old = registrations[action]
        var replacement: Registration?
        if let combo, combo.enabled {
            if old?.combo.matches(combo) == true { return }
            try install()
            nextID &+= 1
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
        monitorEscape(false)
        for action in HotkeyAction.allCases { try? replace(action, with: nil) }
        presses.reset()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
