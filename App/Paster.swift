import AppKit
import RequeueCore

enum Paster {
    private static var asked = false

    /// Puts the item on the pasteboard, then types Cmd+V into the active app if macOS allows it.
    static func paste(_ item: Item, from store: Store, plain: Bool) {
        do { try store.write(item, to: Preferences.board, plain: plain) } catch {
            NSLog("Requeue: the item was not copied: %@", "\(error)")
            NSSound.beep()
            return
        }
        guard Preferences.board === NSPasteboard.general else { return }
        guard AXIsProcessTrusted() else {
            if !asked { ask() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: Shortcut.pasteKey, keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    static func ask() {
        asked = true
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}
