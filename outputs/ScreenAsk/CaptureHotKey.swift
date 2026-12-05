import Carbon.HIToolbox

// The application event target receives this one shortcut even when another app is active.
@MainActor
final class CaptureHotKey {
    enum Shortcut: UInt32 {
        case capture = 1, togglePins, undoClose

        var key: (code: UInt32, modifiers: UInt32) {
            switch self {
            case .capture: (UInt32(kVK_F2), 0)
            case .togglePins: (UInt32(kVK_ANSI_H), UInt32(cmdKey | optionKey))
            case .undoClose: (UInt32(kVK_ANSI_Z), UInt32(cmdKey))
            }
        }
    }

    private let shortcut: Shortcut
    private var identifier: EventHotKeyID { EventHotKeyID(signature: 0x5341534B, id: shortcut.rawValue) } // SASK
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    init(_ shortcut: Shortcut = .capture) { self.shortcut = shortcut }

    func register() -> OSStatus {
        if registration != nil { return noErr }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var received = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &received)
            guard result == noErr else { return result }
            return MainActor.assumeIsolated {
                let owner = Unmanaged<CaptureHotKey>.fromOpaque(context).takeUnretainedValue()
                guard received.signature == owner.identifier.signature,
                      received.id == owner.identifier.id else { return OSStatus(eventNotHandledErr) }
                owner.onPress?()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return installed }
        let key = shortcut.key
        let result = RegisterEventHotKey(key.code, key.modifiers, identifier, target,
                                         UInt32(kEventHotKeyExclusive), &registration)
        if result != noErr { unregister() }
        return result
    }

    func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }
}
