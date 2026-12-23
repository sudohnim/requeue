import AppKit

func label(_ text: String, _ font: NSFont, _ color: NSColor = Theme.ink) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = font
    label.textColor = color
    label.isSelectable = false
    return label
}

/// A large button for the main step of a page.
final class LargeButton: NSButton {
    private let act: () -> Void
    private let fill: NSColor, ink: NSColor, width: CGFloat
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ title: String, _ image: NSImage? = nil, fill: NSColor = Theme.ink, ink: NSColor = Theme.onInk, width: CGFloat = 250,
        act: @escaping () -> Void) {
        self.act = act
        self.fill = fill
        self.ink = ink
        self.width = width
        super.init(frame: .zero)
        self.title = title
        self.image = image
        isBordered = false
        target = self
        action = #selector(fire)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: width, height: 40) }
    /// Vibrancy makes the text gray.
    override var allowsVibrancy: Bool { false }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    @objc private func fire() { act() }
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        shape.fill()
        if hovering || isHighlighted {
            ink.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
            shape.fill()
        }
        Theme.cardEdge.setStroke()
        shape.stroke()
        let text = NSAttributedString(
            string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: ink])
        let size = text.size(), icon = image?.size ?? .zero, gap: CGFloat = image == nil ? 0 : 9
        let x = bounds.midX - (icon.width + gap + size.width) / 2
        image?.draw(
            in: NSRect(x: x, y: bounds.midY - icon.height / 2, width: icon.width, height: icon.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        text.draw(at: NSPoint(x: x + icon.width + gap, y: bounds.midY - size.height / 2))
    }
}

/// Taco, a few words, and what to do.
class Banner: NSStackView {
    init(_ title: String, _ text: String, _ control: NSView) {
        super.init(frame: .zero)
        let mascot = NSImageView(image: Octopus.image(96))
        let text = label(text, .systemFont(ofSize: 13), Theme.mute)
        text.widthAnchor.constraint(equalToConstant: 330).isActive = true
        let words = NSStackView(views: [label(title, .systemFont(ofSize: 20, weight: .semibold)), text])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 6
        setViews([mascot, words, control], in: .center)
        setCustomSpacing(20, after: mascot)
        setCustomSpacing(56, after: words)
        heightAnchor.constraint(equalToConstant: 148).isActive = true
    }

    required init?(coder: NSCoder) { nil }
}

/// The sign-in page. The browser does the rest.
final class LoginView: Banner {
    static let title = "Use Requeue on all your Macs"
    static let text = "You choose the groups that sync. This Mac locks each copy before it leaves, so nobody else can read it."

    init() { super.init(Self.title, Self.text, SignInButtons()) }

    required init?(coder: NSCoder) { nil }
}

final class SignInButtons: NSStackView {
    private let hint = label("", .systemFont(ofSize: 13), Theme.mute)

    init() {
        super.init(frame: .zero)
        let apple = Theme.symbol("apple.logo", 16, .medium).withSymbolConfiguration(.init(paletteColors: [Theme.onInk]))!
        orientation = .vertical
        spacing = 10
        setViews([
            LargeButton("Continue with Apple", apple) { [weak self] in self?.start(.apple) },
            LargeButton("Continue with Google", Self.google(17), fill: Theme.card, ink: Theme.ink) { [weak self] in
                self?.start(.google)
            }, hint,
        ], in: .center)
        hint.stringValue = Account.failed ? "The sign-in did not finish. Try again." : "Your browser opens to sign in."
        if Account.failed { hint.textColor = Theme.coral }
    }

    required init?(coder: NSCoder) { nil }

    private func start(_ provider: Account.Provider) {
        hint.stringValue = "Continue in your browser."
        hint.textColor = Theme.mute
        Account.signIn(with: provider)
    }

    /// The Google logo, on a 48 × 48 grid.
    private static func google(_ size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let parts: [(String, CGFloat, CGFloat)] = [
                ("#4285F4", -46, 2), ("#34A853", 226, 314), ("#FBBC05", 154, 226), ("#EA4335", 44, 154),
            ]
            let scale = size / 48
            for (color, from, to) in parts {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: 24 * scale, y: 24 * scale), radius: 18.5 * scale, startAngle: from, endAngle: to)
                arc.lineWidth = 9 * scale
                NSColor(hex: color).setStroke()
                arc.stroke()
            }
            NSColor(hex: "#4285F4").setFill()
            NSRect(x: 24 * scale, y: 19.5 * scale, width: 23 * scale, height: 9 * scale).fill()
            return true
        }
    }
}
