import AppKit
import Carbon.HIToolbox

struct Shortcut: Equatable {
    var code: UInt32
    var modifiers: UInt32

    static let open = Shortcut(code: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey))
    static let capture = Shortcut(code: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | shiftKey))

    init(code: UInt32, modifiers: UInt32) {
        self.code = code
        self.modifiers = modifiers
    }

    init?(_ event: NSEvent) {
        let pairs: [(NSEvent.ModifierFlags, Int)] = [
            (.command, cmdKey), (.shift, shiftKey), (.option, optionKey), (.control, controlKey),
        ]
        let held = pairs.filter { event.modifierFlags.contains($0.0) }
        guard held.contains(where: { $0.0 != .shift }) else { return nil }
        self.init(code: UInt32(event.keyCode), modifiers: UInt32(held.reduce(0) { $0 | $1.1 }))
    }

    var keys: [String] {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { Int(modifiers) & $0.0 != 0 }.map(\.1) + [Self.name(code)]
    }

    private static let special: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_LeftArrow: "←",
        kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3",
        kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12",
    ]

    private static func name(_ code: UInt32) -> String {
        special[Int(code)] ?? character(code).uppercased()
    }

    private static func character(_ code: UInt32) -> String {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes {
            _ = UCKeyTranslate(
                $0.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// The key that types V. It is not always the same physical key.
    static var pasteKey: CGKeyCode {
        (0..<UInt32(50)).first { character($0) == "v" }.map(CGKeyCode.init) ?? CGKeyCode(kVK_ANSI_V)
    }
}

final class HotKeys {
    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef?] = []
    private var actions: [UInt32: () -> Void] = [:]

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, me in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                Unmanaged<HotKeys>.fromOpaque(me!).takeUnretainedValue().actions[id.id]?()
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        clear()
        RemoveEventHandler(handler)
    }

    func set(_ keys: [(Shortcut, () -> Void)]) {
        clear()
        for (n, (key, action)) in keys.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x5251_5545, id: UInt32(n + 1))
            let status = RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status != noErr { NSLog("Requeue: shortcut %@ is not available (%d)", key.keys.joined(), status) }
            refs.append(ref)
            actions[UInt32(n + 1)] = action
        }
    }

    func clear() {
        refs.forEach { if let ref = $0 { UnregisterEventHotKey(ref) } }
        refs = []
        actions = [:]
    }
}
