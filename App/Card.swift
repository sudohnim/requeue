import AppKit
import RequeueCore

extension Kind {
    var name: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .image: "photo.fill"
        case .file: "doc.fill"
        }
    }
}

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
    static let size = NSSize(width: 224, height: 212)
    private static let footer: CGFloat = 34
    private static let header: CGFloat = 48

    var item: Item? { didSet { refresh() } }
    var group: Group? { didSet { needsDisplay = true } }
    /// Off inside a group, where each card has the same name.
    var namesGroup = true { didSet { needsDisplay = true } }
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
        setAccessibilityLabel(item.map { "\($0.title), \($0.kind.name), \($0.app), \(Self.time($0.created))" })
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

    private var pill: NSRect { NSRect(x: bounds.maxX - 14 - 66, y: bounds.maxY - 10 - 24, width: 66, height: 24) }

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
        // The outline and its gap need 5 points of room inside the view.
        let box = bounds.insetBy(dx: 5, dy: 5)
        let shape = NSBezierPath(roundedRect: box, xRadius: 15, yRadius: 15)
        Theme.card.setFill()
        shape.fill()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let (band, rest) = box.divided(atDistance: Self.header, from: .minYEdge)
        let content = NSRect(x: rest.minX, y: rest.minY, width: rest.width, height: rest.height - Self.footer)
        drawHeader(item, band)
        let inset = content.insetBy(dx: 15, dy: 12)
        switch item.kind {
        case .text:
            text(item.body, inset, .systemFont(ofSize: 14), Theme.ink, spacing: 3, lines: true)
        case .code:
            text(
                item.body, inset, .monospacedSystemFont(ofSize: 12, weight: .regular), Theme.ink, spacing: 4, lines: true)
        case .link:
            let well = NSRect(x: content.minX, y: content.minY, width: content.width, height: content.height - 59)
            Theme.well.setFill()
            well.fill()
            symbol("link", 26, well)
            text(
                item.title, NSRect(x: inset.minX, y: well.maxY + 11, width: inset.width, height: 19),
                .systemFont(ofSize: 14, weight: .semibold), Theme.ink)
            let host = URL(string: item.body.trimmingCharacters(in: .whitespacesAndNewlines))?.host() ?? item.body
            text(
                host, NSRect(x: inset.minX, y: well.maxY + 31, width: inset.width, height: 16),
                .systemFont(ofSize: 12), Theme.mute)
        case .file:
            let path = item.body.split(separator: "\n").first.map(String.init) ?? ""
            let icon: CGFloat = 56, top = content.minY + 12
            NSWorkspace.shared.icon(forFile: path).draw(
                in: NSRect(x: content.midX - icon / 2, y: top, width: icon, height: icon))
            text(
                item.title, NSRect(x: inset.minX, y: top + icon + 8, width: inset.width, height: 40),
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

        let line = NSRect(x: box.minX + 15, y: box.maxY - 25, width: box.width - 30, height: 16)
        let small = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        text(item.app, NSRect(x: line.minX, y: line.minY, width: line.width - 80, height: 16), small, Theme.mute)
        if selected {
            Theme.ink.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
            text(
                "Paste ↩", NSRect(x: pill.minX, y: pill.minY + 4, width: pill.width, height: 16),
                .systemFont(ofSize: 12, weight: .medium), Theme.onInk, align: .center)
        } else if item.kind == .image {
            text("\(item.width) × \(item.height)", line, small, Theme.mute, align: .right)
        }

        (selected ? Theme.ink : Theme.cardEdge).setStroke()
        let ring = NSBezierPath(
            roundedRect: selected ? bounds.insetBy(dx: 1.5, dy: 1.5) : box.insetBy(dx: -0.5, dy: -0.5),
            xRadius: selected ? 18.5 : 15.5, yRadius: selected ? 18.5 : 15.5)
        ring.lineWidth = selected ? 3 : 1
        ring.stroke()
    }

    /// The color shows the group, and the mark shows the kind.
    private func drawHeader(_ item: Item, _ band: NSRect) {
        let color = group.map { NSColor(hex: $0.color) } ?? Theme.coral, ink = color.onTop
        color.setFill()
        band.fill()

        let mark = Theme.symbol(item.kind.symbol, 60, .semibold).withSymbolConfiguration(.init(paletteColors: [ink]))!
        let scale = 66 / max(mark.size.width, mark.size.height)
        let size = NSSize(width: mark.size.width * scale, height: mark.size.height * scale)
        NSGraphicsContext.saveGraphicsState()
        band.clip()
        let turn = NSAffineTransform()
        turn.translateX(by: band.maxX - 26, yBy: band.minY + 30)
        turn.rotate(byDegrees: -10)
        turn.concat()
        mark.draw(
            in: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
            from: .zero, operation: .sourceOver, fraction: 0.3, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        let x = band.minX + 15, y = band.minY + 26, room = band.width - 15 - 64
        text(
            item.kind.name, NSRect(x: x, y: band.minY + 7, width: room, height: 18),
            .systemFont(ofSize: 14, weight: .semibold), ink)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        // A long group name gets shorter, and the time stays.
        var time = Self.time(item.created), left: CGFloat = 0
        if let group, namesGroup {
            time = " · " + time
            left = min(width(group.name), room - width(time))
            text(group.name, NSRect(x: x, y: y, width: left, height: 15), font, ink)
        }
        text(time, NSRect(x: x + left, y: y, width: width(time), height: 15), font, ink)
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
