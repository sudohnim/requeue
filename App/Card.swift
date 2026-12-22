import AppKit
import RequeueCore

final class CardItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    var card: CardView { view as! CardView }
    override func loadView() { view = CardView() }
    override func prepareForReuse() {
        super.prepareForReuse()
        card.thumbnail = nil
    }
}

/// One drawn view per card, so a full shelf stays small in memory.
final class CardView: NSView {
    static let size = NSSize(width: 220, height: 208)
    private static let footer: CGFloat = 42
    private static let header: CGFloat = 30

    var item: Item? { didSet { refresh() } }
    var group: Group? { didSet { needsDisplay = true } }
    var selected = false { didSet { refresh() } }
    var thumbnail: NSImage? { didSet { needsDisplay = true } }
    var select: (() -> Void)?
    var paste: (() -> Void)?
    var contextMenu: (() -> NSMenu?)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refresh() {
        needsDisplay = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.map { "\($0.title), \($0.app), \(Self.time($0.created))" })
        setAccessibilitySelected(selected)
    }

    override func accessibilityPerformPress() -> Bool {
        select?()
        paste?()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        select?()
        contextMenu?()?.popUp(over: self, y: 40)
        return true
    }

    private var pill: NSRect { NSRect(x: bounds.maxX - 12 - 66, y: bounds.maxY - 12 - 26, width: 66, height: 26) }

    override func mouseDown(with event: NSEvent) {
        let hit = selected && pill.contains(convert(event.locationInWindow, from: nil))
        select?()
        if hit || event.clickCount == 2 { paste?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        select?()
        return contextMenu?()
    }

    static func time(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func text(
        _ s: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor, spacing: CGFloat = 0, lines: Bool = false,
        align: NSTextAlignment = .natural
    ) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.alignment = align
        style.lineBreakMode = lines ? .byWordWrapping : .byTruncatingTail
        (s as NSString).draw(
            with: rect, options: lines ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : .usesLineFragmentOrigin,
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        // The outline needs 3 points of room inside the view.
        let box = bounds.insetBy(dx: 3, dy: 3)
        let shape = NSBezierPath(roundedRect: box, xRadius: 15, yRadius: 15)
        Theme.card.setFill()
        shape.fill()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        var content = NSRect(x: box.minX, y: box.minY, width: box.width, height: box.height - Self.footer)
        if let group {
            let (band, rest) = content.divided(atDistance: Self.header, from: .minYEdge)
            let color = NSColor(hex: group.color)
            color.setFill()
            band.fill()
            text(
                group.name, NSRect(x: band.minX + 15, y: band.minY + 7, width: band.width - 30, height: 17),
                .systemFont(ofSize: 13, weight: .semibold), color.onTop)
            content = rest
        }
        let inset = content.insetBy(dx: 15, dy: 14)
        switch item.kind {
        case .text:
            text(item.body, inset, .systemFont(ofSize: 14), Theme.ink, spacing: 3, lines: true)
        case .code:
            text(
                item.body, inset, .monospacedSystemFont(ofSize: 12, weight: .regular), Theme.ink, spacing: 4, lines: true)
        case .color:
            let hex = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let color = NSColor(hex: hex)
            color.setFill()
            content.fill()
            text(
                hex, NSRect(x: inset.minX, y: content.maxY - 38, width: inset.width, height: 26),
                .systemFont(ofSize: 20, weight: .semibold), color.onTop)
        case .link:
            let well = NSRect(x: content.minX, y: content.minY, width: content.width, height: content.height - 59)
            Theme.well.setFill()
            well.fill()
            symbol("link", 30, well)
            text(
                item.title, NSRect(x: inset.minX, y: well.maxY + 11, width: inset.width, height: 19),
                .systemFont(ofSize: 14, weight: .semibold), Theme.ink)
            let host = URL(string: item.body.trimmingCharacters(in: .whitespacesAndNewlines))?.host() ?? item.body
            text(
                host, NSRect(x: inset.minX, y: well.maxY + 31, width: inset.width, height: 16),
                .systemFont(ofSize: 12), Theme.mute)
        case .file:
            let path = item.body.split(separator: "\n").first.map(String.init) ?? ""
            let icon: CGFloat = group == nil ? 72 : 56
            let top = content.minY + (group == nil ? 22 : 14)
            NSWorkspace.shared.icon(forFile: path).draw(
                in: NSRect(x: content.midX - icon / 2, y: top, width: icon, height: icon))
            text(
                item.title, NSRect(x: inset.minX, y: top + icon + (group == nil ? 16 : 8), width: inset.width, height: 40),
                .systemFont(ofSize: 14, weight: .medium), Theme.ink, lines: true, align: .center)
        case .image:
            Theme.well.setFill()
            content.fill()
            if let thumbnail {
                let s = thumbnail.size
                let scale = max(content.width / s.width, content.height / s.height)
                let size = NSSize(width: s.width * scale, height: s.height * scale)
                content.clip()
                thumbnail.draw(
                    in: NSRect(
                        x: content.midX - size.width / 2, y: content.midY - size.height / 2, width: size.width,
                        height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let line = NSRect(x: box.minX + 15, y: box.maxY - Self.footer + 13, width: box.width - 30, height: 16)
        let small = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let app = item.kind == .image && !selected ? "\(item.app)  \(item.width) × \(item.height)" : item.app
        text(app, NSRect(x: line.minX, y: line.minY, width: line.width - 68, height: 16), small, Theme.mute)
        if selected {
            Theme.ink.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
            text(
                "Paste ↩", NSRect(x: pill.minX, y: pill.minY + 5, width: pill.width, height: 16),
                .systemFont(ofSize: 12, weight: .medium), Theme.onInk, align: .center)
        } else {
            text(
                Self.time(item.created), NSRect(x: line.maxX - 70, y: line.minY, width: 70, height: 16), small,
                Theme.mute, align: .right)
        }

        (selected ? Theme.coral : Theme.cardEdge).setStroke()
        let edge = selected ? bounds.insetBy(dx: 1.5, dy: 1.5) : box.insetBy(dx: -0.5, dy: -0.5)
        let ring = NSBezierPath(roundedRect: edge, xRadius: 16, yRadius: 16)
        ring.lineWidth = selected ? 3 : 1
        ring.stroke()
    }

    private func symbol(_ name: String, _ size: CGFloat, _ rect: NSRect) {
        let image = Theme.symbol(name, size, .light).withSymbolConfiguration(.init(paletteColors: [Theme.ink]))!
        image.draw(
            in: NSRect(
                x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2, width: image.size.width,
                height: image.size.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
