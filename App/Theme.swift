import AppKit

extension NSColor {
    convenience init(hex: String) {
        let v = UInt32(hex.dropFirst().prefix(6), radix: 16) ?? 0
        self.init(
            srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255,
            alpha: 1)
    }

    /// The text color that reads best on this color.
    var onTop: NSColor {
        redComponent * 0.299 + greenComponent * 0.587 + blueComponent * 0.114 > 0.6 ? NSColor(hex: "#17181A") : .white
    }

    static func pair(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

enum Theme {
    static let coral = NSColor(hex: "#E4573D")
    static let coralLight = NSColor(hex: "#FF9B85")
    static let ink = NSColor.pair(NSColor(hex: "#17181A"), NSColor(hex: "#F2F3F5"))
    static let mute = NSColor.pair(NSColor(hex: "#62656B"), NSColor(hex: "#A6AAB2"))
    /// Small text on the glass, which is lighter than a card in dark mode.
    static let onGlass = NSColor.pair(NSColor(hex: "#54575D"), NSColor(hex: "#D3D6DB"))
    /// Coral is too weak for small text.
    static let alert = NSColor.pair(NSColor(hex: "#BF3A22"), coralLight)
    static let line = NSColor.pair(NSColor(hex: "#EAEBED"), NSColor(hex: "#3A3C41"))
    static let card = NSColor.pair(.white, NSColor(hex: "#2A2C30"))
    static let cardEdge = NSColor.pair(NSColor(white: 0.09, alpha: 0.09), NSColor(white: 1, alpha: 0.10))
    static let well = NSColor.pair(NSColor(hex: "#EEF0F3"), NSColor(hex: "#35373C"))
    static let glass = NSColor.pair(NSColor(hex: "#F3F4F6").withAlphaComponent(0.25), NSColor(hex: "#1E2023").withAlphaComponent(0.20))
    static let hover = NSColor.pair(NSColor(white: 0.09, alpha: 0.06), NSColor(white: 1, alpha: 0.08))
    static let selected = NSColor.pair(NSColor(white: 0.09, alpha: 0.10), NSColor(white: 1, alpha: 0.16))
    static let off = NSColor.pair(NSColor(hex: "#A9ADB4"), NSColor(hex: "#5A5D64"))
    static let onInk = NSColor.pair(.white, NSColor(hex: "#17181A"))

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))!
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, in color: NSColor) -> NSImage {
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(look)!
    }

    static func dot(_ hex: String, _ size: CGFloat = 9, checked: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor(hex: hex).setFill()
            NSBezierPath(ovalIn: rect).fill()
            guard checked else { return true }
            let check = NSBezierPath()
            check.move(to: NSPoint(x: size * 0.29, y: size * 0.5))
            check.line(to: NSPoint(x: size * 0.44, y: size * 0.34))
            check.line(to: NSPoint(x: size * 0.71, y: size * 0.67))
            check.lineWidth = size * 0.1
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            NSColor(hex: hex).onTop.setStroke()
            check.stroke()
            return true
        }
    }
}

/// The mascot, on a 32 × 32 grid with the origin at the top left.
enum Octopus {
    static let eyeLine: CGFloat = 14.2
    static let edge: CGFloat = 17.43

    static func head() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 16, y: 2.5))
        p.addCurve(to: CGPoint(x: 26.6, y: 12.9), control1: CGPoint(x: 22.2, y: 2.5), control2: CGPoint(x: 26.6, y: 6.9))
        p.addCurve(to: CGPoint(x: 24.9, y: 21), control1: CGPoint(x: 26.6, y: 16.2), control2: CGPoint(x: 25.4, y: 18.1))
        p.addLine(to: CGPoint(x: 7.1, y: 21))
        p.addCurve(to: CGPoint(x: 5.4, y: 12.9), control1: CGPoint(x: 6.6, y: 18.1), control2: CGPoint(x: 5.4, y: 16.2))
        p.addCurve(to: CGPoint(x: 16, y: 2.5), control1: CGPoint(x: 5.4, y: 6.9), control2: CGPoint(x: 9.8, y: 2.5))
        p.closeSubpath()
        return p
    }

    static func arms() -> CGPath {
        let p = CGMutablePath()
        for flip in [false, true] {
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: flip ? 32 - x : x, y: y) }
            p.move(to: at(9.1, 19.5))
            p.addCurve(to: at(3.8, 25.2), control1: at(9.1, 23.2), control2: at(7.6, 25.4))
            p.move(to: at(13.7, 20.5))
            p.addCurve(to: at(9.8, 28.7), control1: at(13.7, 24.7), control2: at(12.9, 27.5))
        }
        return p
    }

    /// The four arm tips that hold the edge in a peek.
    static func hands() -> [CGPath] {
        [(4.38, 19.62), (8.48, 20.86), (23.52, 20.86), (27.62, 19.62)].map { x, end in
            let tip = CGRect(x: x - 1.38, y: 15.76, width: 2.76, height: end - 14.38)
            return CGPath(roundedRect: tip, cornerWidth: 1.38, cornerHeight: 1.38, transform: nil)
        }
    }

    static func eyes(_ radius: CGFloat = 1.9) -> CGPath { dots([12.2, 19.8], eyeLine, radius) }
    static func glints() -> CGPath { dots([12.9, 20.5], 13.4, 0.75) }

    private static func dots(_ xs: [CGFloat], _ y: CGFloat, _ r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for x in xs { p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
        return p
    }

    static func image(_ size: CGFloat, template: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.scaleBy(x: size / 32, y: size / 32)
            c.setFillColor(template ? .black : Theme.coral.cgColor)
            c.setStrokeColor(template ? .black : Theme.coral.cgColor)
            c.addPath(head())
            c.fillPath()
            c.setLineWidth(4.2)
            c.setLineCap(.round)
            c.addPath(arms())
            c.strokePath()
            if template { c.setBlendMode(.clear) }
            c.setFillColor(NSColor(hex: "#2A1410").cgColor)
            c.addPath(eyes(template ? 2.2 : 1.9))
            c.fillPath()
            if !template {
                c.setFillColor(.white)
                c.addPath(glints())
                c.fillPath()
                c.setStrokeColor(NSColor(hex: "#2A1410").cgColor)
                c.setLineWidth(1.1)
                c.move(to: CGPoint(x: 14.3, y: 17.7))
                c.addCurve(to: CGPoint(x: 17.7, y: 17.7), control1: CGPoint(x: 15.2, y: 18.6), control2: CGPoint(x: 16.8, y: 18.6))
                c.strokePath()
            }
            return true
        }
        image.isTemplate = template
        return image
    }
}
