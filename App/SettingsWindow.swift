import AppKit
import RequeueCore
import ServiceManagement

/// A button that shows a shortcut and records a new one.
private final class ShortcutButton: NSButton {
    var recording: ((Bool) -> Void)?
    private var shortcut: Shortcut
    private let save: (Shortcut) -> Void
    private var active = false {
        didSet {
            recording?(active)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    init(_ label: String, _ shortcut: Shortcut, save: @escaping (Shortcut) -> Void) {
        self.shortcut = shortcut
        self.save = save
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(record)
        setAccessibilityLabel("Change shortcut: \(label)")
        setAccessibilityValue(shortcut.keys.joined())
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    private let font14 = NSFont.systemFont(ofSize: 12, weight: .medium)
    private var parts: [String] { active ? ["Type a shortcut"] : shortcut.keys }
    private func width(_ s: String) -> CGFloat {
        max(22, ceil((s as NSString).size(withAttributes: [.font: font14]).width) + 12)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: parts.map(width).reduce(0, +) + CGFloat(parts.count - 1) * 4, height: 22)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() }

    @objc private func record() {
        window?.makeFirstResponder(self)
        active = true
    }

    override func resignFirstResponder() -> Bool {
        if active { active = false }
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { active ? take(event) : super.performKeyEquivalent(with: event) }
    override func keyDown(with event: NSEvent) { if !active || !take(event) { super.keyDown(with: event) } }

    private func take(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            active = false
        } else if let new = Shortcut(event) {
            shortcut = new
            setAccessibilityValue(new.keys.joined())
            save(new)
            active = false
        } else {
            NSSound.beep()
        }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for part in parts {
            let box = NSRect(x: x, y: 0, width: width(part), height: 22)
            Theme.well.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            let size = (part as NSString).size(withAttributes: [.font: font14])
            (part as NSString).draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
                withAttributes: [.font: font14, .foregroundColor: active ? Theme.coral : Theme.ink])
            x = box.maxX + 4
        }
    }
}

private final class RowGroup: NSView {
    override var wantsUpdateLayer: Bool { true }

    init(_ rows: [(String, NSView)]) {
        super.init(frame: .zero)
        wantsLayer = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for (n, (label, control)) in rows.enumerated() {
            let title = NSTextField(labelWithString: label)
            title.font = .systemFont(ofSize: 13)
            let row = NSStackView(views: [title, NSView(), control])
            row.heightAnchor.constraint(equalToConstant: 45).isActive = true
            if n > 0 {
                let line = NSBox()
                line.boxType = .custom
                line.borderWidth = 0
                line.fillColor = Theme.line
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    override func updateLayer() {
        layer?.cornerRadius = 12
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Theme.cardEdge.cgColor
    }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let store: Store
    private let recording: (Bool) -> Void
    private var window: NSWindow?

    init(store: Store, recording: @escaping (Bool) -> Void) {
        self.store = store
        self.recording = recording
    }

    func open(focus: Bool = true) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 380),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
            window.title = "Requeue"
            window.titlebarAppearsTransparent = true
            window.backgroundColor = Theme.window
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
            fill()
            window.center()
        }
        guard focus else {
            window?.orderFrontRegardless()
            return
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }

    /// The user can come back from System Settings with a new permission.
    func windowDidBecomeKey(_ notification: Notification) {
        if missing != Self.missingAccess() { fill() }
    }

    private var missing: [Bool] = []
    private static func missingAccess() -> [Bool] { [!AXIsProcessTrusted(), !CGPreflightScreenCaptureAccess()] }

    private func button(_ title: String, _ act: @escaping (NSButton) -> Void) -> NSButton {
        let button = BlockButton(title, act)
        button.bezelStyle = .push
        return button
    }

    private func fill() {
        guard let window else { return }
        missing = Self.missingAccess()

        let open = ShortcutButton("Open clipboard", Preferences.openShortcut) { Preferences.openShortcut = $0 }
        let capture = ShortcutButton("Copy from screen", Preferences.captureShortcut) { Preferences.captureShortcut = $0 }
        for shortcut in [open, capture] { shortcut.recording = recording }
        let login = Switch("Open at login", on: SMAppService.mainApp.status == .enabled) { on in
            do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
                NSAlert(error: error).runModal()
            }
        }

        let keep = NSPopUpButton()
        let choices = [(1, "1 day"), (7, "7 days"), (30, "30 days"), (365, "1 year"), (0, "Never")]
        for (days, name) in choices {
            keep.menu?.addItem(ActionItem(name) { Preferences.keepDays = days })
        }
        keep.selectItem(at: choices.firstIndex { $0.0 == Preferences.keepDays } ?? 2)
        keep.setAccessibilityLabel("Delete items after")

        let ignored = button(Self.ignoredTitle()) { [weak self] in self?.chooseIgnored($0) }
        let delete = button("Delete…") { [weak self] _ in self?.deleteAll() }

        var groups = [
            RowGroup([("Open clipboard", open), ("Copy from screen", capture), ("Open at login", login)]),
            RowGroup([("Delete items after", keep), ("Ignored apps", ignored), ("Delete all items", delete)]),
        ]
        var access: [(String, NSView)] = []
        if missing[0] { access.append(("Paste into other apps", button("Allow…") { _ in Paster.ask() })) }
        if missing[1] { access.append(("Read text on the screen", button("Allow…") { _ in Capture.askForAccess() })) }
        if !access.isEmpty { groups.append(RowGroup(access)) }

        let stack = NSStackView(views: groups)
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 46, left: 20, bottom: 20, right: 20)
        for group in groups { group.widthAnchor.constraint(equalToConstant: 400).isActive = true }
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
    }

    private static func ignoredTitle() -> String {
        let n = Preferences.ignoredApps.count
        return n == 0 ? "None…" : n == 1 ? "1 app…" : "\(n) apps…"
    }

    private func chooseIgnored(_ button: NSButton) {
        let ignored = Preferences.ignoredApps
        var apps: [String: String] = [:]
        for id in ignored {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            apps[id] = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { apps[id] = app.localizedName ?? id }
        }
        let menu = NSMenu()
        for (id, name) in apps.sorted(by: { $0.value.localizedCompare($1.value) == .orderedAscending }) {
            let on = ignored.contains(id)
            menu.addItem(
                ActionItem(name, on: on) {
                    Preferences.ignoredApps = on ? ignored.filter { $0 != id } : ignored + [id]
                    button.title = Self.ignoredTitle()
                })
        }
        menu.popUp(over: button, y: button.bounds.height + 4)
    }

    private func deleteAll() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Delete all items?"
        alert.informativeText = "This also deletes pinned items and items in groups. You cannot undo this."
        alert.addButton(withTitle: "Delete All").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [store] answer in
            guard answer == .alertFirstButtonReturn else { return }
            do { try store.deleteAll() } catch { NSAlert(error: error).runModal() }
        }
    }
}

private final class BlockButton: NSButton {
    private let act: (NSButton) -> Void

    init(_ title: String, _ act: @escaping (NSButton) -> Void) {
        self.act = act
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func fire() { act(self) }
}
