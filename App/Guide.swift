import AppKit
import RequeueCore

private final class GuideWindow: NSWindow {
    override var canBecomeKey: Bool { System.takesKeys }
}

/// The picture that a person copies text from. Its text cannot be selected.
private final class Receipt: NSView {
    static let words = "Two tacos, extra salsa"
    override var intrinsicContentSize: NSSize { NSSize(width: 300, height: 92) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(hex: "#F5C642").setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        let text = NSAttributedString(
            string: Self.words,
            attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: NSColor(hex: "#17181A")])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// The dots that show how far the person is.
private final class Dots: NSView {
    var step = 0 { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Guide.Step.allCases.count) * 14 - 8, height: 6) }

    override func draw(_ dirtyRect: NSRect) {
        for n in Guide.Step.allCases.indices {
            (n == step ? Theme.coral : Theme.off).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(n) * 14, y: 0, width: 6, height: 6)).fill()
        }
    }
}

/// Taco shows a new person each part of the app, and the person tries it at once.
final class Guide: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Step: Int, CaseIterable { case hello, copy, paste, screen, sync, end }
    static let size = NSSize(width: 560, height: 430)
    /// The part of the screen that the main panel can use.
    private static let below: CGFloat = 300

    private let store: Store
    private let showPanel: (Page?) -> Void
    private let recorder: (Bool) -> Void
    private let window = GuideWindow(
        contentRect: NSRect(origin: .zero, size: Guide.size), styleMask: [.titled, .closable, .fullSizeContentView],
        backing: .buffered, defer: true)
    private let taco = NSImageView(image: Octopus.image(92))
    private let title = label("", .systemFont(ofSize: 24, weight: .semibold))
    private let text = label("", .systemFont(ofSize: 14), Theme.mute)
    private let stage = NSStackView()
    private let dots = Dots()
    private var top: NSLayoutConstraint!
    private var back: PillButton!
    private var next: LargeButton!
    private var allow: BlockButton?
    private var step = Step.hello
    private var done = false
    private var last: String?
    private var timer: Timer?

    var isOpen: Bool { window.isVisible }
    var closed: (() -> Void)?

    init(store: Store, showPanel: @escaping (Page?) -> Void, recorder: @escaping (Bool) -> Void) {
        self.store = store
        self.showPanel = showPanel
        self.recorder = recorder
        super.init()
        window.title = "Welcome to Requeue"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.delegate = self
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        back = PillButton("Back") { [weak self] _ in self?.move(-1) }
        next = LargeButton("", width: 130) { [weak self] in self?.move(1) }
        next.keyEquivalent = "\r"
        for part in [title, text] { part.alignment = .center }
        stage.orientation = .vertical
        stage.spacing = 12
        taco.wantsLayer = true
        let content = window.contentView!
        for view in [taco, title, text, stage, back!, dots, next!] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        top = taco.topAnchor.constraint(equalTo: content.topAnchor)
        NSLayoutConstraint.activate([
            top,
            taco.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            title.topAnchor.constraint(equalTo: taco.bottomAnchor, constant: 12),
            title.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            text.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            text.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            text.widthAnchor.constraint(equalToConstant: 400),
            stage.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stage.centerYAnchor.constraint(equalTo: content.topAnchor, constant: 288),
            back.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            dots.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            next.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            next.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(look), name: Store.changed, object: nil)
    }

    // MARK: Open and close

    func open(_ first: Step = .hello) {
        let mouse = System.mouse()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? .main else { return }
        let room = screen.visibleFrame
        // The main panel needs the bottom of the screen.
        let low = min(room.minY + Self.below, room.maxY - Self.size.height)
        window.setFrameOrigin(
            NSPoint(x: room.midX - Self.size.width / 2, y: (low + room.maxY - Self.size.height) / 2))
        show(first)
        System.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // macOS sends no event for a new permission.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.look() }
    }

    /// Shows the result of a sign-in.
    func refresh() { open(step) }

    /// macOS can restart the app for a permission, so only a close ends the guide.
    func windowWillClose(_ notification: Notification) {
        window.makeFirstResponder(nil)
        timer?.invalidate()
        timer = nil
        Preferences.guideStep = 0
        Preferences.welcomed = true
        Analytics.send("guide closed", ["step": "\(step)"])
        // The window is still visible here.
        DispatchQueue.main.async { [weak self] in self?.closed?() }
    }

    // MARK: Steps

    private func move(_ by: Int) {
        guard let new = Step(rawValue: step.rawValue + by) else { return window.close() }
        show(new)
        guard new == .paste, by > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, step == .paste, isOpen else { return }
            showPanel(nil)
        }
    }

    private func show(_ new: Step) {
        // This ends a shortcut recording.
        window.makeFirstResponder(nil)
        step = new
        done = false
        allow = nil
        Preferences.guideStep = new.rawValue
        last = newest?.uuid
        dots.step = new.rawValue
        back.isHidden = new == .hello
        top.constant = new == .hello ? 88 : 36
        next.title = "Continue"
        switch new {
        case .hello:
            say("Hi, I’m Taco.", "I remember what you copy, so you don’t have to.\nLet me show you around.")
            set([])
            next.title = "Show Me"
        case .copy:
            say("Copy something", "This line is selected. Press ⌘C to copy it.")
            let line = field("Tacos taste better on a Tuesday.", "Text to copy")
            line.isEditable = false
            line.isSelectable = true
            set([well(line)])
            line.selectText(nil)
        case .paste:
            let how = Preferences.pastes ? "Press Return to paste the first one here." : "Press Return to copy the first one, then ⌘V."
            say("Get it back", "Your copies come up from the bottom of the screen.\n\(how)")
            let line = field("", "Paste here")
            line.placeholderString = "Paste here"
            line.delegate = self
            allow = System.canPaste() || !Preferences.pastes ? nil : BlockButton("Allow Pasting…") { _ in Paster.ask() }
            let open = shortcut("Open Requeue", Preferences.openShortcut) { Preferences.openShortcut = $0 }
            set([well(line), row("Open them with", open), allow])
            window.makeFirstResponder(line)
        case .screen:
            say("Copy what you can’t select", "Press the shortcut, then drag over the picture.")
            allow = System.canCapture() ? nil : BlockButton("Allow Screen Reading…") { _ in Capture.askForAccess() }
            let copy = shortcut("Copy from screen", Preferences.captureShortcut) { Preferences.captureShortcut = $0 }
            set([Receipt(), allow ?? copy])
        case .sync:
            if let account = Preferences.account {
                say("You’re signed in", account)
                set([BlockButton("Choose Groups…") { [showPanel] _ in showPanel(.sync) }])
            } else {
                say(LoginView.title, LoginView.text)
                set([SignInButtons()])
                next.title = "Not Now"
            }
        case .end:
            say("That’s everything.", "I’m in the menu bar when you need me.")
            let login = Switch("Open at login", on: System.opensAtLogin()) { on in
                do { try System.setOpensAtLogin(on) } catch { System.report("the login item did not change", error) }
            }
            let share = Switch("Share usage data", on: Preferences.sharesUsage) { Preferences.sharesUsage = $0 }
            let open = shortcut("Open Requeue", Preferences.openShortcut) { Preferences.openShortcut = $0 }
            let copy = shortcut("Copy from screen", Preferences.captureShortcut) { Preferences.captureShortcut = $0 }
            set([row("Open your copies", open), row("Copy from the screen", copy), row("Open me at login", login), row("Share usage and crash data", share)])
            next.title = "Done"
        }
        wave()
    }

    private var newest: Item? { try? store.items(limit: 1).first }

    /// Sees what the person did, and answers.
    @objc private func look() {
        guard isOpen else { return }
        if allow != nil, step == .paste ? System.canPaste() : System.canCapture() {
            show(step)
            System.activate()
            window.makeKeyAndOrderFront(nil)
        }
        guard !done, let item = newest, item.uuid != last else { return }
        if step == .copy { finish("Got it!", "That copy is safe with me.") }
        if step == .screen, item.app == "Screen" {
            finish("I can read that!", item.kind == .image ? "I kept the picture." : "“\(item.title.prefix(60))”")
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        if !done { finish("There it is!", "That works in every app.") }
    }

    private func finish(_ new: String, _ more: String) {
        done = true
        say(new, more)
        wave()
    }

    // MARK: Parts

    private func say(_ new: String, _ more: String) {
        title.stringValue = new
        text.stringValue = more
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: "\(new) \(more)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func set(_ views: [NSView?]) { stage.setViews(views.compactMap { $0 }, in: .center) }

    private func field(_ value: String, _ name: String) -> NSTextField {
        let field = NSTextField(string: value)
        field.font = .systemFont(ofSize: 15)
        field.alignment = .center
        field.setAccessibilityLabel(name)
        return field
    }

    private func well(_ field: NSTextField) -> NSView {
        let box = pill(field, Theme.well, radius: 10, height: 40)
        box.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return box
    }

    private func shortcut(_ name: String, _ now: Shortcut, save: @escaping (Shortcut) -> Void) -> ShortcutButton {
        let button = ShortcutButton(name, now, save: save)
        button.recording = recorder
        return button
    }

    private func row(_ name: String, _ control: NSView) -> NSView {
        let row = NSStackView(views: [label(name, .systemFont(ofSize: 13)), NSView(), control])
        row.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return row
    }

    private func wave() {
        guard let layer = taco.layer, !System.reducesMotion() else { return }
        let half = CGSize(width: layer.bounds.width / 2, height: layer.bounds.height / 2)
        let sway = CAKeyframeAnimation(keyPath: "transform")
        sway.values = [0, 0.16, -0.13, 0.1, -0.06, 0].map { angle -> CATransform3D in
            let turn = CATransform3DMakeTranslation(half.width, half.height, 0)
            return CATransform3DTranslate(CATransform3DRotate(turn, angle, 0, 0, 1), -half.width, -half.height, 0)
        }
        sway.duration = 1.1
        sway.calculationMode = .cubic
        layer.add(sway, forKey: "wave")
    }
}
