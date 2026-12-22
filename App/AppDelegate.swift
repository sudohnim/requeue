import AppKit
import RequeueCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: Store!
    private var watcher: Watcher!
    private var shelf: Shelf!
    private var capture: Capture!
    private var settings: SettingsWindow!
    private var status: NSStatusItem!
    private var cleaner: Timer?
    private let keys = HotKeys()

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { store = try Store(directory: Preferences.folder) } catch {
            let alert = NSAlert()
            alert.messageText = "Requeue cannot open its history"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        watcher = Watcher(store: store, board: Preferences.board)
        watcher.failed = { NSLog("Requeue: a copy was not stored: %@", "\($0)") }
        capture = Capture(store: store)
        shelf = Shelf(store: store) { [weak self] in self?.capture.begin() }
        settings = SettingsWindow(store: store) { [weak self] on in on ? self?.keys.clear() : self?.setKeys() }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Octopus.image(18, template: true)
        status.button?.setAccessibilityLabel("Requeue")
        status.menu = NSMenu()
        status.menu?.delegate = self
        NSApp.mainMenu = editMenu()

        apply()
        NotificationCenter.default.addObserver(self, selector: #selector(apply), name: Preferences.changed, object: nil)
        watcher.start()
        cleaner = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.clean() }
        cleaner?.tolerance = 600
        openForTest()
    }

    @objc private func apply() {
        watcher.ignored = Set(Preferences.ignoredApps)
        setKeys()
        clean()
    }

    private func setKeys() {
        keys.set([
            (Preferences.openShortcut, { [weak self] in self?.shelf.toggle() }),
            (Preferences.captureShortcut, { [weak self] in self?.shelf.close(); self?.capture.begin() }),
        ])
    }

    private func clean() {
        let days = Preferences.keepDays
        DispatchQueue.global(qos: .utility).async { [store] in
            do {
                try store!.expire(olderThan: days == 0 ? nil : Double(days) * 86400, limit: Preferences.sizeLimit)
            } catch { NSLog("Requeue: old items were not deleted: %@", "\(error)") }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(
            ActionItem(watcher.paused ? "Resume" : "Pause") { [weak self] in
                guard let self else { return }
                self.watcher.paused.toggle()
                self.status.button?.appearsDisabled = self.watcher.paused
            })
        menu.addItem(ActionItem("Settings…", key: ",") { [weak self] in self?.settings.open() })
        menu.addItem(ActionItem("Quit", key: "q") { NSApp.terminate(nil) })
    }

    /// Never visible, but text fields need it for Cmd+C, Cmd+V, Cmd+A and Cmd+Z.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    /// Test windows never take the keyboard from the active app.
    private func openForTest() {
        guard Preferences.home != nil else { return }
        let options = ProcessInfo.processInfo.environment
        if options["REQUEUE_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        switch options["REQUEUE_OPEN"] {
        case "shelf": shelf.open(focus: false)
        case let rect? where rect.hasPrefix("{"): capture.begin(selecting: NSRectFromString(rect))
        case "settings": settings.open(focus: false)
        default: break
        }
    }
}
