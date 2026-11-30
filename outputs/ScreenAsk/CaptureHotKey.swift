import Carbon.HIToolbox

// The application event target receives this one shortcut even when another app is active.
@MainActor
final class CaptureHotKey {
    private static let identifier = EventHotKeyID(signature: 0x5341534B, id: 1) // SASK
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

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
                guard received.signature == CaptureHotKey.identifier.signature,
                      received.id == CaptureHotKey.identifier.id else { return OSStatus(eventNotHandledErr) }
                Unmanaged<CaptureHotKey>.fromOpaque(context).takeUnretainedValue().onPress?()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return installed }
        let result = RegisterEventHotKey(UInt32(kVK_F2), 0, Self.identifier, target,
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
