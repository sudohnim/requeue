import AppKit
import RequeueCore

private final class KeyPanel: NSPanel {
    var command: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { System.takesKeys }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        command?(event) == true || super.performKeyEquivalent(with: event)
    }
}

/// Takes the keys while the search is closed.
private final class Keys: NSView {
    var act: ((Selector) -> Bool)?
    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by command: Selector) { _ = act?(command) }
    override func insertText(_ text: Any) {}
}

/// With a mouse, macOS uses scroll bars that take space, also when they are hidden.
final class Shelf: NSScrollView {
    init() { super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}

/// The pages that the main panel shows in place of the history.
enum Page: String {
    case settings = "Settings"
    case sync = "Sync"
    case plan = "Plan"

    init?(name: String) {
        guard let page = ["settings": Page.settings, "sync": .sync, "plan": .plan][name] else { return nil }
        self = page
    }
}

/// The main panel: the clipboard history and its pages. It slides up from the bottom edge and never activates the app.
final class MainPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private static let header: CGFloat = 48
    private static let middle: CGFloat = 25
    private static let bottom: CGFloat = 16
    private static let inset: CGFloat = 12
    private static let page = 100
    private static let field: CGFloat = 260

    private let store: Store
    private let make: (Page) -> NSView
    private let panel: KeyPanel
    private let perch: NSPanel
    private let mascot = Peek()
    private let glass = NSVisualEffectView()
    private let bar = NSStackView()
    private let find = NSBox()
    private var findWidth: NSLayoutConstraint!
    private let search = NSTextField()
    private let keys = Keys()
    private var back: PillButton!
    private let heading = NSTextField(labelWithString: "")
    private var trail: [Page] = []
    private var content: NSView?
    private var screen = NSRect.zero
    private var gear: PillButton!
    private let tabs = NSStackView()
    private let scroll = Shelf()
    private let cards = NSCollectionView()
    private let empty = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(labelWithString: "")
    private let tip = Tip()

    private var items: [Item] = []
    private var groups: [Group] = []
    private var filter = Filter.all
    private var index = 0
    private var complete = false
    private var closing = false
    private var searching = false
    private var naming: NSTextField?
    private let thumbnails = NSCache<NSString, NSImage>()

    init(store: Store, pages: @escaping (Page) -> NSView) {
        self.store = store
        make = pages
        panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 282),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        perch = NSPanel(
            contentRect: NSRect(origin: .zero, size: Peek.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        super.init()
        thumbnails.countLimit = 24
        build()
        NotificationCenter.default.addObserver(
            self, selector: #selector(storeChanged), name: Store.changed, object: nil)
    }

    // MARK: Layout

    private func build() {
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none
        panel.delegate = self
        perch.level = .popUpMenu + 1
        perch.isOpaque = false
        perch.backgroundColor = .clear
        perch.hasShadow = false
        perch.ignoresMouseEvents = true
        perch.collectionBehavior = panel.collectionBehavior
        perch.animationBehavior = .none
        perch.contentView?.wantsLayer = true
        perch.contentView?.layer?.addSublayer(mascot.layer)
        panel.command = { [weak self] in self?.handle($0) ?? false }
        panel.setAccessibilityLabel("Requeue")

        glass.material = .popover
        glass.state = .active
        glass.blendingMode = .behindWindow
        let mask = NSImage(size: NSSize(width: 49, height: 49), flipped: false) {
            NSBezierPath(roundedRect: $0, xRadius: 24, yRadius: 24).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        mask.resizingMode = .stretch
        glass.maskImage = mask
        panel.contentView = glass
        let tint = NSBox(frame: glass.bounds)
        tint.boxType = .custom
        tint.borderWidth = 0
        tint.fillColor = Theme.glass
        tint.autoresizingMask = [.width, .height]
        glass.addSubview(tint)

        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 13)
        search.placeholderString = "Search"
        search.delegate = self
        search.cell?.isScrollable = true
        search.setAccessibilityLabel("Search clipboard")
        let lens = PillButton(
            "Search", image: Theme.symbol("magnifyingglass", 14), icon: NSSize(width: 32, height: 32), radius: 16
        ) { [weak self] _ in self?.lensPressed() }
        lens.toolTip = "Search (⌘F)"
        lens.tint = Theme.onGlass
        find.boxType = .custom
        find.borderWidth = 0
        find.cornerRadius = 16
        find.contentViewMargins = .zero
        find.clipsToBounds = true
        search.isHidden = true
        keys.act = { [weak self] in self?.act($0) ?? false }
        glass.addSubview(keys)
        findWidth = find.widthAnchor.constraint(equalToConstant: 32)
        for view in [lens, search] {
            view.translatesAutoresizingMaskIntoConstraints = false
            find.addSubview(view)
            view.centerYAnchor.constraint(equalTo: find.centerYAnchor).isActive = true
        }
        bar.setViews([find, tabs], in: .center)
        bar.spacing = 8

        back = PillButton("Clipboard", image: Theme.symbol("chevron.left", 12, .medium), radius: 16) { [weak self] _ in
            self?.goBack()
        }
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = Theme.ink

        tabs.spacing = 8
        gear = PillButton("Settings", image: Theme.symbol("gearshape", 15), icon: NSSize(width: 34, height: 34), radius: 17) {
            [weak self] _ in self?.trail.last == .settings ? self?.goBack() : self?.show(.settings)
        }
        gear.toolTip = "Settings (⌘,)"
        gear.tint = Theme.onGlass

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: CardView.size.width, height: CardView.size.height)
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: 2, left: 20, bottom: 14, right: 20)
        cards.collectionViewLayout = layout
        cards.dataSource = self
        cards.delegate = self
        cards.backgroundColors = [.clear]
        cards.register(CardItem.self, forItemWithIdentifier: CardItem.id)
        scroll.documentView = cards
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none

        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyHint.font = .systemFont(ofSize: 13)
        emptyHint.textColor = Theme.onGlass
        emptyTitle.textColor = Theme.ink
        empty.orientation = .vertical
        empty.spacing = 4
        let mascot = NSImageView(image: Octopus.image(84))
        empty.setViews([mascot, emptyTitle, emptyHint], in: .center)
        empty.setCustomSpacing(14, after: mascot)

        for view in [bar, back!, heading, gear!, scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(view)
        }
        let fill = bar.centerXAnchor.constraint(equalTo: glass.centerXAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            findWidth,
            find.heightAnchor.constraint(equalToConstant: 32),
            lens.leadingAnchor.constraint(equalTo: find.leadingAnchor),
            search.leadingAnchor.constraint(equalTo: lens.trailingAnchor),
            search.widthAnchor.constraint(equalToConstant: Self.field - 44),
            back.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 14),
            back.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            heading.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
            heading.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            fill,
            bar.centerYAnchor.constraint(equalTo: glass.topAnchor, constant: Self.middle),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: glass.leadingAnchor, constant: 24),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: gear.leadingAnchor, constant: -16),
            gear.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -15),
            gear.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: glass.topAnchor, constant: Self.header - 4),
            scroll.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: CardView.size.height + Self.bottom),
            empty.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: -10),
        ])
    }

    // MARK: Open and close

    func toggle(_ page: Page? = nil) {
        panel.isVisible && !closing ? close() : open(page)
    }

    func open(_ page: Page? = nil) {
        let start = ContinuousClock.now
        let mouse = System.mouse()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? .main else { return }
        closing = false
        Analytics.count("opened")
        self.screen = screen.frame
        search.stringValue = ""
        setSearching(false, animated: false)
        filter = .all
        index = 0
        endPages()
        reloadTabs()
        reload()
        if let page { show(page) }
        let rest = self.rest
        let still = System.reducesMotion()
        panel.setFrame(still ? rest : rest.offsetBy(dx: 0, dy: -60), display: false)
        panel.alphaValue = 0
        glass.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        panel.makeKeyAndOrderFront(nil)
        if page == nil { focus() }
        panel.displayIfNeeded()
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.22
            $0.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().alphaValue = 1
            if !still { panel.animator().setFrame(rest, display: true) }
        } completionHandler: { [self] in
            guard panel.isVisible else { return }
            perch.orderFrontRegardless()
            mascot.crawl(rest.width - 48)
        }
        perch.setFrame(ledge(rest), display: false)
        if Preferences.home != nil { fputs("main panel open: \(ContinuousClock.now - start)\n", stderr) }
    }

    func close(then next: (() -> Void)? = nil) {
        guard panel.isVisible, !closing else { return }
        closing = true
        panel.orderOut(nil)
        perch.orderOut(nil)
        mascot.stop()
        closing = false
        items = []
        cards.reloadData()
        thumbnails.removeAllObjects()
        endNaming()
        endPages()
        trimMemory()
        next?()
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Pages

    private var rest: NSRect {
        let height = Self.header + (content?.fittingSize.height ?? CardView.size.height - 4) + Self.bottom
        return NSRect(
            x: screen.minX + Self.inset, y: screen.minY + Self.inset, width: screen.width - Self.inset * 2, height: height)
    }

    /// The place of the octopus, on the top edge of the panel.
    private func ledge(_ panel: NSRect) -> NSRect {
        NSRect(x: panel.minX + 24, y: panel.maxY - Peek.grip, width: panel.width - 48, height: Peek.size.height)
    }

    func show(_ page: Page) {
        endNaming()
        trail.append(page)
        arrange()
    }

    private func goBack() {
        trail.removeLast()
        arrange()
        guard trail.isEmpty else { return }
        reload()
        focus()
    }

    private func endPages() {
        trail = []
        arrange()
    }

    private func arrange() {
        // This ends a shortcut recording.
        panel.makeFirstResponder(nil)
        content?.removeFromSuperview()
        content = trail.last.map(make)
        let page = trail.last, on = page != nil
        for view in [bar, scroll] as [NSView] { view.isHidden = on }
        heading.isHidden = !on
        back.isHidden = !on
        gear.isHidden = on && page != .settings
        gear.selected = on
        heading.stringValue = page?.rawValue ?? ""
        back.label = trail.dropLast().last.map(\.rawValue) ?? "Clipboard"
        back.keyEquivalent = on ? "\u{1b}" : ""
        if let view = content {
            empty.isHidden = true
            (view as? SettingsView)?.recording = { [weak self] in self?.back.keyEquivalent = $0 ? "" : "\u{1b}" }
            view.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(view)
            (view as? SyncView)?.resized = { [weak self] in self?.fit() }
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: glass.centerXAnchor),
                view.widthAnchor.constraint(lessThanOrEqualTo: glass.widthAnchor, constant: -38),
                view.topAnchor.constraint(equalTo: glass.topAnchor, constant: Self.header),
            ])
        }
        fit()
    }

    private func fit() {
        guard panel.isVisible, !closing, panel.frame.size != rest.size else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = System.reducesMotion() ? 0 : 0.18
            $0.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().setFrame(rest, display: true)
            perch.animator().setFrame(ledge(rest), display: true)
        }
    }

    // MARK: Data

    @objc private func storeChanged() {
        guard panel.isVisible, trail.isEmpty else { return }
        let uuid = current?.uuid
        reloadTabs()
        reload()
        if let n = items.firstIndex(where: { $0.uuid == uuid }) { select(n, reveal: false) }
    }

    private func load<T>(_ work: () throws -> T, or fallback: T) -> T {
        do { return try work() } catch {
            System.report("the history failed", error)
            return fallback
        }
    }

    private func change(_ work: () throws -> Void) { load(work, or: ()) }

    private var current: Item? { items.indices.contains(index) ? items[index] : nil }

    private func reload() {
        items = load({ try store.items(filter, matching: search.stringValue, limit: Self.page) }, or: [])
        complete = items.count < Self.page
        index = min(index, max(items.count - 1, 0))
        cards.reloadData()
        // The flow layout turns the scroll bar on again.
        scroll.horizontalScroller?.alphaValue = 0
        empty.isHidden = !items.isEmpty
        if items.isEmpty {
            let searching = !search.stringValue.isEmpty
            emptyTitle.stringValue = searching ? "No matches" : filter == .all ? "Nothing copied yet" : "Nothing here yet"
            emptyHint.stringValue =
                searching ? "Try fewer words." : filter == .all ? "Copy something, and it shows here."
                : "Press ⌘G on a card to add it to a group."
        }
    }

    /// What the tabs show now. It is nil while a name field replaces a tab.
    private var shown: (groups: [Group], account: Bool)?

    private func reloadTabs() {
        guard naming == nil else { return }
        groups = load({ try store.groups() }, or: [])
        if case .group(let id) = filter, !groups.contains(where: { $0.id == id }) { filter = .all }
        let account = Preferences.account != nil
        if let shown, shown == (groups, account) {
            for (tab, value) in zip(tabs.views, [.all] + groups.map { Filter.group($0.id) }) {
                (tab as! PillButton).selected = filter == value
            }
            return
        }
        shown = (groups, account)
        var views: [NSView] = [tab("Clipboard", .all)]
        for group in groups {
            let button = tab(group.name, .group(group.id), Theme.dot(group.color))
            let menu = NSMenu()
            let colors = Store.groupColors
            let palette = NSMenu.palette(
                colors: colors.map { NSColor(hex: $0) },
                titles: ["Blue", "Yellow", "Green", "Red", "Purple", "Orange", "Pink", "Teal"]
            ) { [weak self] menu in
                guard let item = menu.selectedItems.first else { return }
                self?.change { try self?.store.colorGroup(group.id, colors[menu.index(of: item)]) }
            }
            palette.selectionMode = .selectOne
            // The system draws palette colors pale, so each item gets its own image.
            for (item, color) in zip(palette.items, colors) {
                item.image = Theme.dot(color, 18)
                item.onStateImage = Theme.dot(color, 18, checked: true)
            }
            if let n = colors.firstIndex(of: group.color) { palette.items[n].state = .on }
            let row = NSMenuItem()
            row.submenu = palette
            menu.addItem(row)
            menu.addItem(.separator())
            menu.addItem(ActionItem("Rename…") { [weak self] in self?.name(group) })
            if account {
                menu.addItem(ActionItem("Sync on All Macs", on: group.syncs) { [weak self] in
                    self?.change { try self?.store.setSyncs(group.id, !group.syncs) }
                })
            }
            menu.addItem(ActionItem("Delete Group") { [weak self] in self?.change { try self?.store.deleteGroup(group.id) } })
            button.menu = menu
            views.append(button)
        }
        views.append(
            PillButton("New group", image: Theme.symbol("plus", 13), icon: NSSize(width: 32, height: 32), radius: 16) {
                [weak self] _ in self?.name(nil)
            })
        (views.last as! PillButton).tint = Theme.onGlass
        tabs.setViews(views, in: .center)
    }

    private func tab(_ name: String, _ value: Filter, _ image: NSImage? = nil) -> PillButton {
        let button = PillButton(name, image: image, radius: 16) { [weak self] _ in self?.show(value) }
        button.selected = filter == value
        return button
    }

    private func show(_ value: Filter) {
        filter = value
        index = 0
        reloadTabs()
        reload()
        scroll.contentView.scroll(to: .zero)
        focus()
    }

    private func nextTab(_ step: Int) {
        let all: [Filter] = [.all] + groups.map { .group($0.id) }
        let n = all.firstIndex(of: filter) ?? 0
        show(all[(n + step + all.count) % all.count])
    }

    // MARK: Group names

    private var renaming: Group?
    private var adding: Item?

    private func name(_ group: Group?, adding item: Item? = nil) {
        endNaming()
        shown = nil
        let field = NSTextField(string: group?.name ?? "")
        field.placeholderString = "Group name"
        field.font = .systemFont(ofSize: 13, weight: .medium)
        field.cell?.isScrollable = true
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 130).isActive = true
        let box = pill(field, Theme.hover, radius: 16, height: 32)
        naming = field
        renaming = group
        adding = item
        if let group, let n = groups.firstIndex(of: group) {
            let old = tabs.views[n + 1]
            tabs.removeView(old)
            tabs.insertView(box, at: n + 1, in: .center)
        } else {
            tabs.insertView(box, at: tabs.views.count - 1, in: .center)
        }
        panel.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = Theme.coral
        guard item != nil else { return }
        tabs.layoutSubtreeIfNeeded()
        let spot = panel.convertToScreen(field.convert(field.bounds, to: nil))
        tip.show("Name a group to keep this card in", at: spot, on: panel.screen, level: panel.level)
    }

    private func endNaming(save: Bool = false) {
        guard let field = naming else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        naming = nil
        tip.hide()
        if save, !name.isEmpty {
            change {
                if let group = renaming { try store.renameGroup(group.id, name) } else {
                    let id = try store.addGroup(name)
                    Analytics.send("group created", ["groups": groups.count + 1])
                    if let adding { try store.setGroup(adding.id, id) }
                    filter = .group(id)
                    index = 0
                }
            }
        }
        reloadTabs()
        guard panel.isVisible else { return }
        reload()
        focus()
    }

    private func setSearching(_ on: Bool, animated: Bool = true) {
        guard on != searching else { return }
        searching = on
        search.isHidden = !on
        find.fillColor = on ? Theme.hover : .clear
        NSAnimationContext.runAnimationGroup {
            $0.duration = animated && !System.reducesMotion() ? 0.2 : 0
            $0.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            $0.allowsImplicitAnimation = true
            findWidth.constant = on ? Self.field : 32
            glass.layoutSubtreeIfNeeded()
        }
    }

    private func lensPressed() {
        setSearching(!searching || !search.stringValue.isEmpty)
        focus()
    }

    private func focus() {
        panel.makeFirstResponder(searching ? search : keys)
        guard let editor = search.currentEditor() as? NSTextView else { return }
        editor.insertionPointColor = Theme.coral
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    }

    // MARK: Actions

    private func select(_ n: Int, reveal: Bool = true) {
        guard items.indices.contains(n) else { return }
        let old = index
        index = n
        for i in [old, n] { (cards.item(at: i) as? CardItem)?.card.selected = i == n }
        guard reveal, let frame = cards.layoutAttributesForItem(at: IndexPath(item: n, section: 0))?.frame else { return }
        cards.scrollToVisible(frame.insetBy(dx: -20, dy: 0))
    }

    /// With no group yet, this asks for the first one and puts the card in it.
    private func chooseGroup() {
        guard let item = current else { return }
        if groups.isEmpty { return name(nil, adding: item) }
        let menu = NSMenu()
        groupItems(for: item).forEach(menu.addItem)
        select(index)
        menu.popUp(over: cards.item(at: index)?.view ?? cards, y: 40)
    }

    private func groupItems(for item: Item) -> [NSMenuItem] {
        groups.map { group in
            let on = item.group == group.id
            return ActionItem(on ? "Remove from \(group.name)" : "Add to \(group.name)", image: Theme.dot(group.color)) {
                [weak self] in
                if !on { Analytics.count("grouped") }
                self?.change { try self?.store.setGroup(item.id, on ? nil : group.id) }
            }
        } + [
            ActionItem("Add to New Group…", image: Theme.symbol("plus", 11)) { [weak self] in
                self?.name(nil, adding: item)
            }
        ]
    }

    private func paste(_ n: Int? = nil, plain: Bool = false) {
        guard let item = n.map({ items.indices.contains($0) ? items[$0] : nil }) ?? current else { return }
        close { [store] in Paster.paste(item, from: store, plain: plain) }
    }

    private func copyItem() {
        guard let item = current else { return }
        Analytics.count("copied")
        close { [self] in
            change { try store.write(item, to: Preferences.board) }
            Paster.raise(item, in: store)
        }
    }

    private func delete() {
        guard let item = current else { return }
        change { try store.delete(item.id) }
    }

    private func menu(for item: Item) -> NSMenu {
        let menu = NSMenu()
        let verb = Preferences.pastes ? "Paste" : "Copy"
        menu.addItem(ActionItem(verb, key: "\r") { [weak self] in self?.paste() })
        menu.items.last?.keyEquivalentModifierMask = []
        if item.kind != .image, item.kind != .file {
            menu.addItem(ActionItem("\(verb) as Plain Text", key: "\r") { [weak self] in self?.paste(plain: true) })
            menu.items.last?.keyEquivalentModifierMask = .shift
        }
        if Preferences.pastes { menu.addItem(ActionItem("Copy", key: "c") { [weak self] in self?.copyItem() }) }
        menu.addItem(.separator())
        groupItems(for: item).forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete", key: "\u{8}") { [weak self] in self?.delete() })
        return menu
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard naming == nil, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return false
        }
        if event.charactersIgnoringModifiers == "," {
            gear.performClick(nil)
            return true
        }
        guard trail.isEmpty else { return false }
        switch event.charactersIgnoringModifiers {
        // People who press the usual pin shortcut also get here.
        case "g", "p": chooseGroup()
        case "f":
            setSearching(true)
            focus()
        case "\u{7f}": delete()
        case "c" where (search.currentEditor()?.selectedRange.length ?? 0) == 0: copyItem()
        case let key? where Int(key).map { (1...9).contains($0) } == true: paste(Int(key)! - 1)
        default: return false
        }
        return true
    }

    func controlTextDidChange(_ note: Notification) {
        guard note.object as? NSTextField === search else { return }
        if search.stringValue.count == 1 { Analytics.count("searched") }
        index = 0
        reload()
        scroll.contentView.scroll(to: .zero)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if control === naming {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): endNaming(save: true)
            case #selector(NSResponder.cancelOperation(_:)): endNaming()
            default: return false
            }
            return true
        }
        switch command {
        case #selector(NSResponder.moveRight(_:)) where NSMaxRange(textView.selectedRange()) < textView.string.utf16.count,
            #selector(NSResponder.moveLeft(_:)) where index == 0 && !textView.string.isEmpty:
            return false
        default: return act(command)
        }
    }

    private func act(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveDown(_:)): select(index + 1)
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveUp(_:)): select(index - 1)
        case #selector(NSResponder.insertNewline(_:)):
            paste(plain: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        case #selector(NSResponder.insertTab(_:)): nextTab(1)
        case #selector(NSResponder.insertBacktab(_:)): nextTab(-1)
        case #selector(NSResponder.cancelOperation(_:)):
            if !searching { close() } else {
                search.stringValue = ""
                setSearching(false)
                index = 0
                reload()
                focus()
            }
        default: return false
        }
        return true
    }

    // MARK: Cards

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = view.makeItem(withIdentifier: CardItem.id, for: path) as! CardItem
        let item = items[path.item]
        let card = cell.card
        card.item = item
        card.group = groups.first { $0.id == item.group }
        card.namesGroup = filter == .all
        card.selected = path.item == index
        card.select = { [weak self] in self?.select(path.item) }
        card.paste = { [weak self] in self?.paste() }
        card.contextMenu = { [weak self] in self?.menu(for: item) }
        if let blob = item.blob {
            load(blob, into: card) { [store] in Self.picture(store.thumbnail(blob)) }
        } else if item.kind == .file, let path = item.body.split(separator: "\n").first.map(String.init) {
            load(path, into: card) { Self.icon(path) }
        }
        return cell
    }

    func collectionView(
        _ view: NSCollectionView, willDisplay cell: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath
    ) {
        guard !complete, path.item > items.count - 20, let last = items.last else { return }
        let more = load(
            { try store.items(filter, matching: search.stringValue, before: last.id, limit: Self.page) }, or: [])
        complete = more.count < Self.page
        items += more
        DispatchQueue.main.async { [self] in
            let shown = cards.numberOfItems(inSection: 0)
            guard shown < items.count else { return }
            cards.insertItems(at: Set((shown..<items.count).map { IndexPath(item: $0, section: 0) }))
        }
    }

    /// Loads a picture or a file icon away from the main thread. The first icon can take 0.3 s.
    private func load(_ key: String, into card: CardView, _ make: @escaping () -> CGImage?) {
        if let image = thumbnails.object(forKey: key as NSString) {
            card.thumbnail = image
            return
        }
        let id = card.item?.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak card] in
            guard let picture = make() else { return }
            DispatchQueue.main.async {
                guard let self, self.panel.isVisible else { return }
                let image = NSImage(cgImage: picture, size: .zero)
                self.thumbnails.setObject(image, forKey: key as NSString)
                if card?.item?.id == id { card?.thumbnail = image }
            }
        }
    }

    private static func picture(_ url: URL) -> CGImage? {
        let now = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, now) }
    }

    private static func icon(_ path: String) -> CGImage? {
        var box = NSRect(x: 0, y: 0, width: 112, height: 112)
        return NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &box, context: nil, hints: nil)
    }
}
