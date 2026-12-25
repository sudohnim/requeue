import AppKit
import Carbon.HIToolbox
import Testing

@testable import Requeue
@testable import RequeueCore

/// Every app test lives in this suite, because all of them share one NSApplication.
@MainActor @Suite(.serialized) final class AppTests {
    static let home = FileManager.default.temporaryDirectory.appending(path: "requeue-app-\(UUID().uuidString)")
    static let ready: Void = {
        setenv("REQUEUE_HOME", home.path, 1)
        setenv("REQUEUE_BOARD", "requeue.tests.\(getpid())", 1)
        NSApplication.shared.setActivationPolicy(.prohibited)
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
        // The test runner has no event loop, and AppKit can stop the plain one. This must not
        // start from the main queue, because that queue would then wait for the loop to end.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { NSApp.run() }
    }()

    static var current: AppTests?
    /// The real calls, for the tests with a real relay.
    static let network = (fetch: System.fetch, events: System.events)
    let store: Store
    var asked: [String] = []
    /// What each alert and each menu gets as its answer.
    var answer: (NSAlert) -> NSApplication.ModalResponse = { _ in .alertSecondButtonReturn }
    var choice: String?
    var menus: [[String]] = []
    var mouse = NSPoint(x: -5000, y: -5000)
    var session: String?
    var requests: [URLRequest] = []
    /// What the relay answers to each request.
    var reply = (200, #"{"token": "secret", "device": "one", "email": "ana@example.com"}"#)

    init() async throws {
        Self.ready
        _ = Self.network
        // A click before the event loop runs would start the loop inside the click, and never return.
        while !NSApp.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        NSApp.windows.forEach { $0.orderOut(nil) }
        UserDefaults(suiteName: "requeue.test")!.removePersistentDomain(forName: "requeue.test")
        // Unusual shortcuts, so that a test never takes the ones of a running Requeue.
        let keys = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        Preferences.openShortcut = Shortcut(code: UInt32(kVK_F11), modifiers: keys)
        Preferences.captureShortcut = Shortcut(code: UInt32(kVK_F12), modifiers: keys)
        store = try Store(directory: Self.home.appending(path: UUID().uuidString))
        Preferences.welcomed = true
        Preferences.board.clearContents()
        // A late callback can still reach the last test, so it stays until the next one starts.
        Self.current = self

        // The first text read after a new build can take many seconds.
        Capture.patience = 60
        Capture.linger = 1
        System.canPaste = { true }
        System.canCapture = { true }
        System.reducesMotion = { false }
        System.picture = { screenshot("Hello from the screen", $0) }
        System.askForPaste = { [unowned self] in asked.append("paste") }
        System.typePaste = { [unowned self] in asked.append("type") }
        System.askForCapture = { [unowned self] in asked.append("capture"); return false }
        System.hasApple = { true }
        System.appleToken = { [unowned self] in AppleToken(token: "token for \($0.count) \(asked.count)", code: "once") }
        Analytics.isOn = { false }
        Account.arrived = { _ in }
        System.opensAtLogin = { false }
        System.setOpensAtLogin = { [unowned self] in asked.append("login \($0)") }
        System.open = { [unowned self] in asked.append($0.absoluteString) }
        System.saveSession = { [unowned self] in session = $0 }
        System.session = { [unowned self] in session }
        System.fetch = { @MainActor [unowned self] request in
            requests.append(request)
            let answer = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: nil)!
            return (Data(reply.1.utf8), answer)
        }
        System.events = { _ in throw URLError(.notConnectedToInternet) }
        System.report = { [unowned self] message, _ in asked.append("report: \(message)") }
        System.quit = { [unowned self] in asked.append("quit") }
        System.mouse = { [unowned self] in mouse }
        System.ask = { [unowned self] in
            asked.append($0.messageText)
            return answer($0)
        }
        System.showMenu = { [unowned self] menu, _, _ in
            menus.append(menu.items.map(\.title))
            if let choice, let n = menu.items.firstIndex(where: { $0.title == choice }) { menu.performActionForItem(at: n) }
        }
    }
}

/// Waits for something that happens on a timer or on another thread.
@MainActor func until(
    _ what: Comment, _ seconds: Double = 5, at place: SourceLocation = #_sourceLocation, _ done: () throws -> Bool
) async throws {
    let end = Date(timeIntervalSinceNow: seconds)
    while try !done() {
        try #require(Date() < end, what, sourceLocation: place)
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// A picture with a line of text, on a light or a dark ground.
func picture(_ text: String, dark: Bool = false) -> CGImage {
    let image = NSImage(size: NSSize(width: 420, height: 80), flipped: false) { rect in
        (dark ? NSColor.black : .white).setFill()
        rect.fill()
        (text as NSString).draw(
            at: NSPoint(x: 20, y: 24),
            withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: dark ? NSColor.white : .black])
        return true
    }
    return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
}

/// A full screen with a line of text at (215, 340), inside the areas that the tests select.
func screenshot(_ text: String, _ screen: NSScreen, dark: Bool = false) -> CGImage {
    let scale = screen.backingScaleFactor, size = screen.frame.size
    let context = CGContext(
        data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    context.setFillColor(dark ? .black : .white)
    context.fill(CGRect(origin: .zero, size: size))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    (text as NSString).draw(
        at: NSPoint(x: 215, y: 340),
        withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: dark ? NSColor.white : .black])
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

extension NSView {
    var tree: [NSView] { [self] + subviews.flatMap(\.tree) }
    func all<T>(_ type: T.Type) -> [T] { tree.compactMap { $0 as? T } }

    /// True when the focus ring has a shape.
    var drawsFocusRing: Bool {
        let image = NSImage(size: bounds.size, flipped: false) { _ in
            self.drawFocusRingMask()
            return true
        }
        guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else { return false }
        return bitmap.color(bounds.midX, bounds.midY).alphaComponent > 0.9
    }

    /// Draws the view, so that a test can look at a pixel. The origin is at the top left.
    func pixels() -> NSBitmapImageRep {
        let image = bitmapImageRepForCachingDisplay(in: bounds)!
        cacheDisplay(in: bounds, to: image)
        return image
    }
}

extension NSBitmapImageRep {
    func color(_ x: CGFloat, _ y: CGFloat) -> NSColor {
        let scale = CGFloat(pixelsWide) / size.width
        return colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!
    }
}

/// True when both colors look the same. Drawing can change a channel a little.
func close(_ a: NSColor, _ b: NSColor) -> Bool {
    let (a, b) = (a.usingColorSpace(.sRGB)!, b.usingColorSpace(.sRGB)!)
    return abs(a.redComponent - b.redComponent) < 0.08 && abs(a.greenComponent - b.greenComponent) < 0.08
        && abs(a.blueComponent - b.blueComponent) < 0.08
}

@MainActor func key(_ characters: String, _ code: Int = 0, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
}

@MainActor func click(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow? = nil, count: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
}
