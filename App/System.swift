import AppKit
import Security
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

    static var fetch: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }

    /// The lines of a stream that stays open.
    static var events: (URLRequest) async throws -> AsyncThrowingStream<String, Error> = { request in
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Relay.Failure(status: status) }
        return AsyncThrowingStream { lines in
            let task = Task {
                do {
                    for try await line in bytes.lines { lines.yield(line) }
                    lines.finish()
                } catch { lines.finish(throwing: error) }
            }
            lines.onTermination = { _ in task.cancel() }
        }
    }

    private static let sessionKey: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "com.sudohnim.requeue", kSecAttrAccount: "session",
    ]
    /// Keeps the account in the Keychain, or in a file of a test home. Nil removes it.
    static var saveSession: (String?) throws -> Void = { token in
        guard live else { return try (token ?? "").write(to: testSession, atomically: true, encoding: .utf8) }
        SecItemDelete(sessionKey as CFDictionary)
        guard let token else { return }
        let status = SecItemAdd(sessionKey.merging([kSecValueData: Data(token.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static var session: () -> String? = {
        guard live else { return try? String(contentsOf: testSession, encoding: .utf8) }
        var out: CFTypeRef?
        SecItemCopyMatching(sessionKey.merging([kSecReturnData: true]) { $1 } as CFDictionary, &out)
        return (out as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    private static var testSession: URL { Preferences.folder.appending(path: "session") }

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
