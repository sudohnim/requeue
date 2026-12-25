import AppKit
import Carbon.HIToolbox
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    private func openSettings() throws -> PanelDriver {
        let driver = PanelDriver(store)
        driver.main.open(.settings)
        return driver
    }

    @Test func settingsReplaceTheCardsAndGoBack() async throws {
        try store.add(.text("one", app: ""))
        let s = try openPanel("two")
        s.press("Search")
        s.type("tw")
        #expect(s.command(","))
        #expect(s.texts.contains("Settings") && s.buttons.map(\.label) == ["Clipboard", "Settings"])
        #expect(!s.command("g") && menus.isEmpty)
        try store.add(.text("three", app: ""))
        #expect(s.panel!.performKeyEquivalent(with: key("\u{1b}", kVK_Escape)))
        #expect(!s.texts.contains("Settings"))
        try await until("the search stays") { s.titles == ["two"] }
        s.press("Settings")
        s.press("Clipboard")
        #expect(!s.texts.contains("Settings"))
        s.press("Settings")
        s.main.close()
        s.main.open()
        #expect(!s.texts.contains("Settings"))
        try await until("all cards show") { s.titles.count == 3 }
    }

    @Test func settingsRecordAShortcut() throws {
        let s = try openSettings()
        let button = s.control("Change shortcut: Open Requeue")
        #expect(button.acceptsFirstResponder && !button.focusRingMaskBounds.isEmpty)
        #expect(!button.performKeyEquivalent(with: key("k", kVK_ANSI_K, .command)))
        button.performClick(nil)
        _ = button.pixels()
        #expect(button.drawsFocusRing)
        #expect(button.performKeyEquivalent(with: key("k", kVK_ANSI_K, .shift)), "a shortcut needs a modifier")
        #expect(button.performKeyEquivalent(with: key("k", kVK_ANSI_K, [.command, .option])))
        #expect(Preferences.openShortcut.keys == ["⌥", "⌘", "K"])
        #expect(s.recording == [true, false])

        let other = s.control("Change shortcut: Copy from screen")
        let before = Preferences.captureShortcut
        other.performClick(nil)
        #expect(s.panel!.performKeyEquivalent(with: key("\u{1b}", kVK_Escape)), "Esc ends the recording only")
        #expect(Preferences.captureShortcut == before && s.texts.contains("Settings"))
        other.performClick(nil)
        other.keyDown(with: key("j", kVK_ANSI_J, .control))
        #expect(Preferences.captureShortcut.keys == ["⌃", "J"])
        other.keyDown(with: key("j", kVK_ANSI_J, .control))
        other.performClick(nil)
        s.main.close()
        #expect(s.recording == [true, false, true, false, true, false, true, false])
    }

    @Test func settingsChangeTheOptions() throws {
        let s = try openSettings()
        let keep = s.control("Delete items after") as! NSPopUpButton
        #expect(keep.titleOfSelectedItem == "30 days")
        keep.menu!.performActionForItem(at: 4)
        #expect(Preferences.keepDays == 0)
        let copies = s.control("Copy from screen as") as! NSPopUpButton
        #expect(copies.titleOfSelectedItem == "Text")
        copies.menu!.performActionForItem(at: 2)
        #expect(Preferences.captures == .both)
        s.control("Paste into the active app").performClick(nil)
        #expect(!Preferences.pastes)
        s.control("Save new copies").performClick(nil)
        #expect(!s.saves)
        s.control("Open at login").performClick(nil)
        s.control("Quit").performClick(nil)
        #expect(asked == ["login true", "quit"])
        s.control("Share usage data").performClick(nil)
        #expect(!Preferences.sharesUsage)
        struct Refused: Error {}
        System.setOpensAtLogin = { _ in throw Refused() }
        s.control("Open at login").performClick(nil)
        #expect(asked.last == "report: the login item did not change")
    }

    @Test func settingsChangeTheAppearance() throws {
        defer { NSApp.appearance = nil }
        var look: NSPopUpButton { s.root.all(NSPopUpButton.self).first { $0.accessibilityLabel() == "Appearance" }! }
        let s = try openSettings()
        #expect(look.titleOfSelectedItem == "System")
        look.menu!.performActionForItem(at: 2)
        #expect(NSApp.appearance?.name == .darkAqua)
        s.main.open(.settings)
        #expect(look.titleOfSelectedItem == "Dark")
        look.menu!.performActionForItem(at: 1)
        #expect(NSApp.appearance?.name == .aqua)
        look.menu!.performActionForItem(at: 0)
        #expect(NSApp.appearance == nil)
        s.control("Open tutorial").performClick(nil)
        #expect(s.guides == 1)
    }

    @Test func settingsListIgnoredApps() throws {
        Preferences.ignoredApps = ["com.example.missing"]
        let s = try openSettings()
        choice = "com.example.missing"
        s.control("1 app…").performClick(nil)
        #expect(Preferences.ignoredApps.isEmpty)
        choice = nil
        s.control("None…").performClick(nil)
        choice = try #require(menus.last?.first)
        s.control("None…").performClick(nil)
        #expect(Preferences.ignoredApps.count == 1)
        Preferences.ignoredApps = ["com.apple.finder", "com.example.missing"]
        s.main.open(.settings)
        choice = nil
        s.control("2 apps…").performClick(nil)
        #expect(menus.last!.contains("Finder"))
    }

    @Test func settingsDeleteEverythingAfterAQuestion() throws {
        try store.add(.text("one", app: ""))
        let s = try openSettings()
        s.control("Delete…").performClick(nil)
        #expect(s.texts.contains("Groups too. No undo."))
        s.control("Cancel").performClick(nil)
        #expect(try store.items().count == 1 && s.texts.contains("Delete all items"))
        s.control("Delete…").performClick(nil)
        s.control("Delete All").performClick(nil)
        #expect(try store.items().isEmpty)
        try store.db.script("DROP TABLE item")
        s.control("Delete…").performClick(nil)
        s.control("Delete All").performClick(nil)
        #expect(asked == ["report: the items were not deleted"])
    }

    @Test func settingsOfferMissingPermissions() throws {
        System.canPaste = { false }
        System.canCapture = { false }
        let s = try openSettings()
        #expect(!s.texts.contains("Allowed"))
        s.control("Allow pasting").performClick(nil)
        s.control("Allow screen reading").performClick(nil)
        #expect(asked.prefix(2) == ["paste", "capture"])
        System.canPaste = { true }
        System.canCapture = { true }
        s.main.open(.settings)
        #expect(s.texts.filter { $0 == "Allowed" }.count == 1)
    }

    @Test(arguments: [1264, 1424]) func settingsFitASmallScreen(_ width: CGFloat) {
        Preferences.openShortcut = .open
        Preferences.captureShortcut = .capture
        System.canPaste = { false }
        System.canCapture = { false }
        let view = SettingsView(
            store: store, sync: Sync(store: store), saves: true, setSaves: { _ in }, recorder: { _ in }, openSync: {},
            openPlan: {}, tutorial: {})
        view.translatesAutoresizingMaskIntoConstraints = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 260), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let host = window.contentView!
        host.addSubview(view)
        view.centerXAnchor.constraint(equalTo: host.centerXAnchor).isActive = true
        view.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -38).isActive = true
        window.layoutIfNeeded()
        #expect(window.frame.width == width && view.frame.width <= width - 38)
    }
}
