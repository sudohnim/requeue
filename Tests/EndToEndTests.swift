import AppKit
import Testing

@testable import Requeue
@testable import RequeueCore

/// Runs the built app as its own process and drives it by accessibility, as a person who uses VoiceOver does.
@MainActor private final class RunningApp {
    let process = Process()
    let root: AXUIElement

    init(home: URL, open: String) throws {
        process.executableURL = Bundle(for: AppTests.self).bundleURL.deletingLastPathComponent().appending(path: "Requeue")
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["REQUEUE_HOME": home.path, "REQUEUE_BOARD": Preferences.board.name.rawValue, "REQUEUE_OPEN": open]
        ) { $1 }
        process.standardError = FileHandle.nullDevice
        try process.run()
        root = AXUIElementCreateApplication(process.processIdentifier)
    }

    private func value(_ element: AXUIElement, _ name: String) -> Any? {
        var out: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &out)
        return out
    }

    func find(_ text: String, pressable: Bool = false, in start: AXUIElement? = nil) -> AXUIElement? {
        let element = start ?? root
        var actions: CFArray?
        AXUIElementCopyActionNames(element, &actions)
        let fits = !pressable || (actions as? [String])?.contains(kAXPressAction) == true
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
            if fits, let found = value(element, name) as? String, found.trimmingCharacters(in: .whitespaces).hasPrefix(text) {
                return element
            }
        }
        for name in start == nil ? [kAXWindowsAttribute] : [kAXChildrenAttribute] {
            for child in value(element, name) as? [AXUIElement] ?? [] {
                if let found = find(text, pressable: pressable, in: child) { return found }
            }
        }
        return nil
    }

    /// Quits as a person does, so that the app also writes its coverage.
    func quit() {
        guard process.isRunning else { return }
        NSRunningApplication(processIdentifier: process.processIdentifier)?.terminate()
        process.waitUntilExit()
    }

    func press(_ text: String) async throws {
        try await until("\(text) shows") { self.find(text, pressable: true) != nil }
        AXUIElementPerformAction(find(text, pressable: true)!, kAXPressAction as CFString)
    }
}

extension AppTests {
    @Test(.enabled(if: AXIsProcessTrusted(), "This needs the Accessibility permission"))
    func endToEndCopyFindPasteAndQuit() async throws {
        let home = Self.home.appending(path: "e2e")
        let app = try RunningApp(home: home, open: "main")
        defer { app.quit() }
        try await until("the panel opens") { app.find("Nothing copied yet") != nil }
        for text in ["first copy", "second copy"] {
            Preferences.board.clearContents()
            Preferences.board.setString(text, forType: .string)
            try await until("the card shows") { app.find(text) != nil }
        }
        try await app.press("first copy")
        try await until("the app puts the first copy back") {
            Preferences.board.string(forType: .string) == "first copy" && app.find("Search") == nil
        }
        try await until("the pasted item is first") {
            try Store(directory: home).items().map(\.body) == ["first copy", "second copy"]
        }
        app.quit()

        let again = try RunningApp(home: home, open: "settings")
        defer { again.quit() }
        try await again.press("Clipboard")
        try await until("the history is still there") { again.find("second copy") != nil }
        try await again.press("Settings")
        try await again.press("Quit")
        try await until("the app quits") { !again.process.isRunning }
        #expect(again.process.terminationStatus == 0)
    }

    @Test(.enabled(if: AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "This needs the Screen Recording permission"))
    func endToEndCopyFromTheScreen() async throws {
        let screen = NSScreen.screens[0].frame
        let image = picture("Requeue reads this")
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: screen.height - 260, width: 420, height: 80), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .popUpMenu
        window.contentView = NSImageView(image: NSImage(cgImage: image, size: NSSize(width: 420, height: 80)))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let home = Self.home.appending(path: "e2e-capture")
        let app = try RunningApp(home: home, open: NSStringFromRect(window.frame))
        defer { app.quit() }
        try await until("the text is on the pasteboard", 30) {
            Preferences.board.string(forType: .string) == "Requeue reads this"
        }
        #expect(try Store(directory: home).items().map(\.app) == ["Screen"])
    }
}
