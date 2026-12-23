import AppKit

/// The octopus holds an edge and looks over it.
final class Peek {
    static let size = CGSize(width: 52, height: 37)
    /// The distance from the bottom of the layer up to the edge that the hands hold.
    static let grip = size.height - Octopus.edge * scale
    private static let scale = size.width / 32

    let layer = CALayer()
    private let clip = CALayer()
    private let head = Peek.grid()
    private let eyes = Peek.grid()
    private let hands = Peek.grid()

    init() {
        layer.bounds.size = Self.size
        layer.anchorPoint = CGPoint(x: 0.5, y: Self.grip / Self.size.height)
        layer.isGeometryFlipped = true
        layer.opacity = 0
        let grid = Self.grid()
        grid.transform = CATransform3DMakeScale(Self.scale, Self.scale, 1)
        layer.addSublayer(grid)
        clip.frame = CGRect(x: 0, y: 0, width: 32, height: Octopus.edge)
        clip.masksToBounds = true
        grid.addSublayer(clip)
        clip.addSublayer(head)
        eyes.anchorPoint = CGPoint(x: 0.5, y: Octopus.eyeLine / 32)
        eyes.position = CGPoint(x: 16, y: Octopus.eyeLine)
        hands.anchorPoint = CGPoint(x: 0, y: Octopus.edge / 32)
        hands.position = CGPoint(x: 0, y: Octopus.edge)
        grid.addSublayer(hands)

        let dark = NSColor(hex: "#2A1410").cgColor
        for (path, color, parent) in [
            (Octopus.head(), Theme.coral.cgColor, head), (Octopus.eyes(), dark, eyes), (Octopus.glints(), .white, eyes),
        ] + Octopus.hands().map({ ($0, Theme.coral.cgColor, hands) }) {
            let shape = CAShapeLayer()
            shape.path = path
            shape.bounds = hands.bounds
            shape.anchorPoint = hands.anchorPoint
            shape.position = CGPoint(x: 0, y: Octopus.edge)
            shape.fillColor = color
            shape.contentsScale = 2 * Self.scale
            parent.addSublayer(shape)
        }
        head.addSublayer(eyes)
    }

    private static func grid() -> CALayer {
        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        return layer
    }

    /// Puts the middle of the hands on a point of an edge. The angle turns the octopus away from the edge.
    func place(_ point: CGPoint, angle: CGFloat = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = point
        layer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        CATransaction.commit()
    }

    /// A random place on a side of the box that has room on the screen. The bar needs the right end of the bottom side.
    static func spot(around box: CGRect, in screen: CGRect, bar: CGFloat = 116) -> (point: CGPoint, angle: CGFloat)? {
        let out = box.insetBy(dx: -2, dy: -2), rise = size.height - grip, margin = size.width / 2 + 6
        func along(_ from: CGFloat, _ to: CGFloat) -> CGFloat? {
            from + margin <= to - margin ? .random(in: from + margin...to - margin) : nil
        }
        let x = along(box.minX, box.maxX), low = along(box.minX, box.maxX - bar), y = along(box.minY, box.maxY)
        let sides: [(CGPoint, CGFloat)?] = [
            out.maxY + rise <= screen.maxY ? x.map { (CGPoint(x: $0, y: out.maxY), 0) } : nil,
            out.minX - rise >= screen.minX ? y.map { (CGPoint(x: out.minX, y: $0), .pi / 2) } : nil,
            out.minY - rise >= screen.minY ? low.map { (CGPoint(x: $0, y: out.minY), .pi) } : nil,
            out.maxX + rise <= screen.maxX ? y.map { (CGPoint(x: out.maxX, y: $0), -.pi / 2) } : nil,
        ]
        // A box as large as the screen has room only inside.
        return sides.compactMap { $0 }.randomElement() ?? low.map { (CGPoint(x: $0, y: box.minY), 0) }
    }

    /// It blinks once, and sinks.
    func play() {
        let start = CACurrentMediaTime()
        let still = System.reducesMotion()
        move(layer, "opacity", still ? [0, 1, 1, 0] : [1, 1, 1, 1], start)
        guard !still else { return }
        move(head, "transform.translation.y", [Octopus.edge, 0, 0, Octopus.edge], start)
        move(hands, "transform.scale.y", [0, 1, 1, 0], start)
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = [1, 0.1, 1]
        blink.duration = 0.18
        blink.beginTime = start + 0.55
        eyes.add(blink, forKey: "blink")
    }

    /// It climbs up, then walks slowly along the edge and back until `stop`.
    func crawl(_ width: CGFloat) {
        stop()
        let far = width - Self.size.width
        let from = CGFloat.random(in: 0.1...0.9)
        let half = Self.size.width / 2
        place(CGPoint(x: half + from * far, y: Self.grip))
        layer.opacity = 1
        let still = System.reducesMotion()
        enter(layer, "opacity", still ? 0 : 1, 1)
        guard !still, far > 0 else { return }
        enter(head, "transform.translation.y", Octopus.edge, 0)
        enter(hands, "transform.scale.y", 0, 1)

        // The walk starts at the random place, and the eyes look the way it goes.
        let lap = Double(far) * 2 / 7
        let skip = Double(from) * lap / 2
        loop(layer, "position.x", [half, half + far, half], [0, 0.5, 1], lap, skip)
        loop(eyes, "transform.translation.x", [0.9, 0.9, -0.9, -0.9, 0.9], [0, 0.495, 0.505, 0.995, 1], lap, skip)
        loop(eyes, "transform.scale.y", [1, 1, 0.1, 1], [0, 0.96, 0.98, 1], 4.5, 0)
        for (n, hand) in (hands.sublayers ?? []).enumerated() {
            let turn = n % 2 == 0 ? 0 : 1.2
            loop(hand, "transform.translation.x", [-0.6, 0.6, -0.6], [0, 0.35, 1], 2.4, turn)
            loop(hand, "transform.scale.y", [1, 0.7, 1, 1], [0, 0.17, 0.35, 1], 2.4, turn)
        }
    }

    func stop() {
        layer.opacity = 0
        for layer in [layer, head, eyes, hands] + (hands.sublayers ?? []) { layer.removeAllAnimations() }
    }

    private func enter(_ layer: CALayer, _ key: String, _ from: CGFloat, _ to: CGFloat) {
        let enter = CABasicAnimation(keyPath: key)
        enter.fromValue = from
        enter.toValue = to
        enter.duration = 0.4
        enter.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        layer.add(enter, forKey: "enter")
    }

    private func loop(
        _ layer: CALayer, _ key: String, _ values: [CGFloat], _ times: [NSNumber], _ duration: TimeInterval,
        _ offset: TimeInterval
    ) {
        let loop = CAKeyframeAnimation(keyPath: key)
        loop.values = values
        loop.keyTimes = times
        loop.duration = duration
        loop.timeOffset = offset
        loop.repeatCount = .infinity
        layer.add(loop, forKey: key)
    }

    private func move(_ layer: CALayer, _ key: String, _ values: [CGFloat], _ start: TimeInterval) {
        let move = CAKeyframeAnimation(keyPath: key)
        move.values = values
        move.keyTimes = [0, 0.2, 0.9, 1]
        move.timingFunctions = [
            CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1), .init(name: .linear), .init(name: .easeIn),
        ]
        move.duration = 1.2
        move.beginTime = start
        move.fillMode = .backwards
        layer.add(move, forKey: "peek")
    }
}
