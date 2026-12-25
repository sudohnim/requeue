import AppKit
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    /// The main panel, plus short names for what a person does with it.
    @MainActor final class PanelDriver {
        let main: MainPanel
        let sync: Sync
        var guides = 0
        var saves = true
        var recording: [Bool] = []

        init(_ store: Store, _ sync: Sync? = nil, plan: Plan? = nil) {
            let sync = sync ?? Sync(store: store)
            self.sync = sync
            sync.start()
            weak var me: PanelDriver?
            main = MainPanel(store: store) { page in
                let recorder: (Bool) -> Void = { me?.recording.append($0) }
                return switch page {
                case .settings:
                    SettingsView(
                        store: store, sync: sync, saves: true, setSaves: { me?.saves = $0 }, recorder: recorder,
                        openSync: { me?.main.show(.sync) }, openPlan: plan == nil ? nil : { me?.main.show(.plan) },
                        tutorial: { me?.guides += 1 })
                case .sync: SyncView(store: store, sync: sync)
                case .plan: PlanView(plan!)
                }
            }
            me = self
        }

        var panel: NSWindow? {
            NSApp.windows.last { $0.accessibilityLabel() == "Requeue" && $0.isVisible }
        }
        var root: NSView { panel!.contentView! }
        var search: NSTextField { root.all(NSTextField.self).first { $0.accessibilityLabel() == "Search clipboard" }! }
        var naming: NSTextField? { root.all(NSTextField.self).first { $0.placeholderString == "Group name" } }
        var buttons: [PillButton] { root.all(PillButton.self).filter { !$0.isHiddenOrHasHiddenAncestor } }
        var tabs: [String] { buttons.map(\.label).filter { !["New group", "Settings", "Search"].contains($0) } }
        var grid: NSCollectionView { root.all(NSCollectionView.self)[0] }
        var cards: [CardView] {
            root.layoutSubtreeIfNeeded()
            grid.layoutSubtreeIfNeeded()
            return (0..<grid.numberOfItems(inSection: 0)).compactMap { (grid.item(at: $0) as? CardItem)?.card }
        }
        var titles: [String] { cards.map { $0.item!.title } }
        var selected: String? { cards.first(where: \.selected)?.item?.title }
        var texts: [String] { root.all(NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue) }
        var editor: NSTextView { panel!.firstResponder as! NSTextView }

        func control(_ label: String) -> NSButton {
            root.all(NSButton.self).first { $0.accessibilityLabel() == label || $0.title == label }!
        }
        func press(_ label: String) { buttons.first { $0.label == label }!.performClick(nil) }
        func type(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }
        func send(_ command: Selector) { panel!.firstResponder!.doCommand(by: command) }
        @discardableResult func command(_ key: String) -> Bool {
            panel!.performKeyEquivalent(with: RequeueTests.key(key, 0, .command))
        }
    }

    func openPanel(_ bodies: String...) throws -> PanelDriver {
        for body in bodies { try store.add(.text(body, app: "Notes")) }
        let driver = PanelDriver(store)
        driver.main.open()
        return driver
    }

    @Test func panelOpensAndClosesWithItsShortcut() async throws {
        let s = PanelDriver(store)
        s.main.toggle()
        #expect(s.panel != nil)
        #expect(s.texts.contains("Nothing copied yet"))
        try await until("the octopus climbs up") { NSApp.windows.contains { $0.isVisible && $0.ignoresMouseEvents } }
        s.main.toggle()
        #expect(s.panel == nil)
        s.main.close()
        #expect(!NSApp.windows.contains { $0.isVisible && $0.ignoresMouseEvents })
    }

    @Test func panelOpensStillWithReducedMotion() async throws {
        System.reducesMotion = { true }
        let s = try openPanel("one")
        #expect(s.panel?.frame.minY == NSScreen.main!.frame.minY + 12)
        try await until("the octopus shows") { NSApp.windows.contains { $0.isVisible && $0.ignoresMouseEvents } }
    }

    @Test func panelClosesWhenItLosesTheKeyboard() throws {
        let s = try openPanel("one")
        s.main.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(s.panel == nil)
    }

    @Test func arrowsMoveTheSelection() throws {
        let s = try openPanel("one", "two", "three")
        #expect(s.titles == ["three", "two", "one"])
        #expect(s.selected == "three")
        s.send(#selector(NSResponder.moveRight(_:)))
        s.send(#selector(NSResponder.moveDown(_:)))
        #expect(s.selected == "one")
        s.send(#selector(NSResponder.moveDown(_:)))
        #expect(s.selected == "one")
        s.send(#selector(NSResponder.moveLeft(_:)))
        s.send(#selector(NSResponder.moveUp(_:)))
        #expect(s.selected == "three")
    }

    @Test func searchFiltersAndEscapeClears() throws {
        let s = try openPanel("Invoice 2291", "Lunch")
        s.press("Search")
        s.type("inv")
        #expect(s.titles == ["Invoice 2291"])
        s.type("zzz")
        #expect(s.titles.isEmpty && s.texts.contains("No matches"))
        s.send(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.titles.count == 2)
        s.send(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.panel == nil)
    }

    @Test func searchOpensFromItsIconAndClosesWithEscape() throws {
        let s = try openPanel("one", "two")
        let box = s.buttons.first { $0.label == "Search" }!.superview!
        var width: CGFloat { box.frame.width }
        #expect(width == 32)
        let lens = s.buttons.first { $0.label == "Search" }!, tab = s.buttons.first { $0.label == "Clipboard" }!
        #expect(lens.convert(lens.bounds, to: nil).maxX < tab.convert(tab.bounds, to: nil).minX)
        s.press("Search")
        #expect(width > 200)
        s.press("Search")
        #expect(width == 32)
        s.command("f")
        #expect(width > 200)
        s.send(#selector(NSResponder.cancelOperation(_:)))
        #expect(width == 32 && s.panel != nil)
        #expect(!(s.panel!.firstResponder is NSText), "a closed search shows no cursor")
        s.panel!.sendEvent(key("t"))
        #expect(width == 32 && s.titles.count == 2)
        s.panel!.sendEvent(key("\u{F703}", 124, [.function, .numericPad]))
        #expect(s.selected == "one")
        s.press("Search")
        s.type("tw")
        #expect(s.titles == ["two"])
        s.press("Search")
        #expect(width > 200, "a search with text stays open")
        s.main.close()
        s.main.open()
        #expect(width == 32 && s.titles.count == 2)
    }

    @Test func returnPastesTheSelectedCard() async throws {
        let s = try openPanel("one", "two")
        s.send(#selector(NSResponder.moveRight(_:)))
        s.send(#selector(NSResponder.insertNewline(_:)))
        #expect(s.panel == nil)
        #expect(Preferences.board.string(forType: .string) == "one")
        try await until("the app types Cmd+V") { self.asked == ["type"] }
    }

    @Test func returnOnlyCopiesWhenPastingIsOff() async throws {
        Preferences.pastes = false
        System.canPaste = { false }
        let s = try openPanel("one", "two")
        let menu = try #require(s.cards[0].menu(for: click(.rightMouseDown, .zero)))
        #expect(menu.items.map(\.title) == ["Copy", "Copy as Plain Text", "", "Add to New Group…", "", "Delete"])
        s.send(#selector(NSResponder.insertNewline(_:)))
        #expect(s.panel == nil)
        #expect(Preferences.board.string(forType: .string) == "two")
        try await Task.sleep(for: .milliseconds(150))
        #expect(asked.isEmpty)
    }

    @Test func pasteAsksOnceForThePermission() throws {
        System.canPaste = { false }
        let id = try store.add(.text("one", app: ""))
        let item = try #require(store.items().first { $0.id == id })
        Paster.ask()
        Paster.paste(item, from: store, plain: true)
        #expect(asked == ["paste"])
        #expect(Preferences.board.string(forType: .string) == "one")
    }

    @Test func aFileCardGetsItsIconAfterThePanelOpens() async throws {
        try store.add(Clip(kind: .file, body: "/etc/hosts", app: "Finder"))
        let s = try openPanel()
        #expect(s.cards[0].thumbnail == nil)
        try await until("the icon shows") { s.cards[0].thumbnail != nil }
        s.main.close()
    }

    @Test func pasteReportsAMissingImage() throws {
        try store.add(Clip(kind: .image, body: "", app: "", image: png()))
        let item = try store.items()[0]
        try FileManager.default.removeItem(at: store.image(item.blob!))
        Paster.paste(item, from: store, plain: false)
        #expect(asked == ["report: the item was not copied"])
    }

    @Test func commandKeysActOnCards() async throws {
        let s = try openPanel("one", "two", "three")
        #expect(!s.command("j"))
        #expect(!s.panel!.performKeyEquivalent(with: key("c")))
        s.command("\u{7f}")
        try await until("the card goes away") { s.titles == ["two", "one"] }
        s.command("2")
        #expect(Preferences.board.string(forType: .string) == "one")
        try await until("the pasted item is first") { try self.store.items().first?.body == "one" }
        s.main.open()
        s.command("9")
        s.main.open()
        s.send(#selector(NSResponder.moveRight(_:)))
        s.command("c")
        #expect(s.panel == nil)
        #expect(Preferences.board.string(forType: .string) == "two")
    }

    @Test func actionsWithoutACardDoNothing() throws {
        let s = try openPanel()
        for key in ["g", "c", "\u{7f}"] { #expect(s.command(key)) }
        #expect(s.panel != nil && menus.isEmpty)
        s.command("1")
        #expect(Preferences.board.string(forType: .string) == nil)
    }

    @Test func firstGroupIsNamedInPlaceAndTakesTheCard() throws {
        let s = try openPanel("one", "two")
        s.command("p")
        #expect(menus.isEmpty && s.naming != nil)
        #expect(
            NSApp.windows.contains { w in
                w.isVisible && w.contentView!.all(NSTextField.self).contains { $0.stringValue.hasPrefix("Name a group") }
            })
        #expect(!s.command("g"))
        s.type("Bills")
        s.editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        s.send(#selector(NSResponder.insertNewline(_:)))
        #expect(s.tabs == ["Clipboard", "Bills"])
        #expect(s.titles == ["two"])
        #expect(s.cards[0].group?.name == "Bills")
    }

    @Test func escapeCancelsAGroupName() throws {
        let s = try openPanel("one")
        s.press("New group")
        s.type("Nope")
        s.send(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.naming == nil)
        #expect(try store.groups().isEmpty)
    }

    @Test func closingThePanelDropsAGroupName() throws {
        let s = try openPanel("one")
        s.press("New group")
        s.type("Nope")
        s.main.close()
        #expect(try store.groups().isEmpty)
    }

    @Test func commandGAddsAndRemoves() async throws {
        try store.addGroup("Bills")
        let s = try openPanel("one")
        choice = "Add to Bills"
        s.command("g")
        #expect(menus == [["Add to Bills", "Add to New Group…"]])
        try await until("the card shows its group") { s.cards.first?.group?.name == "Bills" }
        choice = "Remove from Bills"
        s.command("g")
        try await until("the card has no group") { s.cards.first.map { $0.group == nil } == true }
        choice = "Add to New Group…"
        s.command("g")
        #expect(s.naming != nil)
    }

    @Test func tabsFilterRenameColorAndDelete() async throws {
        let id = try store.addGroup("Bills")
        try store.addGroup("Work")
        try store.setGroup(store.add(.text("bill", app: "")), id)
        let s = try openPanel("other")
        s.send(#selector(NSResponder.insertTab(_:)))
        #expect(s.titles == ["bill"] && !s.cards[0].namesGroup)
        s.send(#selector(NSResponder.insertTab(_:)))
        #expect(s.texts.contains("Nothing here yet"))
        s.send(#selector(NSResponder.insertTab(_:)))
        #expect(s.titles == ["other", "bill"] && s.cards[1].namesGroup)
        s.send(#selector(NSResponder.insertBacktab(_:)))
        #expect(s.titles.isEmpty)

        func menu() -> NSMenu { s.buttons.first { $0.label == "Bills" }!.menu! }
        let palette = try #require(menu().items[0].submenu)
        #expect(palette.items.map(\.title).prefix(2) == ["Blue", "Yellow"])
        #expect(palette.items[0].state == .on)
        palette.performActionForItem(at: 3)
        #expect(try store.groups()[0].color == Store.groupColors[3])

        menu().performActionForItem(at: menu().indexOfItem(withTitle: "Rename…"))
        #expect(s.naming?.stringValue == "Bills")
        s.editor.selectAll(nil)
        s.type("Invoices")
        s.send(#selector(NSResponder.insertNewline(_:)))
        #expect(s.tabs == ["Clipboard", "Invoices", "Work"])

        s.press("Invoices")
        let last = s.buttons.first { $0.label == "Invoices" }!.menu!
        last.performActionForItem(at: last.indexOfItem(withTitle: "Delete Group"))
        try await until("the tab goes away") { s.tabs == ["Clipboard", "Work"] }
        #expect(s.titles == ["other", "bill"])
    }

    @Test func cardsAnswerToClicksAndTheirMenu() async throws {
        let s = try openPanel("one", "two", "three")
        let card = s.cards[1]
        #expect(card.acceptsFirstMouse(for: nil))
        card.mouseDown(with: click(.leftMouseDown, card.convert(NSPoint(x: 30, y: 30), to: nil), in: s.panel))
        #expect(s.selected == "two" && s.panel != nil)
        let menu = try #require(card.menu(for: click(.rightMouseDown, .zero)))
        #expect(menu.items.map(\.title) == ["Paste", "Paste as Plain Text", "Copy", "", "Add to New Group…", "", "Delete"])
        menu.performActionForItem(at: 6)
        try await until("the card goes away") { s.titles == ["three", "one"] }
        for (title, expected) in [("Paste", "three"), ("Paste as Plain Text", "three"), ("Copy", "three")] {
            s.main.open()
            choice = title
            #expect(s.cards.first { $0.item!.title == "three" }!.accessibilityPerformShowMenu())
            #expect(Preferences.board.string(forType: .string) == expected && s.panel == nil)
        }
        s.main.open()
        #expect(s.cards[1].accessibilityPerformPress())
        #expect(s.panel == nil)
        s.main.open()
        let pill = s.cards[0]
        pill.mouseDown(with: click(.leftMouseDown, pill.convert(NSPoint(x: 180, y: 190), to: nil), in: s.panel))
        #expect(s.panel == nil)
    }

    @Test func imageCardsLoadTheirPicture() async throws {
        try store.add(Clip(kind: .image, body: "", app: "Preview", image: png()))
        let s = try openPanel()
        try await until("the picture loads") { s.cards.first?.thumbnail != nil }
        #expect(s.cards[0].menu(for: click(.rightMouseDown, .zero))?.items.map(\.title).contains("Paste as Plain Text") == false)
        s.main.close()
        s.main.open()
        s.command("f")
        s.type("Image")
        try await until("the picture comes again") { s.cards.first?.thumbnail != nil }
        s.type(" ")
        #expect(s.cards.first?.thumbnail != nil, "a picture that is loaded shows at once")
    }

    @Test func newCopiesShowWhileThePanelIsOpen() async throws {
        let s = try openPanel("one", "two")
        s.send(#selector(NSResponder.moveRight(_:)))
        try store.add(.text("three", app: ""))
        try await until("the new card shows") { s.titles == ["three", "two", "one"] }
        #expect(s.selected == "one")
    }

    @Test func longHistoriesLoadInPages() async throws {
        for n in 0..<130 { try store.add(.text("item \(n)", app: "")) }
        let s = try openPanel()
        #expect(s.grid.numberOfItems(inSection: 0) == 100)
        for _ in 0..<99 { s.send(#selector(NSResponder.moveDown(_:))) }
        try await until("the next page loads") { s.grid.numberOfItems(inSection: 0) == 130 }
    }

    @Test func cardsKeepTheirPlaceWithAMouse() throws {
        let s = try openPanel("one")
        let place = s.cards[0].convert(s.cards[0].bounds, to: nil)
        s.grid.enclosingScrollView!.scrollerStyle = .legacy
        #expect(s.cards[0].convert(s.cards[0].bounds, to: nil) == place)
        #expect(place.minY == 14 && s.root.bounds.maxY - place.maxY == 46)
    }

    @Test func panelSurvivesABrokenStore() throws {
        let s = try openPanel("one")
        try store.db.script("DROP TABLE item")
        s.command("f")
        s.type("x")
        #expect(s.titles.isEmpty)
    }
}
