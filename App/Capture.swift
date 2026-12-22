import AppKit
import RequeueCore
import ScreenCaptureKit

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init(_ frame: NSRect, level: Int) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = .init(rawValue: NSWindow.Level.screenSaver.rawValue + level)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }
}

/// Dims one screen, takes the selection, then shows what was copied.
private final class SelectionView: NSView {
    var done: ((NSRect) -> Void)?
    var cancel: (() -> Void)?
    private(set) var selection = NSRect.zero
    private let dim = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let marks = CALayer()
    private let clip = CALayer()
    private let mascot = CALayer()
    private let eyes = CALayer()
    private var start = NSPoint.zero
    private let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(srgbRed: 0.09, green: 0.094, blue: 0.1, alpha: 0.30)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.strokeColor = .white
        for layer in [dim, ring, marks, clip] { self.layer?.addSublayer(layer) }
        update()
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }
    override func rightMouseDown(with event: NSEvent) { cancel?() }
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { cancel?() } }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(
            x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)
        ).integral.intersection(bounds)
        update()
    }

    override func mouseUp(with event: NSEvent) {
        if selection.width >= 6, selection.height >= 6 { done?(selection) } else {
            selection = .zero
            update()
        }
    }

    func finish(_ rect: NSRect) {
        selection = rect
        update()
        done?(rect)
    }

    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.addRect(bounds)
        let box = CGPath(roundedRect: selection, cornerWidth: min(4, selection.width / 2), cornerHeight: min(4, selection.height / 2), transform: nil)
        if !selection.isEmpty { path.addPath(box) }
        dim.path = path
        let edge = selection.insetBy(dx: -1, dy: -1)
        ring.path = selection.isEmpty ? nil
            : CGPath(roundedRect: edge, cornerWidth: min(5, edge.width / 2), cornerHeight: min(5, edge.height / 2), transform: nil)
        CATransaction.commit()
    }

    // MARK: Result

    /// Lights up each line in turn. Returns how long that takes.
    func light(_ lines: [Line], outlined: Bool) -> TimeInterval {
        let step = min(0.1, 0.5 / Double(max(lines.count, 1)))
        for (n, line) in lines.enumerated() {
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: selection.minX + p.x * selection.width, y: selection.minY + p.y * selection.height)
            }
            let a = at(line.topLeft), b = at(line.topRight), c = at(line.bottomLeft)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let layer = CALayer()
            layer.bounds = CGRect(x: 0, y: 0, width: hypot(b.x - a.x, b.y - a.y) + 10, height: hypot(a.x - c.x, a.y - c.y) + 4)
            layer.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer.position = CGPoint(x: (a.x + c.x) / 2 - 5 * cos(angle), y: (a.y + c.y) / 2 - 5 * sin(angle))
            layer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
            layer.cornerRadius = 5
            layer.backgroundColor = Theme.coral.withAlphaComponent(outlined ? 0.26 : 0.20).cgColor
            if outlined {
                layer.borderWidth = 1.5
                layer.borderColor = Theme.coralLight.cgColor
            }
            marks.addSublayer(layer)
            let grow = CABasicAnimation(keyPath: still ? "opacity" : "transform.scale.x")
            grow.fromValue = still ? 0 : 0.001
            grow.duration = 0.3
            grow.beginTime = CACurrentMediaTime() + (still ? 0 : Double(n) * step)
            grow.fillMode = .backwards
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.3, 1)
            layer.add(grow, forKey: "grow")
        }
        return 0.3 + (still ? 0 : Double(lines.count) * step)
    }

    func showImage() {
        marks.isHidden = true
        ring.strokeColor = Theme.coral.cgColor
    }

    func showText() {
        marks.isHidden = false
        ring.strokeColor = .white
    }

    /// The octopus looks over the edge of the selection, blinks once, and sinks.
    func peek(after delay: TimeInterval) {
        guard selection.width >= 90 else { return }
        let size = CGSize(width: 52, height: 30)
        if clip.sublayers == nil { build(size) }
        let above = selection.maxY + 2
        let room = above + size.height <= bounds.maxY
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = CGRect(
            x: selection.maxX - 18 - size.width, y: room ? above : selection.minY, width: size.width, height: size.height)
        CATransaction.commit()

        let rise = CAKeyframeAnimation(keyPath: still ? "opacity" : "transform.translation.y")
        rise.values = still ? [0, 1, 1, 0] : [size.height, 0, 0, size.height]
        rise.keyTimes = [0, 0.2, 0.9, 1]
        rise.timingFunctions = [
            CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1), .init(name: .linear), .init(name: .easeIn),
        ]
        rise.duration = 1.7
        rise.beginTime = CACurrentMediaTime() + delay
        rise.fillMode = .backwards
        mascot.add(rise, forKey: "peek")
        guard !still else { return }
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = [1, 0.1, 1]
        blink.duration = 0.18
        blink.beginTime = CACurrentMediaTime() + delay + 0.8
        eyes.add(blink, forKey: "blink")
    }

    private func build(_ size: CGSize) {
        clip.masksToBounds = true
        clip.isGeometryFlipped = true
        mascot.frame = CGRect(origin: .zero, size: size)
        // At rest the mascot sits below the edge, so nothing shows between peeks.
        mascot.transform = CATransform3DMakeTranslation(0, size.height, 0)
        clip.addSublayer(mascot)
        let scale = size.width / 32
        let grid = CALayer()
        grid.anchorPoint = .zero
        grid.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        grid.position = .zero
        grid.transform = CATransform3DMakeScale(scale, scale, 1)
        mascot.addSublayer(grid)
        eyes.bounds = grid.bounds
        eyes.anchorPoint = CGPoint(x: 0.5, y: Octopus.eyeLine / 32)
        eyes.position = CGPoint(x: 16, y: Octopus.eyeLine)
        let dark = NSColor(hex: "#2A1410").cgColor
        for (path, color, parent) in [
            (Octopus.head(), Theme.coral.cgColor, grid), (Octopus.eyes(), dark, eyes), (Octopus.glints(), .white, eyes),
        ] {
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = color
            shape.contentsScale = (window?.backingScaleFactor ?? 2) * scale
            parent.addSublayer(shape)
        }
        grid.addSublayer(eyes)
    }
}

/// Copy from screen: drag, read, copy, and get out of the way.
final class Capture {
    private let store: Store
    private var overlays: [OverlayPanel] = []
    private var bar: OverlayPanel?
    private var pills: [PillButton] = []
    private var timer: Timer?
    private var run = 0

    init(store: Store) { self.store = store }

    func begin(selecting test: NSRect? = nil) {
        dismiss()
        guard CGPreflightScreenCaptureAccess() else {
            Self.askForAccess()
            return
        }
        run += 1
        Task.detached(priority: .userInitiated) { Reader.warm() }
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen.frame, level: 0)
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.cancel = { [weak self] in self?.dismiss() }
            view.done = { [weak self, unowned panel, unowned view] in self?.take($0, on: screen, panel, view) }
            panel.contentView = view
            panel.orderFrontRegardless()
            overlays.append(panel)
        }
        if let test {
            // One second stands in for the time that a person needs to drag.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                (overlays.first?.contentView as? SelectionView)?.finish(test)
            }
            return
        }
        let mouse = NSEvent.mouseLocation
        let first = overlays.first { $0.frame.contains(mouse) } ?? overlays.first
        first?.makeKeyAndOrderFront(nil)
        first?.makeFirstResponder(first?.contentView)
    }

    func dismiss() {
        run += 1
        timer?.invalidate()
        timer = nil
        for panel in overlays + [bar].compactMap({ $0 }) { panel.orderOut(nil) }
        overlays = []
        bar = nil
        pills = []
        NSCursor.arrow.set()
        trimMemory()
    }

    private static var asked = false

    static func askForAccess() {
        // macOS shows its own prompt only once. After that, only System Settings can help.
        if !CGRequestScreenCaptureAccess(), asked {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        asked = true
    }

    private func take(_ rect: NSRect, on screen: NSScreen, _ panel: OverlayPanel, _ view: SelectionView) {
        for other in overlays where other !== panel { other.orderOut(nil) }
        overlays = [panel]
        panel.ignoresMouseEvents = true
        // This returns the keyboard to the active app while the result still shows.
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        NSCursor.arrow.set()
        let id = run, start = ContinuousClock.now
        Task { @MainActor in
            do {
                let image = try await Self.shoot(rect, screen)
                let reading = try await Task.detached(priority: .userInitiated) { try Reader.read(image) }.value
                if Preferences.home != nil { fputs("capture: \(ContinuousClock.now - start)\n", stderr) }
                guard id == run else { return }
                try show(reading, image, screen, view)
            } catch {
                NSLog("Requeue: the capture failed: %@", "\(error)")
                NSSound.beep()
                if id == run { dismiss() }
            }
        }
    }

    private static func shoot(_ rect: NSRect, _ screen: NSScreen) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == number }) else {
            throw CaptureError.noDisplay
        }
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(
            x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
        config.width = Int(rect.width * screen.backingScaleFactor)
        config.height = Int(rect.height * screen.backingScaleFactor)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private enum CaptureError: Error { case noDisplay }

    // MARK: Result

    private func show(_ reading: Reading, _ image: CGImage, _ screen: NSScreen, _ view: SelectionView) throws {
        let hasText = !reading.lines.isEmpty
        var current = hasText ? try keep(.text(reading.text, app: "Screen")) : try keepImage(image)
        var lit: TimeInterval = 0
        if hasText { lit = view.light(reading.lines, outlined: !Self.isPlain(image)) } else { view.showImage() }
        view.peek(after: lit)

        let bar = OverlayPanel(.zero, level: 1)
        bar.hasShadow = true
        let text = PillButton("Text", image: Theme.symbol("text.alignleft", 13), radius: 8) { [weak self] me in
            guard let self, let item = self.attempt({ try self.keep(.text(reading.text, app: "Screen")) }) else { return }
            current = item
            self.mark(me)
            view.showText()
            view.peek(after: 0)
        }
        let picture = PillButton("Image", image: Theme.symbol("photo", 13), radius: 8) { [weak self] me in
            guard let self, let item = self.attempt({ try self.keepImage(image) }) else { return }
            current = item
            self.mark(me)
            view.showImage()
            view.peek(after: 0)
        }
        let group = PillButton("Group", image: Theme.symbol("folder", 13), radius: 8) { [weak self] me in
            self?.chooseGroup(for: current, me) { view.peek(after: 0) }
        }
        text.isHidden = !hasText
        pills = [text, picture, group]
        mark(hasText ? text : picture)

        let stack = NSStackView(views: pills)
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 4, bottom: 3, right: 4)
        let back = BarView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: back.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            stack.topAnchor.constraint(equalTo: back.topAnchor),
            stack.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        ])
        bar.contentView = back
        self.bar = bar
        layoutBar(view.selection, screen)
        bar.alphaValue = 0
        bar.ignoresMouseEvents = true
        bar.orderFrontRegardless()
        watch(view.selection.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), hold: lit + 2.6)
    }

    private func layoutBar(_ selection: NSRect, _ screen: NSScreen) {
        guard let bar, let content = bar.contentView else { return }
        let size = content.fittingSize
        let below = selection.minY - 10 - size.height
        let y = below >= 4 ? below : selection.minY + 8
        let x = min(max(selection.minX - 2, 4), screen.frame.width - size.width - 4)
        bar.setFrame(
            NSRect(origin: NSPoint(x: screen.frame.minX + x, y: screen.frame.minY + y), size: size), display: true)
    }

    private func mark(_ button: PillButton) {
        for pill in pills.prefix(2) { pill.selected = pill === button }
    }

    private func attempt<T>(_ work: () throws -> T) -> T? {
        do { return try work() } catch {
            NSLog("Requeue: %@", "\(error)")
            NSSound.beep()
            return nil
        }
    }

    private func keep(_ clip: Clip) throws -> Item {
        try store.add(clip)
        let item = try store.items(limit: 1)[0]
        try store.write(item, to: Preferences.board)
        return try store.items(limit: 1)[0]
    }

    private func keepImage(_ image: CGImage) throws -> Item {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try keep(Clip(kind: .image, body: "", app: "Screen", image: data))
    }

    private var choosing = false

    private func chooseGroup(for item: Item, _ button: PillButton, done: @escaping () -> Void) {
        let menu = NSMenu()
        func add(_ id: Int64, _ name: String, _ color: String) {
            guard attempt({ try store.setGroup(item.id, id) }) != nil else { return }
            button.image = Theme.dot(color)
            button.setLabel(name)
            if let bar { bar.setContentSize(bar.contentView!.fittingSize) }
            done()
        }
        for group in attempt({ try store.groups() }) ?? [] {
            menu.addItem(ActionItem(group.name, image: Theme.dot(group.color)) { add(group.id, group.name, group.color) })
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(
            ActionItem("New Group…", image: Theme.symbol("plus", 11)) { [self] in
                guard let name = askForName("New Group"), let id = attempt({ try store.addGroup(name) }),
                    let group = attempt({ try store.groups() })?.first(where: { $0.id == id })
                else { return }
                add(id, group.name, group.color)
            })
        choosing = true
        menu.popUp(over: button, y: button.bounds.height + 6)
        choosing = false
        quiet = Date(timeIntervalSinceNow: 1.8)
    }

    /// The bar stays hidden until the pointer moves onto the selection.
    private var quiet = Date.distantPast

    private func watch(_ selection: NSRect, hold: TimeInterval) {
        let origin = NSEvent.mouseLocation
        var moved = false
        quiet = Date(timeIntervalSinceNow: hold)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let bar = self.bar, !self.choosing else { return }
            let mouse = NSEvent.mouseLocation
            if hypot(mouse.x - origin.x, mouse.y - origin.y) > 8 { moved = true }
            let zone = selection.union(bar.frame).insetBy(dx: -4, dy: -4)
            if moved, zone.contains(mouse) {
                self.quiet = max(self.quiet, Date(timeIntervalSinceNow: 0.5))
                if bar.ignoresMouseEvents {
                    bar.ignoresMouseEvents = false
                    self.fade(bar, to: 1, 0.14)
                }
            } else if self.quiet < Date() {
                self.timer?.invalidate()
                self.timer = nil
                let id = self.run
                for panel in self.overlays + [bar] { self.fade(panel, to: 0, 0.24) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { if id == self.run { self.dismiss() } }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fade(_ panel: NSPanel, to alpha: CGFloat, _ duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = duration
            panel.animator().alphaValue = alpha
        }
    }

    /// True for a light, even page. There a soft tint is enough, with no outline.
    private static func isPlain(_ image: CGImage) -> Bool {
        let n = 16
        var pixels = [UInt8](repeating: 0, count: n * n)
        guard let context = CGContext(
            data: &pixels, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return false }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        return pixels.reduce(0) { $0 + Int($1) } / pixels.count > 205
    }
}

private final class BarView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateLayer() {
        layer?.cornerRadius = 11
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = Theme.cardEdge.cgColor
    }
}
