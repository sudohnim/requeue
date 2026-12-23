import AppKit
import RequeueCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: Store!
    private var watcher: Watcher!
    private var main: MainPanel!
    private var guide: Guide!
    private var sync: Sync!
    private var capture: Capture!
    private var status: NSStatusItem!
    private var cleaner: Timer?
    private let keys = HotKeys()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.applyAppearance()
        do { store = try Store(directory: Preferences.folder) } catch {
            let alert = NSAlert()
            alert.messageText = "Requeue cannot open its history"
            alert.informativeText = "\(error)"
            _ = System.ask(alert)
            System.quit()
            return
        }
        watcher = Watcher(store: store, board: Preferences.board)
        watcher.failed = { System.report("a copy was not stored", $0) }
        capture = Capture(store: store)
        let recorder: (Bool) -> Void = { [weak self] on in on ? self?.keys.clear() : self?.setKeys() }
        sync = Sync(store: store)
        guide = Guide(store: store, showPanel: { [weak self] in self?.main.open($0) }, recorder: recorder)
        main = MainPanel(store: store) { [unowned self] page in
            switch page {
            case .settings:
                return SettingsView(
                    store: store, sync: sync, saves: !watcher.paused,
                    setSaves: { [weak self] on in
                        self?.watcher.paused = !on
                        self?.status.button?.appearsDisabled = !on
                    }, recorder: recorder, openSync: { [weak self] in self?.main.show(.sync) },
                    tutorial: { [weak self] in self?.main.close { self?.guide.open() } })
            case .sync: return SyncView(store: store, sync: sync)
            }
        }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Octopus.image(18, template: true)
        status.button?.setAccessibilityLabel("Requeue")
        status.button?.target = self
        status.button?.action = #selector(openMain)
        NSApp.mainMenu = editMenu()

        apply()
        NotificationCenter.default.addObserver(self, selector: #selector(apply), name: Preferences.changed, object: nil)
        watcher.start()
        sync.start()
        cleaner = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.clean() }
        cleaner?.tolerance = 600
        if !Preferences.welcomed { guide.open(.init(rawValue: Preferences.guideStep) ?? .hello) }
        openForTest()
    }

    /// The browser opens this link at the end of a sign-in.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls {
                if let identity = await Account.finish(url) { await sync.begin(identity) }
            }
            if guide.isOpen { return guide.refresh() }
            main.open(.settings)
            main.show(.sync)
        }
    }

    @objc private func apply() {
        watcher.ignored = Set(Preferences.ignoredApps)
        setKeys()
        clean()
    }

    private func setKeys() {
        keys.set([
            (Preferences.openShortcut, { [weak self] in self?.main.toggle() }),
            (Preferences.captureShortcut, { [weak self] in self?.main.close(); self?.capture.begin() }),
        ])
    }

    private func clean() {
        let days = Preferences.keepDays
        DispatchQueue.global(qos: .utility).async { [store] in
            do {
                try store!.expire(olderThan: days == 0 ? nil : Double(days) * 86400, limit: Preferences.sizeLimit)
            } catch { System.report("old items were not deleted", error) }
        }
    }

    @objc private func openMain() { main.toggle() }

    /// Never visible, but text fields need it for Cmd+C, Cmd+V, Cmd+A and Cmd+Z.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let bar = NSMenu()
        bar.addItem(NSMenuItem())
        bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return bar
    }

    private func openForTest() {
        guard Preferences.home != nil else { return }
        let options = ProcessInfo.processInfo.environment
        if options["REQUEUE_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        switch options["REQUEUE_OPEN"] {
        case "main": main.open()
        case let rect? where rect.hasPrefix("{"): capture.begin(selecting: NSRectFromString(rect))
        case let name? where name.hasPrefix("guide"):
            guide.open(Int(name.dropFirst(5)).flatMap(Guide.Step.init) ?? .hello)
        case let name?: Page(name: name).map { main.open($0) }
        case nil: break
        }
    }
}
