import CryptoKit
import Foundation

/// The clipboard history: one SQLite file, plus image files named by content hash.
/// Row ids grow with recency, so every list reads in id order without a sort.
public final class Store: @unchecked Sendable {
    public static let changed = Notification.Name("RequeueStoreChanged")
    public static let groupColors = [
        "#0A6CFF", "#FFC400", "#079A44", "#C0102E", "#7A3CFF", "#FF8A00", "#E91E82", "#008FB3",
    ]

    let db: Database
    let queue = DispatchQueue(label: "requeue.store")
    let blobs: URL

    public init(directory: URL) throws {
        blobs = directory.appending(path: "blobs")
        try FileManager.default.createDirectory(
            at: blobs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        db = try Database(directory.appending(path: "requeue.db").path)
        try db.script(
            """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA cache_size = -1024;
            PRAGMA foreign_keys = ON;
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS grp (
                id INTEGER PRIMARY KEY, uuid TEXT NOT NULL UNIQUE, name TEXT NOT NULL, color TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS item (
                id INTEGER PRIMARY KEY, uuid TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, title TEXT NOT NULL,
                body TEXT NOT NULL, app TEXT NOT NULL, created REAL NOT NULL,
                grp INTEGER REFERENCES grp(id) ON DELETE SET NULL,
                hash TEXT NOT NULL UNIQUE, rich BLOB, rich_type TEXT, blob TEXT,
                width INTEGER NOT NULL DEFAULT 0, height INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS item_grp ON item(grp, id) WHERE grp IS NOT NULL;
            CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(
                title, body, app, content='item', content_rowid='id', prefix='2 3',
                tokenize='unicode61 remove_diacritics 2');
            CREATE TRIGGER IF NOT EXISTS item_add AFTER INSERT ON item BEGIN
                INSERT INTO search(rowid, title, body, app) VALUES (new.id, new.title, new.body, new.app);
            END;
            CREATE TRIGGER IF NOT EXISTS item_drop AFTER DELETE ON item BEGIN
                INSERT INTO search(search, rowid, title, body, app)
                VALUES ('delete', old.id, old.title, old.body, old.app);
            END;
            CREATE TRIGGER IF NOT EXISTS item_move AFTER UPDATE OF id, title, body, app ON item BEGIN
                INSERT INTO search(search, rowid, title, body, app)
                VALUES ('delete', old.id, old.title, old.body, old.app);
                INSERT INTO search(rowid, title, body, app) VALUES (new.id, new.title, new.body, new.app);
            END;
            """)
        if try db.rows("SELECT 1 FROM pragma_table_info('grp') WHERE name = 'syncs'", map: { $0.int(0) }).isEmpty {
            try db.script("ALTER TABLE grp ADD COLUMN syncs INTEGER NOT NULL DEFAULT 0")
        }
        try db.script(Self.syncSchema)
    }

    func write<T>(_ work: () throws -> T) rethrows -> T {
        let value = try queue.sync(execute: work)
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
        return value
    }

    // MARK: Items

    /// Adds a clip. A clip that is already stored moves to the front instead.
    @discardableResult
    public func add(_ clip: Clip, now: Date = Date()) throws -> Int64 {
        let digest = SHA256.hash(data: clip.image ?? Data((clip.kind.rawValue + "\n" + clip.body).utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        var blob: String?
        var size = (width: 0, height: 0)
        if let image = clip.image {
            size = try Images.store(image, name: hash, in: blobs)
            blob = hash
        }
        let title = clip.kind == .image ? "Image, \(size.width) × \(size.height)" : title(for: clip)
        let bytes = clip.body.utf8.count + (clip.rich?.count ?? 0) + (clip.image?.count ?? 0)
        return try write {
            try db.transaction {
                if let old = try db.rows("SELECT id FROM item WHERE hash = ?", hash, map: { $0.int(0) }).first {
                    return try bump(old, now)
                }
                try db.run(
                    """
                    INSERT INTO item (id, uuid, kind, title, body, app, created, hash, rich, rich_type, blob, width, height, bytes)
                    VALUES ((SELECT IFNULL(MAX(id), 0) + 1 FROM item), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    UUID().uuidString, clip.kind.rawValue, title, clip.body, clip.app, now.timeIntervalSince1970,
                    hash, clip.rich, clip.richType, blob, size.width, size.height, bytes)
                return db.lastID
            }
        }
    }

    private func bump(_ id: Int64, _ now: Date) throws -> Int64 {
        let top = try db.rows("SELECT MAX(id) FROM item") { $0.int(0) }[0]
        let next = top == id ? id : top + 1
        try db.run("UPDATE item SET id = ?, created = ? WHERE id = ?", next, now.timeIntervalSince1970, id)
        return next
    }

    @discardableResult
    public func touch(_ id: Int64, now: Date = Date()) throws -> Int64 {
        try write { try db.transaction { try bump(id, now) } }
    }

    /// Bodies are cut to what a card can show. Use `body(of:)` for the full text.
    public func items(_ filter: Filter = .all, matching text: String = "", before: Int64 = .max, limit: Int = 100)
        throws -> [Item]
    {
        let words = text.split { !$0.isLetter && !$0.isNumber }.map { "\"\($0)\"*" }
        if words.isEmpty && !text.allSatisfy(\.isWhitespace) { return [] }
        let searching = !words.isEmpty
        var sql = """
            SELECT i.id, i.uuid, i.kind, i.title, substr(i.body, 1, 600), i.app, i.created, i.grp, i.blob,
            i.width, i.height FROM
            """
        sql += searching ? " search s CROSS JOIN item i ON i.id = s.rowid WHERE search MATCH ?1 AND s.rowid < ?2"
            : " item i WHERE ?1 IS NULL AND i.id < ?2"
        var group: Int64?
        switch filter {
        case .all: sql += " AND ?3 IS NULL"
        case .group(let id):
            sql += " AND i.grp = ?3"
            group = id
        }
        sql += " ORDER BY \(searching ? "s.rowid" : "i.id") DESC LIMIT ?4"
        return try queue.sync {
            try db.rows(sql, searching ? words.joined(separator: " ") : nil, before, group, limit) { r in
                Item(
                    id: r.int(0), uuid: r.string(1), kind: Kind(rawValue: r.string(2)) ?? .text, title: r.string(3),
                    body: r.string(4), app: r.string(5), created: Date(timeIntervalSince1970: r.double(6)),
                    group: r.isNull(7) ? nil : r.int(7), blob: r.optional(8),
                    width: Int(r.int(9)), height: Int(r.int(10)))
            }
        }
    }

    public func content(of id: Int64) throws -> (body: String, rich: Data?, richType: String?)? {
        try queue.sync {
            try db.rows("SELECT body, rich, rich_type FROM item WHERE id = ?", id) {
                ($0.string(0), $0.data(1), $0.optional(2))
            }.first
        }
    }

    public func setGroup(_ id: Int64, _ group: Int64?) throws {
        try write { try db.run("UPDATE item SET grp = ? WHERE id = ?", group, id) }
    }

    public func delete(_ id: Int64) throws {
        try write {
            try db.run("DELETE FROM item WHERE id = ?", id)
            try sweep()
        }
    }

    public func deleteAll() throws {
        try write {
            try db.run("DELETE FROM item")
            try sweep()
            try db.script("INSERT INTO search(search) VALUES ('rebuild'); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    /// Removes old items, then the oldest ones above the size limit. Grouped items stay.
    public func expire(olderThan age: TimeInterval?, limit: Int, now: Date = Date()) throws {
        try write {
            let loose = "grp IS NULL"
            if let age {
                try db.run("DELETE FROM item WHERE \(loose) AND created < ?", now.timeIntervalSince1970 - age)
            }
            try db.run(
                """
                DELETE FROM item WHERE \(loose) AND id IN (SELECT id FROM (
                    SELECT id, SUM(bytes) OVER (ORDER BY id DESC) AS total FROM item) WHERE total > ?)
                """, limit)
            try sweep()
        }
    }

    func sweep() throws {
        let used = Set(try db.rows("SELECT blob FROM item WHERE blob IS NOT NULL") { $0.string(0) })
        for file in try FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: nil)
        where !used.contains(file.deletingPathExtension().lastPathComponent) {
            let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            // A new file can belong to an item that is not in the table yet.
            if let made, made.timeIntervalSinceNow > -5, !used.isEmpty { continue }
            try FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Groups

    public func groups() throws -> [Group] {
        try queue.sync {
            try db.rows("SELECT id, name, color, syncs FROM grp ORDER BY id") {
                Group(id: $0.int(0), name: $0.string(1), color: $0.string(2), syncs: $0.int(3) == 1)
            }
        }
    }

    @discardableResult
    public func addGroup(_ name: String) throws -> Int64 {
        try write {
            let count = try db.rows("SELECT IFNULL(MAX(id), 0) FROM grp") { Int($0.int(0)) }[0]
            try db.run(
                "INSERT INTO grp (uuid, name, color) VALUES (?, ?, ?)", UUID().uuidString, name,
                Self.groupColors[count % Self.groupColors.count])
            return db.lastID
        }
    }

    public func colorGroup(_ id: Int64, _ color: String) throws {
        try write { try db.run("UPDATE grp SET color = ? WHERE id = ?", color, id) }
    }

    public func renameGroup(_ id: Int64, _ name: String) throws {
        try write { try db.run("UPDATE grp SET name = ? WHERE id = ?", name, id) }
    }

    public func deleteGroup(_ id: Int64) throws {
        try write { try db.run("DELETE FROM grp WHERE id = ?", id) }
    }

    // MARK: Files

    public func image(_ blob: String) -> URL { blobs.appending(path: blob + ".png") }
    public func thumbnail(_ blob: String) -> URL { blobs.appending(path: blob + ".jpg") }
}
