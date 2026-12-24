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
    var label: String { didSet { restyle() } }
    private var hovering = false { didSet { needsDisplay = true } }
    private let act: (PillButton) -> Void
    /// Called when the pointer enters or leaves. It replaces the slow system tooltip.
    var hover: ((PillButton, Bool) -> Void)? { didSet { toolTip = nil } }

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

    /// A symbol image adds insets that make the button taller than its size.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        hover?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        hover?(self, false)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func fire() { act(self) }

    override func accessibilityPerformShowMenu() -> Bool {
        menu?.popUp(over: self, y: bounds.height + 4)
        return menu != nil
    }
}

/// A filled shape around a text field without a border.
func pill(_ field: NSTextField, _ fill: NSColor, radius: CGFloat, height: CGFloat) -> NSBox {
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.translatesAutoresizingMaskIntoConstraints = false
    let box = NSBox()
    box.boxType = .custom
    box.borderWidth = 0
    box.cornerRadius = radius
    box.contentViewMargins = .zero
    box.fillColor = fill
    box.addSubview(field)
    NSLayoutConstraint.activate([
        box.heightAnchor.constraint(equalToConstant: height),
        field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
        field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
        field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
    ])
    return box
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

    required init(coder: NSCoder) {
        act = {}
        super.init(coder: coder)
    }
    @objc private func fire() { act() }
}

extension NSMenu {
    /// Opens at `y` below the top of the view, or higher when the screen has no room below.
    func popUp(over view: NSView, y: CGFloat) {
        guard let window = view.window, let screen = window.screen else { return }
        let top = window.convertPoint(toScreen: view.convert(NSPoint(x: 0, y: view.isFlipped ? y : view.bounds.maxY - y), to: nil))
        let point = NSPoint(x: top.x, y: max(top.y, screen.frame.minY + size.height + 8))
        System.showMenu(self, view.convert(window.convertPoint(fromScreen: point), from: nil), view)
    }
}

/// A small label that shows below a control, or above it when there is no room.
final class Tip {
    private var panel: NSPanel?

    func show(_ text: String, at spot: NSRect, on screen: NSScreen?, level: NSWindow.Level) {
        hide()
        guard let screen = screen?.frame else { return }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.onInk
        label.sizeToFit()
        let size = NSSize(width: ceil(label.frame.width) + 18, height: 26)
        label.setFrameOrigin(NSPoint(x: 9, y: (size.height - label.frame.height) / 2))
        let back = NSBox(frame: NSRect(origin: .zero, size: size))
        back.boxType = .custom
        back.borderWidth = 0
        back.cornerRadius = 7
        back.contentViewMargins = .zero
        back.fillColor = Theme.ink
        back.addSubview(label)

        let below = spot.minY - 6 - size.height
        let y = below >= screen.minY + 4 ? below : spot.maxY + 6
        let x = min(max(spot.midX - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4)
        let panel = NSPanel(
            contentRect: NSRect(x: x.rounded(), y: y, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = level + 1
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true
        panel.contentView = back
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

func askForName(_ title: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: "Create")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
    field.placeholderString = "Name"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.window.level = .screenSaver + 2
    System.activate()
    guard System.ask(alert) == .alertFirstButtonReturn else { return nil }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
}
