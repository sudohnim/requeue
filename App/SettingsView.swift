import AppKit
import RequeueCore

/// A button that shows a shortcut and records a new one.
final class ShortcutButton: NSButton {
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
        max(s.count == 1 ? 24 : 34, ceil((s as NSString).size(withAttributes: [.font: font14]).width) + 12)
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
                withAttributes: [.font: font14, .foregroundColor: active ? Theme.alert : Theme.ink])
            x = box.maxX + 4
        }
    }
}

/// Row lists start at the top.
private final class TopClip: NSClipView {
    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
}

final class RowGroup: NSView {
    override var wantsUpdateLayer: Bool { true }
    private(set) var titles: [NSTextField] = []

    init(_ rows: [(String, NSView)], truncates: Bool = false, slots: Int? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = Shelf()
        scroll.drawsBackground = false
        scroll.verticalScrollElasticity = rows.count > 4 ? .allowed : .none
        scroll.contentView = TopClip()
        scroll.contentView.drawsBackground = false
        scroll.documentView = stack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: CGFloat((slots ?? min(rows.count, 4)) * 49 - 1)),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
        for (n, (label, control)) in rows.enumerated() {
            let title = NSTextField(labelWithString: label)
            title.font = .systemFont(ofSize: 13)
            title.textColor = Theme.ink
            titles.append(title)
            title.lineBreakMode = .byTruncatingTail
            title.setContentCompressionResistancePriority(truncates ? .defaultLow : .required, for: .horizontal)
            let row = NSStackView(views: [title, NSView(), control])
            row.heightAnchor.constraint(equalToConstant: 48).isActive = true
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
        layer?.cornerRadius = 18
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Theme.cardEdge.cgColor
    }
}

/// The settings in the main panel. Each open makes a new view, so that it shows the current state.
final class SettingsView: NSStackView {
    /// The panel listens, because Esc then ends the recording only.
    var recording: ((Bool) -> Void)?
    private let store: Store
    private let delete = NSStackView()
    private var question: NSTextField?

    init(
        store: Store, sync: Sync, saves: Bool, setSaves: @escaping (Bool) -> Void, recorder: @escaping (Bool) -> Void,
        openSync: @escaping () -> Void, openPlan: (() -> Void)?, tutorial: @escaping () -> Void
    ) {
        self.store = store
        super.init(frame: .zero)
        spacing = 12

        let open = ShortcutButton("Open Requeue", Preferences.openShortcut) { Preferences.openShortcut = $0 }
        let capture = ShortcutButton("Copy from screen", Preferences.captureShortcut) { Preferences.captureShortcut = $0 }
        for shortcut in [open, capture] {
            shortcut.recording = { [weak self] on in
                recorder(on)
                self?.recording?(on)
            }
        }
        let login = Switch("Open at login", on: System.opensAtLogin()) { on in
            do { try System.setOpensAtLogin(on) } catch { System.report("the login item did not change", error) }
        }

        let copies = popUp(
            "Copy from screen as", [(Captures.text, "Text"), (.image, "Image"), (.both, "Both")],
            Preferences.captures) { Preferences.captures = $0 }
        let pastes = Switch("Paste into the active app", on: Preferences.pastes) { Preferences.pastes = $0 }
        let keep = popUp(
            "Delete items after", [(1, "1 day"), (7, "7 days"), (30, "30 days"), (365, "1 year"), (0, "Never")],
            Preferences.keepDays) { Preferences.keepDays = $0 }
        let look = popUp(
            "Appearance", [(nil, "System"), (NSAppearance.Name.aqua, "Light"), (.darkAqua, "Dark")],
            Preferences.appearance) { Preferences.appearance = $0 }
        let app = NSStackView(views: [
            button("Tutorial", "Open tutorial", tutorial), BlockButton("Quit") { _ in System.quit() },
        ])
        if let openPlan { app.insertView(button("Plan", "Open plan", openPlan), at: 0, in: .leading) }
        app.spacing = 8
        let ignored = BlockButton(Self.ignoredTitle()) { [weak self] in self?.chooseIgnored($0) }
        delete.spacing = 8
        askToDelete(false)

        let columns = [
            RowGroup([
                ("Open Requeue", open), ("Copy from screen", capture), ("Copy from screen as", copies),
                ("Paste into the active app", pastes),
            ], slots: 4),
            RowGroup([
                ("Save new copies", Switch("Save new copies", on: saves, act: setSaves)), ("Ignored apps", ignored),
                ("Delete items after", keep), ("Delete all items", delete),
            ], slots: 4),
            RowGroup([
                ("Sync", account(sync, openSync)), ("Permissions", permissions()),
                ("Share usage data", Switch("Share usage data", on: Preferences.sharesUsage) { Preferences.sharesUsage = $0 }),
            ], slots: 4),
            RowGroup([("Appearance", look), ("Open at login", login), ("Requeue", app)], slots: 4),
        ]
        question = columns[1].titles[3]
        setViews(columns, in: .center)
        for column in columns {
            let width = column.widthAnchor.constraint(equalToConstant: 360)
            // Below the priority of the window size, so that the panel never grows.
            width.priority = .windowSizeStayPut - 2
            // On a small screen, a column with long buttons takes more room.
            let equal = column.widthAnchor.constraint(equalTo: columns[0].widthAnchor)
            equal.priority = .windowSizeStayPut - 1
            NSLayoutConstraint.activate([width, equal])
        }
    }

    required init?(coder: NSCoder) { nil }

    private func popUp<T: Equatable>(
        _ label: String, _ choices: [(T, String)], _ now: T, _ save: @escaping (T) -> Void
    ) -> NSPopUpButton {
        let button = NSPopUpButton()
        for (value, name) in choices { button.menu?.addItem(ActionItem(name) { save(value) }) }
        button.selectItem(at: choices.firstIndex { $0.0 == now } ?? 0)
        button.setAccessibilityLabel(label)
        return button
    }

    private func account(_ sync: Sync, _ open: @escaping () -> Void) -> NSView {
        guard sync.look.stage != .signedOut else { return button("Sign In…", "Sign In…", open) }
        let row = NSStackView(views: [SyncStatus(sync), button("Open", "Open sync", open)])
        row.spacing = 8
        return row
    }

    private func button(_ title: String, _ label: String, _ act: @escaping () -> Void) -> NSView {
        let button = BlockButton(title) { _ in act() }
        button.setAccessibilityLabel(label)
        return button
    }

    private func permissions() -> NSView {
        var missing: [NSView] = []
        if !System.canPaste() { missing.append(button("Allow Pasting…", "Allow pasting", Paster.ask)) }
        if !System.canCapture() { missing.append(button("Allow Screen…", "Allow screen reading", Capture.askForAccess)) }
        guard missing.isEmpty else { return NSStackView(views: missing) }
        let done = NSTextField(labelWithString: "Allowed")
        done.textColor = Theme.mute
        return done
    }

    /// The question replaces the button, because a dialog closes the panel.
    private func askToDelete(_ asking: Bool) {
        question?.stringValue = asking ? (Preferences.account == nil ? "Groups too. No undo." : "On all Macs. No undo.") : "Delete all items"
        guard asking else {
            return delete.setViews([BlockButton("Delete…") { [weak self] _ in self?.askToDelete(true) }], in: .trailing)
        }
        let all = BlockButton("Delete All") { [weak self] _ in
            guard let self else { return }
            do { try self.store.deleteAll() } catch { System.report("the items were not deleted", error) }
            self.askToDelete(false)
        }
        all.attributedTitle = NSAttributedString(
            string: all.title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.alert])
        delete.setViews([BlockButton("Cancel") { [weak self] _ in self?.askToDelete(false) }, all], in: .trailing)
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
}

final class BlockButton: NSButton {
    private let act: (NSButton) -> Void

    init(_ title: String, _ act: @escaping (NSButton) -> Void) {
        self.act = act
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func fire() { act(self) }
}
