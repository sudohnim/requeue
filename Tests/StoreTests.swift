import AppKit
import Testing

@testable import RequeueCore

func makeStore() throws -> (Store, URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "requeue-\(UUID().uuidString)")
    return (try Store(directory: folder), folder)
}

func png(_ width: Int = 64, _ height: Int = 48) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}

@Test(arguments: [
    ("#0F7B6C", Kind.text), ("https://developer.apple.com/documentation", .link), ("mailto:a@b.co", .link),
    ("SELECT id, kind\nFROM item\nORDER BY created DESC\nLIMIT 50;", .code), ("git log --oneline", .code),
    ("let x = foo(1);\nreturn x;", .code), ("Thanks for the report. I can reproduce it.", .text),
    ("Move the launch to 14 March\nHire two support engineers", .text), ("let me know if that works", .text),
    ("Note: call Sam", .text), ("from here to there", .text),
])
func classifies(text: String, kind: Kind) {
    #expect(classify(text) == kind)
}

@Test func newestFirstAndDuplicatesMoveToTheFront() throws {
    let (store, _) = try makeStore()
    for s in ["one", "two", "three"] { try store.add(.text(s, app: "Notes")) }
    let id = try store.items().last!.id
    let group = try store.addGroup("G")
    try store.setGroup(id, group)
    try store.add(.text("one", app: "Mail"))
    let items = try store.items()
    #expect(items.map(\.body) == ["one", "three", "two"])
    #expect(items[0].group == group)
    #expect(try store.items(matching: "one").count == 1)
}

@Test func searchesByPrefixInAnyField() throws {
    let (store, _) = try makeStore()
    try store.add(.text("Invoice 2291 is due", app: "Mail"))
    try store.add(.text("Résumé draft", app: "Pages"))
    #expect(try store.items(matching: "inv 22").count == 1)
    #expect(try store.items(matching: "resume").count == 1)
    #expect(try store.items(matching: "pages").count == 1)
    #expect(try store.items(matching: "\"* OR (").count == 0)
    #expect(try store.items(matching: "  ").count == 2)
}

@Test func groupsKeepItemsWhenDeleted() throws {
    let (store, _) = try makeStore()
    let group = try store.addGroup("Snippets")
    let id = try store.add(.text("a", app: ""))
    try store.setGroup(id, group)
    #expect(try store.items(.group(group)).map(\.id) == [id])
    try store.colorGroup(group, "#E0202B")
    #expect(try store.groups().first?.color == "#E0202B")
    try store.deleteGroup(group)
    #expect(try store.items().first?.group == nil)
}

@Test func expiryKeepsGroupedItems() throws {
    let (store, _) = try makeStore()
    let old = Date(timeIntervalSinceNow: -100 * 86400)
    try store.add(.text("old", app: ""), now: old)
    try store.setGroup(store.add(.text("grouped", app: ""), now: old), store.addGroup("G"))
    try store.add(.text("new", app: ""))
    try store.expire(olderThan: 30 * 86400, limit: .max)
    #expect(try store.items().map(\.body) == ["new", "grouped"])
    try store.expire(olderThan: nil, limit: 1)
    #expect(try store.items().map(\.body) == ["grouped"])
}

@Test func deleteAllLeavesNothingOnDisk() throws {
    let (store, folder) = try makeStore()
    try store.add(.text("secret-token-value", app: ""))
    try store.add(Clip(kind: .image, body: "", app: "Preview", image: png()))
    #expect(try store.items().first?.title == "Image, 64 × 48")
    try store.deleteAll()
    #expect(try store.items().isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "blobs").path).isEmpty)
    for name in ["requeue.db", "requeue.db-wal"] {
        let data = (try? Data(contentsOf: folder.appending(path: name))) ?? Data()
        #expect(data.range(of: Data("secret-token-value".utf8)) == nil)
    }
}

@MainActor @Test func watcherStoresCopiesAndSkipsPrivateOnes() async throws {
    let (store, _) = try makeStore()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let watcher = Watcher(store: store, board: board)
    func copy(_ text: String, mark: String? = nil, gap: Int = 0) async throws {
        board.clearContents()
        watcher.check()
        try await Task.sleep(for: .milliseconds(gap))
        board.setString(text, forType: .string)
        watcher.check()
        if let mark { board.setData(Data(), forType: .init(mark)) }
        try await Task.sleep(for: .milliseconds(500))
    }
    try await copy("hello")
    try await until("the copy is stored") { try store.items().first?.body == "hello" }
    try await copy("slow app", gap: 200)
    try await until("the slow copy is stored") { try store.items().first?.body == "slow app" }
    try await copy("hunter2", mark: "org.nspasteboard.ConcealedType")
    watcher.paused = true
    try await copy("while paused")
    watcher.paused = false
    #expect(try store.items().map(\.body) == ["slow app", "hello"])

    try store.write(store.items()[1], to: board)
    watcher.check()
    #expect(board.string(forType: .string) == "hello")
    try await Task.sleep(for: .milliseconds(300))
    #expect(try store.items().map(\.body) == ["slow app", "hello"], "the watcher skips the copy of the app itself")
}

@Test func imagesAndFilesRoundTrip() throws {
    let (store, _) = try makeStore()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let image = png()
    board.clearContents()
    board.setData(image, forType: .png)
    try store.add(#require(readClip(board, app: "Preview")))
    try store.write(store.items()[0], to: board)
    #expect(board.data(forType: .png) == image)

    board.clearContents()
    board.writeObjects([NSURL(fileURLWithPath: "/etc/hosts")])
    let clip = try #require(readClip(board, app: "Finder"))
    #expect(clip.kind == .file && clip.body.hasSuffix("/etc/hosts"))
}

@Test func staysFastWith100kItems() throws {
    let (store, _) = try makeStore()
    try store.db.script(
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)
        INSERT INTO item (id, uuid, kind, title, body, app, created, hash, bytes)
        SELECT i, i, 'text', 'number ' || i, word || ' number ' || i, 'Notes', i, i, 30 FROM (
            SELECT i, CASE i % 4 WHEN 0 THEN 'invoice' WHEN 1 THEN 'launch' WHEN 2 THEN 'report' ELSE 'design' END word
            FROM n);
        """)
    let clock = ContinuousClock()
    // The other tests run at the same time, so one slow run says nothing.
    func median(_ work: () throws -> Void) rethrows -> Duration {
        try (0..<20).map { _ in try clock.measure(work) }.sorted()[10]
    }
    let list = try median { _ = try store.items() }
    let common = try median { _ = try store.items(matching: "invoice") }
    let rare = try median { _ = try store.items(matching: "number 9999") }
    print("100k items, median of 20: list \(list), common word \(common), rare word \(rare)")
    #expect(list < .milliseconds(20) && common < .milliseconds(20) && rare < .milliseconds(20))
}
