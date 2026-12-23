import Foundation

/// What a Mac sends about one group or one item.
public struct Record: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        var kind, title, body, app: String
        var created: Double
        var rich: Data?
        var richType: String?
        var image: Data?
        var width, height: Int
    }
    public struct Group: Codable, Equatable, Sendable { var id, name, color: String }

    /// The hash of an item, or the id of a group.
    public var key: String
    var edited: Double
    /// Nil in an item that left its group, and in a group that no longer syncs.
    var group: Group?
    var item: Item?
    var isItem: Bool
    public var kind: String { isItem ? "item" : "group" }

    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    public init(encoded: Data) throws {
        self = try PropertyListDecoder().decode(Record.self, from: encoded)
        let hex = { (text: String, count: Int) in text.count == count && text.allSatisfy { $0.isASCII && $0.isHexDigit } }
        // The key becomes a file name.
        guard isItem ? hex(key, 64) : UUID(uuidString: key) != nil,
            group.map({ UUID(uuidString: $0.id) != nil && hex(String($0.color.dropFirst()), 6) }) ?? true,
            item.map({ Kind(rawValue: $0.kind) != nil }) ?? true
        else { throw SealError(description: "The record is not valid") }
    }

    init(key: String, edited: Double, group: Group?, item: Item?, isItem: Bool) {
        (self.key, self.edited, self.group, self.item, self.isItem) = (key, edited, group, item, isItem)
    }
}

/// A change that the relay does not have yet.
public struct Pending: Equatable, Sendable {
    let id: Int64
    public let kind, key: String
    let edited: Double
}

/// Sync works on groups. The triggers write each change of a group that syncs, and of its items, to
/// `outbox`. `remote` lists what the relay holds, so a deletion reaches it too.
extension Store {
    static let syncSchema = """
        CREATE TABLE IF NOT EXISTS outbox (
            id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, key TEXT NOT NULL, edited REAL NOT NULL,
            UNIQUE (kind, key) ON CONFLICT REPLACE);
        CREATE TABLE IF NOT EXISTS remote (
            name TEXT PRIMARY KEY, kind TEXT NOT NULL, key TEXT NOT NULL, seq INTEGER NOT NULL, UNIQUE (kind, key));
        CREATE TABLE IF NOT EXISTS sync (cursor INTEGER NOT NULL, applying INTEGER NOT NULL);
        INSERT INTO sync SELECT 0, 0 WHERE NOT EXISTS (SELECT 1 FROM sync);
        CREATE TRIGGER IF NOT EXISTS sync_item_move AFTER UPDATE OF grp ON item
        WHEN old.grp IS NOT new.grp AND new.kind <> 'file' AND NOT (SELECT applying FROM sync)
            AND (EXISTS (SELECT 1 FROM grp WHERE id = new.grp AND syncs)
                OR EXISTS (SELECT 1 FROM remote WHERE kind = 'item' AND key = new.hash)) BEGIN
            INSERT INTO outbox (kind, key, edited) VALUES ('item', new.hash, unixepoch('subsec'));
        END;
        CREATE TRIGGER IF NOT EXISTS sync_item_drop AFTER DELETE ON item
        WHEN NOT (SELECT applying FROM sync) AND EXISTS (SELECT 1 FROM remote WHERE kind = 'item' AND key = old.hash) BEGIN
            INSERT INTO outbox (kind, key, edited) VALUES ('item', old.hash, unixepoch('subsec'));
        END;
        CREATE TRIGGER IF NOT EXISTS sync_group AFTER UPDATE OF name, color, syncs ON grp
        WHEN NOT (SELECT applying FROM sync) AND (new.syncs OR old.syncs) BEGIN
            INSERT INTO outbox (kind, key, edited) VALUES ('group', new.uuid, unixepoch('subsec'));
        END;
        CREATE TRIGGER IF NOT EXISTS sync_group_items AFTER UPDATE OF syncs ON grp
        WHEN NOT (SELECT applying FROM sync) AND new.syncs <> old.syncs BEGIN
            INSERT INTO outbox (kind, key, edited)
            SELECT 'item', hash, unixepoch('subsec') FROM item WHERE grp = new.id AND kind <> 'file' ORDER BY id;
        END;
        CREATE TRIGGER IF NOT EXISTS sync_group_drop AFTER DELETE ON grp
        WHEN NOT (SELECT applying FROM sync) AND EXISTS (SELECT 1 FROM remote WHERE kind = 'group' AND key = old.uuid) BEGIN
            INSERT INTO outbox (kind, key, edited) VALUES ('group', old.uuid, unixepoch('subsec'));
        END;
        """

    public func setSyncs(_ group: Int64, _ on: Bool) throws {
        try write { try db.transaction { try db.run("UPDATE grp SET syncs = ? WHERE id = ?", on ? 1 : 0, group) } }
    }

    /// The groups stay on this Mac, and a later sign-in starts from the beginning.
    public func forgetSync() throws {
        try write {
            try db.transaction {
                try db.run("UPDATE grp SET syncs = 0")
                try db.run("DELETE FROM outbox")
                try db.run("DELETE FROM remote")
                try db.run("UPDATE sync SET cursor = 0")
            }
        }
    }

    /// Sends each synced group again, for a new account key. The old time lets a real edit win.
    public func restartSync() throws {
        try write {
            try db.transaction {
                try db.run("DELETE FROM remote")
                try db.run("UPDATE sync SET cursor = 0")
                try db.run(
                    """
                    INSERT INTO outbox (kind, key, edited) SELECT 'group', uuid, 0 FROM grp
                    WHERE syncs AND uuid NOT IN (SELECT key FROM outbox WHERE kind = 'group')
                    """)
                try db.run(
                    """
                    INSERT INTO outbox (kind, key, edited) SELECT 'item', hash, 0 FROM item
                    WHERE grp IN (SELECT id FROM grp WHERE syncs) AND kind <> 'file'
                    AND hash NOT IN (SELECT key FROM outbox WHERE kind = 'item') ORDER BY id
                    """)
            }
        }
    }

    // MARK: Changes of this Mac

    /// Groups come first, so that another Mac has the group before its items.
    public func pending() throws -> Pending? {
        try queue.sync {
            try db.rows("SELECT id, kind, key, edited FROM outbox ORDER BY kind, id LIMIT 1") {
                Pending(id: $0.int(0), kind: $0.string(1), key: $0.string(2), edited: $0.double(3))
            }.first
        }
    }

    public enum Upload: Equatable { case put(Record), delete, nothing }

    public func upload(for change: Pending, name: String) throws -> Upload {
        let isItem = change.kind == "item"
        let (exists, record): (Bool, Record?) = try queue.sync {
            var found: Record?
            let isKnown = try !db.rows("SELECT 1 FROM remote WHERE name = ?", name, map: { $0.int(0) }).isEmpty
            if isItem {
                found = try db.rows(
                    """
                    SELECT i.kind, i.title, i.body, i.app, i.created, i.rich, i.rich_type, i.width, i.height,
                    g.uuid, g.name, g.color FROM item i LEFT JOIN grp g ON g.id = i.grp AND g.syncs WHERE i.hash = ?
                    """, change.key
                ) { r in
                    let group = r.isNull(9) ? nil : Record.Group(id: r.string(9), name: r.string(10), color: r.string(11))
                    let item = Record.Item(
                        kind: r.string(0), title: r.string(1), body: r.string(2), app: r.string(3), created: r.double(4),
                        rich: r.data(5), richType: r.optional(6), width: Int(r.int(7)), height: Int(r.int(8)))
                    return Record(
                        key: change.key, edited: change.edited, group: group, item: group == nil ? nil : item, isItem: true)
                }.first
            } else {
                found = try db.rows("SELECT name, color, syncs FROM grp WHERE uuid = ?", change.key) { r in
                    let group = Record.Group(id: change.key, name: r.string(0), color: r.string(1))
                    return Record(
                        key: change.key, edited: change.edited, group: r.int(2) == 1 ? group : nil, item: nil, isItem: false)
                }.first
            }
            // The row comes before the upload, so that a deletion during the upload is not lost.
            if found?.group != nil {
                try db.run("INSERT OR IGNORE INTO remote VALUES (?, ?, ?, 0)", name, change.kind, change.key)
            }
            return (isKnown || found?.group != nil, found)
        }
        guard exists else { return .nothing }
        guard var record else { return .delete }
        if record.item?.kind == Kind.image.rawValue { record.item!.image = try Data(contentsOf: image(change.key)) }
        return .put(record)
    }

    /// Ends one change. A newer change of the same thing has another id, so it stays.
    public func finish(_ change: Pending, name: String, _ upload: Upload, seq: Int64 = 0) throws {
        try queue.sync {
            try db.transaction {
                try db.run("DELETE FROM outbox WHERE id = ?", change.id)
                if case .put(let record) = upload, record.group != nil {
                    try db.run("UPDATE remote SET seq = ? WHERE name = ?", seq, name)
                } else {
                    try db.run("DELETE FROM remote WHERE name = ?", name)
                }
            }
        }
    }

    // MARK: Changes of other Macs

    public func cursor() throws -> Int64 { try queue.sync { try db.rows("SELECT cursor FROM sync") { $0.int(0) }[0] } }

    /// True when the relay only repeats what this Mac sent.
    public func isOwn(_ name: String, seq: Int64) throws -> Bool {
        try queue.sync { try !db.rows("SELECT 1 FROM remote WHERE name = ? AND seq = ?", name, seq) { $0.int(0) }.isEmpty }
    }

    public func skip(to seq: Int64) throws { try queue.sync { try db.run("UPDATE sync SET cursor = ?", seq) } }

    /// The triggers do nothing here, because the relay has these changes already.
    private func apply(_ seq: Int64, _ work: () throws -> Void) throws {
        try write {
            try db.transaction {
                try db.run("UPDATE sync SET applying = 1")
                try work()
                try db.run("UPDATE sync SET applying = 0, cursor = ?", seq)
            }
        }
    }

    private func count(_ sql: String, _ args: String...) throws -> Bool {
        try !(args.count == 1 ? db.rows(sql, args[0]) { $0.int(0) } : db.rows(sql, args[0], args[1]) { $0.int(0) }).isEmpty
    }

    public func applyDeletion(of name: String, seq: Int64) throws {
        try apply(seq) {
            guard let (kind, key) = try db.rows("SELECT kind, key FROM remote WHERE name = ?", name, map: { ($0.string(0), $0.string(1)) }).first
            else { return }
            // A change that waits here is newer, so it brings the item back.
            if try count("SELECT 1 FROM outbox WHERE kind = ? AND key = ?", kind, key) { return }
            try db.run("DELETE FROM remote WHERE name = ?", name)
            if kind == "group" { return try db.run("DELETE FROM grp WHERE uuid = ?", key) }
            try db.run("DELETE FROM item WHERE hash = ?", key)
            try sweep()
        }
    }

    public func apply(_ record: Record, name: String, seq: Int64) throws {
        let kind = record.kind
        if let image = record.item?.image { _ = try Images.store(image, name: record.key, in: blobs) }
        try apply(seq) {
            let waits = try db.rows("SELECT edited FROM outbox WHERE kind = ? AND key = ?", kind, record.key) { $0.double(0) }.first
            if let waits, waits > record.edited { return }
            try db.run("DELETE FROM outbox WHERE kind = ? AND key = ?", kind, record.key)
            guard let group = record.group else {
                try db.run("DELETE FROM remote WHERE name = ?", name)
                if record.isItem {
                    // In a group that stopped to sync, each Mac keeps its own items.
                    try db.run(
                        "UPDATE item SET grp = NULL WHERE hash = ? AND grp IN (SELECT id FROM grp WHERE syncs)", record.key)
                } else {
                    try db.run("UPDATE grp SET syncs = 0 WHERE uuid = ?", record.key)
                }
                return
            }
            try db.run("INSERT OR REPLACE INTO remote VALUES (?, ?, ?, ?)", name, kind, record.key, seq)
            let old = try db.rows("SELECT id, syncs FROM grp WHERE uuid = ?", group.id) { ($0.int(0), $0.int(1) == 1) }.first
            if old == nil {
                try db.run("INSERT INTO grp (uuid, name, color, syncs) VALUES (?, ?, ?, 1)", group.id, group.name, group.color)
            }
            let id = old?.0 ?? db.lastID
            guard record.isItem else {
                try db.run("UPDATE grp SET name = ?, color = ?, syncs = 1 WHERE id = ?", group.name, group.color, id)
                if old?.1 == false {
                    try db.run(
                        """
                        INSERT INTO outbox (kind, key, edited) SELECT 'item', hash, unixepoch('subsec') FROM item
                        WHERE grp = ? AND kind <> 'file' AND hash NOT IN (SELECT key FROM remote WHERE kind = 'item')
                        """, id)
                }
                return
            }
            if let item = record.item, try !count("SELECT 1 FROM item WHERE hash = ?", record.key) {
                let bytes = item.body.utf8.count + (item.rich?.count ?? 0) + (item.image?.count ?? 0)
                try db.run(
                    """
                    INSERT INTO item (id, uuid, kind, title, body, app, created, hash, rich, rich_type, blob, width, height, bytes)
                    VALUES ((SELECT IFNULL(MAX(id), 0) + 1 FROM item), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, UUID().uuidString, item.kind, item.title, item.body, item.app, item.created, record.key,
                    item.rich, item.richType, item.image == nil ? nil : record.key, item.width, item.height, bytes)
            }
            try db.run("UPDATE item SET grp = ? WHERE hash = ?", id, record.key)
            // This Mac stopped the group a moment ago, so the item must leave the relay too.
            if old?.1 == false {
                try db.run("INSERT INTO outbox (kind, key, edited) VALUES ('item', ?, unixepoch('subsec'))", record.key)
            }
        }
    }
}
