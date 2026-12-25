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
    static let size = NSSize(width: 240, height: 222)
    private static let footer: CGFloat = 36
    private static let header: CGFloat = 40
    private static let margin: CGFloat = 18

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

    private var pill: NSRect { NSRect(x: bounds.maxX - 16 - 66, y: bounds.maxY - 12 - 24, width: 66, height: 24) }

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

    /// The first lines, without the blank lines and the indent that all of them have.
    private static func trimmed(_ body: String) -> String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).lazy.map { $0.prefix(400) }
            .drop { $0.allSatisfy(\.isWhitespace) }.prefix(5)
        let indent = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        return lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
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
        let shape = NSBezierPath(roundedRect: box, xRadius: 18, yRadius: 18)
        Theme.card.setFill()
        shape.fill()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let (band, rest) = box.divided(atDistance: Self.header, from: .minYEdge)
        let content = NSRect(x: rest.minX, y: rest.minY, width: rest.width, height: rest.height - Self.footer)
        drawHeader(item, band)
        let inset = content.insetBy(dx: Self.margin, dy: 14)
        switch item.kind {
        case .text:
            text(Self.trimmed(item.body), inset, .systemFont(ofSize: 14), Theme.ink, spacing: 5, lines: true)
        case .code:
            let code = Self.trimmed(item.body)
            // Lines that end early keep the shape of the code.
            text(
                code, inset, .monospacedSystemFont(ofSize: 12, weight: .regular), Theme.ink, spacing: 5, lines: !code.contains("\n"))
        case .link:
            let host = URL(string: item.body.trimmingCharacters(in: .whitespacesAndNewlines))?.host() ?? item.body
            text(host, NSRect(x: inset.minX, y: inset.minY, width: inset.width, height: 16), .systemFont(ofSize: 12), Theme.mute)
            text(
                item.title, NSRect(x: inset.minX, y: inset.minY + 22, width: inset.width, height: inset.height - 22),
                .systemFont(ofSize: 14, weight: .semibold), Theme.ink, spacing: 3, lines: true)
        case .file:
            let icon: CGFloat = 56, top = content.minY + 16
            thumbnail?.draw(
                in: NSRect(x: content.midX - icon / 2, y: top, width: icon, height: icon),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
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

        let line = NSRect(x: box.minX + Self.margin, y: box.maxY - 27, width: box.width - Self.margin * 2, height: 16)
        let small = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let side: CGFloat = selected ? 72 : item.kind == .image ? 84 : 0
        let left = NSRect(x: line.minX, y: line.minY, width: line.width - side, height: 16)
        pair(item.app, Self.time(item.created), left, small, Theme.mute)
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
            roundedRect: selected ? bounds.insetBy(dx: 1, dy: 1) : box.insetBy(dx: -0.5, dy: -0.5),
            xRadius: selected ? 22 : 18.5, yRadius: selected ? 22 : 18.5)
        ring.lineWidth = selected ? 2 : 1
        ring.stroke()
    }

    /// The color shows the group, and the mark shows the kind.
    private func drawHeader(_ item: Item, _ band: NSRect) {
        let color = group.map { NSColor(hex: $0.color) } ?? Theme.coral, ink = color.onTop
        color.setFill()
        band.fill()

        let mark = Self.mark(item.kind, ink), size = mark.size
        NSGraphicsContext.saveGraphicsState()
        band.clip()
        let turn = NSAffineTransform()
        turn.translateX(by: band.maxX - 26, yBy: band.minY + 25)
        turn.rotate(byDegrees: -10)
        turn.concat()
        mark.draw(
            in: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
            from: .zero, operation: .sourceOver, fraction: 0.3, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        let line = NSRect(x: band.minX + Self.margin, y: band.minY + 11, width: band.width - Self.margin - 60, height: 18)
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        text(item.kind.name, line, font, ink)
        guard let group, namesGroup else { return }
        let left = Self.width(item.kind.name, font) + 8
        text(
            group.name, NSRect(x: line.minX + left, y: line.minY + 1, width: line.width - left, height: 16),
            .systemFont(ofSize: 13, weight: .medium), ink)
    }

    private static var marks: [String: NSImage] = [:]

    /// A symbol takes as long to draw as the rest of the card, so this keeps a bitmap of it.
    private static func mark(_ kind: Kind, _ ink: NSColor) -> NSImage {
        let key = "\(kind) \(ink)"
        if let mark = marks[key] { return mark }
        let symbol = Theme.symbol(kind.symbol, 60, .semibold, in: ink)
        let scale = 56 / max(symbol.size.width, symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        var box = NSRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2)
        let bitmap = symbol.cgImage(forProposedRect: &box, context: nil, hints: nil)
        let mark = bitmap.map { NSImage(cgImage: $0, size: size) } ?? symbol
        marks[key] = mark
        return mark
    }

    private static func width(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    /// A long first part gets shorter, and the last part stays.
    private func pair(_ first: String, _ last: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor) {
        let last = first.isEmpty ? last : " · " + last, end = Self.width(last, font)
        let left = min(Self.width(first, font), rect.width - end)
        text(first, NSRect(x: rect.minX, y: rect.minY, width: left, height: rect.height), font, color)
        text(last, NSRect(x: rect.minX + left, y: rect.minY, width: end, height: rect.height), font, color)
    }
}
