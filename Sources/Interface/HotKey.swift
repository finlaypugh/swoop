import Carbon.HIToolbox
import SwoopShared

/// Watches the hold-to-talk key everywhere.
@MainActor
protocol HotKeyRegistering: AnyObject {
    /// False if the system refused the key, for example because another app has it.
    func register(_ key: HoldKey, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) -> Bool
    func unregister()
}

extension HoldKey {
    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        return UInt32(flags)
    }
}

/// A Carbon hot key: press and release events, with no Accessibility or Input Monitoring permission.
/// While registered it keeps itself alive, because the system holds a plain pointer to it.
@MainActor
final class CarbonHotKey: HotKeyRegistering {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    /// The reference behind the pointer given to Carbon.
    private var retained: Unmanaged<CarbonHotKey>?
    private var onPress: () -> Void = {}
    private var onRelease: () -> Void = {}

    func register(_ key: HoldKey, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) -> Bool {
        unregister()
        self.onPress = onPress
        self.onRelease = onRelease
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let retained = Unmanaged.passRetained(self)
        self.retained = retained
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<CarbonHotKey>.fromOpaque(context).takeUnretainedValue()
                let kind = GetEventKind(event)
                // Carbon delivers hot keys on the main thread.
                MainActor.assumeIsolated { owner.received(kind) }
                return noErr
            },
            2,
            &events,
            retained.toOpaque(),
            &handler
        )
        guard installed == noErr else {
            unregister()
            return false
        }
        let id = EventHotKeyID(signature: OSType(0x5357_4F50), id: 1)
        let registered = RegisterEventHotKey(
            UInt32(key.keyCode), key.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKey
        )
        guard registered == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        // Last, because this may be the only reference.
        let held = retained
        retained = nil
        held?.release()
    }

    private func received(_ kind: UInt32) {
        if kind == UInt32(kEventHotKeyPressed) {
            onPress()
        } else if kind == UInt32(kEventHotKeyReleased) {
            onRelease()
        }
    }
}
