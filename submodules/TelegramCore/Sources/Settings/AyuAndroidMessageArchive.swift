import Foundation
import Postbox
import sqlcipher

// AyuGram4A 70131456, com.radolyn.ayugram.database.AyuDatabase/{18...21}.json.
// 20261104 full (72379): AyuDatabase_Impl.createOpenDelegate (Room 39)
// and AyuDatabaseCompat export modes (32, 34, 35).
// The Android backup contains references to a separate attachment directory.
// Never dereference these paths, decode TL blobs or reuse a sender's selection.
struct AyuAndroidMessageArchive {
    struct Revision: Equatable {
        let id: MessageId
        let authorId: PeerId?
        let threadId: Int64?
        let messageDate: Int32
        var entry: AyuEditHistoryEntry
    }

    struct RevisionAttachment {
        let revision: Revision
        let photo: Bool
    }

    private enum Owner: Equatable {
        case deletion(Int64)
        case edit(Int64)
    }

    private struct RevisionKey: Hashable {
        let id: MessageId
        let author: PeerId?
        let thread: Int64?
        let date: Int32
        let version: Int32
        let text: String
    }

    static let signature = Data("SQLite format 3\0".utf8)
    static let roomHashes: [UInt8: String] = [
        18: "af2c50600cb1be642813258bcdd7c943",
        19: "9a209d2acf20052c972e8d138299ee09",
        20: "d38020a49ac2b094d8fdc1eb522ec6c6",
        21: "75ee43cc23a4c250996ef1dd53c63ed0",
        32: "1f8a22de132d8e4345683f7b9fdf4a39",
        34: "fe66ea1c540b31f7b50e2ef1d194a167",
        35: "3902602c75eac45a92a76e4acaab4efd",
        39: "6257e9eadbe8b9a9c41888424126852b"
    ]
    static let maximumRowsPerTable = 512
    let entries: [AyuDeletedMessageArchiveEntry]
    // Transient lookup for a second, explicit Files selection. Only the leaf
    // name survives parsing. A path in a database is never an input URL.
    let attachments: [String: AyuDeletedMessageArchiveEntry]
    let revisionAttachments: [String: RevisionAttachment]
    let revisions: [Revision]
    let skippedCount: Int
    enum Source: Equatable {
        case database
        case checkpointOnly
        case databaseAndJournal
    }
    let source: Source

    private static func supportedVersion(_ number: Int64) throws -> UInt8 {
        guard let version = UInt8(exactly: number), roomHashes[version] != nil else {
            throw AyuDeletedMessageArchiveExchangeError.unsupportedAndroidVersion(number)
        }
        return version
    }

    static func parse(_ data: Data, accountPeerId: PeerId, peerId: PeerId, writeAheadLog: Data? = nil) throws -> Self {
        guard data.count <= AyuDeletedMessageArchiveImport.maximumFileSize,
              (writeAheadLog?.count ?? 0) <= AyuDeletedMessageArchiveImport.maximumFileSize - data.count else {
            throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
        }
        guard data.count >= 512, data.starts(with: signature) else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        let header = Array(data.prefix(100))
        let size = Int(header[16]) * 256 + Int(header[17])
        let pageSize = size == 1 ? 65_536 : size
        guard pageSize >= 512, pageSize.nonzeroBitCount == 1, data.count % pageSize == 0,
              (header[18] == 1 || header[18] == 2), header[19] == header[18] else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        let account = accountPeerId.id._internalGetInt64Value()
        let peer = peerId.id._internalGetInt64Value()
        guard accountPeerId.namespace == Namespaces.Peer.CloudUser, account > 0, peer > 0, accountPeerId != peerId,
              peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudChannel || peerId.namespace == Namespaces.Peer.CloudGroup else {
            throw AyuDeletedMessageArchiveExchangeError.wrongChatOrAccount
        }
        // Android's DialogObject.getPeerDialogId uses raw negative IDs for both kinds of chat.
        let dialog = peerId.namespace == Namespaces.Peer.CloudUser ? peer : -peer
        let wal = header[18] == 2
        if let writeAheadLog {
            guard wal else { throw AyuDeletedMessageArchiveExchangeError.invalidFormat }
            return try readPair(database: data, journal: writeAheadLog, pageSize: pageSize,
                                account: account, dialog: dialog, peerId: peerId)
        }
        let rawVersion = header[60 ... 63].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let version = try supportedVersion(Int64(Int32(bitPattern: rawVersion)))
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Self in
            // SQLite rejects WAL-mode headers in deserialize(). Only change the
            // in-memory copy, and explicitly flag its checkpoint-only scope in the preview.
            guard let source = bytes.baseAddress, let raw = sqlite3_malloc64(UInt64(bytes.count)) else {
                throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
            }
            defer { sqlite3_free(raw) }
            raw.copyMemory(from: source, byteCount: bytes.count)
            let buffer = raw.assumingMemoryBound(to: UInt8.self)
            buffer[18] = 1
            buffer[19] = 1
            var handle: OpaquePointer?
            let result = sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            defer { sqlite3_close(handle) }
            guard result == SQLITE_OK, let db = handle,
                  sqlite3_deserialize(db, "main", buffer, Int64(bytes.count), Int64(bytes.count), UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
            try configure(db)
            return try read(db: db, version: version, account: account, dialog: dialog, peerId: peerId,
                            source: wal ? .checkpointOnly : .database)
        }
    }

    // deserialize() cannot open a WAL. Work on isolated, protected copies of
    // the two selected files so SQLite can build a fresh index and validate
    // the journal. Never open the picker URL, its siblings or a supplied SHM.
    private static func readPair(database: Data, journal: Data, pageSize: Int, account: Int64,
                                 dialog: Int64, peerId: PeerId) throws -> Self {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("ayu-import-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [
            .protectionKey: FileProtectionType.complete, .posixPermissions: 0o700
        ])
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("archive")
        try database.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        try journal.write(to: directory.appendingPathComponent("archive-wal"), options: [.withoutOverwriting, .completeFileProtection])
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        try configure(db)
        // A newly created Room database can have its entire schema and
        // version in the journal. Read SQLite's committed view first.
        var schemaVersion: Int64?
        try query(db, "PRAGMA main.user_version") { row in schemaVersion = row.integer(0) }
        // SQLite normally ignores a torn or stale tail. Require a complete
        // backup instead of quietly importing an older checkpoint.
        var frames: Int32 = -1
        guard sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_NOOP, &frames, nil) == SQLITE_OK,
              frames > 0, journal.count == 32 + Int(frames) * (pageSize + 24) else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        guard let schemaVersion else { throw AyuDeletedMessageArchiveExchangeError.invalidFormat }
        let version = try supportedVersion(schemaVersion)
        return try read(db: db, version: version, account: account, dialog: dialog, peerId: peerId, source: .databaseAndJournal)
    }

    private static func configure(_ db: OpaquePointer) throws {
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 2 * 1024 * 1024)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 64)
        sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 32)
        sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA cell_size_check=ON;", nil, nil, nil) == SQLITE_OK else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
    }

    // Room's stored hash can survive a table rebuild. A reaction has no
    // account or dialog of its own: a repeated fakeId would merge reactions
    // from unrelated chats, even with both scope predicates on the messages.
    private static func validateRoomKeys(_ db: OpaquePointer, version: UInt8) throws {
        // Check the columns used by conditional queries even in an edits-only
        // backup, where there are no reactions or attachments to fetch.
        var messageInts: Set<String> = ["userId", "dialogId", "messageId", "date", "editDate", "entityCreateDate",
                                        "flags", "fromId", "groupedId", "topicId", "documentType"]
        var messageTexts: Set<String> = ["text", "mediaPath"]
        var reactionInts: Set<String> = ["deletedMessageId", "isCustom", "documentId", "count"]
        if version < 20 { messageInts.insert("out") }
        if version >= 21 { messageTexts.insert("hqThumbPath") }
        if version >= 35 { reactionInts.insert("isPaid") }
        let keys: [(table: String, primary: String, integers: Set<String>, texts: Set<String>)] = [
            ("room_master_table", "id", [], ["identity_hash"]),
            ("DeletedMessage", "fakeId", messageInts, messageTexts),
            ("EditedMessage", "fakeId", messageInts, messageTexts),
            ("DeletedMessageReaction", "fakeReactionId", reactionInts, ["emoticon"])
        ]
        for key in keys {
            var integers = key.integers.union([key.primary])
            var texts = key.texts
            // Only the fixed table names above reach this pragma.
            try query(db, "PRAGMA main.table_xinfo(\(key.table))") { row in
                guard let name = row.text(1, limit: 64), row.integer(6) == 0,
                      name.lowercased() != "rowid", row.integer(5) == (name == key.primary ? 1 : 0) else {
                    throw AyuDeletedMessageArchiveExchangeError.invalidFormat
                }
                if key.table == "DeletedMessageReaction", version < 35, name.lowercased() == "ispaid" {
                    throw AyuDeletedMessageArchiveExchangeError.differentAndroidSchema(Int64(version))
                }
                let type = row.text(2, limit: 16)?.uppercased()
                if (integers.remove(name) != nil && type != "INTEGER") || (texts.remove(name) != nil && type != "TEXT") {
                    throw AyuDeletedMessageArchiveExchangeError.invalidFormat
                }
            }
            guard integers.isEmpty, texts.isEmpty else {
                throw AyuDeletedMessageArchiveExchangeError.differentAndroidSchema(Int64(version))
            }
        }
    }

    private static func read(db: OpaquePointer, version: UInt8, account: Int64, dialog: Int64, peerId: PeerId, source: Source) throws -> Self {
        guard sqlite3_set_authorizer(db, { _, action, name, _, _, origin in
            guard origin == nil else { return SQLITE_DENY }
            if action == SQLITE_PRAGMA, let name, String(cString: name) == "table_xinfo" { return SQLITE_OK }
            return action == SQLITE_SELECT || action == SQLITE_READ ? SQLITE_OK : SQLITE_DENY
        }, nil) == SQLITE_OK else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        var tables = Set<String>()
        try query(db, "SELECT name FROM sqlite_schema WHERE type='table' AND rootpage>0") { row in
            if let name = row.text(0, limit: 64) { tables.insert(name) }
        }
        guard tables.isSuperset(of: ["room_master_table", "DeletedMessage", "EditedMessage", "DeletedMessageReaction"]) else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        try validateRoomKeys(db, version: version)
        var hash: String?
        try query(db, "SELECT identity_hash FROM room_master_table NOT INDEXED WHERE id=42") { row in
            hash = row.text(0, limit: 32)
        }
        guard let hash, hash == roomHashes[version] else {
            throw AyuDeletedMessageArchiveExchangeError.differentAndroidSchema(Int64(version))
        }
        var matched = 0
        var deleted: [AndroidRow] = []
        var captionCount = 0
        var editRows: [AndroidRow] = []
        var editCaptionCount = 0
        var seenDeleted = Set<MessageId>()
        var seenEdits = Set<RevisionKey>()
        let scope = [account, dialog]
        // Versions 18 and 19 additionally store an explicit outgoing flag.
        let direction = version < 20 ? "AND [out]=0" : ""
        try query(db, """
            SELECT fakeId, messageId, date, editDate, entityCreateDate, flags, fromId, text, groupedId, topicId, documentType, mediaPath
            FROM DeletedMessage NOT INDEXED WHERE userId=? AND dialogId=? AND fakeId=rowid \(direction) ORDER BY rowid DESC
            """, scope) { row in
            matched += 1
            // Optional, captionless files must not displace the rows a
            // database-only import could read before file support was added.
            guard deleted.count < 2 * maximumRowsPerTable,
                  let item = AndroidRow(row, account: account, peerId: peerId), item.captured > 0,
                  (item.text.isEmpty ? deleted.count - captionCount : captionCount) < maximumRowsPerTable,
                  seenDeleted.insert(item.id).inserted else { return }
            if !item.text.isEmpty { captionCount += 1 }
            deleted.append(item)
        }
        try query(db, """
            SELECT fakeId, messageId, date, editDate, entityCreateDate, flags, fromId, text, groupedId, topicId, documentType, mediaPath
            FROM EditedMessage NOT INDEXED WHERE userId=? AND dialogId=? AND fakeId=rowid \(direction) ORDER BY rowid DESC
            """, scope) { row in
            matched += 1
            guard editRows.count < 2 * maximumRowsPerTable,
                  let item = AndroidRow(row, account: account, peerId: peerId),
                  (item.text.isEmpty ? editRows.count - editCaptionCount : editCaptionCount) < maximumRowsPerTable else { return }
            let versionDate = max(item.date, item.editDate)
            guard seenEdits.insert(RevisionKey(id: item.id, author: item.author, thread: item.topic, date: item.date,
                                              version: versionDate, text: item.text)).inserted else { return }
            if !item.text.isEmpty { editCaptionCount += 1 }
            editRows.append(item)
        }
        guard matched > 0 else { throw AyuDeletedMessageArchiveExchangeError.wrongChatOrAccount }
        var owners: [String: Owner] = [:]
        for item in deleted {
            if let name = item.attachmentName { owners[name] = .deletion(item.key) }
        }
        for item in editRows {
            if let name = item.attachmentName { owners[name] = .edit(item.key) }
        }
        if !owners.isEmpty {
            // A basename reused in another dialog, account or even an older
            // duplicate outside the reader limit cannot identify a file.
            // Room 21+ stores thumbnail names separately. A selected file
            // sharing a name with any thumbnail cannot identify the original.
            let thumbnail = version >= 21 ? "hqThumbPath" : "NULL"
            try query(db, "SELECT fakeId, mediaPath, \(thumbnail) FROM DeletedMessage NOT INDEXED WHERE mediaPath IS NOT NULL OR \(thumbnail) IS NOT NULL") { row in
                if let name = attachmentName(row.text(2, limit: 4096)) { owners.removeValue(forKey: name) }
                guard let name = attachmentName(row.text(1, limit: 4096)), let key = owners[name] else { return }
                if key != row.integer(0).map(Owner.deletion) { owners.removeValue(forKey: name) }
            }
            // A different attachment in an earlier revision can have the
            // same filename. Files does not preserve the Android directory.
            try query(db, "SELECT fakeId, mediaPath, \(thumbnail) FROM EditedMessage NOT INDEXED WHERE mediaPath IS NOT NULL OR \(thumbnail) IS NOT NULL") { row in
                if let name = attachmentName(row.text(2, limit: 4096)) { owners.removeValue(forKey: name) }
                guard let name = attachmentName(row.text(1, limit: 4096)), let key = owners[name] else { return }
                if key != row.integer(0).map(Owner.edit) { owners.removeValue(forKey: name) }
            }
        }
        let keys = Set(deleted.map(\.key))
        var reactions: [Int64: [MessageReaction]] = [:]
        let paid = version >= 35 ? "r.isPaid" : "0"
        if !keys.isEmpty {
            try query(db, """
                SELECT r.deletedMessageId, r.isCustom, r.emoticon, r.documentId, r.count, \(paid)
                FROM DeletedMessageReaction AS r NOT INDEXED
                WHERE r.deletedMessageId IN (SELECT fakeId FROM DeletedMessage NOT INDEXED WHERE userId=? AND dialogId=?)
                """, scope) { row in
                guard let key = row.integer(0), keys.contains(key), (reactions[key]?.count ?? 0) < 32,
                      let count = row.int32(4), count > 0, let custom = row.integer(1),
                      let isPaid = row.integer(5), isPaid == 0 || isPaid == 1 else { return }
                let value: MessageReaction.Reaction
                if isPaid == 1 {
                    guard custom == 0 else { return }
                    value = .stars
                } else if custom == 1, let id = row.integer(3), id != 0 {
                    value = .custom(id)
                } else if custom == 0, let emoji = row.text(2, limit: 64), !emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          emoji.rangeOfCharacter(from: .controlCharacters) == nil {
                    value = .builtin(emoji)
                } else {
                    return
                }
                guard reactions[key]?.contains(where: { $0.value == value }) != true else { return }
                reactions[key, default: []].append(MessageReaction(value: value, count: count, chosenOrder: nil))
            }
        }
        // Room stores formatted entities as opaque TL data. Index only links
        // visible in the caption and never open or persist a target separately.
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var attachments: [String: AyuDeletedMessageArchiveEntry] = [:]
        let entries = deleted.compactMap { item -> AyuDeletedMessageArchiveEntry? in
            let hasLink = (item.text.contains(".") || item.text.contains("://")) &&
                detector?.firstMatch(in: item.text, options: [], range: NSRange(location: 0, length: item.text.utf16.count)) != nil
            let entry = AyuDeletedMessageArchiveEntry(id: item.id, text: item.text, deletionDate: item.captured, messageDate: item.date,
                reactions: reactions[item.key], threadId: item.topic, authorId: item.author,
                metadata: AyuArchivedSearchMetadata(groupingKey: item.grouping, type: item.type, hasLink: hasLink))
            if let name = item.attachmentName, owners[name] == .deletion(item.key) { attachments[name] = entry }
            return item.text.isEmpty ? nil : entry
        }
        var revisionAttachments: [String: RevisionAttachment] = [:]
        let edits = editRows.compactMap { item -> Revision? in
            let revision = Revision(id: item.id, authorId: item.author, threadId: item.topic, messageDate: item.date,
                entry: AyuEditHistoryEntry(text: item.text, date: max(item.date, item.editDate)))
            if let name = item.attachmentName, owners[name] == .edit(item.key) {
                revisionAttachments[name] = RevisionAttachment(revision: revision, photo: item.type == .photo)
            }
            return item.text.isEmpty ? nil : revision
        }
        return Self(entries: entries, attachments: attachments, revisionAttachments: revisionAttachments,
                    revisions: edits, skippedCount: matched - entries.count - edits.count, source: source)
    }

    private static func attachmentName(_ value: String?) -> String? {
        guard let value, !value.hasSuffix("/"), !value.contains("\\"), !value.contains("://"),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              value.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let parts = value.split(separator: "/")
        guard !parts.contains(".."), !parts.contains("."), let leaf = parts.last else { return nil }
        let name = String(leaf)
        guard !name.hasPrefix("."), !["ayu-data", "ayu-data-wal", "ayu-data-shm", "ayu-data-journal"].contains(name.lowercased()),
              AyuArchivedFile.isAllowedName(name) else { return nil }
        return name
    }

    // Exports sit next to attachments and can be renamed by either file picker.
    // Check the SQLite header and AyuGram Room identifiers without opening a
    // second database. Ordinary SQLite documents may share the same filename.
    static func resemblesExport(_ bytes: Data) -> Bool {
        guard bytes.count >= 512, bytes.starts(with: signature),
              bytes.dropFirst(60).prefix(3).allSatisfy({ $0 == 0 }),
              let hash = roomHashes[bytes[bytes.startIndex + 63]] else { return false }
        return bytes.range(of: Data("room_master_table".utf8)) != nil &&
            bytes.range(of: Data(hash.utf8)) != nil
    }

    private struct AndroidRow {
        let key: Int64
        let id: MessageId
        let date: Int32
        let editDate: Int32
        let captured: Int32
        let author: PeerId?
        let text: String
        let grouping: Int64?
        let topic: Int64?
        let type: AyuFilterMessageType
        let attachmentName: String?

        init?(_ row: Row, account: Int64, peerId: PeerId) {
            // TLRPC.Message flags for outgoing, restricted, auto-deleting and protected messages.
            let excluded: Int32 = (1 << 1) | (1 << 22) | (1 << 25) | (1 << 26)
            guard let key = row.integer(0), key > 0, let message = row.int32(1), message > 0,
                  let date = row.int32(2), date > 0, let edit = row.int32(3), let captured = row.int32(4),
                  let flags = row.int32(5), flags & excluded == 0, let from = row.integer(6), from != account,
                  from.magnitude <= 0x00ff_ffff_ffff_ffff,
                  let grouping = row.integer(8), let topic = row.int32(9), topic >= 0, let document = row.integer(10) else { return nil }
            let name = (document == 1 || document == 3)
                ? AyuAndroidMessageArchive.attachmentName(row.text(11, limit: 4096)) : nil
            // Distinguish a missing caption from a malformed or oversize one.
            let text: String
            if row.isEmptyText(7) {
                text = ""
            } else {
                guard let value = row.text(7, limit: ayuDeletedTextArchiveTextLimit) else { return nil }
                text = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : value
            }
            guard !text.isEmpty || name != nil else { return nil }
            self.attachmentName = name
            self.key = key
            self.id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: message)
            self.date = date
            self.editDate = edit
            self.captured = captured
            if peerId.namespace == Namespaces.Peer.CloudUser {
                guard from == 0 || from == peerId.id._internalGetInt64Value() else { return nil }
                self.author = peerId
            } else if from == 0 {
                self.author = nil
            } else {
                self.author = PeerId(namespace: from > 0 ? Namespaces.Peer.CloudUser : Namespaces.Peer.CloudChannel,
                    id: ._internalFromInt64Value(abs(from)))
            }
            self.text = text
            self.grouping = grouping == 0 ? nil : grouping
            // Match EngineMessage.ayuFilterThreadId. AyuGram4A stores zero
            // for a missing topic, including General on a forum channel.
            self.topic = topic > 0 ? Int64(topic) : (peerId.namespace == Namespaces.Peer.CloudChannel ? 1 : nil)
            switch document {
            case 0: self.type = .text
            case 1: self.type = .photo
            case 2: self.type = .sticker
            case 3: self.type = .file
            default: return nil
            }
        }
    }

    private struct Row {
        let statement: OpaquePointer

        func isEmptyText(_ index: Int32) -> Bool {
            let type = sqlite3_column_type(statement, index)
            return type == SQLITE_NULL || (type == SQLITE_TEXT && sqlite3_column_bytes(statement, index) == 0)
        }

        func integer(_ index: Int32) -> Int64? {
            guard sqlite3_column_type(statement, index) == SQLITE_INTEGER else { return nil }
            return sqlite3_column_int64(statement, index)
        }

        func int32(_ index: Int32) -> Int32? {
            guard let value = self.integer(index) else { return nil }
            return Int32(exactly: value)
        }

        func text(_ index: Int32, limit: Int) -> String? {
            guard sqlite3_column_type(statement, index) == SQLITE_TEXT else { return nil }
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, count <= limit, let pointer = sqlite3_column_text(statement, index) else { return nil }
            let bytes = UnsafeBufferPointer(start: pointer, count: count)
            guard !bytes.contains(0) else { return nil }
            return String(bytes: bytes, encoding: .utf8)
        }
    }

    private static func query(_ db: OpaquePointer, _ sql: String, _ bindings: [Int64] = [], visit: (Row) throws -> Void) throws {
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        let flags = UInt32(SQLITE_PREPARE_NO_VTAB | SQLITE_PREPARE_DONT_LOG)
        guard sqlite3_prepare_v3(db, sql, -1, flags, &prepared, nil) == SQLITE_OK, let statement = prepared,
              sqlite3_stmt_readonly(statement) != 0 else { throw AyuDeletedMessageArchiveExchangeError.invalidFormat }
        for (index, value) in bindings.enumerated() {
            guard sqlite3_bind_int64(statement, Int32(index + 1), value) == SQLITE_OK else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try visit(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
        }
    }
}
