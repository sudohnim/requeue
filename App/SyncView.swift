import AppKit
import RequeueCore

/// One line about sync, which stays current.
final class SyncStatus: NSTextField {
    private let sync: Sync

    init(_ sync: Sync) {
        self.sync = sync
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for name in [Sync.changed, Sync.statusChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: sync)
        }
        update()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func update() {
        stringValue = sync.request ?? sync.status
        textColor = sync.request == nil ? Theme.mute : Theme.alert
    }
}

/// The sync page: the sign-in, the approval of this Mac, and then the groups and the Macs that sync.
final class SyncView: NSStackView, NSTextFieldDelegate {
    var resized: (() -> Void)?
    private let store: Store
    private let sync: Sync
    private var recovering = false
    private enum Question: Equatable { case newKey, deletion, removal(String) }
    private var question: Question?
    private weak var field: NSTextField?
    private weak var hint: NSTextField?
    private var groups: [Group] = []

    init(store: Store, sync: Sync) {
        (self.store, self.sync) = (store, sync)
        super.init(frame: .zero)
        spacing = 12
        show()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: Sync.changed, object: sync)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged), name: Store.changed, object: store)
    }

    required init?(coder: NSCoder) { nil }

    /// A group of another Mac shows at once, but not while a person types a code.
    @objc private func storeChanged() {
        guard sync.look.stage == .ready, sync.look.adding == nil, (try? store.groups()) != groups else { return }
        show()
    }

    /// The text in a field must stay when a code arrives.
    @objc private func changed() {
        if recovering, case .waiting = sync.look.stage { return tell() }
        recovering = false
        show()
    }

    private func show() {
        let parts: [NSView]
        switch sync.look.stage {
        case .signedOut: parts = [LoginView()]
        case .connecting: parts = [Banner("Connecting", "This Mac asks the relay for your account.", signOut())]
        case .waiting where recovering:
            parts = [Banner("Use your recovery key", "It has 24 letters and digits. You saved it on your first Mac.", recovery())]
        case .waiting(let code): parts = [Banner("Add this Mac", Self.steps, waiting(code))]
        case .confirm:
            let question = "Press Add only when your other Mac says “Added” next to this Mac."
            parts = [Banner("Did your other Mac add this one?", question, answers())]
        case .recovery(let groups):
            let text = "It opens your groups when you have no other Mac. Keep it in your password manager. Nobody can make it again."
            parts = [Banner("Save your recovery key", text, key(groups))]
        case .ready: parts = columns()
        }
        setViews(parts, in: .center)
        alignment = .top
        if sync.look.stage == .ready {
            for part in parts {
                let width = part.widthAnchor.constraint(equalToConstant: 360)
                width.priority = .defaultHigh
                NSLayoutConstraint.activate([width, part.widthAnchor.constraint(equalTo: parts[0].widthAnchor)])
            }
        }
        resized?()
        if let field { window?.makeFirstResponder(field) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let field { window?.makeFirstResponder(field) }
    }

    // MARK: Before this Mac syncs

    private static let steps = "On a Mac that syncs, open Settings, then Sync. Press Add next to this Mac, and type the code that shows here."

    private func column(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 12
        stack.widthAnchor.constraint(equalToConstant: 250).isActive = true
        return stack
    }

    private func signOut() -> NSView {
        BlockButton("Sign Out") { [sync] _ in Task { await sync.signOut() } }
    }

    private func waiting(_ code: String?) -> NSView {
        let digits = label(code.map { "\($0.prefix(3)) \($0.suffix(3))" } ?? "••• •••", Self.digits(34), code == nil ? Theme.onGlass : Theme.ink)
        digits.setAccessibilityLabel(code.map { "Code \($0)" } ?? "Waiting for your other Mac")
        let other = BlockButton("Use Recovery Key…") { [weak self] _ in self?.recover(true) }
        return column([digits, NSStackView(views: [other, signOut()])])
    }

    private static func digits(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .medium) }

    private func answers() -> NSView {
        column([LargeButton("Add This Mac") { [sync] in sync.confirm() }, signOut()])
    }

    private func recover(_ on: Bool) {
        recovering = on
        show()
    }

    private func recovery() -> NSView {
        let field = input("Recovery key", width: 330)
        let hint = label("", .systemFont(ofSize: 13), Theme.alert)
        self.hint = hint
        let use = BlockButton("Use Key") { [weak self] _ in self?.useKey() }
        let stack = column([field, hint, NSStackView(views: [BlockButton("Cancel") { [weak self] _ in self?.recover(false) }, use])])
        tell()
        return stack
    }

    private func tell() {
        hint?.stringValue = sync.look.recoveryFailed ?? " "
    }

    private func useKey() {
        guard let text = field?.stringValue else { return }
        Task { await sync.recover(with: text) }
    }

    private func key(_ groups: [String]) -> NSView {
        let lines = "\(groups.prefix(3).joined(separator: "  "))\n\(groups.suffix(3).joined(separator: "  "))"
        let key = label(lines, Self.digits(20))
        key.setAccessibilityLabel(groups.joined(separator: " "))
        let copy = BlockButton("Copy") { button in
            let board = Preferences.board
            // The watcher and other clipboard apps skip concealed text.
            board.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
            board.setString(groups.joined(separator: "-"), forType: .string)
            board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            button.title = "Copied"
        }
        let done = BlockButton("I Saved It") { [sync] _ in sync.savedRecovery() }
        return column([key, NSStackView(views: [copy, done])])
    }

    private func input(_ name: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(string: "")
        field.font = Self.digits(13)
        field.bezelStyle = .roundedBezel
        field.placeholderString = name
        field.setAccessibilityLabel(name)
        field.delegate = self
        field.cell?.isScrollable = true
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        self.field = field
        return field
    }

    // MARK: Groups, Macs and the account

    private func columns() -> [NSView] {
        do { groups = try store.groups() } catch { System.report("the groups failed", error) }
        let choices = RowGroup(
            groups.isEmpty ? [("No groups yet. Press + in the clipboard.", NSView())]
                : groups.map { group in
                    (group.name, Switch("Sync \(group.name)", on: group.syncs) { [weak self, store] on in
                        // This page made the change, so it needs no new controls.
                        if let n = self?.groups.firstIndex(where: { $0.id == group.id }) { self?.groups[n].syncs = on }
                        Analytics.send("group sync changed", ["on": on])
                        do { try store.setSyncs(group.id, on) } catch { System.report("the group did not change", error) }
                    })
                }, truncates: true)
        for (title, group) in zip(choices.titles, groups) {
            let dot = NSTextAttachment()
            dot.image = Theme.dot(group.color)
            let text = NSMutableAttributedString(attachment: dot)
            text.append(NSAttributedString(string: "  \(group.name)", attributes: [.font: title.font!, .foregroundColor: Theme.ink]))
            title.attributedStringValue = text
        }

        let macs = RowGroup(sync.look.macs.map(row), truncates: true)
        if let adding = sync.look.adding, let n = sync.look.macs.firstIndex(where: { $0.id == adding.id }), adding.failed {
            macs.titles[n].textColor = Theme.alert
        }

        let new = BlockButton("New Key…") { [weak self, sync] _ in
            sync.look.savedRecovery ? self?.ask(.newKey) : self?.makeKey()
        }
        let delete = BlockButton("Delete…") { [weak self] _ in self?.ask(.deletion) }
        let account = RowGroup([
            ("Status", SyncStatus(sync)), (sync.email, signOut()),
            question == .newKey ? ("The old key stops working.", answers("Make New Key") { [weak self] in self?.makeKey() })
                : ("Recovery key", new),
            question == .deletion ? ("Your Macs keep their copies.", answers("Delete") { [sync] in Task { await sync.deleteAccount() } })
                : ("Delete account", delete),
        ], truncates: true)
        return [("Groups that sync", choices), ("Your Macs", macs), ("Account", account)].map { name, rows in
            let title = label(name, .systemFont(ofSize: 12, weight: .medium), Theme.onGlass)
            let stack = NSStackView(views: [title, rows])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            rows.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return stack
        }
    }

    private func makeKey() { Task { await sync.makeRecovery() } }

    private func ask(_ new: Question?) {
        question = new
        show()
    }

    /// The question stands in the row, because a dialog closes the panel.
    private func answers(_ title: String, _ act: @escaping () -> Void) -> NSView {
        let yes = BlockButton(title) { [weak self] _ in
            self?.ask(nil)
            act()
        }
        yes.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.alert])
        return NSStackView(views: [BlockButton("Cancel") { [weak self] _ in self?.ask(nil) }, yes])
    }

    private func row(_ mac: Sync.Mac) -> (String, NSView) {
        if let adding = sync.look.adding, adding.id == mac.id {
            let cancel = BlockButton("Cancel") { [sync] _ in sync.cancelAdding() }
            guard adding.ready else { return ("Waiting for \(mac.name)", cancel) }
            return (adding.failed ? "Wrong code" : "Code on \(mac.name)", NSStackView(views: [input("Code", width: 84), cancel]))
        }
        if mac.isThis { return (mac.name, note("This Mac")) }
        if question == .removal(mac.id) {
            let others = sync.look.macs.filter(\.isApproved).count > 2
            return (others ? "You add the others again." : "You get a new recovery key.", answers("Remove") { [sync] in
                Task { await sync.remove(mac.id) }
            })
        }
        let button = BlockButton(mac.isApproved ? "Remove…" : "Add…") { [weak self, sync] _ in
            mac.isApproved ? self?.ask(.removal(mac.id)) : sync.add(mac.id)
        }
        button.setAccessibilityLabel("\(mac.isApproved ? "Remove" : "Add") \(mac.name)")
        return (mac.name, sync.look.added.contains(mac.id) ? NSStackView(views: [note("Added"), button]) : button)
    }

    private func note(_ text: String) -> NSTextField {
        let note = NSTextField(labelWithString: text)
        note.textColor = Theme.mute
        return note
    }

    // MARK: Keys

    func controlTextDidChange(_ note: Notification) {
        guard !recovering, let code = field?.stringValue.filter(\.isNumber), code.count == 6 else { return }
        Task { await sync.enter(code) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)) where recovering: useKey()
        case #selector(NSResponder.cancelOperation(_:)): recovering ? recover(false) : sync.cancelAdding()
        default: return false
        }
        return true
    }
}
