import AppKit
import RequeueCore

enum Paster {
    private static var asked = false

    /// Puts the item on the pasteboard, then types Cmd+V into the active app if macOS allows it.
    static func paste(_ item: Item, from store: Store, plain: Bool) {
        do { try store.write(item, to: Preferences.board, plain: plain) } catch {
            return System.report("the item was not copied", error)
        }
        Analytics.count("pasted")
        guard System.canPaste() else {
            if !asked { ask() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { System.typePaste() }
    }

    static func ask() {
        asked = true
        System.askForPaste()
    }
}
