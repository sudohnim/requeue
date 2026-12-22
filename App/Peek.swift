import AppKit

/// The octopus holds an edge, looks over it, blinks once, and sinks.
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
        layer.anchorPoint = .zero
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
            (Octopus.hands(), Theme.coral.cgColor, hands),
        ] {
            let shape = CAShapeLayer()
            shape.path = path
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

    /// Puts the edge at `y`, with the octopus to the left of `x`.
    func place(x: CGFloat, y: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = CGPoint(x: x - Self.size.width, y: y - Self.grip)
        CATransaction.commit()
    }

    func play(after delay: TimeInterval) {
        let start = CACurrentMediaTime() + delay
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        move(layer, "opacity", still ? [0, 1, 1, 0] : [1, 1, 1, 1], start)
        guard !still else { return }
        move(head, "transform.translation.y", [Octopus.edge, 0, 0, Octopus.edge], start)
        move(hands, "transform.scale.y", [0, 1, 1, 0], start)
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = [1, 0.1, 1]
        blink.duration = 0.18
        blink.beginTime = start + 0.8
        eyes.add(blink, forKey: "blink")
    }

    private func move(_ layer: CALayer, _ key: String, _ values: [CGFloat], _ start: TimeInterval) {
        let move = CAKeyframeAnimation(keyPath: key)
        move.values = values
        move.keyTimes = [0, 0.2, 0.9, 1]
        move.timingFunctions = [
            CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1), .init(name: .linear), .init(name: .easeIn),
        ]
        move.duration = 1.7
        move.beginTime = start
        move.fillMode = .backwards
        layer.add(move, forKey: "peek")
    }
}
