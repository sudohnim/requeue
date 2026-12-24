import AppKit
import AuthenticationServices
import Carbon.HIToolbox
import CryptoKit
import Testing

@testable import Requeue
@testable import RequeueCore

extension AppTests {
    /// The guide window, plus short names for what a person does with it.
    @MainActor struct GuideDriver {
        var window: NSWindow? { NSApp.windows.last { $0.isVisible && $0.title == "Welcome to Requeue" } }
        private var views: [NSView] { window!.contentView!.tree.filter { !$0.isHiddenOrHasHiddenAncestor } }
        var texts: [String] { views.compactMap { ($0 as? NSTextField)?.stringValue } }
        func button(_ name: String) -> NSButton? {
            views.compactMap { $0 as? NSButton }.first {
                $0.title == name || $0.accessibilityLabel() == name || ($0 as? PillButton)?.label == name
            }
        }
        func press(_ name: String) { button(name)!.performClick(nil) }
        func field(_ name: String) -> NSTextField? {
            views.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == name }
        }
    }

    private func open(_ page: Page) -> PanelDriver {
        let driver = PanelDriver(store)
        driver.main.open(page)
        return driver
    }

    @Test func theGuideTakesAPersonThroughEachStep() async throws {
        Preferences.welcomed = false
        var shown = 0
        var recording: [Bool] = []
        let guide = Guide(store: store, showPanel: { _ in shown += 1 }, recorder: { recording.append($0) })
        guide.open()
        let g = GuideDriver()
        let room = NSScreen.main!.visibleFrame
        #expect(room.contains(g.window!.frame) && g.window!.frame.minY >= room.minY + 280, "the main panel has room below")
        #expect(g.texts.contains("Hi, I’m Taco.") && g.button("Back") == nil)

        g.press("Show Me")
        #expect(g.field("Text to copy")?.currentEditor()?.selectedRange.length == 32)
        try store.add(.text("my first copy", app: ""))
        try await until("Taco sees the copy") { g.texts.contains("Got it!") }

        g.press("Continue")
        try await until("the panel comes up") { shown == 1 }
        let editor = g.field("Paste here")!.currentEditor() as! NSTextView
        editor.insertText("my first copy", replacementRange: editor.selectedRange())
        #expect(g.texts.contains("There it is!"))
        g.press("Change shortcut: Open Requeue")
        #expect(recording == [true])

        g.press("Continue")
        #expect(recording == [true, false] && Preferences.guideStep == 3)
        try store.add(.text("not from the screen", app: "Notes"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(g.texts.contains("Copy what you can’t select"))
        try store.add(.text("Two tacos, extra salsa", app: "Screen"))
        try await until("Taco sees the text") { g.texts.contains("“Two tacos, extra salsa”") }

        g.press("Continue")
        g.press("Not Now")
        g.press("Open at login")
        #expect(asked == ["login true"])
        g.press("Back")
        #expect(g.texts.contains("Use Requeue on all your Macs") && shown == 1)
        g.press("Not Now")
        #expect(!Preferences.welcomed)
        g.press("Done")
        #expect(!guide.isOpen && Preferences.welcomed && Preferences.guideStep == 0)
    }

    @Test func theGuideOffersMissingPermissions() async throws {
        System.canPaste = { false }
        System.canCapture = { false }
        let guide = Guide(store: store, showPanel: { _ in }, recorder: { _ in })
        guide.open(.paste)
        let g = GuideDriver()
        g.press("Allow Pasting…")
        System.canPaste = { true }
        try await until("the button leaves") { g.button("Allow Pasting…") == nil }
        g.press("Continue")
        g.press("Allow Screen Reading…")
        #expect(asked.prefix(2) == ["paste", "capture"])
        System.canCapture = { true }
        try await until("the shortcut shows") { g.button("Change shortcut: Copy from screen") != nil }
        g.window!.performClose(nil)
        #expect(!guide.isOpen)
    }

    @Test(.enabled(if: CGPreflightScreenCaptureAccess(), "This needs the Screen Recording permission"))
    func aRealCaptureReadsThePictureInTheGuide() async throws {
        System.picture = nil
        let guide = Guide(store: store, showPanel: { _ in }, recorder: { _ in })
        guide.open(.screen)
        let g = GuideDriver()
        let screen = g.window!.screen!, frame = g.window!.frame
        try await Task.sleep(for: .milliseconds(300))
        let capture = Capture(store: store)
        let area = NSRect(x: frame.midX - 150, y: frame.minY + 60, width: 300, height: 170)
        capture.begin(selecting: area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY))
        try await until("Taco sees the text", 60) { g.texts.contains { $0.contains("Two tacos, extra salsa") } }
        capture.dismiss()
    }

    @Test func theGuideReportsALoginItemProblem() {
        struct Refused: Error {}
        System.setOpensAtLogin = { _ in throw Refused() }
        let guide = Guide(store: store, showPanel: { _ in }, recorder: { _ in })
        guide.open(.end)
        GuideDriver().press("Open at login")
        #expect(asked == ["report: the login item did not change"])
    }

    @Test func loginGoesBackToTheSettings() {
        let s = open(.settings)
        s.control("Sign In…").performClick(nil)
        #expect(s.texts.contains("Use Requeue on all your Macs") && s.buttons.map(\.label) == ["Settings"])
        s.press("Settings")
        s.control("Open tutorial").performClick(nil)
        #expect(s.guides == 1)
    }

    @Test func providerButtonsDrawAndOpenTheBrowser() throws {
        let s = open(.sync)
        for title in ["Continue with Apple", "Continue with Google"] {
            let button = s.control(title)
            let calm = button.pixels().color(20, 8)
            button.mouseEntered(with: click(.mouseMoved, .zero))
            #expect(button.pixels().color(20, 8) != calm)
            button.mouseExited(with: click(.mouseMoved, .zero))
            #expect(button.drawsFocusRing && !button.focusRingMaskBounds.isEmpty && button.acceptsFirstMouse(for: nil))
        }
        s.control("Continue with Google").performClick(nil)
        #expect(asked.last?.hasPrefix("\(Preferences.relay)/login/google?challenge=") == true)
        #expect(s.texts.contains("Continue in your browser."))
    }

    @Test func appleSignsInThroughTheMac() async throws {
        var results: [Identity?] = []
        Account.arrived = { results.append($0) }
        var hash = ""
        System.appleToken = { hash = $0; return AppleToken(token: "signed", code: "once") }
        open(.sync).control("Continue with Apple").performClick(nil)
        try await until("the relay answers") { results.count == 1 }
        #expect(results[0]?.email == "ana@example.com" && requests[0].url!.path == "/sessions/apple")
        let body = try JSONDecoder().decode([String: String].self, from: requests[0].httpBody!)
        #expect(body["token"] == "signed" && body["code"] == "once")
        #expect(hash == SHA256.hash(data: Data(body["nonce"]!.utf8)).map { String(format: "%02x", $0) }.joined())

        System.appleToken = { _ in throw ASAuthorizationError(.canceled) }
        await Account.signInWithApple()
        #expect(results.count == 2 && results[1] == nil && Account.failed && asked.isEmpty)
        System.appleToken = { _ in throw URLError(.unknown) }
        await Account.signInWithApple()
        #expect(asked == ["report: the sign-in failed"])
        System.hasApple = { false }
        #expect(!open(.sync).root.all(NSButton.self).contains { $0.title == "Continue with Apple" })
    }

    @Test func aSignInSendsTheSecretAndKeepsTheSession() async throws {
        Account.signInWithGoogle()
        let challenge = URLComponents(string: asked[0])!.queryItems![0].value!
        let identity = await Account.finish(URL(string: "requeue://login?code=abc")!)
        #expect(identity == Identity(token: "secret", device: "one", email: "ana@example.com") && !Account.failed)
        let body = try JSONDecoder().decode([String: String].self, from: requests[0].httpBody!)
        let hash = Data(SHA256.hash(data: Data(body["verifier"]!.utf8))).base64EncodedString()
        #expect(hash.filter { $0 != "=" } == challenge.replacing("-", with: "+").replacing("_", with: "/"))
        #expect(body["code"] == "abc" && requests[0].url!.path == "/sessions")
        #expect(await Account.finish(URL(string: "requeue://login?code=again")!) == nil)
        #expect(requests.count == 1, "a link works only after a sign-in starts here")
        let s = open(.settings)
        await s.sync.begin(identity!)
        #expect(session!.contains("secret") && Preferences.account == "ana@example.com")
        s.main.open(.settings)
        s.control("Open sync").performClick(nil)
        s.control("Sign Out").performClick(nil)
        try await until("this Mac forgets the account") { session == nil && Preferences.account == nil }
        try await until("the relay ends the session") { requests.count == 2 }
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(s.texts.contains("Use Requeue on all your Macs"))
    }

    @Test func aFailedSignInSaysSo() async throws {
        for (link, code) in [("requeue://login", 200), ("requeue://login?code=old", 400)] {
            reply.0 = code
            Account.signInWithGoogle()
            #expect(await Account.finish(URL(string: link)!) == nil)
            #expect(Account.failed && session == nil && Preferences.account == nil)
            #expect(asked.last == "report: the sign-in failed")
        }
        #expect(open(.sync).texts.contains("The sign-in did not finish. Try again."))
    }

    @Test func aSignOutWorksWithoutTheRelay() async throws {
        struct Refused: Error {}
        let sync = Sync(store: store)
        await sync.begin(Identity(token: "secret", device: "one", email: "ana@example.com"))
        reply.0 = 500
        System.saveSession = { _ in throw Refused() }
        await sync.signOut()
        #expect(Preferences.account == nil && sync.look.stage == .signedOut)
        #expect(asked == ["report: the account was not removed", "report: the relay did not end the session"])
        session = "an old session"
        sync.start()
        #expect(sync.look.stage == .signedOut)
    }
}
