import AppKit
import RequeueCore

/// This Mac on the relay. The Keychain keeps it.
struct Identity: Codable, Equatable {
    var token, device, email: String
    /// Nil until another Mac approves this one.
    var key: Data?
    var savedRecovery = false
    /// The key that replaces `key` when a Mac leaves. It waits here until the relay agrees.
    var next: NextKey?

    struct NextKey: Codable, Equatable {
        let key: Data
        let removes: String
    }
}

/// Keeps the groups that sync equal on all Macs of an account.
@MainActor final class Sync {
    /// The page must show something else.
    static let changed = Notification.Name("RequeueSyncChanged")
    static let statusChanged = Notification.Name("RequeueSyncStatusChanged")

    enum Stage: Equatable {
        case signedOut, connecting, ready
        /// The code shows once an approved Mac answers.
        case waiting(code: String?)
        /// The person confirms that the other Mac is really theirs.
        case confirm
        case recovery([String])
    }

    struct Mac: Equatable {
        let id, name: String
        let isThis, isApproved: Bool
    }

    /// The Mac that this one adds now.
    struct Adding: Equatable {
        let id: String
        var ready = false, failed = false
    }

    /// Everything that a page shows, except the status.
    struct Look: Equatable {
        var stage = Stage.signedOut
        var macs: [Mac] = []
        var adding: Adding?
        var added: Set<String> = []
        var recoveryFailed: String?
        var savedRecovery = false
    }

    private(set) var look = Look() {
        didSet { if look != oldValue { NotificationCenter.default.post(name: Self.changed, object: self) } }
    }
    private(set) var status = "" {
        didSet { if status != oldValue { NotificationCenter.default.post(name: Self.statusChanged, object: self) } }
    }
    var email: String { identity?.email ?? "" }
    /// What the person must do before all is well.
    var request: String? {
        switch look.stage {
        case .waiting, .confirm: "This Mac waits"
        case .ready where look.macs.contains { !$0.isApproved && !$0.isThis }: "A new Mac waits"
        case .ready where !look.savedRecovery: "Save a recovery key"
        case .recovery: "Save a recovery key"
        default: nil
        }
    }
    var canSync: Bool { identity?.key != nil && look.stage != .connecting }

    private let store: Store
    private let url: URL
    private let save: (String?) throws -> Void
    private let load: () -> String?
    private var identity: Identity? { didSet { look.savedRecovery = identity?.savedRecovery ?? false } }
    private var relay: Relay { Relay(url: url, token: identity?.token ?? "") }
    private var task: Task<Void, Never>?
    private var poke: AsyncStream<Void>.Continuation?
    private var newMacs = true, newChanges = true, approved = false
    private var pause = 1.0

    // The new Mac.
    private var joiner: Pairing.Joiner?
    private var answer: (commitment: String, nonce: Data)?
    private var answers = 0
    private var session: Pairing.Session?
    private var offered: AccountKey?
    private var refused = false

    // The approved Mac.
    private var approver = Pairing.Approver()
    private var meeting: Pairing.Session?
    private var misses = 0, started = false

    init(
        store: Store, url: URL = Preferences.relay, load: @escaping () -> String? = { System.session() },
        save: @escaping (String?) throws -> Void = { try System.saveSession($0) }
    ) {
        (self.store, self.url, self.load, self.save) = (store, url, load, save)
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged), name: Store.changed, object: store)
    }

    // MARK: Start and stop

    func start() {
        guard task == nil, let text = load() else { return }
        guard let identity = try? JSONDecoder().decode(Identity.self, from: Data(text.utf8)) else { return forget() }
        self.identity = identity
        run()
    }

    /// Starts after a sign-in.
    func begin(_ new: Identity) async {
        await stop()
        do { try store.forgetSync() } catch { System.report("the old sync was not ended", error) }
        keep { $0 = new }
        run()
    }

    private func run() {
        look = Look(stage: identity?.key == nil ? .connecting : .ready, savedRecovery: identity?.savedRecovery ?? false)
        status = "Connecting…"
        task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await self?.connect() } catch let failure as Relay.Failure where failure.status == 401 {
                    // Another Mac removed this one.
                    self?.forget()
                    return
                } catch {}
                guard let self, !Task.isCancelled else { return }
                status = "Offline"
                let rest = pause
                pause = min(pause * 2, 60)
                try? await Task.sleep(for: .seconds(rest))
            }
        }
    }

    func stop() async {
        let old = task
        task = nil
        old?.cancel()
        poke?.finish()
        await old?.value
    }

    /// This Mac forgets the account at once, also when the relay does not answer. Its groups stay.
    func signOut() async {
        let relay = relay
        await stop()
        forget()
        do { try await relay.delete("/sessions/current") } catch { System.report("the relay did not end the session", error) }
    }

    private func forget() {
        do {
            try store.forgetSync()
            try save(nil)
        } catch { System.report("the account was not removed", error) }
        identity = nil
        (joiner, answer, session, offered, meeting) = (nil, nil, nil, nil, nil)
        (answers, refused, approved, task) = (0, false, false, nil)
        Preferences.account = nil
        status = ""
        look = Look()
    }

    private func keep(_ change: (inout Identity?) -> Void) {
        change(&identity)
        guard let identity else { return }
        do {
            try save(String(decoding: JSONEncoder().encode(identity), as: UTF8.self))
            Preferences.account = identity.email
        } catch { System.report("the account was not saved", error) }
    }

    // MARK: The connection

    /// Reads the events of the relay, and works when something is new here or there.
    private func connect() async throws {
        let events = try await System.events(relay.request("GET", "/events"))
        let (signals, poke) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.poke = poke
        (newMacs, newChanges) = (true, true)
        let reader = Task {
            defer { poke.finish() }
            for try await line in events where line.hasPrefix("data:") {
                if line.hasSuffix(" 0") { newMacs = true }
                newChanges = true
                poke.yield()
            }
        }
        defer { reader.cancel() }
        poke.yield()
        for await _ in signals {
            try Task.checkCancellation()
            try await work()
            pause = 1
        }
    }

    @objc private func storeChanged() {
        DispatchQueue.main.async { [weak self] in self?.poke?.yield() }
    }

    private func work() async throws {
        while newMacs {
            newMacs = false
            try await meet()
        }
        if approved, let next = identity?.next { try await replaceKey(with: next) }
        guard approved, let data = identity?.key else { return }
        let key = try AccountKey(data)
        while newChanges {
            newChanges = false
            try await Self.pull(store, key, relay) { [weak self] in self?.status = "Syncing…" }
        }
        do {
            try await Self.push(store, key, relay) { [weak self] in self?.status = "Syncing…" }
            status = "Up to date"
        } catch let failure as Relay.Failure where failure.status == 507 {
            status = "Storage is full"
        }
    }

    private nonisolated static func pull(
        _ store: Store, _ key: AccountKey, _ relay: Relay, busy: @escaping @MainActor () -> Void
    ) async throws {
        while true {
            let list: [Relay.Change] = try await relay.get("/changes?after=\(store.cursor())")
            if list.isEmpty { return }
            for change in list {
                try Task.checkCancellation()
                if try store.isOwn(change.id, seq: change.seq) {
                    try store.skip(to: change.seq)
                    continue
                }
                await busy()
                if change.deleted {
                    try store.applyDeletion(of: change.id, seq: change.seq)
                    continue
                }
                do {
                    let sealed = try await relay.object(change.id)
                    try Task.checkCancellation()
                    do {
                        let record = try Record(encoded: key.open(sealed, as: change.id))
                        guard key.name(record.kind, record.key) == change.id else { throw Relay.Failure(status: 0) }
                        try store.apply(record, name: change.id, seq: change.seq)
                    } catch {
                        // One bad object must not stop the others.
                        System.report("an item from another Mac was not read", error)
                        try store.skip(to: change.seq)
                    }
                    if sealed.count > 1_000_000 { trimMemory() }
                } catch let failure as Relay.Failure where failure.status == 404 {
                    try store.skip(to: change.seq)
                }
            }
        }
    }

    private nonisolated static func push(
        _ store: Store, _ key: AccountKey, _ relay: Relay, busy: @escaping @MainActor () -> Void
    ) async throws {
        while let change = try store.pending() {
            try Task.checkCancellation()
            await busy()
            let name = key.name(change.kind, change.key)
            let upload = try store.upload(for: change, name: name)
            var seq: Int64 = 0
            switch upload {
            case .nothing: break
            case .delete: try await relay.delete("/objects/\(name)")
            case .put(let record):
                let sealed = try key.seal(record.encoded(), as: name)
                do { seq = try await relay.put(object: name, sealed) } catch let failure as Relay.Failure
                where failure.status == 413 { System.report("an item is too large to sync", failure) }
                if sealed.count > 1_000_000 { trimMemory() }
            }
            try Task.checkCancellation()
            try store.finish(change, name: name, upload, seq: seq)
        }
    }

    // MARK: The Macs of the account

    private func meet() async throws {
        let list: [Relay.Device] = try await relay.get("/devices")
        guard let me = list.first(where: { $0.id == identity?.device }) else { throw Relay.Failure(status: 401) }
        look.macs = list.map { Mac(id: $0.id, name: $0.name, isThis: $0.id == me.id, isApproved: $0.approved) }
        approved = me.approved && identity?.key != nil
        if approved {
            if look.stage == .connecting { look.stage = .ready }
            return try await answer(list)
        }
        if identity?.key != nil, list.contains(where: \.approved) {
            // Another Mac made a new account key.
            keep {
                $0?.key = nil
                $0?.next = nil
                $0?.savedRecovery = false
            }
            joiner = nil
        }
        if joiner == nil { joiner = try Pairing.Joiner() }
        guard let joiner else { return }
        guard me.publicKey == joiner.publicKey.base64EncodedString() else {
            (answer, session, offered) = (nil, nil, nil)
            newMacs = true
            return try await relay.put(
                "/devices/current/public-key", ["public_key": joiner.publicKey.base64EncodedString()])
        }
        if !refused, !list.contains(where: \.approved) { return try await makeAccountKey() }
        try await join(me, joiner)
    }

    /// The first Mac makes the key of the account. The relay refuses when the account has one already.
    private func makeAccountKey() async throws {
        let key = try identity?.key.map(AccountKey.init) ?? AccountKey()
        keep { $0?.key = key.data }
        do { try await relay.put("/devices/\(identity!.device)/key", ["sealed_key": "first"]) } catch let failure as Relay.Failure
        where failure.status == 403 {
            keep { $0?.key = nil }
            refused = true
            look.stage = .waiting(code: nil)
            return
        }
        (approved, newMacs) = (true, true)
        look.stage = .ready
        await makeRecovery()
    }

    private func join(_ me: Relay.Device, _ joiner: Pairing.Joiner) async throws {
        if let commitment = me.commitment, commitment != answer?.commitment {
            // A dishonest relay could ask again and again until it likes the code.
            guard answers < 10 else { return look.stage = .waiting(code: nil) }
            answers += 1
            let nonce = Pairing.nonce()
            (answer, session) = ((commitment, nonce), nil)
            look.stage = .waiting(code: nil)
            return try await relay.put(
                "/devices/\(me.id)/pairing", ["commitment": commitment, "nonce": nonce.base64EncodedString()])
        }
        if session == nil, let answer, let reveal = me.reveal {
            session = joiner.session(
                commitment: Data(base64Encoded: answer.commitment) ?? Data(), nonce: answer.nonce,
                reveal: Data(base64Encoded: reveal) ?? Data())
        }
        if let session, let package = me.sealedKey {
            offered = try? joiner.open(package, in: session)
            if offered != nil { return look.stage = .confirm }
        }
        // Without the code of this start, an old approval is worth nothing.
        if me.sealedKey != nil { (self.joiner, newMacs) = (nil, true) }
        look.stage = .waiting(code: session?.code)
    }

    /// The person saw that the other Mac added this one.
    func confirm() {
        guard let offered else { return }
        keep {
            $0?.key = offered.data
            $0?.savedRecovery = true
        }
        self.offered = nil
        do { try store.restartSync() } catch { System.report("the sync did not start again", error) }
        look.stage = .ready
        (newMacs, newChanges) = (true, true)
        poke?.yield()
    }

    // MARK: Adding a Mac

    func add(_ id: String, failed: Bool = false) {
        approver = Pairing.Approver()
        (meeting, misses, started) = (nil, 0, false)
        look.adding = Adding(id: id, failed: failed)
        newMacs = true
        poke?.yield()
    }

    private func answer(_ list: [Relay.Device]) async throws {
        guard let adding = look.adding, !adding.ready else { return }
        guard let mac = list.first(where: { $0.id == adding.id }), !mac.approved else { return look.adding = nil }
        // The new Mac can be slower than the person, or start again.
        guard let publicKey = mac.publicKey.flatMap({ Data(base64Encoded: $0) }) else { return }
        let commitment = approver.commitment.base64EncodedString()
        if mac.commitment == nil || !started {
            started = true
            return try await relay.put("/devices/\(mac.id)/pairing", ["commitment": commitment])
        }
        guard mac.commitment == commitment, let nonce = mac.nonce.flatMap({ Data(base64Encoded: $0) }) else { return }
        meeting = approver.session(publicKey: publicKey, nonce: nonce)
        try await relay.put(
            "/devices/\(mac.id)/pairing", ["commitment": commitment, "reveal": approver.reveal.base64EncodedString()])
        look.adding?.ready = true
    }

    /// Compares the code of the new Mac. After three wrong codes, both Macs start again.
    func enter(_ code: String) async {
        guard let adding = look.adding, let meeting, let data = identity?.key else { return }
        guard code.filter(\.isNumber) == meeting.code else {
            misses += 1
            if misses == 3 { return add(adding.id, failed: true) }
            look.adding?.failed = true
            return NSSound.beep()
        }
        let added = await act {
            try await $0.put("/devices/\(adding.id)/key", ["sealed_key": self.approver.seal(AccountKey(data), for: meeting)])
        }
        guard added else { return }
        Analytics.send("mac added")
        look.added.insert(adding.id)
        look.adding = nil
    }

    func cancelAdding() { look.adding = nil }

    /// The removed Mac knows the account key, so the others get a new one.
    func remove(_ id: String) async {
        guard look.macs.first(where: { $0.id == id })?.isApproved == true else {
            await act { try await $0.delete("/devices/\(id)") }
            return
        }
        keep { $0?.next = .init(key: AccountKey().data, removes: id) }
        poke?.yield()
    }

    /// A stop at any point is safe: the relay accepts the same request again.
    private func replaceKey(with next: Identity.NextKey) async throws {
        try await relay.put("/account/key", ["remove": next.removes])
        try store.restartSync()
        keep {
            $0?.key = next.key
            $0?.next = nil
            $0?.savedRecovery = false
        }
        look.added = []
        (newMacs, newChanges) = (true, true)
        poke?.yield()
        await makeRecovery()
    }

    /// The copies stay on each Mac.
    func deleteAccount() async {
        guard await act({ try await $0.delete("/account") }) else { return }
        await stop()
        forget()
        Analytics.send("account deleted")
    }

    // MARK: The recovery key

    func makeRecovery() async {
        guard let data = identity?.key else { return }
        let recovery = RecoveryKey()
        let made = await act {
            try await $0.put("/recovery", ["sealed": recovery.seal(AccountKey(data)), "proof": recovery.proof])
        }
        if made { look.stage = .recovery(recovery.groups) }
    }

    func savedRecovery() {
        keep { $0?.savedRecovery = true }
        look.stage = .ready
    }

    func recover(with text: String) async {
        struct Sealed: Decodable { let sealed: String }
        guard let recovery = RecoveryKey(text) else { return look.recoveryFailed = "A recovery key has 24 letters and digits." }
        do {
            let sealed: Sealed = try await relay.get("/recovery")
            guard let key = try? recovery.open(sealed.sealed) else {
                return look.recoveryFailed = "This key does not open your account."
            }
            try await relay.put(
                "/devices/\(identity?.device ?? "")/key", ["sealed_key": "recovered", "proof": recovery.proof])
            offered = key
            look.recoveryFailed = nil
            confirm()
        } catch let failure as Relay.Failure where failure.status == 404 {
            look.recoveryFailed = "This account has no recovery key."
        } catch { look.recoveryFailed = "The relay does not answer. Try again." }
    }

    @discardableResult
    private func act(_ work: (Relay) async throws -> Void) async -> Bool {
        do {
            try await work(relay)
            return true
        } catch {
            System.report("the relay did not answer", error)
            return false
        }
    }
}
