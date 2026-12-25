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
    var began: (() -> Void)?
    var changed: (() -> Void)?
    private(set) var selection = NSRect.zero
    private let dim = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let marks = CALayer()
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
        marks.masksToBounds = true
        for layer in [dim, ring, marks] { self.layer?.addSublayer(layer) }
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

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        began?()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(
            x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)
        ).integral.intersection(bounds)
        update()
    }

    override func mouseUp(with event: NSEvent) {
        if isReadable { done?(selection) } else {
            selection = .zero
            update()
        }
    }

    var isReadable: Bool { selection.width >= 6 && selection.height >= 6 }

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
        marks.frame = selection
        marks.bounds.origin = selection.origin
        if !isReadable { marks.sublayers = nil }
        CATransaction.commit()
        changed?()
    }

    // MARK: Result

    /// Shows the lines of a read area. The first ones light up in turn.
    func light(_ lines: [Line], in area: NSRect, outlined: Bool) {
        let step = min(0.05, 0.2 / Double(max(lines.count, 1)))
        let first = marks.sublayers?.isEmpty ?? true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        marks.sublayers = nil
        for (n, line) in lines.enumerated() {
            func at(_ p: CGPoint) -> CGPoint {
                CGPoint(x: area.minX + p.x * area.width, y: area.minY + p.y * area.height)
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
            guard first else { continue }
            let grow = CABasicAnimation(keyPath: still ? "opacity" : "transform.scale.x")
            grow.fromValue = still ? 0 : 0.001
            grow.duration = 0.2
            grow.beginTime = CACurrentMediaTime() + (still ? 0 : Double(n) * step)
            grow.fillMode = .backwards
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.3, 1)
            layer.add(grow, forKey: "grow")
        }
    }

    func outline(_ color: NSColor) { ring.strokeColor = color.cgColor }
}

/// Copy from screen: drag, read, copy, and get out of the way.
final class Capture {
    private let store: Store
    private var overlays: [OverlayPanel] = []
    private var bar: OverlayPanel?
    private var icons: (text: PillButton, picture: PillButton)?
    private var latest: (area: NSRect, task: Task<Shot, Error>)?
    private var isPreviewing = false
    private var result: (shot: Shot, items: [Item])?
    private let tip = Tip()
    private var timer: Timer?
    private var run = 0
    private var content: Task<SCShareableContent, Error>?
    private var picture: Task<CGImage, Error>?

    private struct Shot {
        let image: CGImage
        let reading: Reading
        var hasText: Bool { !reading.lines.isEmpty }
    }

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
            view.began = { [weak self] in self?.shoot(screen) }
            view.changed = { [weak self, unowned view] in self?.preview(view, screen) }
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
        picture = nil
        bar = nil
        icons = nil
        latest?.task.cancel()
        latest = nil
        isPreviewing = false
        result = nil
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
            guard let self, id == self.run, self.result == nil else { return }
            System.report("the capture failed", CaptureError.tooSlow)
            self.dismiss()
        }
        Task { @MainActor in
            do {
                if Preferences.captures == .image { return try await takePicture(rect, screen, view) }
                let shot = try await read(rect, screen).value
                if Preferences.home != nil { fputs("capture: \(ContinuousClock.now - start)\n", stderr) }
                guard id == run else { return }
                try await show(shot, view)
            } catch {
                guard id == run else { return }
                System.report("the capture failed", error)
                dismiss()
            }
        }
    }

    /// The picture does not wait for the text.
    @MainActor private func takePicture(_ area: NSRect, _ screen: NSScreen, _ view: SelectionView) async throws {
        let id = run, image = try await image(area, screen)
        guard id == run else { return }
        mark(.image, hasText: nil, view)
        let item = try await keepImage(image)
        Analytics.count("image_captured")
        guard id == run else { return }
        result = (Shot(image: image, reading: Reading(lines: [])), [item])
        bar?.ignoresMouseEvents = false
        watch()
        let shot = Shot(image: image, reading: (try? await Reader.read(image)) ?? Reading(lines: []))
        guard id == run else { return }
        result = (shot, [item])
        mark(.image, hasText: shot.hasText, view)
    }

    /// The preview and the result share one read of the same area.
    private func read(_ area: NSRect, _ screen: NSScreen) -> Task<Shot, Error> {
        if let latest, latest.area == area { return latest.task }
        let task = Task { @MainActor in
            try Task.checkCancellation()
            let image = try await image(area, screen)
            return Shot(image: image, reading: try await Reader.read(image))
        }
        latest = (area, task)
        return task
    }

    /// One picture serves the whole drag, because macOS needs 50 ms for each picture.
    @discardableResult private func shoot(_ screen: NSScreen) -> Task<CGImage, Error> {
        let task = Task { @MainActor in try await screenshot(screen) }
        picture = task
        return task
    }

    @MainActor private func image(_ area: NSRect, _ screen: NSScreen) async throws -> CGImage {
        let scale = screen.backingScaleFactor, whole: CGImage
        do { whole = try await (picture ?? shoot(screen)).value } catch {
            // The next read tries again.
            picture = nil
            throw error
        }
        let part = CGRect(x: area.minX, y: screen.frame.height - area.maxY, width: area.width, height: area.height)
        guard let image = whole.cropping(to: part.applying(.init(scaleX: scale, y: scale))) else {
            throw CaptureError.noDisplay
        }
        return image
    }

    /// Shows the bar and lights up the text while the person drags. One read runs at a time.
    private func preview(_ view: SelectionView, _ screen: NSScreen) {
        guard view.isReadable else {
            bar?.orderOut(nil)
            return
        }
        if bar == nil { makeBar(view) }
        layoutBar(view.selection, screen)
        bar?.orderFrontRegardless()
        let area = view.selection, id = run
        guard !isPreviewing, Preferences.captures != .image, latest?.area != area else { return }
        isPreviewing = true
        let read = read(area, screen)
        Task { @MainActor in
            let shot = try? await read.value
            guard id == run, result == nil else { return }
            isPreviewing = false
            if let shot { light(shot, area, view) } else { latest = nil }
            if view.selection != area { preview(view, screen) }
        }
    }

    private func light(_ shot: Shot, _ area: NSRect, _ view: SelectionView) {
        view.light(shot.reading.lines, in: area, outlined: !Self.isPlain(shot.image))
        mark(shot.hasText ? Preferences.captures : .image, hasText: shot.hasText, view)
    }

    /// Shows in the bar what the capture keeps. `hasText` is nil until the text is read.
    private func mark(_ kept: Captures, hasText: Bool?, _ view: SelectionView) {
        guard let icons else { return }
        icons.text.isEnabled = hasText == true
        icons.text.selected = kept != .image
        icons.text.label =
            switch hasText {
            case nil: "Reading text"
            case false?: "No text"
            default: kept == .image ? "Copy as text" : "Text copied"
            }
        icons.picture.selected = kept != .text
        icons.picture.label = kept == .image ? "Image copied" : "Copy as image"
        view.outline(kept == .text ? .white : Theme.coral)
    }

    private static func look() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private func screenshot(_ screen: NSScreen) async throws -> CGImage {
        if let picture = System.picture { return try await picture(screen) }
        func own(_ content: SCShareableContent) -> [SCRunningApplication] {
            content.applications.filter { $0.processID == getpid() }
        }
        var content = try await self.content?.value
        // The early list can miss this app, and then the dimming shows in the picture.
        if content.map({ own($0).isEmpty }) ?? true {
            content = try await Self.look()
            if let content { self.content = Task { content } }
        }
        guard let content else { throw CaptureError.noDisplay }
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == number }) else {
            throw CaptureError.noDisplay
        }
        // The guide has a picture to try this on. The dimming and the bar are on higher layers.
        let guide = content.windows.filter { $0.owningApplication?.processID == getpid() && $0.windowLayer == 0 }
        let filter = SCContentFilter(display: display, excludingApplications: own(content), exceptingWindows: guide)
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private enum CaptureError: Error { case noDisplay, tooSlow }

    // MARK: Result

    @MainActor private func show(_ shot: Shot, _ view: SelectionView) async throws {
        let kept = shot.hasText ? Preferences.captures : .image, id = run
        if shot.hasText { light(shot, view.selection, view) } else { mark(kept, hasText: false, view) }
        // The text comes last, so that it is on the pasteboard when both stay.
        let picture = kept == .text ? nil : try await keepImage(shot.image)
        let text = kept == .image ? nil : try keep(.text(shot.reading.text, app: "Screen"))
        if picture != nil { Analytics.count("image_captured") }
        if text != nil { Analytics.count("text_captured") }
        guard id == run else { return }
        result = (shot, [picture, text].compactMap { $0 })
        bar?.ignoresMouseEvents = false
        watch()
    }

    /// Closes the result, and copies the other form when the person asks for it.
    private func choose(_ form: Captures) {
        guard let result else { return }
        dismiss()
        CATransaction.flush()
        guard result.items.last?.kind == .image ? form == .text : form == .image else { return }
        if form == .text {
            _ = attempt { try keep(.text(result.shot.reading.text, app: "Screen")) }
            return
        }
        Task { @MainActor in
            do { _ = try await keepImage(result.shot.image) } catch { System.report("the item was not stored", error) }
        }
    }

    private func makeBar(_ view: SelectionView) {
        let bar = OverlayPanel(.zero, level: 1)
        bar.hasShadow = true
        bar.ignoresMouseEvents = true
        let icon = NSSize(width: 34, height: 34)
        let text = PillButton("Copy as text", image: Theme.symbol("text.alignleft", 15), icon: icon, radius: 8) {
            [weak self] _ in self?.choose(.text)
        }
        let picture = PillButton("Copy as image", image: Theme.symbol("photo", 15), icon: icon, radius: 8) {
            [weak self] _ in self?.choose(.image)
        }
        let group = PillButton("Add to group", image: Theme.symbol("folder", 15), icon: icon, radius: 8) {
            [weak self] me in
            self?.name(me, false)
            self?.chooseGroup(me)
        }
        for button in [text, picture, group] { button.hover = { [weak self] in self?.name($0, $1) } }
        icons = (text, picture)
        mark(Preferences.captures, hasText: true, view)

        let logo = NSImageView(image: Octopus.image(20))
        logo.setAccessibilityElement(false)
        let stack = NSStackView(views: [logo, text, picture, group])
        stack.spacing = 2
        stack.setCustomSpacing(8, after: logo)
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 3)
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
        try copy(store.add(clip))
    }

    private func copy(_ id: Int64) throws -> Item {
        let item = try store.items(before: id + 1, limit: 1)[0]
        try store.write(item, to: Preferences.board)
        return item
    }

    /// The PNG of a full screen takes 0.2 s. With a lower priority, it can take 1 s.
    @MainActor private func keepImage(_ image: CGImage) async throws -> Item {
        let id = try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInteractive).async { [store] in
                done.resume(
                    with: Result {
                        // The store refuses empty data.
                        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                        return try store.add(Clip(kind: .image, body: "", app: "Screen", image: png ?? Data()))
                    })
            }
        }
        return try copy(id)
    }

    private var choosing = false

    private func chooseGroup(_ button: PillButton) {
        let items = result?.items ?? []
        let menu = NSMenu()
        func add(_ id: Int64) {
            dismiss()
            _ = attempt { try items.forEach { try store.setGroup($0.id, id) } }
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

    /// How long the result shows while the pointer rests.
    static var linger: TimeInterval = 1
    private var quiet = Date.distantPast

    /// A pointer that goes to the bar keeps the result open. One that goes away closes it.
    private func watch() {
        let origin = System.mouse(), start = Date()
        var moved = false, last = CGFloat.infinity, nearest = CGFloat.infinity
        quiet = start + Self.linger
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let bar = self.bar, !self.choosing else { return }
            let mouse = System.mouse()
            if hypot(mouse.x - origin.x, mouse.y - origin.y) > 8 { moved = true }
            let box = bar.frame.insetBy(dx: -4, dy: -12), now = Date()
            let away = hypot(
                max(box.minX - mouse.x, mouse.x - box.maxX, 0), max(box.minY - mouse.y, mouse.y - box.maxY, 0))
            nearest = min(nearest, away)
            if moved, away == 0 || away < last - 1 {
                self.quiet = max(self.quiet, now + 0.3)
            } else if away > nearest + 40 {
                self.quiet = min(self.quiet, max(now + 0.15, start + 0.4))
            }
            last = away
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
