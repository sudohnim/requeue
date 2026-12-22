import AppKit

/// A borderless button with a rounded hover and selected state.
final class PillButton: NSButton {
    var selected = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(selected ? "selected" : nil)
        }
    }
    var tint: NSColor = Theme.ink { didSet { restyle() } }
    private let radius: CGFloat
    private let fixed: NSSize?
    private var label: String
    private var hovering = false { didSet { needsDisplay = true } }
    private let act: (PillButton) -> Void

    init(
        _ label: String, image: NSImage? = nil, icon: NSSize? = nil, radius: CGFloat = 9,
        act: @escaping (PillButton) -> Void
    ) {
        self.label = label
        self.radius = radius
        self.act = act
        fixed = icon
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = icon != nil ? .imageOnly : image == nil ? .noImage : .imageLeading
        imageHugsTitle = true
        self.image = image
        if icon != nil {
            toolTip = label
            setAccessibilityLabel(label)
        }
        target = self
        action = #selector(fire)
        restyle()
    }

    required init?(coder: NSCoder) { nil }

    func setLabel(_ label: String) {
        self.label = label
        restyle()
        invalidateIntrinsicContentSize()
    }

    private func restyle() {
        contentTintColor = tint
        guard fixed == nil else {
            title = ""
            return
        }
        attributedTitle = NSAttributedString(
            string: image != nil ? " " + label : label,
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: tint])
    }

    override var intrinsicContentSize: NSSize {
        if let fixed { return fixed }
        let size = super.intrinsicContentSize
        return NSSize(width: ceil(size.width) + 22, height: 32)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || hovering {
            (selected ? Theme.selected : Theme.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func fire() { act(self) }
}

/// NSSwitch cannot take a tint, so this draws the same control in coral.
final class Switch: NSButton {
    private let act: (Bool) -> Void

    init(_ label: String, on: Bool, act: @escaping (Bool) -> Void) {
        self.act = act
        super.init(frame: .zero)
        setButtonType(.toggle)
        isBordered = false
        title = ""
        state = on ? .on : .off
        setAccessibilityLabel(label)
        setAccessibilitySubrole(.switch)
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 22) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill() }
    @objc private func fire() { act(state == .on) }

    override func draw(_ dirtyRect: NSRect) {
        (state == .on ? Theme.coral : Theme.off).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: state == .on ? bounds.maxX - 20 : 2, y: 2, width: 18, height: 18)).fill()
    }
}

final class ActionItem: NSMenuItem {
    private let act: () -> Void

    init(_ title: String, key: String = "", on: Bool = false, image: NSImage? = nil, act: @escaping () -> Void) {
        self.act = act
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        state = on ? .on : .off
        self.image = image
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { act() }
}

extension NSMenu {
    /// Opens at `y` below the top of the view, or higher when the screen has no room below.
    func popUp(over view: NSView, y: CGFloat) {
        guard let window = view.window, let screen = window.screen else { return }
        let top = window.convertPoint(toScreen: view.convert(NSPoint(x: 0, y: view.isFlipped ? y : view.bounds.maxY - y), to: nil))
        let point = NSPoint(x: top.x, y: max(top.y, screen.frame.minY + size.height + 8))
        popUp(positioning: nil, at: view.convert(window.convertPoint(fromScreen: point), from: nil), in: view)
    }
}

func askForName(_ title: String, _ value: String = "") -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: value.isEmpty ? "Create" : "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    field.stringValue = value
    field.placeholderString = "Name"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.window.level = .screenSaver + 2
    NSApp.activate()
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
}
