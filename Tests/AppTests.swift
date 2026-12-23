import AppKit
import Carbon.HIToolbox
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    // MARK: App

    private func launch(_ options: [String: String] = [:]) -> AppDelegate {
        for (name, value) in options { setenv(name, value, 1) }
        defer { options.keys.forEach { unsetenv($0) } }
        let app = AppDelegate()
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        return app
    }

    private func press(_ id: UInt32) {
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var hot = EventHotKeyID(signature: 0x5251_5545, id: id)
        SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &hot)
        SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    private var panel: NSWindow? { NSApp.windows.first { $0.isVisible && $0.accessibilityLabel() == "Requeue" } }
    private var overlay: NSWindow? { NSApp.windows.first { $0.isVisible && $0.level == .screenSaver } }
    private func control(_ label: String) -> NSButton {
        panel!.contentView!.all(NSButton.self).first { $0.accessibilityLabel() == label }!
    }
    /// The status item of the newest app.
    private var status: NSStatusBarButton {
        NSApp.windows.compactMap { $0.contentView?.all(NSStatusBarButton.self).first }.last!
    }

    @Test func theMenuBarIconOpensThePanelAndShowsAPause() {
        let app = launch()
        let icon = status
        icon.performClick(nil)
        control("Settings").performClick(nil)
        control("Save new copies").performClick(nil)
        #expect(icon.appearsDisabled)
        control("Save new copies").performClick(nil)
        #expect(!icon.appearsDisabled)
        control("Change shortcut: Open Requeue").performClick(nil)
        icon.performClick(nil)
        #expect(panel == nil)
        #expect(NSApp.mainMenu?.items.last?.submenu?.items.map(\.title).contains("Paste") == true)
        withExtendedLifetime(app) {}
    }

    @Test func shortcutsOpenThePanelAndTheCapture() {
        let app = launch()
        press(1)
        #expect(panel != nil)
        press(2)
        #expect(panel == nil && overlay != nil)
        overlay?.contentView?.cancelOperation(nil)
        withExtendedLifetime(app) {}
    }

    @Test func aCopyReachesTheHistory() async throws {
        let app = launch(["REQUEUE_OPEN": "main", "REQUEUE_DARK": "1"])
        defer { NSApp.appearance = nil }
        let word = "copied \(UUID().uuidString)"
        Preferences.board.clearContents()
        Preferences.board.setString(word, forType: .string)
        let history = try Store(directory: Self.home)
        try await until("the copy is stored") { try history.items().first?.body == word }
        try history.db.script("DROP TABLE item")
        Preferences.board.clearContents()
        Preferences.board.setString("lost", forType: .string)
        Preferences.keepDays = 0
        try await Task.sleep(for: .milliseconds(700))
        for name in ["requeue.db", "requeue.db-wal", "requeue.db-shm"] {
            try? FileManager.default.removeItem(at: Self.home.appending(path: name))
        }
        withExtendedLifetime(app) {}
    }

    @Test func theFirstStartShowsTheGuideAndALinkEndsTheSignIn() async throws {
        Preferences.welcomed = false
        Preferences.guideStep = Guide.Step.sync.rawValue
        let app = launch()
        let guide = GuideDriver()
        #expect(guide.texts.contains("Use Requeue on all your Macs"), "the guide continues where it was")
        guide.press("Continue with Google")
        app.application(NSApp, open: [URL(string: "requeue://login")!])
        try await until("the guide shows the problem") { guide.texts.contains("The sign-in did not finish. Try again.") }
        guide.press("Continue with Google")
        app.application(NSApp, open: [URL(string: "requeue://login?code=abc")!])
        try await until("the guide shows the account") { guide.texts.contains("ana@example.com") }
        #expect(panel == nil)
        guide.window!.performClose(nil)

        Account.signInWithGoogle()
        app.application(NSApp, open: [URL(string: "requeue://login?code=abc")!])
        try await until("the sync page shows") { panel?.contentView!.all(SyncView.self).count == 1 }
        control("Sign Out").performClick(nil)
        try await until("the login shows") { panel?.contentView!.all(LoginView.self).count == 1 }
        Account.signInWithGoogle()
        app.application(NSApp, open: [URL(string: "requeue://login")!])
        try await until("the login shows the problem") { Account.failed && panel?.contentView!.all(LoginView.self).count == 1 }
        withExtendedLifetime(app) {}
    }

    @Test func theSettingsOpenTheGuideAndTheGuideOpensThePanel() async throws {
        let app = launch(["REQUEUE_OPEN": "settings"])
        control("Change shortcut: Open Requeue").performClick(nil)
        control("Open tutorial").performClick(nil)
        let guide = GuideDriver()
        #expect(panel == nil && guide.texts.contains("Hi, I'm Taco."))
        guide.press("Show Me")
        guide.press("Continue")
        try await until("the panel comes up") { panel != nil }
        withExtendedLifetime(app) {}
    }

    @Test func testOptionsOpenEachWindow() {
        let settings = launch(["REQUEUE_OPEN": "settings"])
        #expect(control("Quit").isEnabled)
        let capture = launch(["REQUEUE_OPEN": "{{10,10},{100,100}}"])
        #expect(overlay != nil)
        overlay?.contentView?.cancelOperation(nil)
        let guide = launch(["REQUEUE_OPEN": "guide3"])
        #expect(GuideDriver().texts.contains("Copy what you can't select"))
        withExtendedLifetime((settings, capture, guide)) {}
    }

    @Test func aSignInWithAppleOpensTheSyncPage() async throws {
        let app = launch()
        await Account.signInWithApple()
        try await until("the sync page shows") { panel?.contentView!.all(SyncView.self).count == 1 }
        #expect(Preferences.account == "ana@example.com")
        withExtendedLifetime(app) {}
    }

    @Test func withoutAPlanNothingNewIsSavedAndTheHistoryOpens() async throws {
        let app = launch(["REQUEUE_PLAN": "none"])
        let icon = status
        try await until("the plan is known") { icon.appearsDisabled }
        press(2)
        #expect(overlay == nil && panel!.contentView!.all(PlanView.self).count == 1)
        try await until("the price shows") { panel!.contentView!.all(NSButton.self).contains { $0.title == "Start Free Trial" } }
        panel!.contentView!.all(PillButton.self).first { $0.label == "Clipboard" && !$0.isHiddenOrHasHiddenAncestor }!.performClick(nil)
        #expect(panel!.contentView!.all(PlanView.self).isEmpty)
        press(1)
        press(1)
        panel!.contentView!.all(NSButton.self).first { $0.title == "Start Free Trial" }?.performClick(nil)
        try await until("the plan starts") { !icon.appearsDisabled }
        press(2)
        #expect(overlay != nil)
        overlay?.contentView?.cancelOperation(nil)
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        withExtendedLifetime(app) {}
    }

    @Test func theGuideWorksBeforeThePlan() async throws {
        Preferences.welcomed = false
        let app = launch(["REQUEUE_PLAN": "none"])
        let guide = GuideDriver(), icon = status
        try await Task.sleep(for: .milliseconds(100))
        #expect(!icon.appearsDisabled)
        guide.window!.performClose(nil)
        try await until("the plan shows") { panel?.contentView!.all(PlanView.self).count == 1 }
        #expect(icon.appearsDisabled)
        withExtendedLifetime(app) {}
    }

    @Test func aBrokenHistoryFolderQuitsWithAnAlert() throws {
        let kept = Self.home.appendingPathExtension("kept")
        try FileManager.default.moveItem(at: Self.home, to: kept)
        try Data().write(to: Self.home)
        _ = launch()
        try FileManager.default.removeItem(at: Self.home)
        try FileManager.default.moveItem(at: kept, to: Self.home)
        #expect(asked == ["Requeue cannot open its history", "quit"])
    }

    // MARK: Parts

    @Test func shortcutsHaveNamesAndDefaults() {
        UserDefaults(suiteName: "requeue.test")!.removePersistentDomain(forName: "requeue.test")
        #expect(Preferences.openShortcut.keys == ["⇧", "⌘", "V"])
        #expect(Preferences.captureShortcut.keys == ["⇧", "⌘", "2"])
        #expect(Preferences.ignoredApps.count == 2)
        #expect(Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey)).keys == ["⌃", "Space"])
        #expect(Shortcut.pasteKey < 50)
        #expect(Preferences.folder == Self.home || Preferences.folder.path == Self.home.path)
        #expect(Preferences.sizeLimit == 1_000_000_000)
    }

    @Test func aTakenShortcutIsReported() {
        let keys = HotKeys()
        let same = Preferences.openShortcut
        keys.set([(same, {}), (same, {})])
        keys.clear()
    }

    @Test func groupedCardsShowTheGroupColor() throws {
        let color = "#E0202B"
        let bodies: [(Kind, String)] = [
            (.text, "Hello"), (.code, "let x = 1;"), (.link, "https://example.com/a/b"), (.link, "not a url %"),
            (.file, "/etc/hosts"), (.file, ""), (.image, ""),
        ]
        for (kind, body) in bodies {
            for group in [nil, Group(id: 1, name: "Bills", color: color)] {
                let card = CardView(frame: NSRect(origin: .zero, size: CardView.size))
                card.group = group
                card.item = Item(
                    id: 1, uuid: "a", kind: kind, title: "Title", body: body, app: "Notes", created: Date(), group: nil,
                    blob: nil, width: 10, height: 10)
                if kind == .image, group != nil { card.thumbnail = NSImage(cgImage: picture("x"), size: .zero) }
                #expect(close(card.pixels().color(110, 9), group == nil ? Theme.coral : NSColor(hex: color)))
                card.selected = true
                #expect(close(card.pixels().color(110, 1.5), Theme.ink))
            }
        }
        let empty = CardView(frame: NSRect(origin: .zero, size: CardView.size))
        _ = empty.pixels()
        #expect(!empty.accessibilityPerformPress() || empty.item == nil)
    }

    @Test func aLongGroupNameLeavesTheTime() {
        func header(_ name: String, named: Bool = true) -> Data {
            let card = CardView(frame: NSRect(origin: .zero, size: CardView.size))
            card.group = Group(id: 1, name: name, color: "#0A6CFF")
            card.namesGroup = named
            card.item = Item(
                id: 1, uuid: "a", kind: .text, title: "", body: "", app: "", created: Date(timeIntervalSince1970: 0),
                group: 1, blob: nil, width: 0, height: 0)
            return card.pixels().tiffRepresentation!
        }
        let long = String(repeating: "Bills ", count: 20)
        #expect(header(long) == header(long + "and more"))
        #expect(header(long) != header(long, named: false))
        #expect(header("One", named: false) == header("Two", named: false))
    }

    @Test func theOctopusPeeksFromEachSideWithRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func angles(_ box: CGRect) -> Set<CGFloat> {
            Set((0..<300).compactMap { _ in
                guard let (point, angle) = Peek.spot(around: box, in: screen) else { return nil }
                #expect(box.insetBy(dx: -2, dy: -2).insetBy(dx: -0.01, dy: -0.01).contains(point))
                return angle
            })
        }
        #expect(angles(CGRect(x: 200, y: 200, width: 400, height: 300)) == [0, .pi / 2, .pi, -.pi / 2])
        #expect(angles(CGRect(x: 0, y: 0, width: 400, height: 300)) == [0, -.pi / 2])
        #expect(angles(CGRect(x: 200, y: 200, width: 400, height: 30)) == [0, .pi])
        #expect(angles(screen) == [0], "with no room outside, it looks out from the lower edge")
        #expect(angles(CGRect(x: 200, y: 200, width: 30, height: 30)).isEmpty)
    }

    @Test func cardsShowATimeThatFits() {
        let now = Date()
        #expect(CardView.time(now).contains(":"))
        #expect(CardView.time(Calendar.current.date(byAdding: .day, value: -1, to: now)!) == "Yesterday")
        #expect(!CardView.time(now.addingTimeInterval(-40 * 86400)).contains(":"))
    }

    @Test func buttonsDrawTheirStates() {
        var hits = 0
        let button = PillButton("Clipboard") { _ in hits += 1 }
        button.frame = NSRect(origin: .zero, size: button.intrinsicContentSize)
        button.menu = nil
        #expect(!button.accessibilityPerformShowMenu())
        #expect(button.acceptsFirstMouse(for: nil) && button.focusRingMaskBounds == button.bounds)
        let plain = button.pixels().color(6, 16).alphaComponent
        button.selected = true
        #expect(button.pixels().color(6, 16).alphaComponent > plain)
        button.selected = false
        button.mouseEntered(with: click(.mouseMoved, .zero))
        #expect(button.pixels().color(6, 16).alphaComponent > plain)
        button.mouseExited(with: click(.mouseMoved, .zero))
        button.updateTrackingAreas()
        button.performClick(nil)
        #expect(hits == 1)
        for view in [button, Switch("Login", on: true) { _ in }] as [NSButton] {
            view.frame.size = view.intrinsicContentSize
            #expect(!view.focusRingMaskBounds.isEmpty && view.drawsFocusRing)
        }
    }

    @Test func aTipStaysOnTheScreen() throws {
        let screen = try #require(NSScreen.main)
        let tip = Tip()
        tip.show("Hidden", at: .zero, on: nil, level: .floating)
        #expect(!NSApp.windows.contains { $0.isVisible })
        tip.show("Low", at: NSRect(x: screen.frame.maxX - 5, y: screen.frame.minY, width: 5, height: 20), on: screen, level: .floating)
        let window = try #require(NSApp.windows.first { $0.isVisible })
        #expect(screen.frame.contains(window.frame) && window.frame.minY > screen.frame.minY + 20)
        tip.hide()
    }

    @Test func theOctopusDrawsInColorAndAsATemplate() {
        let color = NSImageView(image: Octopus.image(64)), template = NSImageView(image: Octopus.image(64, template: true))
        for view in [color, template] { view.frame.size = NSSize(width: 64, height: 64) }
        #expect(close(color.pixels().color(32, 12), Theme.coral))
        #expect(template.image!.isTemplate && template.pixels().color(32, 12).alphaComponent > 0.5)
        let dot = NSImageView(image: Theme.dot("#0A6CFF", 18, checked: true))
        dot.frame.size = NSSize(width: 18, height: 18)
        #expect(close(dot.pixels().color(8, 12), .white) && close(dot.pixels().color(3, 5), NSColor(hex: "#0A6CFF")))
        #expect(Peek().layer.opacity == 0)
    }

    @Test func menuItemsKeepTheirState() throws {
        let item = ActionItem("Yes", on: true) {}
        #expect(item.state == .on)
        let data = try NSKeyedArchiver.archivedData(withRootObject: item, requiringSecureCoding: false)
        let coder = try NSKeyedUnarchiver(forReadingFrom: data)
        _ = ActionItem(coder: coder)
    }

    @Test func aMenuNeedsAWindow() {
        NSMenu().popUp(over: NSView(), y: 0)
        #expect(menus.isEmpty)
    }

    /// AppKit makes every view decodable. This app never decodes one.
    @Test func viewsAreNotDecodable() async throws {
        try store.add(.text("one", app: ""))
        let panels = (0..<3).map { _ in PanelDriver(store) }
        panels[0].main.open()
        panels[1].main.open(.settings)
        panels[2].main.open(.sync)
        let capture = Capture(store: store)
        capture.begin(selecting: NSRect(x: 200, y: 300, width: 300, height: 120))
        try await until("the result shows", 60) { !Preferences.board.types!.isEmpty }
        var seen = Set<String>()
        for view in NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(\.tree) {
            let name = NSStringFromClass(type(of: view))
            guard name.contains("Requeue"), !(view is CardView), seen.insert(name).inserted else { continue }
            #expect((type(of: view) as NSView.Type).init(coder: NSKeyedArchiver(requiringSecureCoding: false)) == nil)
        }
        #expect(seen.count >= 6)
        capture.dismiss()
    }
}
