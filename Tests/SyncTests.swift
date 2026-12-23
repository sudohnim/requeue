import AppKit
import CryptoKit
import Testing

@testable import Requeue
@testable import RequeueCore

private let relayBinary = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "relay/target/debug/requeue-relay")

/// A real relay with one account.
@MainActor private final class LocalRelay {
    let process = Process()
    let folder = AppTests.home.appending(path: "relay-\(UUID().uuidString)")
    let port = Int.random(in: 20000...60000)
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }
    private var macs = 0

    init() async throws {
        System.fetch = AppTests.network.fetch
        System.events = AppTests.network.events
        try start()
        try await until("the relay starts") { FileManager.default.fileExists(atPath: folder.appending(path: "relay.db").path) }
        try await answers()
        try db().run("INSERT INTO account (id, email, created) VALUES ('ana', 'ana@example.com', 0)")
    }

    private func start() throws {
        process.executableURL = relayBinary
        process.environment = ["PORT": "\(port)", "RELAY_DATA": folder.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
    }

    private func answers() async throws {
        for _ in 0..<200 {
            if (try? await URLSession.shared.data(from: url.appending(path: "health"))) != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func db() throws -> Database { try Database(folder.appending(path: "relay.db").path) }

    /// Does what a sign-in does, without Google.
    func signIn() throws -> Identity {
        macs += 1
        let id = UUID().uuidString.lowercased(), token = "token \(macs)"
        let hash = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        try db().run(
            "INSERT INTO device (id, account, name, token, created) VALUES (?, 'ana', ?, ?, ?)", id, "Mac \(macs)", hash, macs)
        return Identity(token: token, device: id, email: "ana@example.com")
    }

    func mac() async throws -> Mac {
        let mac = try Mac(url)
        try await mac.sync.begin(signIn())
        return mac
    }

    /// The first Mac of the account.
    func first() async throws -> Mac {
        let mac = try await mac()
        try await until("the first Mac makes a recovery key") { mac.recoveryKey != nil }
        mac.sync.savedRecovery()
        return mac
    }

    func second(after one: Mac) async throws -> Mac {
        let two = try await mac()
        try await until("the first Mac sees it") { one.waiting != nil }
        one.sync.add(one.waiting!)
        try await until("both Macs know the code") { two.code != nil && one.sync.look.adding?.ready == true }
        await one.sync.enter(two.code!)
        try await until("the second Mac asks") { two.sync.look.stage == .confirm }
        two.sync.confirm()
        return two
    }

    var stored: [Data] {
        let blobs = folder.appending(path: "blobs")
        return (try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: nil))?
            .filter { !$0.lastPathComponent.hasPrefix("backup") }.compactMap { try? Data(contentsOf: $0) } ?? []
    }
}

@MainActor private final class Mac {
    let store: Store
    let sync: Sync
    let url: URL
    var saved: String?

    init(_ url: URL) throws {
        self.url = url
        store = try Store(directory: AppTests.home.appending(path: UUID().uuidString))
        weak var me: Mac?
        sync = Sync(store: store, url: url, load: { me?.saved }, save: { me?.saved = $0 })
        me = self
    }

    var waiting: String? { sync.look.macs.first { !$0.isApproved && !$0.isThis }?.id }
    var code: String? {
        if case .waiting(let code) = sync.look.stage { code } else { nil }
    }
    var recoveryKey: [String]? {
        if case .recovery(let key) = sync.look.stage { key } else { nil }
    }
    func bodies(_ group: String) throws -> [String] {
        guard let id = try store.groups().first(where: { $0.name == group })?.id else { return [] }
        return try store.items(.group(id)).map { $0.kind == .image ? "image" : $0.body }.sorted()
    }
    func add(_ text: String, to group: Int64) throws { try store.setGroup(store.add(.text(text, app: "Notes")), group) }
    func group(_ name: String) throws -> Group { try store.groups().first { $0.name == name }! }
}

private let hasRelay = FileManager.default.fileExists(atPath: relayBinary.path)

extension AppTests {
    private func png(_ text: String) -> Data {
        NSBitmapImageRep(cgImage: picture(text)).representation(using: .png, properties: [:])!
    }

    @Test(.enabled(if: hasRelay)) func twoMacsKeepAGroupEqual() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        let work = try one.store.addGroup("Work"), home = try one.store.addGroup("Home")
        let image = png("A picture")
        try one.add("the secret plan", to: work)
        try one.store.setGroup(one.store.add(Clip(kind: .image, body: "", app: "Preview", image: image)), work)
        try one.add("only here", to: home)
        try one.store.setSyncs(work, true)

        let two = try await relay.second(after: one)
        try await until("the group arrives") { try two.bodies("Work") == ["image", "the secret plan"] }
        #expect(try two.store.groups().map(\.name) == ["Work"] && two.group("Work").syncs)
        #expect(try two.store.groups()[0].color == one.group("Work").color)
        let copy = try two.store.items().first { $0.kind == .image }!
        #expect(try Data(contentsOf: two.store.image(copy.blob!)) == image && copy.app == "Preview")
        #expect(relay.stored.count == 3)
        #expect(!relay.stored.contains { $0.range(of: Data("secret".utf8)) != nil || $0.range(of: Data("Work".utf8)) != nil })

        try two.add("from two", to: two.group("Work").id)
        try two.store.renameGroup(two.group("Work").id, "Office")
        try await until("the new item and name arrive") {
            try one.bodies("Office") == ["from two", "image", "the secret plan"]
        }
        try one.store.delete(one.store.items().first { $0.body == "the secret plan" }!.id)
        try await until("the deletion arrives") { try two.bodies("Office") == ["from two", "image"] }
        try one.store.setGroup(one.store.items().first { $0.body == "from two" }!.id, nil)
        try await until("the item leaves the group") { try two.bodies("Office") == ["image"] }
        #expect(try two.store.items().contains { $0.body == "from two" }, "it stays in the history")
        #expect(try !two.store.items().contains { $0.body == "only here" })

        try two.store.setSyncs(two.group("Office").id, false)
        try await until("the group stops to sync") { try !one.group("Office").syncs }
        #expect(try one.bodies("Office") == ["image"], "each Mac keeps its items")
        try one.store.setSyncs(work, true)
        try await until("it syncs again") { try two.group("Office").syncs }
        try one.store.deleteGroup(work)
        try await until("the group is gone") { try two.store.groups().isEmpty }
        #expect(try two.store.items().count == 2)
        try await until("all is sent") { one.sync.status == "Up to date" && two.sync.status == "Up to date" }
        #expect(asked.isEmpty)
        await one.sync.stop()
        await two.sync.stop()
    }

    @Test(.enabled(if: hasRelay)) func changesWaitWhileAMacIsOffline() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        let id = try one.store.addGroup("Work")
        try one.store.setSyncs(id, true)
        for n in 1...3 { try one.add("item \(n)", to: id) }
        let two = try await relay.second(after: one)
        try await until("the items arrive") { try two.bodies("Work").count == 3 }

        await two.sync.stop()
        try two.store.renameGroup(two.group("Work").id, "Older name")
        try two.store.delete(two.store.items().first { $0.body == "item 1" }!.id)
        try two.add("made offline", to: two.group("Older name").id)
        try await Task.sleep(for: .milliseconds(20))
        try one.store.renameGroup(id, "Newer name")
        try one.store.delete(one.store.items().first { $0.body == "item 2" }!.id)
        try await until("one is done") { try one.store.pending() == nil }
        two.sync.start()
        for mac in [one, two] {
            try await until("both Macs agree") { try mac.bodies("Newer name") == ["item 3", "made offline"] }
        }
        #expect(two.sync.look.stage == .ready, "an approved Mac needs no new code")
        await one.sync.stop()
        await two.sync.stop()
    }

    @Test(.enabled(if: hasRelay)) func aWrongCodeAddsNobody() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        let two = try await relay.mac()
        try await until("the first Mac sees it") { one.waiting != nil }
        #expect(one.sync.request == "A new Mac waits" && two.sync.request == "This Mac waits")
        one.sync.add(one.waiting!)
        try await until("the code shows") { two.code != nil && one.sync.look.adding?.ready == true }
        let old = two.code!
        let wrong = old == "000000" ? "111111" : "000000"
        await one.sync.enter(wrong)
        #expect(one.sync.look.adding == Sync.Adding(id: one.waiting!, ready: true, failed: true))
        await one.sync.enter(wrong)
        await one.sync.enter(wrong)
        try await until("a new code comes") { two.code != nil && two.code != old && one.sync.look.adding?.ready == true }
        #expect(two.sync.look.stage != .confirm)
        one.sync.cancelAdding()
        await one.sync.enter(two.code!)
        #expect(one.waiting != nil && one.sync.look.adding == nil)
        await one.sync.remove(one.waiting!)
        try await until("the removed Mac is signed out") { two.sync.look.stage == .signedOut && two.saved == nil }
        try await until("it leaves the list") { one.sync.look.macs.count == 1 }
        await one.sync.stop()
    }

    @Test(.enabled(if: hasRelay)) func aRemovedMacLeavesNoKeyBehind() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        let id = try one.store.addGroup("Work")
        try one.add("first", to: id)
        try one.store.setSyncs(id, true)
        let two = try await relay.second(after: one), three = try await relay.second(after: one)
        for mac in [two, three] { try await until("the item arrives") { try mac.bodies("Work") == ["first"] } }
        let old = relay.stored
        await three.sync.stop()
        try three.add("made offline", to: three.group("Work").id)
        await one.sync.remove(one.sync.look.macs[1].id)
        try await until("the removed Mac is signed out") { two.sync.look.stage == .signedOut }
        try await until("a new recovery key shows") { one.recoveryKey != nil }
        one.sync.savedRecovery()
        try await until("all is sent again") { try one.store.pending() == nil && relay.stored.count >= 2 }
        #expect(try relay.db().rows("SELECT id FROM object") { $0.string(0) }.count == 2)
        #expect(relay.stored.filter { !old.contains($0) }.count == 2)

        three.sync.start()
        try await until("the other Mac needs a code") { three.sync.look.stage == .waiting(code: nil) }
        try await until("the first Mac sees it") { one.waiting != nil }
        one.sync.add(one.waiting!)
        try await until("both Macs know the code") { three.code != nil && one.sync.look.adding?.ready == true }
        await one.sync.enter(three.code!)
        try await until("it asks") { three.sync.look.stage == .confirm }
        three.sync.confirm()
        try await until("both agree") { try one.bodies("Work") == ["first", "made offline"] }
        #expect(try three.bodies("Work") == ["first", "made offline"])
        for mac in [one, three] { await mac.sync.stop() }
    }

    @Test(.enabled(if: hasRelay)) func aRemovalFinishesAfterAStop() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        let id = try one.store.addGroup("Work")
        try one.store.setSyncs(id, true)
        let two = try await relay.second(after: one)
        try await until("the group arrives") { try !two.store.groups().isEmpty }
        await one.sync.stop()
        await one.sync.remove(one.sync.look.macs[1].id)
        #expect(two.sync.look.stage == .ready)
        one.sync.start()
        try await until("the removal reaches the relay") { two.sync.look.stage == .signedOut }
        try await until("the first Mac goes on") { one.recoveryKey != nil }
        await one.sync.stop()
    }

    @Test(.enabled(if: hasRelay)) func aRecoveryKeyOpensTheAccount() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.mac()
        try await until("the recovery key shows") { one.recoveryKey != nil }
        let first = one.recoveryKey!.joined()
        one.sync.savedRecovery()
        await one.sync.makeRecovery()
        let key = one.recoveryKey!.joined(separator: " ").lowercased()
        one.sync.savedRecovery()
        let id = try one.store.addGroup("Work")
        try one.add("keep me", to: id)
        try one.store.setSyncs(id, true)
        try await until("it is on the relay") { try one.store.pending() == nil && relay.stored.count == 2 }
        await one.sync.signOut()
        #expect(try one.bodies("Work") == ["keep me"] && !one.group("Work").syncs && one.saved == nil)

        let two = try await relay.mac()
        try await until("no Mac can approve it") { two.sync.look.stage == .waiting(code: nil) }
        for (text, problem) in [("short", "A recovery key has 24 letters and digits."), (first, "This key does not open your account.")] {
            await two.sync.recover(with: text)
            #expect(two.sync.look.recoveryFailed == problem)
        }
        await two.sync.recover(with: key)
        try await until("the group is back") { try two.bodies("Work") == ["keep me"] }
        await two.sync.stop()
    }

    @Test(.enabled(if: hasRelay)) func aPersonAddsAMacInThePanel() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.mac()
        try one.store.addGroup("Work")
        let s = PanelDriver(one.store, one.sync)
        s.main.open(.settings)
        s.control("Open sync").performClick(nil)
        try await until("the recovery key shows") { s.texts.contains("Save your recovery key") }
        s.control("Copy").performClick(nil)
        #expect(Preferences.board.string(forType: .string) == one.recoveryKey!.joined(separator: "-"))
        #expect(readClip(Preferences.board, app: "") == nil, "the history does not keep it")
        s.control("I Saved It").performClick(nil)
        s.control("Sync Work").performClick(nil)
        #expect(try one.group("Work").syncs && s.texts.contains("This Mac"))

        let two = try await relay.mac()
        try await until("the new Mac shows") { s.texts.contains("Mac 2") && s.texts.contains("A new Mac waits") }
        s.control("Add Mac 2").performClick(nil)
        let field = { s.root.all(NSTextField.self).first { $0.accessibilityLabel() == "Code" } }
        try await until("the field shows") { field() != nil && two.code != nil }
        #expect(field()!.currentEditor() != nil)
        s.type("12345")
        #expect(s.texts.contains("Code on Mac 2"))
        s.send(#selector(NSResponder.selectAll(_:)))
        s.type(two.code!)
        try await until("the panel says so") { s.texts.contains("Added") }
        try await until("the new Mac asks") { two.sync.look.stage == .confirm }
        s.main.close()

        let t = PanelDriver(two.store, two.sync)
        t.main.open(.sync)
        #expect(t.texts.contains("Did your other Mac add this one?"))
        t.control("Add This Mac").performClick(nil)
        try await until("the columns show") { t.texts.contains("Your Macs") && t.texts.contains("ana@example.com") }
        try await until("the group shows without a new open") { t.root.all(Switch.self).map { $0.accessibilityLabel() } == ["Sync Work"] }
        t.control("New Key…").performClick(nil)
        #expect(t.texts.contains("The old key stops working."))
        t.control("Cancel").performClick(nil)
        t.control("Remove Mac 1").performClick(nil)
        #expect(t.texts.contains("You get a new recovery key."))
        t.control("Remove").performClick(nil)
        try await until("the other Mac is out") { one.sync.look.stage == .signedOut }
        try await until("the new recovery key shows") { t.texts.contains("Save your recovery key") }
        t.control("I Saved It").performClick(nil)
        t.control("Delete…").performClick(nil)
        #expect(t.texts.contains("Your Macs keep their copies."))
        t.control("Delete").performClick(nil)
        try await until("the account is gone") { two.sync.look.stage == .signedOut }
        #expect(try relay.db().rows("SELECT id FROM account") { $0.string(0) }.isEmpty)
        #expect(try two.store.groups().map(\.name) == ["Work"])
    }

    @Test(.enabled(if: hasRelay)) func aWaitingMacCanUseTheRecoveryKey() async throws {
        let relay = try await LocalRelay()
        defer { relay.process.terminate() }
        let one = try await relay.first()
        await one.sync.makeRecovery()
        let key = one.recoveryKey!.joined(separator: "-")
        let two = try await relay.mac()
        let s = PanelDriver(two.store, two.sync)
        s.main.open(.sync)
        try await until("it waits") { s.texts.contains("Add this Mac") }
        s.control("Use Recovery Key…").performClick(nil)
        s.type("wrong")
        s.send(#selector(NSResponder.insertNewline(_:)))
        try await until("the problem shows") { s.texts.contains("A recovery key has 24 letters and digits.") }
        s.send(#selector(NSResponder.cancelOperation(_:)))
        #expect(s.texts.contains("Add this Mac"))
        s.control("Use Recovery Key…").performClick(nil)
        s.type(key)
        s.control("Use Key").performClick(nil)
        try await until("it syncs") { s.texts.contains("Groups that sync") }
        for mac in [one, two] { await mac.sync.stop() }
    }

    @Test func theRelayIsOfflineAndTheAppGoesOn() async throws {
        let mac = try Mac(URL(string: "http://127.0.0.1:1")!)
        await mac.sync.begin(Identity(token: "t", device: "d", email: "e", key: AccountKey().data, savedRecovery: true))
        try await until("the status shows it") { mac.sync.status == "Offline" }
        #expect(mac.sync.look.stage == .ready && mac.sync.request == nil)
        let id = try mac.store.addGroup("Work")
        try mac.store.setSyncs(id, true)
        try mac.add("later", to: id)
        #expect(try mac.store.pending()?.kind == "group")
        await mac.sync.stop()
    }
}

@Suite struct SealTests {
    @Test func onlyTheAccountKeyOpensAnItem() throws {
        let key = AccountKey(), name = key.name("item", "abc")
        #expect(name == key.name("item", "abc") && name != AccountKey().name("item", "abc") && UUID(uuidString: name) != nil)
        var sealed = try key.seal(Data("hello".utf8), as: name)
        #expect(try key.open(sealed, as: name) == Data("hello".utf8))
        #expect(throws: (any Error).self) { try key.open(sealed, as: key.name("item", "other")) }
        #expect(throws: (any Error).self) { try AccountKey().open(sealed, as: name) }
        sealed[sealed.count - 1] ^= 1
        #expect(throws: (any Error).self) { try key.open(sealed, as: name) }
        #expect(throws: SealError.self) { try AccountKey(Data([1])) }
    }

    @Test func aRecoveryKeyAcceptsWhatAPersonTypes() throws {
        let key = AccountKey(), recovery = RecoveryKey()
        #expect(recovery.groups.count == 6 && recovery.groups.allSatisfy { $0.count == 4 })
        let typed = recovery.groups.joined(separator: " - ").lowercased()
            .replacing("0", with: "o").replacing("1", with: "l")
        let again = try #require(RecoveryKey(typed))
        #expect(again == recovery && again.proof == recovery.proof && again.proof != RecoveryKey().proof)
        let sealed = try recovery.seal(key)
        #expect(try again.open(sealed) == key)
        #expect(throws: (any Error).self) { try RecoveryKey().open(sealed) }
        #expect(RecoveryKey("ABCD") == nil && RecoveryKey(String(repeating: "U", count: 24)) == nil)
    }

    @Test func aRelayInTheMiddleIsSeen() throws {
        let key = AccountKey(), nonce = Pairing.nonce()
        let approver = Pairing.Approver(), joiner = try Pairing.Joiner(), thief = try Pairing.Joiner()
        let here = approver.session(publicKey: joiner.publicKey, nonce: nonce)
        let there = try #require(joiner.session(commitment: approver.commitment, nonce: nonce, reveal: approver.reveal))
        #expect(here.code == there.code && here.code.count == 6)
        let package = try approver.seal(key, for: here)
        #expect(try joiner.open(package, in: there) == key)

        #expect(joiner.session(commitment: Pairing.Approver().commitment, nonce: nonce, reveal: approver.reveal) == nil)
        let swapped = approver.session(publicKey: thief.publicKey, nonce: nonce)
        #expect(swapped.code != there.code)
        #expect(throws: (any Error).self) { try thief.open(package, in: there) }
        let other = Pairing.Approver()
        #expect(throws: (any Error).self) { try joiner.open(other.seal(AccountKey(), for: there), in: there) }
    }

    @Test func aBadRecordIsRefused() throws {
        let group = Record.Group(id: UUID().uuidString, name: "Work", color: "#112233")
        func read(_ key: String, _ group: Record.Group?, isItem: Bool) throws -> Record {
            try Record(encoded: Record(key: key, edited: 1, group: group, item: nil, isItem: isItem).encoded())
        }
        #expect(try read(group.id, group, isItem: false).group == group)
        #expect(throws: SealError.self) { try read("../../escape", group, isItem: true) }
        #expect(throws: SealError.self) { try read(group.id, .init(id: "x", name: "", color: "#112233"), isItem: false) }
        #expect(throws: SealError.self) { try read(group.id, .init(id: group.id, name: "", color: "red"), isItem: false) }
    }
}
