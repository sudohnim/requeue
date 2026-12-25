import AppKit
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    private var overlays: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.level.rawValue >= NSWindow.Level.screenSaver.rawValue }
    }
    private var bar: NSWindow? { overlays.first { !$0.contentView!.all(PillButton.self).isEmpty } }
    private var icons: [PillButton] { bar?.contentView!.all(PillButton.self).filter { !$0.isHidden } ?? [] }
    private var tip: String? {
        overlays.compactMap { ($0.contentView as? NSBox)?.all(NSTextField.self).first?.stringValue }.first
    }
    private func icon(_ label: String) -> PillButton { icons.first { $0.label == label }! }
    private var area: NSRect { NSRect(x: 200, y: 300, width: 300, height: 120) }

    /// Selects an area and waits for the result.
    private func capture(_ rect: NSRect? = nil) async throws -> Capture {
        let capture = Capture(store: store)
        capture.begin(selecting: rect ?? area)
        try await until("the result shows", 60) { self.bar?.ignoresMouseEvents == false }
        return capture
    }

    private func moveOver(_ label: String) {
        let button = icon(label)
        mouse = bar!.convertToScreen(button.convert(button.bounds, to: nil)).origin
        button.mouseEntered(with: click(.mouseMoved, .zero))
    }

    @Test func captureCopiesTextAndClosesByItself() async throws {
        let capture = try await capture()
        #expect(Preferences.board.string(forType: .string) == "Hello from the screen")
        #expect(try store.items().map(\.app) == ["Screen"])
        #expect(icons.map(\.label) == ["Text copied", "Copy as image", "Add to group"])
        try await until("the result goes away") { self.overlays.isEmpty }
        capture.dismiss()
    }

    @Test func aPointerThatGoesAwayClosesTheResult() async throws {
        Capture.linger = 60
        mouse = NSPoint(x: area.maxX, y: area.minY)
        let capture = try await capture()
        try await Task.sleep(for: .milliseconds(600))
        #expect(bar != nil, "a pointer that rests does not close it")
        mouse.y += 200
        try await until("the result goes away") { self.overlays.isEmpty }
        capture.dismiss()
    }

    @Test func aPointerOnItsWayToTheBarKeepsTheResult() async throws {
        Capture.linger = 0.2
        mouse = NSPoint(x: area.minX - 190, y: area.maxY)
        let capture = Capture(store: store)
        capture.begin(selecting: area)
        try await until("the result shows", 60) {
            self.mouse.x += 0.01
            return self.bar?.ignoresMouseEvents == false
        }
        for _ in 0..<30 {
            mouse.x += 10
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(bar != nil)
        try await until("the result goes away") { self.overlays.isEmpty }
        capture.dismiss()
    }

    @Test func barStaysUnderThePointerAndNamesEachIcon() async throws {
        let capture = try await capture()
        moveOver("Copy as image")
        #expect(tip == "Copy as image")
        try await Task.sleep(for: .seconds(3))
        #expect(bar != nil, "the pointer on the bar keeps it open")
        icon("Copy as image").mouseExited(with: click(.mouseMoved, .zero))
        #expect(tip == nil)
        icon("Text copied").performClick(nil)
        #expect(overlays.isEmpty)
        capture.dismiss()
    }

    @Test func imageIconCopiesThePicture() async throws {
        let capture = try await capture()
        icon("Copy as image").performClick(nil)
        #expect(overlays.isEmpty)
        try await until("the picture is copied") { Preferences.board.data(forType: .png) != nil }
        #expect(try store.items().map(\.kind) == [.image, .text])
        capture.dismiss()
    }

    @Test func imageIconReportsABrokenStore() async throws {
        let capture = try await capture()
        try store.db.script("DROP TABLE item")
        icon("Copy as image").performClick(nil)
        #expect(overlays.isEmpty)
        capture.dismiss()
    }

    @Test func groupIconPutsTheCopyInAGroup() async throws {
        let group = try store.addGroup("Bills")
        let capture = try await capture()
        icon("Add to group").performClick(nil)
        #expect(menus == [["Bills", "", "New Group…"]] && bar != nil)
        choice = "Bills"
        icon("Add to group").performClick(nil)
        #expect(overlays.isEmpty)
        #expect(try store.items()[0].group == group)
        capture.dismiss()
    }

    @Test func groupIconCanMakeANewGroup() async throws {
        let capture = try await capture()
        choice = "New Group…"
        icon("Add to group").performClick(nil)
        #expect(try store.groups().isEmpty)
        answer = { alert in
            (alert.accessoryView as! NSTextField).stringValue = "  "
            return .alertFirstButtonReturn
        }
        icon("Add to group").performClick(nil)
        #expect(try store.groups().isEmpty)
        answer = { alert in
            (alert.accessoryView as! NSTextField).stringValue = " Bills "
            return .alertFirstButtonReturn
        }
        icon("Add to group").performClick(nil)
        #expect(try store.groups().map(\.name) == ["Bills"])
        #expect(try store.items()[0].group != nil && overlays.isEmpty)
        capture.dismiss()
    }

    @Test func pictureWithoutTextIsCopiedAsAnImage() async throws {
        System.picture = { screenshot("", $0) }
        let capture = try await capture()
        #expect(icons.map(\.label) == ["No text", "Image copied", "Add to group"])
        #expect(!icon("No text").isEnabled)
        #expect(Preferences.board.data(forType: .png) != nil)
        icon("Image copied").performClick(nil)
        #expect(try store.items().count == 1)
        capture.dismiss()
    }

    @Test func darkPicturesAndReducedMotionWorkNearTheScreenEdge() async throws {
        System.reducesMotion = { true }
        System.picture = { screenshot("White on black", $0, dark: true) }
        let capture = try await capture(NSRect(x: 0, y: 0, width: 400, height: NSScreen.screens[0].frame.height))
        #expect(Preferences.board.string(forType: .string) == "White on black")
        #expect(bar!.frame.minY >= NSScreen.screens[0].frame.minY)
        icon("Text copied").mouseEntered(with: click(.mouseMoved, .zero))
        #expect(tip == "Text copied")
        capture.dismiss()
    }

    @Test func aCaptureCanKeepTheImage() async throws {
        Preferences.captures = .image
        let capture = try await capture()
        #expect(Preferences.board.data(forType: .png) != nil)
        try await until("the text is read", 60) { self.icons[0].label == "Copy as text" }
        #expect(icons.map(\.label) == ["Copy as text", "Image copied", "Add to group"])
        #expect(icons.map(\.selected) == [false, true, false])
        #expect(try store.items().map(\.kind) == [.image])
        icon("Copy as text").performClick(nil)
        #expect(Preferences.board.string(forType: .string) == "Hello from the screen")
        #expect(try store.items().map(\.kind) == [.text, .image])
        capture.dismiss()
    }

    @Test func aCaptureCanKeepTextAndImage() async throws {
        Preferences.captures = .both
        let group = try store.addGroup("Bills")
        let capture = try await capture()
        #expect(icons.map(\.selected) == [true, true, false])
        #expect(Preferences.board.string(forType: .string) == "Hello from the screen")
        #expect(try store.items().map(\.kind) == [.text, .image])
        choice = "Bills"
        icon("Add to group").performClick(nil)
        #expect(try store.items().map(\.group) == [group, group])
        capture.dismiss()
    }

    @Test func theTextLightsUpDuringTheDrag() async throws {
        var pictures = 0
        System.picture = { screen in
            pictures += 1
            return screenshot("Hello from the screen", screen)
        }
        let capture = Capture(store: store)
        capture.begin()
        let view = overlays[0].contentView!
        var marks: [CALayer] { view.layer!.sublayers![2].sublayers ?? [] }
        view.mouseDown(with: click(.leftMouseDown, NSPoint(x: 200, y: 400)))
        view.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 400, y: 300)))
        #expect(bar != nil && bar!.ignoresMouseEvents, "the bar shows before the button goes up")
        view.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 500, y: 280)))
        try await until("the text lights up", 60) { marks.count == 1 }
        #expect(try store.items().isEmpty)
        try await Task.sleep(for: .milliseconds(500))
        view.mouseUp(with: click(.leftMouseUp, NSPoint(x: 500, y: 280)))
        try await until("the result shows") { self.bar?.ignoresMouseEvents == false }
        #expect(pictures == 1, "one picture serves the whole drag")
        #expect(try store.items().map(\.title) == ["Hello from the screen"])
        capture.dismiss()

        capture.begin()
        let next = overlays[0].contentView!
        next.mouseDown(with: click(.leftMouseDown, NSPoint(x: 200, y: 400)))
        next.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 400, y: 300)))
        next.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 202, y: 398)))
        #expect(bar == nil, "a small area has no bar")
        capture.dismiss()
    }

    @Test func aFailedPreviewDoesNotStopTheCapture() async throws {
        struct Broken: Error {}
        var tries = 0
        System.picture = { screen in
            tries += 1
            if tries == 1 { throw Broken() }
            return screenshot("Hello from the screen", screen)
        }
        let capture = Capture(store: store)
        capture.begin()
        let view = overlays[0].contentView!
        view.mouseDown(with: click(.leftMouseDown, NSPoint(x: 200, y: 400)))
        view.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 400, y: 300)))
        try await until("the preview fails") { tries == 1 }
        try await Task.sleep(for: .milliseconds(100))
        view.mouseUp(with: click(.leftMouseUp, NSPoint(x: 400, y: 300)))
        try await until("the result shows", 60) { self.bar?.ignoresMouseEvents == false }
        #expect(asked.isEmpty && tries == 2)
        capture.dismiss()
    }

    @Test func aFailedPictureClosesTheCapture() async throws {
        struct Broken: Error {}
        System.picture = { _ in throw Broken() }
        let capture = Capture(store: store)
        capture.begin(selecting: area)
        #expect(!overlays.isEmpty)
        try await until("the capture closes") { self.overlays.isEmpty }
        #expect(try store.items().isEmpty)
    }

    @Test func aSlowCaptureClosesAndCopiesNothing() async throws {
        Capture.patience = 0.3
        System.picture = { screen in
            try await Task.sleep(for: .milliseconds(800))
            return screenshot("Too late", screen)
        }
        let capture = Capture(store: store)
        capture.begin(selecting: area)
        try await until("the capture closes") { self.overlays.isEmpty }
        #expect(asked == ["report: the capture failed"])
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try store.items().isEmpty && overlays.isEmpty)
        capture.dismiss()
    }

    @Test func aDismissedCaptureCopiesNothing() async throws {
        var taken = false
        System.picture = { screen in
            taken = true
            try await Task.sleep(for: .milliseconds(200))
            return screenshot("Too late", screen)
        }
        let capture = Capture(store: store)
        capture.begin(selecting: area)
        try await until("the picture starts") { taken }
        capture.dismiss()
        try await Task.sleep(for: .milliseconds(900))
        #expect(try store.items().isEmpty)
    }

    @Test func aPersonDragsOrCancels() async throws {
        let capture = Capture(store: store)
        capture.begin()
        var view: NSView { overlays[0].contentView! }
        #expect(view.acceptsFirstResponder && view.acceptsFirstMouse(for: nil))
        view.resetCursorRects()
        view.mouseMoved(with: click(.mouseMoved, .zero))
        view.mouseDown(with: click(.leftMouseDown, NSPoint(x: 100, y: 100)))
        view.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 103, y: 103)))
        view.mouseUp(with: click(.leftMouseUp, NSPoint(x: 103, y: 103)))
        #expect(!overlays.isEmpty, "a click without a drag keeps the selection open")
        view.keyDown(with: key("a"))
        #expect(!overlays.isEmpty)
        view.keyDown(with: key("\u{1b}", 53))
        #expect(overlays.isEmpty)
        capture.begin()
        view.rightMouseDown(with: click(.rightMouseDown, .zero))
        #expect(overlays.isEmpty)
        capture.begin()
        view.cancelOperation(nil)
        #expect(overlays.isEmpty)

        capture.begin()
        view.mouseDown(with: click(.leftMouseDown, NSPoint(x: 500, y: 400)))
        view.mouseDragged(with: click(.leftMouseDragged, NSPoint(x: 200, y: 300)))
        view.mouseUp(with: click(.leftMouseUp, NSPoint(x: 200, y: 300)))
        try await until("the result shows", 60) { self.bar?.ignoresMouseEvents == false }
        #expect(Preferences.board.string(forType: .string) == "Hello from the screen")
        capture.dismiss()
    }

    @Test func captureNeedsThePermission() {
        System.canCapture = { false }
        let capture = Capture(store: store)
        capture.begin()
        capture.begin()
        #expect(overlays.isEmpty)
        #expect(asked.filter { $0 == "capture" }.count == 2)
        #expect(asked.last?.hasSuffix("Privacy_ScreenCapture") == true)
    }
}
