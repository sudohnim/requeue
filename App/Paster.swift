import AppKit
import RequeueCore

enum Paster {
    private static var asked = false

    /// Puts the item on the pasteboard, then types Cmd+V if the person wants it and macOS allows it.
    static func paste(_ item: Item, from store: Store, plain: Bool) {
        do { try store.write(item, to: Preferences.board, plain: plain) } catch {
            return System.report("the item was not copied", error)
        }
        raise(item, in: store)
        Analytics.count(Preferences.pastes ? "pasted" : "copied")
        guard Preferences.pastes else { return }
        guard System.canPaste() else {
            if !asked { ask() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { System.typePaste() }
    }

    /// The search index of a long text needs up to 0.4 s, so the paste does not wait for it.
    static func raise(_ item: Item, in store: Store) {
        DispatchQueue.global(qos: .userInitiated).async {
            do { try store.touch(item.id) } catch { System.report("the item was not moved", error) }
        }
    }

    static func ask() {
        asked = true
        System.askForPaste()
    }
}
