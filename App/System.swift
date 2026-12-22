import AppKit
import ServiceManagement

/// The macOS calls that block, need a permission, or act outside this app. Tests replace them.
enum System {
    /// With a test home, the app never types into other apps and never asks for a permission.
    private static let live = Preferences.home == nil

    /// Test windows take the keyboard only with REQUEUE_KEYS.
    static let takesKeys = live || ProcessInfo.processInfo.environment["REQUEUE_KEYS"] != nil
    static func activate() { if takesKeys { NSApp.activate() } }

    static var canPaste: () -> Bool = { !live || AXIsProcessTrusted() }
    static var askForPaste: () -> Void = {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    static var typePaste: () -> Void = {
        guard live else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: Shortcut.pasteKey, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    static var canCapture: () -> Bool = CGPreflightScreenCaptureAccess
    static var askForCapture: () -> Bool = CGRequestScreenCaptureAccess
    /// When this is set, it replaces the screenshot of the selected area.
    static var picture: ((NSRect, NSScreen) async throws -> CGImage)?

    static var opensAtLogin: () -> Bool = { SMAppService.mainApp.status == .enabled }
    static var setOpensAtLogin: (Bool) throws -> Void = {
        try $0 ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
    }

    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static var quit: () -> Void = { NSApp.terminate(nil) }
    static var ask: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    static var showMenu: (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }
    static var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    static var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static var report: (String, Error) -> Void = {
        NSLog("Requeue: %@: %@", $0, "\($1)")
        NSSound.beep()
    }
}
