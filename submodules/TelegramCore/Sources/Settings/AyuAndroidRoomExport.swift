import Foundation
import Postbox
import sqlcipher

public enum AyuAndroidRoomVersion: UInt8, CaseIterable {
    case current = 39
    case v12_1 = 35
    case v11_12 = 34
    case v11_5 = 32
}

// Only the selected chat's validated snapshot texts. No media paths, TL
// objects, local filters, reactions, or phantom messages for missing captions.
enum AyuAndroidRoomExport {
    struct Row {
        let snapshot: AyuDeletedMessageArchiveEntry
        let edits: [AyuEditHistoryEntry]
    }

    private typealias Failure = AyuDeletedMessageArchiveExchangeError

    static func encode(_ rows: [Row], accountId: PeerId, peerId: PeerId, version: AyuAndroidRoomVersion) throws -> Data {
        guard !rows.isEmpty else { throw Failure.emptyArchive }
        let account = accountId.id._internalGetInt64Value()
        let peer = peerId.id._internalGetInt64Value()
        let direct = peerId.namespace == Namespaces.Peer.CloudUser
        guard accountId.namespace == Namespaces.Peer.CloudUser, account > 0, peer > 0, peerId != accountId,
              direct || peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel else {
            throw Failure.wrongChatOrAccount
        }
        let dialog = direct ? peer : -peer
        guard let hash = AyuAndroidMessageArchive.roomHashes[version.rawValue] else { throw Failure.writeFailed }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open(":memory:", &database) == SQLITE_OK, let db = database else { throw Failure.writeFailed }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.writeFailed }
        }

        try run("PRAGMA temp_store=MEMORY")
        try run("BEGIN")
        for sql in create { try run(sql) }
        var seen = Set<MessageId>()
        var editCount = 0
        let ordered = rows.sorted {
            ($0.snapshot.messageDate, $0.snapshot.id.id) < ($1.snapshot.messageDate, $1.snapshot.id.id)
        }
        for row in ordered {
            let item = row.snapshot
            guard item.id.peerId == peerId, item.id.namespace == Namespaces.Message.Cloud, item.id.id > 0,
                  item.messageDate > 0, let deleted = item.deletionDate, deleted > 0, item.legacyAttachment == nil,
                  seen.insert(item.id).inserted, !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let topic = Int32(exactly: item.threadId ?? 0), topic >= 0 else { throw Failure.invalidFormat }
            let sender: Int64
            if let author = item.authorId {
                let raw = author.id._internalGetInt64Value()
                guard raw > 0, author != accountId, !direct || author == peerId,
                      author.namespace == Namespaces.Peer.CloudUser || author.namespace == Namespaces.Peer.CloudChannel else {
                    throw Failure.invalidFormat
                }
                sender = author.namespace == Namespaces.Peer.CloudUser ? raw : -raw
            } else {
                sender = direct ? peer : 0
            }
            // In a direct incoming message the recipient is this account.
            // In a group or channel the recipient is the dialog itself.
            let recipient = direct ? account : dialog
            let grouping = item.metadata?.groupingKey ?? 0
            func insert(edit: Bool, text: String, changed: Int32, captured: Int32) throws {
                guard text.utf8.count <= ayuDeletedTextArchiveTextLimit, !text.utf8.contains(0) else {
                    throw Failure.invalidFormat
                }
                // Only advertise fields actually present on this plain-text row.
                var flags: Int64 = sender == 0 ? 0 : (1 << 8)
                if grouping != 0 { flags |= 1 << 17 }
                if changed > 0 { flags |= 1 << 15 }
                let numbers: [Int64] = [account, dialog, grouping, recipient, sender, Int64(topic),
                    Int64(item.id.id), Int64(item.messageDate), flags, Int64(changed), Int64(captured)]
                try write(db, edit: edit, numbers: numbers, text: text)
            }
            var previous = item.messageDate
            for edit in row.edits {
                guard edit.date >= previous else { throw Failure.invalidFormat }
                previous = edit.date
                guard !edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                editCount += 1
                guard editCount <= AyuAndroidMessageArchive.maximumRowsPerTable else { throw Failure.tooManyAndroidEdits }
                try insert(edit: true, text: edit.text, changed: edit.date == item.messageDate ? 0 : edit.date, captured: edit.date)
            }
            try insert(edit: false, text: item.text, changed: 0, captured: max(deleted, previous))
        }

        for current in stride(from: 39, to: Int(version.rawValue), by: -1) {
            guard let commands = downgrades[current] else { throw Failure.writeFailed }
            for sql in commands { try run(sql) }
        }
        // Both constants are from closed tables. All message data is bound.
        try run("PRAGMA user_version=\(version.rawValue)")
        try run("UPDATE room_master_table SET identity_hash='\(hash)' WHERE id=42")
        try run("COMMIT")
        var count: Int64 = 0
        guard let bytes = sqlite3_serialize(db, "main", &count, 0) else { throw Failure.writeFailed }
        defer { sqlite3_free(bytes) }
        guard count > 0, count <= Int64(AyuDeletedMessageArchiveImport.maximumFileSize) else { throw Failure.fileTooLarge }
        return Data(bytes: bytes, count: Int(count))
    }

    private static let columns = """
        (userId, dialogId, groupedId, peerId, fromId, topicId, messageId, date, flags, editDate, entityCreateDate,
         text, views, fwdFlags, fwdFromId, fwdDate, replyFlags, replyMessageId, replyPeerId, replyTopId, replyForumTopic, documentType)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        """

    private static func write(_ db: OpaquePointer, edit: Bool, numbers: [Int64], text: String) throws {
        let sql = (edit ? "INSERT INTO EditedMessage " : "INSERT INTO DeletedMessage ") + columns
        try text.utf8CString.withUnsafeBufferPointer { buffer in
            var raw: OpaquePointer?
            defer { sqlite3_finalize(raw) }
            guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else { throw Failure.writeFailed }
            for (index, value) in numbers.enumerated() {
                guard sqlite3_bind_int64(statement, Int32(index + 1), value) == SQLITE_OK else { throw Failure.writeFailed }
            }
            guard sqlite3_bind_text(statement, 12, buffer.baseAddress, Int32(buffer.count - 1), nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE else { throw Failure.writeFailed }
        }
    }

    // AyuGram Android 20261104, AyuDatabase_Impl and AyuMigrations.
    // Checked against the 60 SQL literals in both full and lite.
    private static let create = [
        "CREATE TABLE IF NOT EXISTS `EditedMessage` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `groupedId` INTEGER NOT NULL, `peerId` INTEGER NOT NULL, `fromId` INTEGER NOT NULL, `topicId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `date` INTEGER NOT NULL, `flags` INTEGER NOT NULL, `editDate` INTEGER NOT NULL, `views` INTEGER NOT NULL, `fwdFlags` INTEGER NOT NULL, `fwdFromId` INTEGER NOT NULL, `fwdName` TEXT, `fwdDate` INTEGER NOT NULL, `fwdPostAuthor` TEXT, `postAuthor` TEXT, `replyFlags` INTEGER NOT NULL, `replyMessageId` INTEGER NOT NULL, `replyPeerId` INTEGER NOT NULL, `replyTopId` INTEGER NOT NULL, `replyForumTopic` INTEGER NOT NULL, `replySerialized` BLOB, `replyMarkupSerialized` BLOB, `entityCreateDate` INTEGER NOT NULL, `text` TEXT, `textEntities` BLOB, `mediaPath` TEXT, `hqThumbPath` TEXT, `documentType` INTEGER NOT NULL, `documentSerialized` BLOB, `thumbsSerialized` BLOB, `documentAttributesSerialized` BLOB, `mimeType` TEXT, `richMessageSerialized` BLOB)",
        "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId_mediaPath` ON `EditedMessage` (`userId`, `dialogId`, `messageId`, `mediaPath`)",
        "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId_entityCreateDate` ON `EditedMessage` (`userId`, `dialogId`, `messageId`, `entityCreateDate`)",
        "CREATE TABLE IF NOT EXISTS `DeletedMessage` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `groupedId` INTEGER NOT NULL, `peerId` INTEGER NOT NULL, `fromId` INTEGER NOT NULL, `topicId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `date` INTEGER NOT NULL, `flags` INTEGER NOT NULL, `editDate` INTEGER NOT NULL, `views` INTEGER NOT NULL, `fwdFlags` INTEGER NOT NULL, `fwdFromId` INTEGER NOT NULL, `fwdName` TEXT, `fwdDate` INTEGER NOT NULL, `fwdPostAuthor` TEXT, `postAuthor` TEXT, `replyFlags` INTEGER NOT NULL, `replyMessageId` INTEGER NOT NULL, `replyPeerId` INTEGER NOT NULL, `replyTopId` INTEGER NOT NULL, `replyForumTopic` INTEGER NOT NULL, `replySerialized` BLOB, `replyMarkupSerialized` BLOB, `entityCreateDate` INTEGER NOT NULL, `text` TEXT, `textEntities` BLOB, `mediaPath` TEXT, `hqThumbPath` TEXT, `documentType` INTEGER NOT NULL, `documentSerialized` BLOB, `thumbsSerialized` BLOB, `documentAttributesSerialized` BLOB, `mimeType` TEXT, `richMessageSerialized` BLOB)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_topicId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `topicId`, `messageId`)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_topicId_groupedId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `topicId`, `groupedId`, `messageId`)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_messageId_fakeId` ON `DeletedMessage` (`userId`, `dialogId`, `messageId`, `fakeId`)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_groupedId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `groupedId`, `messageId`)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_date_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `date`, `messageId`)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_topicId_date_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `topicId`, `date`, `messageId`)",
        "CREATE TABLE IF NOT EXISTS `DeletedMessageReaction` (`fakeReactionId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `deletedMessageId` INTEGER NOT NULL, `emoticon` TEXT, `documentId` INTEGER NOT NULL, `isCustom` INTEGER NOT NULL, `isPaid` INTEGER NOT NULL DEFAULT false, `count` INTEGER NOT NULL, `selfSelected` INTEGER NOT NULL, FOREIGN KEY(`deletedMessageId`) REFERENCES `DeletedMessage`(`fakeId`) ON UPDATE NO ACTION ON DELETE CASCADE )",
        "CREATE INDEX IF NOT EXISTS `index_DeletedMessageReaction_deletedMessageId` ON `DeletedMessageReaction` (`deletedMessageId`)",
        "CREATE TABLE IF NOT EXISTS `DeletedDialog` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `peerId` INTEGER NOT NULL, `folderId` INTEGER, `topMessage` INTEGER NOT NULL, `lastMessageDate` INTEGER NOT NULL, `flags` INTEGER NOT NULL, `entityCreateDate` INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS `index_DeletedDialog_userId_dialogId` ON `DeletedDialog` (`userId`, `dialogId`)",
        "CREATE TABLE IF NOT EXISTS `RegexFilter` (`id` BLOB NOT NULL, `text` TEXT, `enabled` INTEGER NOT NULL, `reversed` INTEGER NOT NULL DEFAULT false, `caseInsensitive` INTEGER NOT NULL, `dialogId` INTEGER, PRIMARY KEY(`id`))",
        "CREATE TABLE IF NOT EXISTS `RegexFilterGlobalExclusion` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `dialogId` INTEGER NOT NULL, `filterId` BLOB)",
        "CREATE TABLE IF NOT EXISTS `SpyMessageRead` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `entityCreateDate` INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS `index_SpyMessageRead_userId_dialogId_messageId` ON `SpyMessageRead` (`userId`, `dialogId`, `messageId`)",
        "CREATE TABLE IF NOT EXISTS `SpyMessageContentsRead` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `entityCreateDate` INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS `index_SpyMessageContentsRead_userId_dialogId_messageId` ON `SpyMessageContentsRead` (`userId`, `dialogId`, `messageId`)",
        "CREATE TABLE IF NOT EXISTS `SpyLastSeen` (`userId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `lastSeenDate` INTEGER NOT NULL)",
        "CREATE TABLE IF NOT EXISTS room_master_table (id INTEGER PRIMARY KEY,identity_hash TEXT)",
        "INSERT OR REPLACE INTO room_master_table (id,identity_hash) VALUES(42, '6257e9eadbe8b9a9c41888424126852b')"
    ]

    private static let downgrades: [Int: [String]] = [
        39: [
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_date_messageId`",
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_topicId_date_messageId`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_date` ON `DeletedMessage` (`userId`, `dialogId`, `date`)"
        ],
        38: [
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_date`"
        ],
        37: [
            "CREATE TABLE IF NOT EXISTS `EditedMessage_new` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `groupedId` INTEGER NOT NULL, `peerId` INTEGER NOT NULL, `fromId` INTEGER NOT NULL, `topicId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `date` INTEGER NOT NULL, `flags` INTEGER NOT NULL, `editDate` INTEGER NOT NULL, `views` INTEGER NOT NULL, `fwdFlags` INTEGER NOT NULL, `fwdFromId` INTEGER NOT NULL, `fwdName` TEXT, `fwdDate` INTEGER NOT NULL, `fwdPostAuthor` TEXT, `postAuthor` TEXT, `replyFlags` INTEGER NOT NULL, `replyMessageId` INTEGER NOT NULL, `replyPeerId` INTEGER NOT NULL, `replyTopId` INTEGER NOT NULL, `replyForumTopic` INTEGER NOT NULL, `replySerialized` BLOB, `replyMarkupSerialized` BLOB, `entityCreateDate` INTEGER NOT NULL, `text` TEXT, `textEntities` BLOB, `mediaPath` TEXT, `hqThumbPath` TEXT, `documentType` INTEGER NOT NULL, `documentSerialized` BLOB, `thumbsSerialized` BLOB, `documentAttributesSerialized` BLOB, `mimeType` TEXT)",
            "INSERT INTO `EditedMessage_new` (`fakeId`, `userId`, `dialogId`, `groupedId`, `peerId`, `fromId`, `topicId`, `messageId`, `date`, `flags`, `editDate`, `views`, `fwdFlags`, `fwdFromId`, `fwdName`, `fwdDate`, `fwdPostAuthor`, `postAuthor`, `replyFlags`, `replyMessageId`, `replyPeerId`, `replyTopId`, `replyForumTopic`, `replySerialized`, `replyMarkupSerialized`, `entityCreateDate`, `text`, `textEntities`, `mediaPath`, `hqThumbPath`, `documentType`, `documentSerialized`, `thumbsSerialized`, `documentAttributesSerialized`, `mimeType`) SELECT `fakeId`, `userId`, `dialogId`, `groupedId`, `peerId`, `fromId`, `topicId`, `messageId`, `date`, `flags`, `editDate`, `views`, `fwdFlags`, `fwdFromId`, `fwdName`, `fwdDate`, `fwdPostAuthor`, `postAuthor`, `replyFlags`, `replyMessageId`, `replyPeerId`, `replyTopId`, `replyForumTopic`, `replySerialized`, `replyMarkupSerialized`, `entityCreateDate`, `text`, `textEntities`, `mediaPath`, `hqThumbPath`, `documentType`, `documentSerialized`, `thumbsSerialized`, `documentAttributesSerialized`, `mimeType` FROM `EditedMessage`",
            "DROP TABLE `EditedMessage`",
            "ALTER TABLE `EditedMessage_new` RENAME TO `EditedMessage`",
            "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId_mediaPath` ON `EditedMessage` (`userId`, `dialogId`, `messageId`, `mediaPath`)",
            "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId_entityCreateDate` ON `EditedMessage` (`userId`, `dialogId`, `messageId`, `entityCreateDate`)",
            "CREATE TABLE IF NOT EXISTS `DeletedMessage_new` (`fakeId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `userId` INTEGER NOT NULL, `dialogId` INTEGER NOT NULL, `groupedId` INTEGER NOT NULL, `peerId` INTEGER NOT NULL, `fromId` INTEGER NOT NULL, `topicId` INTEGER NOT NULL, `messageId` INTEGER NOT NULL, `date` INTEGER NOT NULL, `flags` INTEGER NOT NULL, `editDate` INTEGER NOT NULL, `views` INTEGER NOT NULL, `fwdFlags` INTEGER NOT NULL, `fwdFromId` INTEGER NOT NULL, `fwdName` TEXT, `fwdDate` INTEGER NOT NULL, `fwdPostAuthor` TEXT, `postAuthor` TEXT, `replyFlags` INTEGER NOT NULL, `replyMessageId` INTEGER NOT NULL, `replyPeerId` INTEGER NOT NULL, `replyTopId` INTEGER NOT NULL, `replyForumTopic` INTEGER NOT NULL, `replySerialized` BLOB, `replyMarkupSerialized` BLOB, `entityCreateDate` INTEGER NOT NULL, `text` TEXT, `textEntities` BLOB, `mediaPath` TEXT, `hqThumbPath` TEXT, `documentType` INTEGER NOT NULL, `documentSerialized` BLOB, `thumbsSerialized` BLOB, `documentAttributesSerialized` BLOB, `mimeType` TEXT)",
            "INSERT INTO `DeletedMessage_new` (`fakeId`, `userId`, `dialogId`, `groupedId`, `peerId`, `fromId`, `topicId`, `messageId`, `date`, `flags`, `editDate`, `views`, `fwdFlags`, `fwdFromId`, `fwdName`, `fwdDate`, `fwdPostAuthor`, `postAuthor`, `replyFlags`, `replyMessageId`, `replyPeerId`, `replyTopId`, `replyForumTopic`, `replySerialized`, `replyMarkupSerialized`, `entityCreateDate`, `text`, `textEntities`, `mediaPath`, `hqThumbPath`, `documentType`, `documentSerialized`, `thumbsSerialized`, `documentAttributesSerialized`, `mimeType`) SELECT `fakeId`, `userId`, `dialogId`, `groupedId`, `peerId`, `fromId`, `topicId`, `messageId`, `date`, `flags`, `editDate`, `views`, `fwdFlags`, `fwdFromId`, `fwdName`, `fwdDate`, `fwdPostAuthor`, `postAuthor`, `replyFlags`, `replyMessageId`, `replyPeerId`, `replyTopId`, `replyForumTopic`, `replySerialized`, `replyMarkupSerialized`, `entityCreateDate`, `text`, `textEntities`, `mediaPath`, `hqThumbPath`, `documentType`, `documentSerialized`, `thumbsSerialized`, `documentAttributesSerialized`, `mimeType` FROM `DeletedMessage`",
            "DROP TABLE `DeletedMessage`",
            "ALTER TABLE `DeletedMessage_new` RENAME TO `DeletedMessage`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_topicId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `topicId`, `messageId`)",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_topicId_groupedId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `topicId`, `groupedId`, `messageId`)",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_messageId_fakeId` ON `DeletedMessage` (`userId`, `dialogId`, `messageId`, `fakeId`)",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_userId_dialogId_groupedId_messageId` ON `DeletedMessage` (`userId`, `dialogId`, `groupedId`, `messageId`)",
            "CREATE TABLE IF NOT EXISTS `DeletedMessageReaction_old` (`fakeReactionId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `deletedMessageId` INTEGER NOT NULL, `emoticon` TEXT, `documentId` INTEGER NOT NULL, `isCustom` INTEGER NOT NULL, `isPaid` INTEGER NOT NULL DEFAULT false, `count` INTEGER NOT NULL, `selfSelected` INTEGER NOT NULL)",
            "INSERT INTO `DeletedMessageReaction_old` (`fakeReactionId`, `deletedMessageId`, `emoticon`, `documentId`, `isCustom`, `isPaid`, `count`, `selfSelected`) SELECT `fakeReactionId`, `deletedMessageId`, `emoticon`, `documentId`, `isCustom`, `isPaid`, `count`, `selfSelected` FROM `DeletedMessageReaction`",
            "DROP TABLE `DeletedMessageReaction`",
            "ALTER TABLE `DeletedMessageReaction_old` RENAME TO `DeletedMessageReaction`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessageReaction_deletedMessageId` ON `DeletedMessageReaction` (`deletedMessageId`)"
        ],
        36: [
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_topicId_groupedId_messageId`",
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_messageId_fakeId`",
            "DROP INDEX IF EXISTS `index_DeletedMessage_userId_dialogId_groupedId_messageId`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_dialogId_groupedId` ON `DeletedMessage` (`dialogId`, `groupedId`)",
            "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId` ON `EditedMessage` (`userId`, `dialogId`, `messageId`)",
            "CREATE INDEX IF NOT EXISTS `index_EditedMessage_userId_dialogId_messageId_fakeId` ON `EditedMessage` (`userId`, `dialogId`, `messageId`, `fakeId`)"
        ],
        35: [
            "CREATE TABLE IF NOT EXISTS `DeletedMessageReaction_old` (`fakeReactionId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `deletedMessageId` INTEGER NOT NULL, `emoticon` TEXT, `documentId` INTEGER NOT NULL, `isCustom` INTEGER NOT NULL, `count` INTEGER NOT NULL, `selfSelected` INTEGER NOT NULL)",
            "INSERT INTO `DeletedMessageReaction_old` (`fakeReactionId`, `deletedMessageId`, `emoticon`, `documentId`, `isCustom`, `count`, `selfSelected`) SELECT `fakeReactionId`, `deletedMessageId`, `emoticon`, `documentId`, `isCustom`, `count`, `selfSelected` FROM `DeletedMessageReaction`",
            "DROP TABLE `DeletedMessageReaction`",
            "ALTER TABLE `DeletedMessageReaction_old` RENAME TO `DeletedMessageReaction`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessageReaction_deletedMessageId` ON `DeletedMessageReaction` (`deletedMessageId`)"
        ],
        34: [
            "DROP INDEX IF EXISTS `index_DeletedMessage_dialogId_groupedId`",
            "CREATE INDEX IF NOT EXISTS `index_DeletedMessage_groupedId` ON `DeletedMessage` (`groupedId`)"
        ],
        33: [
            "DROP TABLE IF EXISTS `SpyLastSeen`"
        ]
    ]
}
