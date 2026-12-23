import AppKit
import RequeueCore
import ScreenCaptureKit

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { System.takesKeys }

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
    private let mascot = Peek()
    private var start = NSPoint.zero
    private let still = System.reducesMotion()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = CGColor(srgbRed: 0.09, green: 0.094, blue: 0.1, alpha: 0.30)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.strokeColor = .white
        for layer in [dim, ring, marks, mascot.layer] { self.layer?.addSublayer(layer) }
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

    /// Lights up each line in turn.
    func light(_ lines: [Line], outlined: Bool) {
        let step = min(0.05, 0.2 / Double(max(lines.count, 1)))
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
            grow.duration = 0.2
            grow.beginTime = CACurrentMediaTime() + (still ? 0 : Double(n) * step)
            grow.fillMode = .backwards
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.3, 1)
            layer.add(grow, forKey: "grow")
        }
    }

    func showImage() {
        marks.isHidden = true
        ring.strokeColor = Theme.coral.cgColor
    }

    func peek() {
        guard selection.width >= 90 else { return }
        let above = selection.maxY + 2
        let room = above + Peek.size.height - Peek.grip <= bounds.maxY
        mascot.place(x: selection.maxX - 18, y: room ? above : selection.minY)
        mascot.play()
    }
}

/// Copy from screen: drag, read, copy, and get out of the way.
final class Capture {
    private let store: Store
    private var overlays: [OverlayPanel] = []
    private var bar: OverlayPanel?
    private let tip = Tip()
    private var timer: Timer?
    private var run = 0
    private var content: Task<SCShareableContent, Error>?

    init(store: Store) { self.store = store }

    func begin(selecting test: NSRect? = nil) {
        dismiss()
        guard System.canCapture() else {
            Self.askForAccess()
            return
        }
        run += 1
        Reader.warm()
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen.frame, level: 0)
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.cancel = { [weak self] in self?.dismiss() }
            view.done = { [weak self, unowned panel, unowned view] in self?.take($0, on: screen, panel, view) }
            panel.contentView = view
            panel.orderFrontRegardless()
            overlays.append(panel)
        }
        if System.picture == nil { content = Task { try await Self.look() } }
        if let test {
            // One second stands in for the time that a person needs to drag.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                (overlays.first?.contentView as? SelectionView)?.finish(test)
            }
            return
        }
        let mouse = System.mouse()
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
        content = nil
        bar = nil
        tip.hide()
        NSCursor.arrow.set()
        trimMemory()
    }

    /// macOS can need many seconds to load its text model, for example after an update.
    static var patience: TimeInterval = 8
    private static var asked = false

    static func askForAccess() {
        // macOS shows its own prompt only once. After that, only System Settings can help.
        if !System.askForCapture(), asked {
            System.open(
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in
            guard let self, id == self.run, self.bar == nil else { return }
            System.report("the capture failed", CaptureError.tooSlow)
            self.dismiss()
        }
        Task { @MainActor in
            do {
                let image = try await shoot(rect, screen)
                let reading = try await Reader.read(image)
                if Preferences.home != nil { fputs("capture: \(ContinuousClock.now - start)\n", stderr) }
                guard id == run else { return }
                try show(reading, image, screen, view)
            } catch {
                System.report("the capture failed", error)
                if id == run { dismiss() }
            }
        }
    }

    private static func look() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private func shoot(_ rect: NSRect, _ screen: NSScreen) async throws -> CGImage {
        if let picture = System.picture { return try await picture(rect, screen) }
        func own(_ content: SCShareableContent) -> [SCRunningApplication] {
            content.applications.filter { $0.processID == getpid() }
        }
        var content = try await self.content?.value
        // The early list can miss this app, and then the dimming shows in the picture.
        if content.map({ own($0).isEmpty }) ?? true { content = try await Self.look() }
        guard let content else { throw CaptureError.noDisplay }
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == number }) else {
            throw CaptureError.noDisplay
        }
        // The guide has a picture to try this on. The dimming and the bar are on higher layers.
        let guide = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.windowLayer == 0 }
        let filter = SCContentFilter(display: display, excludingApplications: own(content), exceptingWindows: guide)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(
            x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
        config.width = Int(rect.width * screen.backingScaleFactor)
        config.height = Int(rect.height * screen.backingScaleFactor)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private enum CaptureError: Error { case noDisplay, tooSlow }

    // MARK: Result

    private func show(_ reading: Reading, _ image: CGImage, _ screen: NSScreen, _ view: SelectionView) throws {
        let hasText = !reading.lines.isEmpty
        let item = hasText ? try keep(.text(reading.text, app: "Screen")) : try keepImage(image)
        if hasText { view.light(reading.lines, outlined: !Self.isPlain(image)) } else { view.showImage() }
        view.peek()

        let bar = OverlayPanel(.zero, level: 1)
        bar.hasShadow = true
        let icon = NSSize(width: 34, height: 34)
        let text = PillButton("Text copied", image: Theme.symbol("text.alignleft", 15), icon: icon, radius: 8) {
            [weak self] _ in
            self?.dismiss()
        }
        let picture = PillButton(
            hasText ? "Copy as image" : "Image copied", image: Theme.symbol("photo", 15), icon: icon, radius: 8
        ) { [weak self] _ in
            self?.dismiss()
            CATransaction.flush()
            if hasText { _ = self?.attempt { try self?.keepImage(image) } }
        }
        let group = PillButton("Add to group", image: Theme.symbol("folder", 15), icon: icon, radius: 8) {
            [weak self] me in
            self?.name(me, false)
            self?.chooseGroup(for: item, me)
        }
        text.isHidden = !hasText
        (hasText ? text : picture).selected = true
        for button in [text, picture, group] { button.hover = { [weak self] in self?.name($0, $1) } }

        let stack = NSStackView(views: [text, picture, group])
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3)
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
        watch(view.selection.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
    }

    private func layoutBar(_ selection: NSRect, _ screen: NSScreen) {
        guard let bar, let content = bar.contentView else { return }
        let size = content.fittingSize
        let below = selection.minY - 10 - size.height
        let y = below >= 4 ? below : selection.minY + 8
        let x = min(max(selection.maxX - size.width, 4), screen.frame.width - size.width - 4)
        bar.setFrame(
            NSRect(origin: NSPoint(x: screen.frame.minX + x, y: screen.frame.minY + y), size: size), display: true)
    }

    /// Shows the name of an icon next to the bar.
    private func name(_ button: PillButton, _ show: Bool) {
        tip.hide()
        guard show, let bar, !bar.ignoresMouseEvents else { return }
        let icon = bar.convertToScreen(button.convert(button.bounds, to: nil))
        let spot = NSRect(x: icon.minX, y: bar.frame.minY, width: icon.width, height: bar.frame.height)
        tip.show(button.label, at: spot, on: bar.screen, level: bar.level)
    }

    private func attempt<T>(_ work: () throws -> T) -> T? {
        do { return try work() } catch {
            System.report("the item was not stored", error)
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
        // The store refuses empty data.
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
        return try keep(Clip(kind: .image, body: "", app: "Screen", image: data))
    }

    private var choosing = false

    private func chooseGroup(for item: Item, _ button: PillButton) {
        let menu = NSMenu()
        func add(_ id: Int64) {
            dismiss()
            _ = attempt { try store.setGroup(item.id, id) }
        }
        for group in attempt({ try store.groups() }) ?? [] {
            menu.addItem(ActionItem(group.name, image: Theme.dot(group.color)) { add(group.id) })
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(
            ActionItem("New Group…", image: Theme.symbol("plus", 11)) { [self] in
                guard let name = askForName("New Group"), let id = attempt({ try store.addGroup(name) }) else { return }
                add(id)
            })
        choosing = true
        menu.popUp(over: button, y: button.bounds.height + 6)
        choosing = false
        quiet = Date(timeIntervalSinceNow: 0.8)
    }

    /// The bar stays hidden until the pointer moves onto the selection.
    private var quiet = Date.distantPast

    private func watch(_ selection: NSRect) {
        let origin = System.mouse()
        var moved = false
        quiet = Date(timeIntervalSinceNow: 1.2)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let bar = self.bar, !self.choosing else { return }
            let mouse = System.mouse()
            if hypot(mouse.x - origin.x, mouse.y - origin.y) > 8 { moved = true }
            let zone = selection.union(bar.frame).insetBy(dx: -4, dy: -4)
            if moved, zone.contains(mouse) {
                if bar.ignoresMouseEvents {
                    bar.ignoresMouseEvents = false
                    self.fade(bar, to: 1, 0.1)
                    self.quiet = Date(timeIntervalSinceNow: 1.5)
                }
                // Only the bar keeps the result open, so a pointer left on the selection does not.
                if bar.frame.insetBy(dx: -4, dy: -12).contains(mouse) {
                    self.quiet = max(self.quiet, Date(timeIntervalSinceNow: 0.4))
                }
            }
            if self.quiet < Date() {
                self.timer?.invalidate()
                self.timer = nil
                let id = self.run
                for panel in self.overlays + [bar] { self.fade(panel, to: 0, 0.12) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { if id == self.run { self.dismiss() } }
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
