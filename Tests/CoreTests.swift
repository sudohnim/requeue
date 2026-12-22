import AppKit
import Testing
import UniformTypeIdentifiers

@testable import RequeueCore

private struct Stop: Error {}

private func board() -> NSPasteboard {
    let board = NSPasteboard.withUniqueName()
    board.clearContents()
    return board
}

private func tiff() -> Data { NSBitmapImageRep(data: png())!.tiffRepresentation! }

// MARK: Database

@Test func databaseReportsErrors() throws {
    #expect(throws: DatabaseError.self) { try Database("/missing/folder/x.db") }
    let db = try Database(":memory:")
    #expect(throws: DatabaseError.self) { try db.script("NOT SQL") }
    #expect(throws: DatabaseError.self) { try db.run("SELECT * FROM missing") }
    try db.script("CREATE TABLE t (a UNIQUE)")
    try db.run("INSERT INTO t VALUES (?)", 1)
    #expect(throws: DatabaseError.self) { try db.run("INSERT INTO t VALUES (?)", 1) }
}

@Test func databaseKeepsEachType() throws {
    let db = try Database(":memory:")
    try db.script("CREATE TABLE t (a, b, c, d, e, f)")
    try db.run("INSERT INTO t VALUES (?, ?, ?, ?, ?, ?)", "é", Int64(7), 8, 1.5, Data([1, 2]), nil)
    let rows = try db.rows("SELECT * FROM t") {
        #expect($0.string(0) == "é" && $0.int(1) == 7 && $0.int(2) == 8 && $0.double(3) == 1.5)
        #expect($0.data(4) == Data([1, 2]) && $0.isNull(5) && $0.optional(5) == nil && $0.data(5) == nil)
        #expect($0.optional(0) == "é" && $0.string(5) == "")
        return 1
    }
    #expect(rows == [1] && db.lastID == 1)
}

@Test func aFailedTransactionChangesNothing() throws {
    let db = try Database(":memory:")
    try db.script("CREATE TABLE t (a)")
    #expect(throws: Stop.self) {
        try db.transaction {
            try db.run("INSERT INTO t VALUES (1)")
            throw Stop()
        }
    }
    #expect(try db.rows("SELECT * FROM t") { _ in }.isEmpty)
}

// MARK: Store

@Test func historySurvivesARestartAndIsPrivate() throws {
    let (store, folder) = try makeStore()
    try store.add(.text("kept", app: "Notes"))
    #expect(try Store(directory: folder).items().map(\.body) == ["kept"])
    let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
    #expect(mode == 0o700)
}

@Test func touchMovesAnItemToTheFront() throws {
    let (store, _) = try makeStore()
    let first = try store.add(.text("one", app: ""))
    let second = try store.add(.text("two", app: ""))
    #expect(try store.touch(second) == second)
    let moved = try store.touch(first)
    #expect(try store.items().map(\.body) == ["one", "two"])
    #expect(try store.items(matching: "one").map(\.id) == [moved])
}

@Test func itemsLoadInPagesAndCutLongText() throws {
    let (store, _) = try makeStore()
    let long = String(repeating: "a", count: 2000)
    for body in [long, "b", "c"] { try store.add(.text(body, app: "")) }
    let page = try store.items(limit: 2)
    #expect(page.map(\.body) == ["c", "b"])
    let rest = try store.items(before: page[1].id, limit: 2)
    #expect(rest.map(\.body.count) == [600])
    #expect(try store.content(of: rest[0].id)?.body == long)
    #expect(try store.content(of: 999) == nil)
}

@Test func deleteRemovesTheRowAndItsFilesOnly() throws {
    let (store, folder) = try makeStore()
    let blobs = folder.appending(path: "blobs")
    let first = try store.add(Clip(kind: .image, body: "", app: "", image: png()))
    try store.add(Clip(kind: .image, body: "", app: "", image: png(20, 20)))
    let old = [FileAttributeKey.creationDate: Date(timeIntervalSinceNow: -60)]
    for file in try FileManager.default.contentsOfDirectory(atPath: blobs.path) {
        try FileManager.default.setAttributes(old, ofItemAtPath: blobs.appending(path: file).path)
    }
    let new = blobs.appending(path: "new.png")
    try Data().write(to: new)
    try store.delete(first)
    #expect(try FileManager.default.contentsOfDirectory(atPath: blobs.path).count == 3)
    #expect(FileManager.default.fileExists(atPath: new.path), "a new file can belong to an item that is not stored yet")
}

@Test func groupsCycleThroughTheColorsAndTakeNewNames() throws {
    let (store, _) = try makeStore()
    for n in 0...8 { try store.addGroup("G\(n)") }
    let groups = try store.groups()
    #expect(groups.map(\.color) == Store.groupColors + [Store.groupColors[0]])
    try store.renameGroup(groups[0].id, "New")
    #expect(try store.groups()[0].name == "New")
}

@Test func changesSendANotification() async throws {
    let (store, _) = try makeStore()
    await confirmation { sent in
        let token = NotificationCenter.default.addObserver(forName: Store.changed, object: store, queue: nil) { _ in sent() }
        defer { NotificationCenter.default.removeObserver(token) }
        _ = try? store.add(.text("one", app: ""))
        try? await Task.sleep(for: .milliseconds(200))
    }
}

// MARK: Titles and images

@Test(arguments: [
    (Kind.text, "\n  first line \nsecond", "first line"), (.text, "", ""),
    (.link, "https://example.com", "example.com"), (.link, "https://example.com/a/b/c%20d", "b/c d"),
    (.link, "mailto:a@b.co", "a@b.co"), (.link, "", ""), (.file, "/a/one.txt", "one.txt"),
    (.file, "/a/one.txt\n/a/two.txt", "2 files"),
])
func namesClips(kind: Kind, body: String, expected: String) {
    #expect(title(for: Clip(kind: kind, body: body, app: "")) == expected)
}

@Test func emptyTextIsNotCode() { #expect(!looksLikeCode("  \n ")) }

@Test func imagesConvertToPNG() throws {
    let (store, _) = try makeStore()
    try store.add(Clip(kind: .image, body: "", app: "", image: tiff()))
    let item = try store.items()[0]
    #expect(try Data(contentsOf: store.image(item.blob!)).starts(with: [0x89, 0x50, 0x4E, 0x47]))
    #expect(NSImage(contentsOf: store.thumbnail(item.blob!)) != nil)
}

@Test func badImagesAreRefused() throws {
    let (store, folder) = try makeStore()
    #expect(throws: DatabaseError.self) { try store.add(Clip(kind: .image, body: "", app: "", image: Data([1, 2, 3]))) }
    #expect(try store.items().isEmpty)
    #expect(throws: DatabaseError.self) { try Images.store(tiff().prefix(120), name: "cut", in: folder) }
    #expect(throws: DatabaseError.self) { try Images.store(tiff(), name: "x", in: URL(filePath: "/missing")) }
    let image = NSBitmapImageRep(data: png())!.cgImage!
    #expect(throws: DatabaseError.self) { try Images.write(nil, to: folder.appending(path: "x.png"), type: .png) }
    #expect(throws: DatabaseError.self) { try Images.write(image, to: folder.appending(path: "x"), type: .plainText) }
}

// MARK: Pasteboard

@Test func readsEachKindOfCopy() throws {
    let board = board()
    defer { board.releaseGlobally() }
    #expect(readClip(board, app: "") == nil)
    for text in ["  \n", String(repeating: "a", count: 5_000_001)] {
        board.clearContents()
        board.setString(text, forType: .string)
        #expect(readClip(board, app: "") == nil)
    }
    board.clearContents()
    board.setString("styled", forType: .string)
    board.setData(Data(count: 500_001), forType: .rtf)
    board.setData(Data("<b>styled</b>".utf8), forType: .html)
    let styled = try #require(readClip(board, app: "Mail"))
    #expect(styled.richType == NSPasteboard.PasteboardType.html.rawValue && styled.app == "Mail")
    board.clearContents()
    board.setData(tiff(), forType: .tiff)
    #expect(readClip(board, app: "")?.kind == .image)
    board.clearContents()
    board.setData(Data(count: 50_000_001), forType: .png)
    #expect(readClip(board, app: "") == nil)
}

@Test func writesStyledAndPlainText() throws {
    let (store, _) = try makeStore()
    let board = board()
    defer { board.releaseGlobally() }
    var clip = Clip.text("styled", app: "")
    clip.rich = Data("<b>styled</b>".utf8)
    clip.richType = NSPasteboard.PasteboardType.html.rawValue
    try store.add(clip)
    let item = try store.items()[0]
    try store.write(item, to: board)
    #expect(board.data(forType: .html) == clip.rich && board.types?.contains(requeueType) == true)
    #expect(readClip(board, app: "") == nil, "the app does not store its own copy")
    try store.write(item, to: board, plain: true)
    #expect(board.data(forType: .html) == nil && board.string(forType: .string) == "styled")
    try store.delete(item.id)
    try store.write(item, to: board)
    #expect(board.string(forType: .string) == "styled", "an item that is gone leaves the pasteboard as it is")
}

@Test func writesFilesAndRefusesAnImageWithoutAFile() throws {
    let (store, _) = try makeStore()
    let board = board()
    defer { board.releaseGlobally() }
    try store.add(Clip(kind: .file, body: "/etc/hosts\n/etc/zshrc", app: ""))
    try store.write(store.items()[0], to: board)
    #expect(board.readObjects(forClasses: [NSURL.self])?.count == 2)
    var clip = Clip.text("x", app: "")
    clip.kind = .image
    try store.add(clip)
    try store.write(store.items()[0], to: board)
    #expect(board.types?.isEmpty != false)
}

@MainActor @Test func watcherRunsByItselfAndObeysItsRules() async throws {
    let (store, _) = try makeStore()
    let board = board()
    defer { board.releaseGlobally() }
    var watcher: Watcher! = Watcher(store: store, board: board)
    var errors = 0
    watcher.failed = { _ in errors += 1 }
    func copy(_ write: () -> Void, wait: Int = 300) async throws {
        board.clearContents()
        write()
        watcher.check()
        try await Task.sleep(for: .milliseconds(wait))
    }
    try await copy({ board.setData(png(), forType: .png) })
    try await until("the image is stored") { try store.items().map(\.kind) == [.image] }
    try await copy({}, wait: 1100)
    try await copy({ board.setData(Data(), forType: .png) })
    try await until("the bad image is reported") { errors == 1 }
    if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
        watcher.ignored = [front]
        try await copy({ board.setString("ignored", forType: .string) })
        watcher.ignored = []
    }
    #expect(try store.items().count == 1)
    watcher.start()
    board.clearContents()
    board.setString("by timer", forType: .string)
    try await until("the timer sees the copy") { try store.items().first?.body == "by timer" }
    board.clearContents()
    watcher.check()
    watcher = nil
    try await Task.sleep(for: .milliseconds(300))
}
