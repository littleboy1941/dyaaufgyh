import Foundation
import XCTest
import Postbox
import TelegramApi
import sqlcipher
@testable import TelegramCore

final class AyuDeletedMessageArchiveTests: StateSyncTestCase {
    // Keep only the columns the importer reads. Exercise them through the
    // same serialized SQLite format as an Android Room 21 checkpoint.
    private func androidArchive(_ statements: String) throws -> Data {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(":memory:", &db), SQLITE_OK)
        let fields = """
            fakeId INTEGER PRIMARY KEY AUTOINCREMENT, userId INTEGER DEFAULT 1000, dialogId INTEGER DEFAULT 242,
            fromId INTEGER DEFAULT 242, messageId INTEGER, date INTEGER, editDate INTEGER DEFAULT 0,
            entityCreateDate INTEGER DEFAULT \(self.baseDate + 600), flags INTEGER DEFAULT 0,
            text TEXT, groupedId INTEGER DEFAULT 0, topicId INTEGER DEFAULT 0, documentType INTEGER DEFAULT 0, mediaPath TEXT, hqThumbPath TEXT
            """
        let sql = """
            PRAGMA user_version=21;
            CREATE TABLE room_master_table(id INTEGER PRIMARY KEY,identity_hash TEXT);
            INSERT INTO room_master_table VALUES(42,'75ee43cc23a4c250996ef1dd53c63ed0');
            CREATE TABLE DeletedMessage(\(fields));
            CREATE TABLE EditedMessage(\(fields));
            CREATE TABLE DeletedMessageReaction(fakeReactionId INTEGER PRIMARY KEY, deletedMessageId INTEGER,
                emoticon TEXT, documentId INTEGER, isCustom INTEGER, count INTEGER, selfSelected INTEGER);
            \(statements)
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        var length: Int64 = 0
        let pointer = try XCTUnwrap(sqlite3_serialize(db, "main", &length, 0))
        defer { sqlite3_free(pointer) }
        return Data(bytes: pointer, count: Int(length))
    }

    func testAndroidRoomScopesRowsRetainsAlbumAndReactionsAndIgnoresFilePaths() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedChannel(4_300_000_242, pts: 11, storedMessageId: nil)
        var data = try self.androidArchive("""
            INSERT INTO DeletedMessage(fakeId, dialogId, fromId, messageId, date, text, groupedId, topicId, documentType, mediaPath)
                VALUES(1,-4300000242,555,11,101,'caption',-202,19,1,'/not/a/local/file');
            INSERT INTO DeletedMessage(userId, dialogId, messageId, date, text)
                VALUES(1001,-4300000242,12,102,'other owner'), (1000,4300000242,13,103,'other dialog');
            INSERT INTO DeletedMessageReaction VALUES(1,1,'👍',0,0,2,1),(2,1,NULL,444,1,7,0),(3,2,'👎',0,0,3,1);
            """)
        data[18] = 2
        data[19] = 2
        let imported = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        XCTAssertTrue(imported.isAndroid)
        XCTAssertTrue(imported.isCheckpointOnly)
        XCTAssertEqual(data[18], 2)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(preview.skippedCount, 0)
        XCTAssertEqual(preview.attachmentCount, 0)
        XCTAssertEqual(preview.reactionMessageCount, 1)
        XCTAssertEqual(self.archive(peer)?.entries, [])
        let applied = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: preview)
        }).get()
        XCTAssertEqual(preview, applied)
        let entry = try XCTUnwrap(self.archive(peer)?.entries.first)
        XCTAssertEqual(entry.text, "caption")
        XCTAssertEqual(entry.authorId, StateSyncFixture.userPeerId(555))
        XCTAssertEqual(entry.metadata?.groupingKey, -202)
        XCTAssertEqual(entry.threadId, 19)
        XCTAssertEqual(entry.reactions?.count, 2)
        XCTAssertTrue(entry.reactions?.contains(MessageReaction(value: .builtin("👍"), count: 2, chosenOrder: nil)) == true)
        XCTAssertTrue(entry.reactions?.contains(MessageReaction(value: .custom(444), count: 7, chosenOrder: nil)) == true)
        let json = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer, full: true)
        }).get()
        XCTAssertFalse(try AyuDeletedMessageArchiveImport(data: json, accountPeerId: account, peerId: peer).isAndroid)
    }

    func testAndroidExplicitFilesCompleteACaptionAndImportAPhotoWithoutText() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath) VALUES
                (1,101,'caption',3,'/download/report.pdf'),(2,102,NULL,1,'/gallery/фото.jpg'),
                (3,103,'other',1,'/gallery/missing.jpg'),(4,104,'plain',0,NULL);
            INSERT INTO EditedMessage(messageId,date,text) VALUES (1,101,'earlier');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
        func apply(_ input: AyuDeletedMessageArchiveImport, _ confirmed: AyuDeletedMessageArchiveImportSummary? = nil) throws -> AyuDeletedMessageArchiveImportSummary {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                    archive: input, confirmed: confirmed)
            }).get()
        }
        let first = try apply(archive)
        XCTAssertEqual(first.addedCount, 3)
        XCTAssertEqual(first.attachmentCount, 0)
        XCTAssertEqual(first.editCount, 1)
        XCTAssertEqual(first.skippedCount, 1)
        XCTAssertEqual(try apply(archive, first), first)
        let pdf = Data("%PDF-1.7".utf8)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        var opened = Set<Int>()
        let selected = try archive.selectingAndroidFiles(names: ["ignore", "фото.jpg", "report.pdf"]) { index, limit, photo in
            opened.insert(index)
            XCTAssertEqual(limit, 12 * 1024 * 1024)
            XCTAssertEqual(photo, index == 1)
            return photo ? jpeg : pdf
        }
        XCTAssertEqual(opened, Set([1, 2]))
        let preview = try apply(selected)
        XCTAssertEqual(preview.enrichedCount, 1)
        XCTAssertEqual(preview.attachmentCount, 2)
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(preview.androidFileMatches, ["фото.jpg → №2", "report.pdf → №1"])
        XCTAssertTrue(try XCTUnwrap(self.archive(peer)).entries.allSatisfy { !$0.hasAttachment })
        let changed = try archive.selectingAndroidFiles(names: ["report.pdf", "фото.jpg"]) { _, _, photo in
            return photo ? jpeg : Data("%PDF-different".utf8)
        }
        XCTAssertThrowsError(try apply(changed, preview))
        XCTAssertEqual(try apply(selected, preview), preview)
        let entries = try XCTUnwrap(self.archive(peer)).entries
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries.first(where: { $0.id.id == 1 })?.file?.bytes, pdf)
        XCTAssertEqual(entries.first(where: { $0.id.id == 2 })?.photoData, jpeg)
        let repeated = try apply(changed)
        XCTAssertEqual(repeated.attachmentCount, 0)
        XCTAssertEqual(repeated.addedCount, 0)
        let exported = try XCTUnwrap(self.fixture.transaction { transaction in
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: self.messageId(peer, 1)).map(\.text), ["earlier"])
            return ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer, full: true, includeEdits: true)
        }).get()
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("/download/"))
        _ = try AyuDeletedMessageArchiveImport(data: exported, accountPeerId: account, peerId: peer)
    }

    func testAndroidFilesExcludeRenamedExportsButKeepOtherSQLiteDocuments() throws {
        let peer = self.seedUserChat(242)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath) VALUES
                (7,101,'kept',3,'/download/renamed.pdf'),
                (8,102,'copy',3,'/download/ayugram-db-20261213.sqlite'),
                (9,103,'document',3,'/download/database-export.sqlite');
            INSERT INTO EditedMessage(messageId,date,text,documentType,mediaPath)
                VALUES(7,101,'before',3,'/download/old.bin');
            """)
        let otherExport = try self.androidArchive("INSERT INTO DeletedMessage(messageId,date,text) VALUES(2,100,'other');")
        let unrelated = try self.androidArchive("UPDATE room_master_table SET identity_hash='00000000000000000000000000000000';")
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        let names = ["renamed.pdf", "ayugram-db-20261213.sqlite", "database-export.sqlite", "old.bin"]
        let selected = try archive.selectingAndroidFiles(names: names) { index, _, _ in
            return [db, otherExport, unrelated, db][index]
        }
        let preview = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(preview.addedCount, 3)
        XCTAssertEqual(preview.editAttachmentCount, 0)
        XCTAssertEqual(preview.androidFileMatches, ["database-export.sqlite → №9"])
    }

    func testAndroidFileSelectionSkipsDuplicateNamesBadDataAndLiveRows() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath) VALUES
                (1,101,NULL,1,'/album/shared.jpg'),(2,102,NULL,1,'/gallery/bad.jpg'),
                (3,103,'caption',3,'/gallery/../wrong.pdf'),(4,104,NULL,3,'/files/large.zip'),
                (5,105,'plain',3,'/files/twice.pdf'),(6,106,NULL,3,'/files/song.mp3');
            INSERT INTO DeletedMessage(userId,messageId,date,documentType,mediaPath) VALUES
                (1001,1,101,1,'/other/shared.jpg');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
        XCTAssertEqual(archive.androidAttachmentCount, 4)
        let names = ["shared.jpg", "bad.jpg", "wrong.pdf", "large.zip", "twice.pdf", "twice.pdf", "song.mp3"]
        var reads: [Int] = []
        let selected = try archive.selectingAndroidFiles(names: names) { index, limit, _ in
            reads.append(index)
            if index == 3 { return Data(count: limit + 1) }
            return Data("ID3abcd".utf8)
        }
        XCTAssertEqual(reads, [6, 3, 1])
        func apply(_ confirmed: AyuDeletedMessageArchiveImportSummary? = nil) throws -> AyuDeletedMessageArchiveImportSummary {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                    archive: selected, confirmed: confirmed)
            }).get()
        }
        let preview = try apply()
        XCTAssertEqual(preview.androidFileMatches, ["song.mp3 → №6"])
        XCTAssertEqual(preview.skippedCount, 3)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([self.storedMessage(peerId: peer, id: 6)], location: .UpperHistoryBlock)
        }
        XCTAssertThrowsError(try apply(preview))
        XCTAssertEqual(try apply().attachmentCount, 0)
        XCTAssertEqual(self.archive(peer)?.entries, [])
    }

    private func applyArchive(_ archive: AyuDeletedMessageArchiveImport, to peer: PeerId,
                              confirmed: AyuDeletedMessageArchiveImportSummary? = nil) throws -> AyuDeletedMessageArchiveImportSummary {
        return try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: StateSyncFixture.accountPeerId,
                                                 peerId: peer, archive: archive, confirmed: confirmed)
        }).get()
    }

    func testReplacementRequiresMatchingArchiveAndKeepsLiveMessagesIntact() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        func make(_ rows: String) throws -> AyuDeletedMessageArchiveImport {
            return try AyuDeletedMessageArchiveImport(data: self.androidArchive(rows), accountPeerId: account, peerId: peer)
        }
        let first = try make("""
            INSERT INTO DeletedMessage(messageId,date,text) VALUES (10,100,'old');
            INSERT INTO EditedMessage(messageId,date,editDate,text) VALUES (10,100,0,'revision');
            """)
        let second = try make("INSERT INTO DeletedMessage(messageId,date,text) VALUES (10,100,'new');")
        let third = try make("INSERT INTO DeletedMessage(messageId,date,text) VALUES (11,101,'extra');")
        func replacePreview(_ archive: AyuDeletedMessageArchiveImport) throws -> AyuDeletedMessageArchiveImportSummary {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account,
                    peerId: peer, archive: archive, confirmed: nil, replacing: true)
            }).get()
        }
        XCTAssertThrowsError(try replacePreview(second))
        let initial = try self.applyArchive(first, to: peer)
        XCTAssertEqual(initial.editCount, 1)
        XCTAssertFalse(initial.canOfferReplacement)
        _ = try self.applyArchive(first, to: peer, confirmed: initial)
        let merge = try self.applyArchive(second, to: peer)
        XCTAssertTrue(merge.canOfferReplacement)
        XCTAssertEqual(merge.addedCount, 0)
        let preview = try replacePreview(second)
        XCTAssertEqual(preview.replacingCount, 1)
        XCTAssertFalse(preview.canOfferReplacement)
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(self.archive(peer)?.entries.map(\.text), ["old"])
        let addition = try self.applyArchive(third, to: peer)
        _ = try self.applyArchive(third, to: peer, confirmed: addition)
        XCTAssertThrowsError(try self.applyArchive(second, to: peer, confirmed: preview))
        XCTAssertEqual(self.archive(peer)?.entries.count, 2)
        let backup = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account,
                                                peerId: peer, full: true, includeEdits: true)
        }).get()
        let prepared = try replacePreview(second)
        XCTAssertThrowsError(try self.applyArchive(third, to: peer, confirmed: prepared))
        _ = try self.applyArchive(second, to: peer, confirmed: prepared)
        XCTAssertEqual(self.archive(peer)?.entries.map(\.text), ["new"])
        let detached = self.fixture.transaction { transaction in
            AyuDetachedEdits.read(transaction, peerId: peer)?.messages.count ?? -1
        }
        XCTAssertEqual(detached, 0)
        let restored = try AyuDeletedMessageArchiveImport(data: backup, accountPeerId: account, peerId: peer)
        let restore = try replacePreview(restored)
        XCTAssertEqual(restore.editCount, 1)
        _ = try self.applyArchive(restored, to: peer, confirmed: restore)
        XCTAssertEqual(self.archive(peer)?.entries.count, 2)
        let live = self.storedMessage(peerId: peer, id: 12)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([live], location: .UpperHistoryBlock)
        }
        let collision = try make("INSERT INTO DeletedMessage(messageId,date,text) VALUES (12,100,'collision');")
        XCTAssertThrowsError(try replacePreview(collision))
        XCTAssertEqual(self.archive(peer)?.entries.count, 2)
    }

    func testAndroidDeletedEditFilesEnrichOnlyOnceAndSurviveFullExport() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let id = self.messageId(peer, 27)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text) VALUES (27,100,'latest');
            INSERT INTO EditedMessage(messageId,date,editDate,text,documentType,mediaPath) VALUES
                (27,100,0,'first',3,'/history/original.pdf'), (27,100,110,NULL,1,'/history/before.jpg');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
        let textOnly = try self.applyArchive(archive, to: peer)
        XCTAssertEqual(textOnly.editCount, 1)
        XCTAssertEqual(textOnly.attachmentCount, 0)
        XCTAssertEqual(try self.applyArchive(archive, to: peer, confirmed: textOnly), textOnly)
        let observed = self.fixture.observe(ayuObserveEditHistory(postbox: self.fixture.postbox, id: id))
        observed.wait { $0.last?.map(\.text) == ["first"] }
        let pdf = Data("%PDF-1.7".utf8)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        func select(_ document: Data) throws -> AyuDeletedMessageArchiveImport {
            return try archive.selectingAndroidFiles(names: ["before.jpg", "original.pdf"]) { index, _, photo in
                XCTAssertEqual(photo, index == 0)
                return photo ? jpeg : document
            }
        }
        let selected = try select(pdf)
        let preview = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(preview.addedCount, 0)
        XCTAssertEqual(preview.androidFileMatches.count, 2)
        XCTAssertEqual(preview.attachmentCount, 2)
        // Going back to Files must replace the previous selection, including
        // an edit without a caption that only exists while its file is picked.
        let reselected = try selected.selectingAndroidFiles(names: ["original.pdf"]) { _, _, photo in
            XCTAssertFalse(photo)
            return pdf
        }
        XCTAssertEqual(try self.applyArchive(reselected, to: peer).attachmentCount, 1)
        XCTAssertThrowsError(try self.applyArchive(reselected, to: peer, confirmed: preview))
        let changed = try select(Data("%PDF-1.6".utf8))
        XCTAssertThrowsError(try self.applyArchive(changed, to: peer, confirmed: preview)) { error in
            guard case .previewChanged? = error as? AyuDeletedMessageArchiveExchangeError else {
                return XCTFail("Unexpected preview error: \(error)")
            }
        }
        func read() throws -> [AyuEditHistoryEntry] {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuReadableEditHistory(transaction: transaction, id: id)
            })
        }
        XCTAssertEqual(try read(), [AyuEditHistoryEntry(text: "first", date: 100)])
        XCTAssertEqual(try self.applyArchive(selected, to: peer, confirmed: preview), preview)
        // Opening the history before adding files must also refresh a detached-only write.
        observed.wait { $0.last?.first?.file?.bytes == pdf && $0.last?.last?.photo?.bytes == jpeg }
        let versions = try read()
        XCTAssertEqual(versions.map(\.date), [100, 110])
        XCTAssertEqual(versions.map(\.text), ["first", ""])
        let file = try XCTUnwrap(versions.first?.file)
        let photo = try XCTUnwrap(versions.last?.photo)
        XCTAssertEqual(file.bytes, pdf)
        XCTAssertEqual(file.displayName, "original.pdf")
        XCTAssertEqual(photo.bytes, jpeg)
        let repeated = try self.applyArchive(changed, to: peer)
        XCTAssertEqual(repeated.editCount, 0)
        XCTAssertEqual(repeated.attachmentCount, 0)
        XCTAssertTrue(repeated.androidFileMatches.isEmpty)
        func export(_ includeEdits: Bool) throws -> Data {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer,
                                                   full: true, includeEdits: includeEdits)
            }).get()
        }
        let withoutEdits = String(decoding: try export(false), as: UTF8.self)
        XCTAssertFalse(withoutEdits.contains(pdf.base64EncodedString()))
        XCTAssertFalse(withoutEdits.contains(jpeg.base64EncodedString()))
        let data = try export(true)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("/history/"))
        var downgraded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(downgraded["version"] as? Int, 3)
        downgraded["version"] = 2
        let wrongVersion = try JSONSerialization.data(withJSONObject: downgraded)
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: wrongVersion, accountPeerId: account, peerId: peer))
        let modified = json.replacingOccurrences(of: pdf.base64EncodedString(), with: Data("%PDF-1.6".utf8).base64EncodedString())
        XCTAssertNotEqual(modified, json)
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: Data(modified.utf8), accountPeerId: account, peerId: peer))
        self.fixture.transaction { transaction -> Void in
            _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
            XCTAssertNil(ayuArchivedEditFile(transaction: transaction, id: id, date: 100, fileId: file.id))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: 110, photoId: photo.id))
        }
        observed.wait { $0.last == [] }
        let restored = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let confirmation = try self.applyArchive(restored, to: peer)
        XCTAssertEqual(confirmation.editCount, 2)
        XCTAssertEqual(confirmation.attachmentCount, 2)
        XCTAssertEqual(try self.applyArchive(restored, to: peer, confirmed: confirmation), confirmation)
        XCTAssertEqual(try read(), versions)
        self.fixture.transaction { transaction -> Void in
            XCTAssertEqual(ayuArchivedEditFile(transaction: transaction, id: id, date: 100, fileId: file.id)?.bytes, pdf)
            XCTAssertEqual(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: 110, photoId: photo.id), jpeg)
            let live = self.storedMessage(peerId: peer, id: 27, attributes: [EditedMessageAttribute(date: self.baseDate + 61, isHidden: false)])
            let _ = transaction.addMessages([live], location: .UpperHistoryBlock)
            XCTAssertNil(ayuArchivedEditFile(transaction: transaction, id: id, date: 100, fileId: file.id))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: 110, photoId: photo.id))
        }
    }

    func testAndroidDatabaseRetryAddsMissingTextRevisionsOnlyForMatchingDeletedMessage() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let id = self.messageId(peer, 45)
        func source(parent: String = "current", date: Int32 = 100, edits: Bool) throws -> AyuDeletedMessageArchiveImport {
            let extra = edits ? """
                INSERT INTO EditedMessage(messageId,date,editDate,text) VALUES
                    (45,100,101,'older'), (45,100,102,'newer'), (45,101,103,'different message');
                """ : ""
            let db = try self.androidArchive("""
                INSERT INTO DeletedMessage(messageId,date,text) VALUES (45,\(date),'\(parent)');
                \(extra)
                """)
            return try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
        }
        let first = try source(edits: false)
        let initial = try self.applyArchive(first, to: peer)
        XCTAssertEqual(try self.applyArchive(first, to: peer, confirmed: initial), initial)
        let retry = try source(edits: true)
        let preview = try self.applyArchive(retry, to: peer)
        XCTAssertEqual(preview.addedCount, 0)
        XCTAssertEqual(preview.editCount, 2)
        XCTAssertEqual(preview.attachmentCount, 0)
        for conflict in [try source(parent: "different", edits: true), try source(date: 101, edits: true)] {
            XCTAssertEqual(try self.applyArchive(conflict, to: peer).editCount, 0)
            XCTAssertThrowsError(try self.applyArchive(conflict, to: peer, confirmed: preview))
        }
        self.fixture.transaction { transaction -> Void in
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
        XCTAssertEqual(try self.applyArchive(retry, to: peer, confirmed: preview), preview)
        XCTAssertEqual(try self.applyArchive(retry, to: peer).editCount, 0)
        self.fixture.transaction { transaction -> Void in
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id).map(\.text), ["older", "newer"])
        }
    }

    func testAndroidRevisionRetryRejectsConflictingParent() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        func select(_ names: [String], parent: String = "current.pdf", type: Int = 3,
                    contents: String = "%PDF-1.7") throws -> AyuDeletedMessageArchiveImport {
            let db = try self.androidArchive("""
                INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath)
                    VALUES (42,100,'caption',\(type),'/new/\(parent)');
                INSERT INTO EditedMessage(messageId,date,editDate,text,documentType,mediaPath)
                    VALUES (42,100,101,NULL,3,'/old/before.pdf');
                """)
            let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
            return try archive.selectingAndroidFiles(names: names) { index, _, _ in
                return Data((names[index] == "before.pdf" ? "%PDF-1.5" : contents).utf8)
            }
        }
        let first = try select(["current.pdf"])
        let initial = try self.applyArchive(first, to: peer)
        XCTAssertEqual(initial.attachmentCount, 1)
        XCTAssertEqual(try self.applyArchive(first, to: peer, confirmed: initial), initial)
        let retry = try select(["before.pdf"])
        let preview = try self.applyArchive(retry, to: peer)
        XCTAssertEqual(preview.editAttachmentCount, 1)
        let both = try select(["before.pdf", "current.pdf"])
        XCTAssertEqual(try self.applyArchive(both, to: peer).editAttachmentCount, 1)
        let conflicts = [
            try select(["before.pdf", "current.pdf"], contents: "%PDF-1.6"),
            try select(["before.pdf"], parent: "different.pdf"),
            try select(["before.pdf"], parent: "different.jpg", type: 1),
            try select(["before.pdf"], type: 0)
        ]
        for conflict in conflicts {
            XCTAssertEqual(try self.applyArchive(conflict, to: peer).editAttachmentCount, 0)
            XCTAssertThrowsError(try self.applyArchive(conflict, to: peer, confirmed: preview))
        }
        XCTAssertEqual(try self.applyArchive(retry, to: peer, confirmed: preview), preview)
        XCTAssertEqual(try self.applyArchive(retry, to: peer).editAttachmentCount, 0)
    }

    func testSelectedEditFilesFollowDeletionSettingsAndFullExport() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let pdf = Data("%PDF-1.7".utf8)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        for number in Int32(51) ... Int32(54) {
            let id = self.messageId(peer, number)
            let date = self.baseDate + number
            let edit = EditedMessageAttribute(date: date + 30, isHidden: false)
            var settings = AyuSettings.default
            settings.saveDeletedTextArchive = true
            settings.saveDeletedFiles = number == 51 || number == 53
            settings.saveDeletedPhotos = number == 51 || number == 52
            self.fixture.transaction { transaction -> Void in
                transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { _ in PreferencesEntry(settings) }
                let live = self.storedMessage(peerId: peer, id: number, attributes: [edit], customText: "current")
                let _ = transaction.addMessages([live], location: .UpperHistoryBlock)
            }
            let db = try self.androidArchive("""
                INSERT INTO EditedMessage(messageId,date,editDate,text,documentType,mediaPath) VALUES
                    (\(number),\(date),0,NULL,3,'/old/file.pdf'),
                    (\(number),\(date),\(date + 5),'old caption',1,'/old/photo.jpg');
                """)
            let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: account, peerId: peer)
            let picked = try archive.selectingAndroidFiles(names: ["file.pdf", "photo.jpg"]) { _, _, photo in
                return photo ? jpeg : pdf
            }
            let preview = try self.applyArchive(picked, to: peer)
            XCTAssertEqual(preview.editAttachmentCount, 2)
            XCTAssertEqual(try self.applyArchive(picked, to: peer, confirmed: preview), preview)
            self.fixture.transaction { transaction -> Void in
                ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: account)
                transaction.deleteMessages([id], forEachMedia: nil)
                let entries = ayuReadableEditHistory(transaction: transaction, id: id)
                XCTAssertEqual(entries.map(\.text), settings.saveDeletedFiles ? ["", "old caption"] : ["old caption"])
                XCTAssertEqual(entries.first?.file?.bytes, settings.saveDeletedFiles ? pdf : nil)
                XCTAssertEqual(entries.last?.photo?.bytes, settings.saveDeletedPhotos ? jpeg : nil)
            }
        }
        let exported = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer,
                                               full: true, includeEdits: true)
        }).get()
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 3)
        self.fixture.transaction { transaction -> Void in
            _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        }
        let archive = try AyuDeletedMessageArchiveImport(data: exported, accountPeerId: account, peerId: peer)
        let preview = try self.applyArchive(archive, to: peer)
        XCTAssertEqual(preview.addedCount, 4)
        XCTAssertEqual(preview.editCount, 6)
        XCTAssertEqual(preview.editAttachmentCount, 4)
        XCTAssertEqual(try self.applyArchive(archive, to: peer, confirmed: preview), preview)
        self.fixture.transaction { transaction -> Void in
            let entries = ayuReadableEditHistory(transaction: transaction, id: self.messageId(peer, 51))
            XCTAssertEqual(entries.first?.file?.bytes, pdf)
            XCTAssertEqual(entries.last?.photo?.bytes, jpeg)
        }
    }

    func testAndroidLiveEditFilesRecheckSpoilersAccessAndVersionOnOpen() throws {
        let peer = self.seedUserChat(242)
        let id = self.messageId(peer, 45)
        let date = self.baseDate + 45
        let edited = EditedMessageAttribute(date: date + 30, isHidden: false)
        let live = self.storedMessage(peerId: peer, id: 45, attributes: [edited], customText: "same caption")
        let hidden = self.storedMessage(peerId: peer, id: 45, attributes: [edited, MediaSpoilerMessageAttribute()], customText: "same caption")
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([live], location: .UpperHistoryBlock)
        }
        let db = try self.androidArchive("""
            INSERT INTO EditedMessage(messageId,date,editDate,text,documentType,mediaPath) VALUES
                (45,\(date),0,NULL,3,'/old/file.pdf'),
                (45,\(date),\(date + 5),'same caption',1,'/old/photo.jpg'),
                (45,\(date + 1),0,NULL,3,'/old/wrong-date.pdf'),
                (45,\(date),\(date + 31),NULL,3,'/old/too-late.pdf');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        let pdf = Data("%PDF-1.7".utf8)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let selected = try archive.selectingAndroidFiles(names: ["file.pdf", "photo.jpg", "wrong-date.pdf", "too-late.pdf"]) { _, _, photo in
            return photo ? jpeg : pdf
        }
        let preview = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(preview.addedCount, 0)
        XCTAssertEqual(preview.editCount, 2)
        XCTAssertEqual(preview.attachmentCount, 2)
        XCTAssertEqual(preview.androidFileMatches.count, 2)
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(id) { _ in .update(hidden) }
        }
        XCTAssertThrowsError(try self.applyArchive(selected, to: peer, confirmed: preview))
        XCTAssertEqual(try self.applyArchive(selected, to: peer).attachmentCount, 0)
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(id) { _ in .update(live) }
        }
        XCTAssertEqual(try self.applyArchive(selected, to: peer, confirmed: preview), preview)
        XCTAssertEqual(try self.applyArchive(selected, to: peer).editCount, 0)
        self.fixture.transaction { transaction -> Void in
            let versions = ayuReadableEditHistory(transaction: transaction, id: id)
            XCTAssertEqual(versions.map(\.date), [date, date + 5])
            guard let file = versions.first?.file, let photo = versions.last?.photo else { return XCTFail("Missing edit media") }
            XCTAssertEqual(ayuArchivedEditFile(transaction: transaction, id: id, date: date, fileId: file.id)?.bytes, pdf)
            XCTAssertEqual(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date + 5, photoId: photo.id), jpeg)
            XCTAssertNil(ayuArchivedEditFile(transaction: transaction, id: id, date: date + 5, fileId: file.id))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: photo.id))
            transaction.updateMessage(id) { _ in .update(hidden) }
            XCTAssertNil(ayuArchivedEditFile(transaction: transaction, id: id, date: date, fileId: file.id))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date + 5, photoId: photo.id))
            transaction.updateMessage(id) { _ in .update(live) }
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.myCopyProtectionEnabled]) }
            XCTAssertNil(ayuArchivedEditFile(transaction: transaction, id: id, date: date, fileId: file.id))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date + 5, photoId: photo.id))
        }
    }

    func testAndroidEditFilesExcludeAmbiguousNamesAndWrongThreads() throws {
        let peer = self.seedChannel(247, pts: 1, storedMessageId: nil)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(dialogId,fromId,messageId,date,text,topicId,documentType,mediaPath)
                VALUES(-247,555,48,100,'latest',9,3,'/current/same.pdf');
            INSERT INTO EditedMessage(userId,dialogId,fromId,messageId,date,editDate,topicId,documentType,mediaPath) VALUES
                (1000,-247,555,48,100,101,9,3,'/old/same.pdf'),
                (1000,-247,555,48,100,102,9,3,'/old/account.pdf'),
                (1001,-247,555,48,100,102,9,3,'/other/account.pdf'),
                (1000,-247,555,48,100,103,9,3,'/old/chat.pdf'),
                (1000,-248,555,48,100,103,9,3,'/other/chat.pdf'),
                (1000,-247,555,48,100,104,8,3,'/old/thread.pdf'),
                (1000,-247,556,48,100,105,9,3,'/old/author.pdf'),
                (1000,-247,555,48,100,106,9,3,'/old/valid.pdf');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        var opened = Set<Int>()
        let names = ["same.pdf", "account.pdf", "chat.pdf", "thread.pdf", "author.pdf", "valid.pdf"]
        let selected = try archive.selectingAndroidFiles(names: names) { index, _, photo in
            opened.insert(index)
            XCTAssertFalse(photo)
            return Data("%PDF-1.\(index)".utf8)
        }
        XCTAssertTrue(opened.isDisjoint(with: [0, 1, 2]))
        let preview = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(preview.attachmentCount, 1)
        XCTAssertEqual(preview.editCount, 1)
        XCTAssertEqual(preview.androidFileMatches.count, 1)
        XCTAssertEqual(try self.applyArchive(selected, to: peer, confirmed: preview), preview)
        self.fixture.transaction { transaction -> Void in
            let versions = ayuReadableEditHistory(transaction: transaction, id: self.messageId(peer, 48))
            XCTAssertEqual(versions.map(\.date), [106])
            XCTAssertEqual(versions.first?.file?.displayName, "valid.pdf")
        }
    }

    func testAndroidJournalIncludesCommittedRowsAndRejectsAnIncompletePair() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ayu-data")
        let journalURL = directory.appendingPathComponent("ayu-data-wal")
        let original = try self.androidArchive("INSERT INTO DeletedMessage(messageId,date,text) VALUES(20,201,'checkpoint');")
        try original.write(to: url)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath) VALUES(21,202,'journal',3,'/saved/renamed.bin');
            INSERT INTO EditedMessage(messageId,date,text) VALUES(21,202,'initial');
            """, nil, nil, nil), SQLITE_OK)
        // Capture the two files before closing the writer checkpoints the WAL.
        let database = try Data(contentsOf: url)
        let journal = try Data(contentsOf: journalURL)
        let checkpoint = try AyuAndroidMessageArchive.parse(database, accountPeerId: account, peerId: peer)
        XCTAssertEqual(checkpoint.entries.map(\.text), ["checkpoint"])
        let imported = try AyuDeletedMessageArchiveImport(data: database, accountPeerId: account, peerId: peer, writeAheadLog: journal)
        XCTAssertTrue(imported.includesAndroidJournal)
        XCTAssertFalse(imported.isCheckpointOnly)
        let picked = try imported.selectingAndroidFiles(names: ["renamed.bin"]) { _, _, _ in journal }
        XCTAssertTrue(try self.applyArchive(picked, to: peer).androidFileMatches.isEmpty)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                                                 archive: imported, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 2)
        XCTAssertEqual(preview.editCount, 1)
        XCTAssertEqual(self.archive(peer)?.entries, [])
        var corrupted = journal
        corrupted[corrupted.count - 1] ^= 1
        for invalid in [Data(), journal.dropLast(), corrupted, journal + Data([0])] {
            XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: database, accountPeerId: account, peerId: peer, writeAheadLog: invalid))
        }
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: original, accountPeerId: account, peerId: peer, writeAheadLog: journal))
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: database, accountPeerId: StateSyncFixture.userPeerId(1001),
                                                                peerId: peer, writeAheadLog: journal))
        XCTAssertEqual(try Data(contentsOf: url), database)
        XCTAssertEqual(try Data(contentsOf: journalURL), journal)
    }

    func testAndroidEditsRequireSameAccessibleLiveMessageAndApprovedPreview() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let id = self.messageId(peer, 45)
        let current = self.storedMessage(peerId: peer, id: 45, attributes: [EditedMessageAttribute(date: self.baseDate + 60, isHidden: false)])
        let data = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text) VALUES(81,200,'deleted');
            INSERT INTO EditedMessage(messageId,date,text,editDate) VALUES
               (45,\(self.baseDate + 45),'original',0),(45,\(self.baseDate + 45),'later',\(self.baseDate + 52)),
               (45,\(self.baseDate + 45),'later',\(self.baseDate + 52)),(45,200,'wrong date',0),(46,200,'unavailable',0);
            """)
        let imported = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages([current], location: .UpperHistoryBlock)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(preview.editCount, 2)
        XCTAssertEqual(preview.skippedCount, 3)
        let stale = try XCTUnwrap(self.fixture.transaction { transaction in
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            transaction.deleteMessages([id], forEachMedia: nil)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: preview)
        })
        guard case .failure(.previewChanged) = stale else { return XCTFail("Accepted changed edit scope") }
        XCTAssertEqual(self.archive(peer)?.entries, [])
        let applied = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages([current], location: .UpperHistoryBlock)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: preview)
        }).get()
        XCTAssertEqual(applied, preview)
        let repeated = try XCTUnwrap(self.fixture.transaction { transaction in
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id).map(\.text), ["original", "later"])
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
        }).get()
        XCTAssertEqual(repeated.addedCount + repeated.editCount, 0)
    }

    func testAndroidGeneralTopicMatchesRevisionsAndClearInvalidatesTheOpenScreen() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedChannel(247, pts: 1, storedMessageId: nil)
        let id = self.messageId(peer, 48)
        let data = try self.androidArchive("""
            INSERT INTO DeletedMessage(dialogId,fromId,messageId,date,text,topicId) VALUES
                (-247,555,48,100,'https://example.com/path',0),(-247,555,49,101,'other topic',20);
            INSERT INTO EditedMessage(dialogId,fromId,messageId,date,text,topicId,editDate) VALUES
                (-247,555,48,100,'before',1,0),(-247,555,48,100,'middle',0,110),
                (-247,555,48,100,'wrong thread',20,111),(-247,556,48,100,'wrong sender',1,112),
                (-247,555,48,107,'wrong timestamp',0,113),(-247,555,48,100,'too late',0,2147483647),
                (-247,555,48,100,'before',1,0);
            """)
        let parsed = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                                                 archive: parsed, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 2)
        XCTAssertEqual(preview.editCount, 2)
        XCTAssertEqual(preview.skippedCount, 5)
        let observed = self.fixture.observe(ayuObserveEditHistory(postbox: self.fixture.postbox, id: id))
        observed.wait { $0.last == [] }
        let applied = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                                                 archive: parsed, confirmed: preview)
        }).get()
        XCTAssertEqual(applied, preview)
        observed.wait { $0.last?.map(\.text) == ["before", "middle"] }
        let entries = try XCTUnwrap(self.archive(peer)).searchableSnapshots
        let links = ayuArchiveSearchHits(entries: entries, peerId: peer, threadId: 1, authorId: nil, term: "",
                                         types: .webPage, filters: AyuMessageFilters(), broadcast: true)
        XCTAssertEqual(links.map(\.index.id), [id])
        self.fixture.transaction { transaction -> Void in
            _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
        observed.wait { $0.last == [] }
    }

    func testLocalDeletionRetainsOnlyTextAndHonorsSingleAndAllHistoryClears() throws {
        let peer = self.seedUserChat(248)
        self.enableArchive()
        let ids = [self.messageId(peer, 1), self.messageId(peer, 2)]
        let photo = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 248),
                                       representations: [], immediateThumbnailData: Data([1, 2, 3, 0]),
                                       reference: nil, partialReference: nil, flags: [])
        self.fixture.transaction { transaction -> Void in
            let source = ids.map { self.storedMessage(peerId: peer, id: $0.id, media: [photo]) }
            let _ = transaction.addMessages(source, location: .UpperHistoryBlock)
            for id in ids {
                guard let previous = transaction.getMessage(id) else { return XCTFail("Missing test message") }
                let current = self.storedMessage(peerId: peer, id: id.id,
                    attributes: [EditedMessageAttribute(date: self.baseDate + 10, isHidden: false)], customText: "after")
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: current)
                transaction.updateMessage(id) { _ in .update(current) }
                XCTAssertNotNil(ayuReadableEditHistory(transaction: transaction, id: id).first?.photoPreview)
            }
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(peer)?.entries.count, 2)
        self.fixture.transaction { transaction -> Void in
            for id in ids {
                let versions = ayuReadableEditHistory(transaction: transaction, id: id)
                XCTAssertEqual(versions, [AyuEditHistoryEntry(text: "Message \(id.id)", date: self.baseDate + id.id)])
            }
            ayuRemoveEditHistory(transaction: transaction, id: ids[0])
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: ids[0]).isEmpty)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: ids[1]).count, 1)
            ayuRemoveAllEditHistory(transaction: transaction)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: ids[1]).isEmpty)
        }
        XCTAssertEqual(self.archive(peer)?.entries.count, 2)
    }

    func testAndroidDuplicatesDoNotConsumeTheReaderLimit() throws {
        let peer = self.seedUserChat(249)
        let data = try self.androidArchive("""
            INSERT INTO DeletedMessage(dialogId,fromId,messageId,date,text) VALUES(249,249,7,70,'older');
            WITH RECURSIVE i(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM i WHERE x<600)
            INSERT INTO DeletedMessage(dialogId,fromId,messageId,date,text) SELECT 249,249,8,80,'duplicate' FROM i;
            """)
        let parsed = try AyuAndroidMessageArchive.parse(data, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        XCTAssertEqual(parsed.entries.map(\.id.id), [8, 7])
        XCTAssertEqual(parsed.skippedCount, 599)
        XCTAssertTrue(parsed.entries.allSatisfy { $0.threadId == nil })
    }

    func testAndroidRejectsOtherAccountsSchemasViewsAndUnsafeRows() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(242)
        let other = StateSyncFixture.userPeerId(243)
        let data = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text,flags) VALUES
                (1,200,'out',2),(2,200,'ttl',33554432),(3,200,'protected',67108864),(4,200,'restricted',4194304),
                (5,200,printf('%016385d',1),0),(6,200,CAST(x'feff' AS TEXT),0),(7,200,'',0),(2147483648,200,'overflow',0);
            INSERT INTO DeletedMessage(messageId,date,text,fromId) VALUES(8,200,'wrong author',-9223372036854775808);
            """)
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: data, accountPeerId: other, peerId: peer))
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: other))
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: data.dropLast(), accountPeerId: account, peerId: peer))
        for statement in ["PRAGMA user_version=20;", "UPDATE room_master_table SET identity_hash='unknown';",
                          "DROP TABLE EditedMessage; CREATE VIEW EditedMessage AS SELECT * FROM DeletedMessage;"] {
            let invalid = try self.androidArchive("INSERT INTO DeletedMessage(messageId,date,text) VALUES(10,200,'text'); " + statement)
            XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: invalid, accountPeerId: account, peerId: peer))
        }
        let parsed = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: parsed, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 0)
        XCTAssertEqual(preview.skippedCount, 9)
    }

    func testOlderAndroidSchemasCheckTheSeparateOutgoingFlag() throws {
        let peer = self.seedUserChat(242)
        let data = try self.androidArchive("""
            PRAGMA user_version=18;
            UPDATE room_master_table SET identity_hash='af2c50600cb1be642813258bcdd7c943';
            ALTER TABLE EditedMessage ADD COLUMN [out] INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE DeletedMessage ADD COLUMN [out] INTEGER NOT NULL DEFAULT 0;
            INSERT INTO DeletedMessage(messageId,date,text,[out]) VALUES(1,111,'incoming',0),(2,112,'outgoing',1);
            """)
        let parsed = try AyuAndroidMessageArchive.parse(data, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        XCTAssertEqual(parsed.entries.map(\.text), ["incoming"])
    }

    func testDocumentOptInRejectsPartialProtectedAndTimedFiles() throws {
        let peer = self.seedUserChat(218)
        let mediaBox = self.fixture.postbox.mediaBox
        let bytes = Data([37, 80, 68, 70])
        func document(_ id: Int64, size: Int64) -> TelegramMediaFile {
            let resource = CloudDocumentMediaResource(datacenterId: 1, fileId: id, accessHash: 0, size: size, fileReference: nil, fileName: "report.pdf")
            mediaBox.storeResourceData(resource.id, data: bytes, synchronous: true)
            return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/pdf", size: size, attributes: [.FileName(fileName: "report.pdf")], alternativeRepresentations: [])
        }
        let file = document(871, size: 4)
        let partial = document(872, size: 5)
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [file], hasCaption: false),
            self.storedMessage(peerId: peer, id: 2, media: [file], hasCaption: false),
            self.storedMessage(peerId: peer, id: 3, media: [partial], hasCaption: false),
            self.storedMessage(peerId: peer, id: 4, flags: [.Incoming, .CopyProtected], media: [file]),
            self.storedMessage(peerId: peer, id: 5, attributes: [AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)], media: [file]),
            self.storedMessage(peerId: peer, id: 6, attributes: [MediaSpoilerMessageAttribute()], media: [file])
        ]
        let ids = (Int32(1) ... 6).map { self.messageId(peer, $0) }
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [ids[0]], accountPeerId: StateSyncFixture.accountPeerId, mediaBox: mediaBox)
            var settings = AyuSettings.default
            settings.saveDeletedTextArchive = true
            settings.saveDeletedMessages = false
            settings.saveDeletedFiles = true
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            ayuRecordDeletedMessageText(transaction: transaction, ids: Array(ids.dropFirst()), accountPeerId: StateSyncFixture.accountPeerId, mediaBox: mediaBox)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        let entries = try XCTUnwrap(self.archive(peer)).entries
        XCTAssertEqual(entries.map(\.id), [ids[1]])
        XCTAssertEqual(entries.first?.file?.bytes, bytes)
        XCTAssertEqual(entries.first?.file?.fileExtension, "pdf")
        XCTAssertEqual(entries.first?.file?.kind, .document)
        XCTAssertEqual(entries.first?.file?.displayName, "report.pdf")
        XCTAssertEqual(entries.first?.authorId, peer)
        let snapshot = try XCTUnwrap(entries.first)
        XCTAssertEqual(CodableEntry(snapshot)?.get(AyuDeletedMessageArchiveEntry.self), snapshot)
        let byName = ayuArchiveSearchHits(entries: entries, peerId: peer, threadId: nil, authorId: peer,
                                          term: "REPORT", types: .file, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertEqual(byName.map(\.text), ["report.pdf"])
        let byType = ayuArchiveSearchHits(entries: entries, peerId: peer, threadId: nil, authorId: nil,
                                          term: "", types: .file, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertEqual(byType, byName)
        let otherType = ayuArchiveSearchHits(entries: entries, peerId: peer, threadId: nil, authorId: nil,
                                             term: "", types: .music, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertTrue(otherType.isEmpty)
    }

    func testLegacyEntriesDecodeWithoutFileOrMetadata() throws {
        struct LegacyEdit: Encodable {
            let text: String
            let date: Int32
        }
        struct LegacyDeletion: Encodable {
            let id: MessageId
            let text: String
            let deletionDate: Int32
            let messageDate: Int32
        }
        let id = self.messageId(self.seedUserChat(219), 1)
        let edit = LegacyEdit(text: "previous", date: self.baseDate)
        let archived = LegacyDeletion(id: id, text: "deleted", deletionDate: self.baseDate + 10, messageDate: self.baseDate)
        XCTAssertEqual(CodableEntry(edit)?.get(AyuEditHistoryEntry.self), AyuEditHistoryEntry(text: edit.text, date: edit.date))
        let restored = try XCTUnwrap(CodableEntry(archived)?.get(AyuDeletedMessageArchiveEntry.self))
        XCTAssertEqual(restored.id, id)
        XCTAssertNil(restored.metadata)
        XCTAssertNil(restored.authorId)
        XCTAssertFalse(restored.hasAttachment)
        XCTAssertTrue(restored.matchesArchiveQuery("DELETED"))
    }

    func testGoldagram4033HistoryKeySurvivesFirstNewEdit() throws {
        struct LegacyHistory: Codable, Equatable {
            struct Entry: Codable, Equatable {
                let text: String
                let date: Int32
            }
            let entries: [Entry]
        }
        let peer = self.seedUserChat(225)
        let id = self.messageId(peer, 27)
        let date = self.baseDate + 3
        let key = ValueBoxKey(length: 16)
        key.setInt64(0, value: peer.toInt64())
        key.setInt32(8, value: id.namespace)
        key.setInt32(12, value: id.id)
        let oldId = ItemCacheEntryId(collectionId: 100, key: key)
        let first = LegacyHistory.Entry(text: "original", date: date)
        let oldData = try XCTUnwrap(CodableEntry(LegacyHistory(entries: [first])))
        let current = self.storedMessage(peerId: peer, id: 27, attributes: [EditedMessageAttribute(date: date + 30, isHidden: false)])
        let replacement = self.storedMessage(peerId: peer, id: 27, attributes: [EditedMessageAttribute(date: date + 40, isHidden: false)], hasCaption: false)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([current], location: .UpperHistoryBlock)
            transaction.putItemCacheEntry(id: oldId, entry: oldData)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id), [AyuEditHistoryEntry(text: first.text, date: first.date)])
            guard let previous = transaction.getMessage(id) else { return XCTFail("Missing message") }
            ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: replacement)
            transaction.updateMessage(id) { _ in .update(replacement) }
        }
        // The key is identical in each account. Only the owning Postbox may
        // supply the history, even if a second account clears its collection.
        let other = try StateSyncFixture(name: "archive-history-other")
        self.addTeardownBlock { let _ = other.close() }
        other.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "U225")])
        other.seedChat(peerId: peer)
        let otherFirst = LegacyHistory.Entry(text: "other account", date: date)
        let otherData = try XCTUnwrap(CodableEntry(LegacyHistory(entries: [otherFirst])))
        other.transaction { transaction -> Void in
            let _ = transaction.addMessages([current], location: .UpperHistoryBlock)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            transaction.putItemCacheEntry(id: oldId, entry: otherData)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id).map(\.text), [otherFirst.text])
            transaction.clearItemCacheCollection(collectionId: Namespaces.CachedItemCollection.ayuEditHistory)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
        self.fixture.transaction { transaction -> Void in
            let expected = [first, LegacyHistory.Entry(text: current.text, date: date + 30)]
            let oldReader = transaction.retrieveItemCacheEntry(id: oldId)?.get(LegacyHistory.self)
            XCTAssertEqual(oldReader?.entries, expected)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id), expected.map { AyuEditHistoryEntry(text: $0.text, date: $0.date) })
            let marker = AyuDeletedMessageAttribute(date: date + 50)
            let edited = EditedMessageAttribute(date: date + 40, isHidden: false)
            let retained = self.storedMessage(peerId: peer, id: 27, attributes: [edited, marker], hasCaption: false)
            transaction.updateMessage(id) { _ in .update(retained) }
            guard let marked = transaction.getMessage(id) else { return XCTFail("Missing retained message") }
            XCTAssertTrue(EngineMessage(marked).ayuCanReadEditHistory)
            XCTAssertFalse(EngineMessage(marked).ayuCanShowEditMedia)
            let newer = self.storedMessage(peerId: peer, id: 27, attributes: [EditedMessageAttribute(date: date + 60, isHidden: false)])
            ayuRecordEdit(transaction: transaction, previousMessage: marked, updatedMessage: newer)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id).map(\.text), expected.map(\.text))
            let protected = self.storedMessage(peerId: peer, id: 27, flags: [.Incoming, .CopyProtected], attributes: [edited, marker])
            transaction.updateMessage(id) { _ in .update(protected) }
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            let timed = self.storedMessage(peerId: peer, id: 27, attributes: [edited, marker, AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)])
            transaction.updateMessage(id) { _ in .update(timed) }
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            transaction.deleteMessages([id], forEachMedia: nil)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
    }

    func testOpenEditHistoryUpdatesOnNewEntrySingleClearAndRangeClear() {
        let peer = self.seedUserChat(233)
        let id = self.messageId(peer, 1)
        let current = self.storedMessage(peerId: peer, id: 1)
        let replacement = self.storedMessage(peerId: peer, id: 1, hasCaption: false)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([current], location: .UpperHistoryBlock)
        }
        let observed = self.fixture.observe(ayuObserveEditHistory(postbox: self.fixture.postbox, id: id))
        observed.wait { $0.last == [] }
        for clearAll in [false, true] {
            // Deliberately leave the message and peer untouched, so that a
            // successful refresh must come from the cache notification.
            self.fixture.transaction { transaction -> Void in
                guard let previous = transaction.getMessage(id) else { return XCTFail("Missing message") }
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: replacement)
            }
            observed.wait { $0.last?.map(\.text) == [current.text] }
            self.fixture.transaction { transaction -> Void in
                if clearAll {
                    ayuRemoveAllEditHistory(transaction: transaction)
                } else {
                    ayuRemoveEditHistory(transaction: transaction, id: id)
                }
            }
            observed.wait { $0.last == [] }
        }
        XCTAssertEqual(observed.values.map { $0.count }, [0, 1, 0, 1, 0])
    }

    func testSkippedAttachmentPreservesSpaceForSmallerEntriesAndKeepsCaptions() throws {
        let peer = self.seedUserChat(220)
        func snapshot(_ id: Int32, text: String, size: Int) -> AyuDeletedMessageArchiveEntry {
            return AyuDeletedMessageArchiveEntry(id: self.messageId(peer, id), text: text, deletionDate: self.baseDate + 10,
                                                 messageDate: self.baseDate + id, photoData: Data(count: size), threadId: 4, authorId: peer)
        }
        var remaining = 8
        let large = snapshot(3, text: "caption", size: 11)
        let caption = try XCTUnwrap(large.retainingAttachments(remaining: &remaining))
        XCTAssertEqual(caption.text, "caption")
        XCTAssertEqual(caption.threadId, 4)
        XCTAssertEqual(caption.authorId, peer)
        XCTAssertFalse(caption.hasAttachment)
        XCTAssertNil(snapshot(2, text: "", size: 9).retainingAttachments(remaining: &remaining))
        XCTAssertEqual(remaining, 8)
        let small = snapshot(1, text: "", size: 8)
        XCTAssertEqual(small.retainingAttachments(remaining: &remaining), small)
        XCTAssertEqual(remaining, 0)
    }

    func testArchiveSenderFiltersApplyToAlbumsForwardsAndInlineBotsButStayLocal() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(271)
        let hidden = self.seedUserChat(272)
        let forward = StoreMessageForwardInfo(authorId: hidden, sourceId: nil, sourceMessageId: nil, date: self.baseDate,
                                              authorSignature: nil, psaType: nil, flags: [])
        let messages = [
            self.storedMessage(peerId: peer, id: 1, groupingKey: 91, forwardInfo: forward),
            self.storedMessage(peerId: peer, id: 2, groupingKey: 91),
            self.storedMessage(peerId: peer, id: 3, attributes: [InlineBotMessageAttribute(peerId: hidden, title: nil)]),
            self.storedMessage(peerId: peer, id: 4)
        ]
        let ids = (Int32(1) ... 4).map { self.messageId(peer, $0) }
        self.enableArchive()
        let data = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: account)
            transaction.deleteMessages(ids, forEachMedia: nil)
            return ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer, full: true)
        }).get()
        let entries = try XCTUnwrap(self.archive(peer)).searchableSnapshots
        XCTAssertEqual(entries.map(\.id), ids)
        XCTAssertEqual(entries.first?.metadata?.forwardedAuthorId, hidden.toInt64())
        XCTAssertEqual(entries.first(where: { $0.id == ids[2] })?.metadata?.inlineBotId, hidden.toInt64())
        let json = String(decoding: data, as: UTF8.self)
        for key in ["forwardedAuthorId", "inlineBotId", "authorIsBot"] {
            XCTAssertFalse(json.contains(key))
        }
        _ = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let group = StateSyncFixture.channelPeerId(273)
        let authored = AyuDeletedMessageArchiveEntry(id: self.messageId(group, 1), text: "Message", deletionDate: self.baseDate + 3,
                                                     messageDate: self.baseDate, authorId: hidden)
        func search(_ rows: [AyuDeletedMessageArchiveEntry], _ chat: PeerId, enabled: Bool = true) -> [MessageId] {
            let filters = AyuMessageFilters(enabled: enabled, hiddenSenderIds: [hidden.toInt64(), peer.toInt64()])
            return ayuArchiveSearchHits(entries: rows, peerId: chat, threadId: nil, authorId: nil, term: "Message", types: nil,
                                        filters: filters, broadcast: false).map { $0.index.id }
        }
        XCTAssertEqual(search(entries, peer), [ids[3]])
        XCTAssertEqual(search(entries, peer, enabled: false), ids)
        XCTAssertEqual(search([authored], group), [])
        XCTAssertEqual(search([authored], group, enabled: false), [authored.id])
    }

    func testSearchAppliesAlbumFiltersBeforeTextAndUsesTopicAndAuthor() throws {
        let peer = self.seedChannel(321, pts: 1, storedMessageId: nil)
        let other = self.seedUserChat(221)
        let photo = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 905),
                                       representations: [], immediateThumbnailData: Data([1, 3, 2, 0]), reference: nil, partialReference: nil, flags: [])
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [photo], groupingKey: 12),
            self.storedMessage(peerId: peer, id: 2, media: [photo], groupingKey: 12, threadId: 1),
            self.storedMessage(peerId: peer, id: 3, media: [photo], groupingKey: 12, threadId: 15)
        ]
        let ids = (Int32(1) ... 3).map { self.messageId(peer, $0) }
        self.enableArchive(photoPreviews: true)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        let entries = try XCTUnwrap(self.archive(peer)).searchableSnapshots
        XCTAssertEqual(entries.map(\.threadId), [1, 1, 15])
        func find(_ term: String, thread: Int64? = nil, author: PeerId? = nil, types: MessageTags? = nil, blocked: String? = nil) -> [MessageId] {
            var filters = AyuMessageFilters()
            if let blocked { filters.rules = [AyuMessageFilterRule(text: blocked)] }
            return ayuArchiveSearchHits(entries: entries, peerId: peer, threadId: thread, authorId: author, term: term,
                                       types: types, filters: filters, broadcast: true).map { $0.index.id }
        }
        XCTAssertEqual(find(""), [])
        XCTAssertEqual(find("", author: peer), ids)
        XCTAssertEqual(find("", author: other), [])
        XCTAssertEqual(find("", thread: 1, types: .photoOrVideo), Array(ids.prefix(2)))
        XCTAssertEqual(find("Message 1", blocked: "Message 2"), [])
        XCTAssertEqual(find("Message", blocked: "Message 2"), [ids[2]])
        XCTAssertEqual(find("Message", blocked: "<type>1</type>"), [])
        XCTAssertEqual(find("Message", thread: 15), [ids[2]])
    }

    func testOpenArchiveSearchUpdatesBlockedAuthorsWithoutReloading() {
        let group = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(318))
        let author = self.seedUserChat(228)
        let other = self.seedUserChat(229)
        let authors: [PeerId?] = [author, other, nil, author, group]
        let entries = authors.enumerated().map { index, id in
            AyuDeletedMessageArchiveEntry(id: self.messageId(group, Int32(index + 1)), text: "hit", deletionDate: self.baseDate + 30,
                                          messageDate: self.baseDate + Int32(index), authorId: id)
        }
        let hits = ayuArchiveSearchHits(entries: entries, peerId: group, threadId: nil, authorId: nil, term: "hit",
                                        types: nil, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertEqual(hits.count, 5)
        let visible = self.fixture.observe(ayuVisibleArchiveSearchHits(postbox: self.fixture.postbox, hits: hits, entries: entries, hideBlockedGroupAuthors: true))
        // A legacy row without an author must follow the same group policy as in chat.
        visible.wait { $0.last?.map { $0.index.id.id } == [1, 2, 4, 5] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [author]) { _, _ in CachedUserData().withUpdatedIsBlocked(true) }
        }
        visible.wait { $0.last?.map { $0.index.id.id } == [2, 5] }
        let disabled = ayuVisibleArchiveSearchHits(postbox: self.fixture.postbox, hits: hits, entries: entries, hideBlockedGroupAuthors: false)
        XCTAssertEqual(self.fixture.wait(disabled), hits)
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [author]) { _, _ in CachedUserData().withUpdatedIsBlocked(false) }
        }
        visible.wait { $0.last?.map { $0.index.id.id } == [1, 2, 4, 5] }
    }

    func testVideoAndPhotoEditSnapshotsRecheckAccessAndCurrentMessage() throws {
        let peer = self.seedUserChat(222)
        let mediaBox = self.fixture.postbox.mediaBox
        let data = Data([11, 22, 33, 44])
        let resource = CloudDocumentMediaResource(datacenterId: 1, fileId: 906, accessHash: 0, size: 4, fileReference: nil, fileName: "sample.mp4")
        mediaBox.storeResourceData(resource.id, data: data, synchronous: true)
        let video = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 906), partialReference: nil, resource: resource,
                                      previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: 4,
                                      attributes: [.Video(duration: 1, size: PixelDimensions(width: 32, height: 32), flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)],
                                      alternativeRepresentations: [])
        let thumbnail = Data([1, 3, 2, 0])
        let photo = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 907),
                                       representations: [], immediateThumbnailData: thumbnail, reference: nil, partialReference: nil, flags: [])
        let id = self.messageId(peer, 1)
        let date = self.baseDate + 1
        let first = self.storedMessage(peerId: peer, id: 1, media: [video], hasCaption: false)
        let second = self.storedMessage(peerId: peer, id: 1, attributes: [EditedMessageAttribute(date: date + 10, isHidden: false)], media: [photo], hasCaption: false)
        let third = self.storedMessage(peerId: peer, id: 1, attributes: [EditedMessageAttribute(date: date + 20, isHidden: false)], media: [video], hasCaption: false)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([first], location: .UpperHistoryBlock)
            guard let previous = transaction.getMessage(id) else { return XCTFail("Missing original") }
            ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: second, mediaBox: mediaBox)
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id), [])
            var settings = AyuSettings.default
            settings.saveEditHistory = true
            settings.saveEditVideos = true
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            for _ in 0 ..< 2 {
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: second, mediaBox: mediaBox)
            }
            transaction.updateMessage(id) { _ in .update(second) }
            guard let edited = transaction.getMessage(id) else { return XCTFail("Missing edit") }
            ayuRecordEdit(transaction: transaction, previousMessage: edited, updatedMessage: third, mediaBox: mediaBox)
            transaction.updateMessage(id) { _ in .update(third) }
            let history = ayuReadableEditHistory(transaction: transaction, id: id)
            XCTAssertEqual(history.map(\.date), [date, date + 10])
            XCTAssertEqual(history.first?.video?.kind, .video)
            XCTAssertEqual(history.last?.photoPreview?.thumbnail, thumbnail)
            let originalPhoto = AyuArchivedEditPhoto(id: 907, bytes: data)
            let oldPhoto = AyuEditHistoryEntry(text: "old caption", date: date - 1, photo: originalPhoto)
            let newPhoto = AyuEditHistoryEntry(text: "", date: date + 30, photo: originalPhoto)
            let combined = [oldPhoto] + history + [newPhoto]
            let retained = ayuRetainingEditMedia(combined, budget: data.count * 2)
            XCTAssertEqual(retained.map(\.date), [date - 1, date, date + 10, date + 30])
            XCTAssertEqual(retained.first?.text, "old caption")
            XCTAssertNil(retained.first?.photo)
            XCTAssertEqual(retained.first(where: { $0.date == date })?.video?.bytes, data)
            XCTAssertEqual(retained.last?.photo, originalPhoto)
            let limited = ayuRetainingEditMedia(combined, budget: data.count)
            XCTAssertEqual(limited.map(\.date), [date - 1, date + 10, date + 30])
            XCTAssertEqual(limited.first?.text, "old caption")
            XCTAssertEqual(limited.last?.photo, originalPhoto)
            XCTAssertEqual(ayuArchivedEditVideo(transaction: transaction, id: id, date: date, fileId: 906)?.bytes, data)
            XCTAssertNil(ayuArchivedEditVideo(transaction: transaction, id: id, date: date, fileId: 907))
            XCTAssertNil(ayuArchivedEditVideo(transaction: transaction, id: id, date: date + 10, fileId: 906))
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.myCopyProtectionEnabled]) }
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            XCTAssertNil(ayuArchivedEditVideo(transaction: transaction, id: id, date: date, fileId: 906))
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData() }
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id), history)
            transaction.deleteMessages([id], forEachMedia: nil)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
    }

    func testReplacedPhotoWithoutThumbnailRequiresOptInAndStillReadableMessage() throws {
        let peer = self.seedUserChat(223)
        let mediaBox = self.fixture.postbox.mediaBox
        let bytes = Data([91, 2, 3, 4])
        let photo = self.cloudPhoto(id: 908, bytes: bytes, declaredSize: 4)
        let replacement = self.cloudPhoto(id: 909, bytes: nil)
        let date = self.baseDate + 1
        let id = self.messageId(peer, 1)
        let original = self.storedMessage(peerId: peer, id: 1, media: [photo], hasCaption: false)
        let edit = self.storedMessage(peerId: peer, id: 1, attributes: [EditedMessageAttribute(date: date + 1, isHidden: false)], media: [replacement], hasCaption: false)
        let restricted = [
            self.storedMessage(peerId: peer, id: 1, flags: [.Incoming, .CopyProtected], media: [replacement], hasCaption: false),
            self.storedMessage(peerId: peer, id: 1, attributes: [AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)], media: [replacement], hasCaption: false),
            self.storedMessage(peerId: peer, id: 1, attributes: [MediaSpoilerMessageAttribute()], media: [replacement], hasCaption: false),
            self.storedMessage(peerId: peer, id: 1, media: [TelegramMediaExpiredContent(data: .image)], hasCaption: false),
            self.storedMessage(peerId: peer, id: 1, media: [TelegramMediaPaidContent(amount: 1, extendedMedia: [])], hasCaption: false)
        ]
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([original], location: .UpperHistoryBlock)
            guard let previous = transaction.getMessage(id) else { return XCTFail("Missing photo") }
            ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edit, mediaBox: mediaBox)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            var settings = AyuSettings.default
            settings.saveEditHistory = true
            settings.saveEditPhotos = true
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            for invalid in restricted {
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: invalid, mediaBox: mediaBox)
            }
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            for _ in 0 ..< 2 {
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edit, mediaBox: mediaBox)
            }
            transaction.updateMessage(id) { _ in .update(edit) }
        }
        self.fixture.transaction { transaction -> Void in
            let entries = ayuReadableEditHistory(transaction: transaction, id: id)
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries.first?.photo?.bytes, bytes)
            XCTAssertNil(entries.first?.photoPreview)
            XCTAssertEqual(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: 908), bytes)
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date + 1, photoId: 908))
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: 909))
            for invalid in restricted {
                transaction.updateMessage(id) { _ in .update(invalid) }
                XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: 908))
            }
            transaction.updateMessage(id) { _ in .update(edit) }
            XCTAssertEqual(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: 908), bytes)
            transaction.deleteMessages([id], forEachMedia: nil)
            XCTAssertNil(ayuArchivedEditPhotoData(transaction: transaction, id: id, date: date, photoId: 908))
        }
    }

    func testEditPhotoSkipsIncompleteLocalFilesAndUnchangedImage() {
        let peer = self.seedUserChat(224)
        let mediaBox = self.fixture.postbox.mediaBox
        let bytes = Data([5, 6, 7])
        let complete = self.cloudPhoto(id: 910, bytes: bytes, declaredSize: 3)
        let missing = self.cloudPhoto(id: 911, bytes: nil)
        let partial = self.cloudPhoto(id: 912, bytes: bytes, declaredSize: 4)
        let inputs = [complete, missing, partial]
        let rows = inputs.enumerated().map { index, photo in
            self.storedMessage(peerId: peer, id: Int32(index + 1), media: [photo], hasCaption: false)
        }
        self.fixture.transaction { transaction -> Void in
            var settings = AyuSettings.default
            settings.saveEditHistory = true
            settings.saveEditPhotos = true
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
            for n in Int32(1) ... 3 {
                let id = self.messageId(peer, n)
                guard let previous = transaction.getMessage(id) else { return XCTFail("Missing photo") }
                let edit = self.storedMessage(peerId: peer, id: n, media: [complete], hasCaption: true)
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edit, mediaBox: mediaBox)
                transaction.updateMessage(id) { _ in .update(edit) }
                let entries = ayuReadableEditHistory(transaction: transaction, id: id)
                XCTAssertEqual(entries.count, 1)
                XCTAssertNil(entries.first?.photo)
            }
        }
    }

    private func enableArchive(inChannels: Bool = true, photoPreviews: Bool = false, photos: Bool = false) {
        var settings = AyuSettings.default
        settings.saveDeletedTextArchive = true
        settings.saveDeletedMessages = false
        settings.saveDeletedInChannels = inChannels
        settings.saveDeletedPhotoPreviews = photoPreviews
        settings.saveDeletedPhotos = photos
        let entry = PreferencesEntry(settings)
        self.fixture.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { _ in entry }
        }
    }

    private func archive(_ peerId: PeerId, earlierThan anchor: MessageIndex? = nil) -> AyuDeletedMessageArchivePage? {
        return self.fixture.transaction { transaction in
            return ayuDeletedMessageArchivePage(transaction: transaction, peerId: peerId, earlierThan: anchor, mediaBox: self.fixture.postbox.mediaBox)
        }
    }

    private func storedMessage(peerId: PeerId, id: Int32, flags: StoreMessageFlags = [.Incoming], attributes: [MessageAttribute] = [], media: [Media] = [], hasCaption: Bool = true, groupingKey: Int64? = nil, threadId: Int64? = nil, customText: String? = nil, forwardInfo: StoreMessageForwardInfo? = nil) -> StoreMessage {
        return StoreMessage(
            id: self.messageId(peerId, id), customStableId: nil, globallyUniqueId: nil, groupingKey: groupingKey, threadId: threadId,
            timestamp: self.baseDate + id, flags: flags, tags: [], globalTags: [], localTags: [], forwardInfo: forwardInfo,
            authorId: flags.contains(.Incoming) ? peerId : StateSyncFixture.accountPeerId,
            text: customText ?? (hasCaption ? "Message \(id)" : ""), attributes: attributes, media: media
        )
    }

    func testPhotoPreviewIsOptInAndExportStaysTextOnly() throws {
        let peer = self.seedUserChat(211)
        let thumbnail = Data([1, 2, 2, 0])
        let photo = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 211), representations: [], immediateThumbnailData: thumbnail, reference: nil, partialReference: nil, flags: [])
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [photo]),
            self.storedMessage(peerId: peer, id: 2, media: [photo], hasCaption: false),
            self.storedMessage(peerId: peer, id: 3, attributes: [MediaSpoilerMessageAttribute()], media: [photo]),
            self.storedMessage(peerId: peer, id: 4, media: [photo])
        ]
        let ids = (Int32(1) ... 4).map { self.messageId(peer, $0) }
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [ids[0]], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([ids[0]], forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(peer)?.entries, [])

        self.enableArchive(photoPreviews: true)
        self.fixture.transaction { transaction -> Void in
            ayuRecordDeletedMessageText(transaction: transaction, ids: Array(ids.dropFirst()), accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(Array(ids.dropFirst()), forEachMedia: nil)
        }
        let entries = try XCTUnwrap(self.archive(peer)).entries
        XCTAssertEqual(entries.map(\.id), [ids[3], ids[1]])
        XCTAssertEqual(entries.map { $0.photoPreview?.thumbnail }, [thumbnail, thumbnail])
        XCTAssertEqual(entries.map(\.photoData), [nil, nil])
        let result = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        })
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: result.get()) as? [String: Any])
        let records = try XCTUnwrap(document["records"] as? [[String: Any]])
        XCTAssertEqual(records.compactMap { $0["text"] as? String }, ["Message 4"])
        XCTAssertNil(records.first?["photoPreview"])
    }

    private func cloudPhoto(id: Int64, bytes: Data?, declaredSize: Int64? = nil, live: Bool = false) -> TelegramMediaImage {
        let resource = CloudPhotoSizeMediaResource(datacenterId: 1, photoId: id, accessHash: 0, sizeSpec: "x", size: declaredSize, fileReference: nil)
        if let bytes {
            self.fixture.postbox.mediaBox.storeResourceData(resource.id, data: bytes, synchronous: true)
        }
        let representation = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 640, height: 480), resource: resource, progressiveSizes: [], immediateThumbnailData: nil)
        return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: id), representations: [representation], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: live ? [.isLivePhoto] : [])
    }

    func testArchiveDownloadRequiresFreshIncomingEligibleAndMissingPhoto() throws {
        let peer = self.seedUserChat(281)
        let account = StateSyncFixture.accountPeerId
        let box = self.fixture.postbox.mediaBox
        let photo = self.cloudPhoto(id: 281, bytes: nil, declaredSize: 1024 * 1024)
        let tooLarge = self.cloudPhoto(id: 282, bytes: nil, declaredSize: 1024 * 1024 + 1)
        let cached = self.cloudPhoto(id: 283, bytes: Data([2, 4]), declaredSize: 2)
        let unknown = self.cloudPhoto(id: 284, bytes: nil)
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [photo], hasCaption: false),
            self.storedMessage(peerId: peer, id: 2, media: [tooLarge]),
            self.storedMessage(peerId: peer, id: 3, media: [cached]),
            self.storedMessage(peerId: peer, id: 4, media: [unknown]),
            self.storedMessage(peerId: peer, id: 5, flags: [], media: [photo]),
            self.storedMessage(peerId: peer, id: 6, flags: [.Incoming, .CopyProtected], media: [photo]),
            self.storedMessage(peerId: peer, id: 7, attributes: [MediaSpoilerMessageAttribute()], media: [photo]),
            self.storedMessage(peerId: peer, id: 8, attributes: [AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)], media: [photo])
        ]
        let now = TimeInterval(self.baseDate)
        var settings = AyuSettings.default
        settings.saveDeletedTextArchive = true
        settings.saveDeletedPhotos = true
        settings.archiveDownloadWiFiMB = 1
        let policy = try XCTUnwrap(AyuArchiveDownloadPolicy(settings: settings, network: .wifi, foreground: true))
        let entry = PreferencesEntry(settings)
        let ids = (Int32(1) ... 8).map { self.messageId(peer, $0) }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { _ in entry }
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            func request(_ id: MessageId, activation: TimeInterval = 0, age: TimeInterval = 8) -> Int64? {
                return policy.request(transaction: transaction, mediaBox: box, accountPeerId: account,
                                      id: id, activated: now + activation, now: now + age)?.bytes
            }
            XCTAssertEqual(request(ids[0]), 1024 * 1024)
            for id in ids.dropFirst() { XCTAssertNil(request(id)) }
            XCTAssertNil(request(ids[0], activation: 2))
            XCTAssertNil(request(ids[0], age: 32))
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { _ in nil }
            XCTAssertNil(request(ids[0]))
        }
    }

    func testArchiveDownloadLimitsAndRollingBudget() throws {
        var settings = AyuSettings.default
        settings.saveEditHistory = true
        settings.saveEditPhotos = true
        func limit(_ network: NetworkType, active: Bool = true) -> Int64? {
            return AyuArchiveDownloadPolicy(settings: settings, network: network, foreground: active)?.byteLimit
        }
        XCTAssertNil(limit(.wifi))
        settings.archiveDownloadWiFiMB = 12
        XCTAssertNil(limit(.none))
        XCTAssertNil(limit(.wifi, active: false))
        XCTAssertEqual(limit(.wifi), 12 * 1024 * 1024)
        #if os(iOS)
        XCTAssertNil(limit(.cellular(.lte)))
        settings.archiveDownloadCellularMB = 4
        XCTAssertEqual(limit(.cellular(.lte)), 4 * 1024 * 1024)
        XCTAssertEqual(limit(.wifi), 12 * 1024 * 1024)
        #endif
        settings.saveDeletedMedia = false
        XCTAssertNil(limit(.wifi))
        settings.archiveDownloadWiFiMB = -1
        settings.archiveDownloadCellularMB = Int32.max
        let restored = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(restored.archiveDownloadWiFiMB, 0)
        XCTAssertEqual(restored.archiveDownloadCellularMB, 0)

        let budget = AyuArchiveDownloadBudget()
        func reserve(_ id: Int, _ size: Int64, _ time: TimeInterval) -> Bool {
            return budget.reserve(id: MediaResourceId(String(id)), bytes: size, now: time)
        }
        let maxFile = Int64(12 * 1024 * 1024)
        XCTAssertFalse(reserve(0, 0, 0))
        XCTAssertFalse(reserve(0, maxFile + 1, 0))
        XCTAssertTrue(reserve(1, maxFile, 0))
        XCTAssertFalse(reserve(1, 1, 1))
        XCTAssertTrue(reserve(2, maxFile, 1))
        XCTAssertFalse(reserve(3, 1, 59.9))
        XCTAssertTrue(reserve(1, 1, 60))
        for id in 3 ... 8 { XCTAssertTrue(reserve(id, 1, 60)) }
        XCTAssertFalse(reserve(9, 1, 60))
        XCTAssertTrue(reserve(9, 1, 61))
    }

    func testStoredPhotoIsOptInAvailableBeyondFirstPageAndRechecksAccess() throws {
        let peer = self.seedUserChat(212)
        let otherPeer = self.seedUserChat(213)
        let account = StateSyncFixture.accountPeerId
        let mediaBox = self.fixture.postbox.mediaBox
        let bytes = Data([1, 2, 3, 4])
        let photo = self.cloudPhoto(id: 212, bytes: bytes, declaredSize: Int64(bytes.count))
        let livePhoto = self.cloudPhoto(id: 213, bytes: bytes, live: true)
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [photo]),
            self.storedMessage(peerId: peer, id: 2, media: [photo], hasCaption: false),
            self.storedMessage(peerId: peer, id: 3, media: [photo]),
            self.storedMessage(peerId: peer, id: 4, attributes: [MediaSpoilerMessageAttribute()], media: [photo]),
            self.storedMessage(peerId: peer, id: 5, flags: [.Incoming, .CopyProtected], media: [photo]),
            self.storedMessage(peerId: peer, id: 6, attributes: [AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)], media: [photo]),
            self.storedMessage(peerId: peer, id: 7, media: [livePhoto])
        ]
        let ids = (Int32(1) ... 7).map { self.messageId(peer, $0) }
        let newer = (Int32(8) ... 208).map { self.storedMessage(peerId: peer, id: $0) }
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages + newer, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [ids[0]], accountPeerId: account, mediaBox: mediaBox)
            transaction.deleteMessages([ids[0]], forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(peer)?.searchableSnapshots, [])

        self.enableArchive(photos: true)
        self.fixture.transaction { transaction -> Void in
            ayuRecordDeletedMessageText(transaction: transaction, ids: Array(ids.dropFirst()), accountPeerId: account, mediaBox: mediaBox)
            transaction.deleteMessages(Array(ids.dropFirst()), forEachMedia: nil)
        }
        let first = try XCTUnwrap(self.archive(peer))
        XCTAssertTrue(first.entries.isEmpty)
        XCTAssertEqual(first.searchableSnapshots.map(\.id), [ids[1], ids[2]])
        let anchor = try XCTUnwrap(first.nextAnchor)
        XCTAssertEqual(self.archive(peer, earlierThan: anchor)?.entries.map(\.id), [ids[2], ids[1]])
        let exported = try XCTUnwrap(self.fixture.transaction { transaction in
            return ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer)
        }).get()
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        let records = try XCTUnwrap(document["records"] as? [[String: Any]])
        XCTAssertEqual(records.compactMap { $0["text"] as? String }, ["Message 3"])
        XCTAssertNil(records.first?["photoData"])

        self.fixture.transaction { transaction -> Void in
            XCTAssertEqual(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[1]), bytes)
            XCTAssertEqual(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[2]), bytes)
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: otherPeer, id: ids[2]))
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in
                return CachedUserData().withUpdatedFlags([.copyProtectionEnabled])
            }
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[2]))
            let restricted = ayuDeletedMessageArchivePage(transaction: transaction, peerId: peer, earlierThan: nil)
            XCTAssertFalse(restricted.isReadable)
            XCTAssertTrue(restricted.hasLocalSnapshots)
            XCTAssertTrue(restricted.entries.isEmpty)
            XCTAssertTrue(restricted.searchableSnapshots.isEmpty)
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in
                return CachedUserData()
            }
            XCTAssertEqual(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[2]), bytes)
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[2]))
        }
    }

    func testPhotoNeedsACompleteMatchingCloudResourceButRetainsAvailableCaptions() throws {
        let peer = self.seedUserChat(214)
        let mediaBox = self.fixture.postbox.mediaBox
        let bytes = Data([1, 2, 3])
        let valid = self.cloudPhoto(id: 214, bytes: bytes)
        let missing = self.cloudPhoto(id: 215, bytes: nil)
        let truncated = self.cloudPhoto(id: 216, bytes: bytes, declaredSize: 4)
        let unrelated = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 217), representations: valid.representations, immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        let messages = [
            self.storedMessage(peerId: peer, id: 1, media: [valid]),
            self.storedMessage(peerId: peer, id: 2, media: [missing]),
            self.storedMessage(peerId: peer, id: 3, media: [truncated]),
            self.storedMessage(peerId: peer, id: 4, media: [unrelated]),
            self.storedMessage(peerId: peer, id: 5, media: [valid], groupingKey: 10),
            self.storedMessage(peerId: peer, id: 6, media: [valid], groupingKey: 10),
            self.storedMessage(peerId: peer, id: 7, flags: [], media: [valid]),
            self.storedMessage(peerId: peer, id: 8, media: [missing], hasCaption: false),
            self.storedMessage(peerId: peer, id: 9, attributes: [MediaSpoilerMessageAttribute()], media: [missing])
        ]
        let ids = (Int32(1) ... 9).map { self.messageId(peer, $0) }
        self.enableArchive(photos: true)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: StateSyncFixture.accountPeerId, mediaBox: mediaBox)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        let page = try XCTUnwrap(self.archive(peer))
        let attachments = page.entries.filter(\.hasAttachment)
        XCTAssertEqual(Set(attachments.map(\.id)), Set([ids[0], ids[4], ids[5]]))
        XCTAssertTrue(attachments.allSatisfy { $0.photoData == bytes })
        let captions = page.entries.filter { !$0.hasAttachment }
        XCTAssertEqual(captions.map(\.text), ["Message 4", "Message 3", "Message 2"])
        XCTAssertTrue(captions.allSatisfy { $0.photoData == nil && $0.photoPreview == nil })
        XCTAssertEqual(page.entries.first?.photoData, bytes)
    }

    func testGlobalDeletionArchivesOnlyOrdinaryIncomingTextAndStillRemovesEveryMessage() {
        let peer = self.seedUserChat(200)
        let messages = [
            self.storedMessage(peerId: peer, id: 10),
            self.storedMessage(peerId: peer, id: 11, flags: []),
            self.storedMessage(peerId: peer, id: 12, flags: [.Incoming, .CopyProtected]),
            self.storedMessage(peerId: peer, id: 13, attributes: [AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)])
        ]
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
        }
        self.enableArchive()
        self.launchIdle()
        self.server.push(StateSyncApi.updates([
            .updateDeleteMessages(.init(messages: [10, 11, 12, 13], pts: 104, ptsCount: 4))
        ], date: self.baseDate + 15, seq: 0))
        self.drainOperationQueue()

        XCTAssertEqual(self.fixture.accountState()?.state?.pts, 104)
        for id in 10 ... 13 {
            XCTAssertNil(self.fixture.message(self.messageId(peer, Int32(id))))
        }
        let entries = self.archive(peer)?.entries
        XCTAssertEqual(entries?.map(\.text), ["Message 10"])
        XCTAssertEqual(entries?.first?.id, self.messageId(peer, 10))
        XCTAssertNotNil(entries?.first?.deletionDate)
    }

    func testDefaultDoesNotArchiveAndChannelPreferenceControlsLaterDeletions() {
        let channel = self.seedChannel(304, pts: 50, storedMessageId: nil)
        for id: Int32 in 10 ... 12 {
            self.fixture.storeMessage(peerId: channel, id: id, timestamp: self.baseDate + id, authorId: nil, text: "Post \(id)")
        }
        self.launchIdle()
        for id: Int32 in 10 ... 12 {
            if id > 10 {
                self.enableArchive(inChannels: id == 12)
            }
            self.server.push(StateSyncApi.updates([
                StateSyncApi.updateDeleteChannelMessages(channelId: 304, messages: [id], pts: id + 41, ptsCount: 1)
            ], date: self.baseDate + id, seq: 0))
            self.drainOperationQueue()
            XCTAssertNil(self.fixture.message(self.messageId(channel, id)))
        }

        XCTAssertEqual(self.fixture.channelState(channel)?.pts, 53)
        XCTAssertEqual(self.archive(channel)?.entries.map(\.text), ["Post 12"])
    }

    func testGoldagram4033AttachmentsUseOnlyExistingHistoryAndLocalCache() throws {
        let peer = self.seedUserChat(230)
        let otherPeer = self.seedUserChat(231)
        let mediaBox = self.fixture.postbox.mediaBox
        let marker = AyuDeletedMessageAttribute(date: self.baseDate + 205)
        let bytes = Data([37, 80, 68, 70])
        let photo = self.cloudPhoto(id: 913, bytes: bytes, declaredSize: 4)
        let partial = self.cloudPhoto(id: 914, bytes: bytes, declaredSize: 5)
        let resource = CloudDocumentMediaResource(datacenterId: 1, fileId: 915, accessHash: 0, size: 4, fileReference: nil, fileName: "report.pdf")
        mediaBox.storeResourceData(resource.id, data: bytes, synchronous: true)
        let document = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 915), partialReference: nil, resource: resource,
                                         previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/pdf", size: 4,
                                         attributes: [.FileName(fileName: "report.pdf")], alternativeRepresentations: [])
        let oldRows = [
            self.storedMessage(peerId: peer, id: 1, attributes: [marker], media: [photo], hasCaption: false),
            self.storedMessage(peerId: peer, id: 2, attributes: [marker], media: [document]),
            self.storedMessage(peerId: peer, id: 3, attributes: [marker], media: [partial]),
            self.storedMessage(peerId: peer, id: 4, attributes: [marker, MediaSpoilerMessageAttribute()], media: [photo]),
            self.storedMessage(peerId: peer, id: 5, flags: [.Incoming, .CopyProtected], attributes: [marker], media: [document]),
            self.storedMessage(peerId: peer, id: 6, attributes: [marker, AutoremoveTimeoutMessageAttribute(timeout: 60, countdownBeginTime: nil)], media: [document]),
            self.storedMessage(peerId: peer, id: 7, media: [photo]),
            self.storedMessage(peerId: peer, id: 8, media: [document])
        ]
        let newer = (Int32(9) ... 208).map { self.storedMessage(peerId: peer, id: $0) }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(oldRows + newer, location: .UpperHistoryBlock)
        }
        let first = try XCTUnwrap(self.archive(peer))
        XCTAssertTrue(first.entries.isEmpty)
        XCTAssertFalse(first.hasLocalSnapshots)
        let anchor = try XCTUnwrap(first.nextAnchor)
        let second = try XCTUnwrap(self.archive(peer, earlierThan: anchor))
        XCTAssertTrue(second.searchableSnapshots.isEmpty)
        XCTAssertNil(second.nextAnchor)
        XCTAssertEqual(second.entries.map(\.id.id), [3, 2, 1])
        XCTAssertEqual(second.entries.filter(\.hasAttachment).map(\.id.id), [2, 1])
        XCTAssertEqual(second.entries.first?.text, "Message 3")
        let legacyFile = try XCTUnwrap(second.entries.first(where: { $0.id.id == 2 }))
        let legacyPhoto = try XCTUnwrap(second.entries.last)
        XCTAssertEqual(legacyFile.legacyAttachment, .file(id: 915, name: "report.pdf", size: 4))
        XCTAssertEqual(legacyPhoto.legacyAttachment, .photo(id: 913))
        XCTAssertTrue(legacyFile.matchesArchiveQuery("REPORT"))
        let files = ayuArchiveSearchHits(entries: second.entries, peerId: peer, threadId: nil, authorId: peer,
                                         term: "REPORT", types: .file, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertEqual(files.map { $0.index.id.id }, [2])
        let photos = ayuArchiveSearchHits(entries: second.entries, peerId: peer, threadId: nil, authorId: nil,
                                          term: "", types: .photo, filters: AyuMessageFilters(), broadcast: false)
        XCTAssertEqual(photos.map { $0.index.id.id }, [3, 1])
        XCTAssertNil(legacyFile.file)
        XCTAssertNil(legacyPhoto.photoData)
        let decoded = try XCTUnwrap(CodableEntry(legacyFile)?.get(AyuDeletedMessageArchiveEntry.self))
        XCTAssertNil(decoded.legacyAttachment)
        let other = try StateSyncFixture(name: "archive-attachments-other")
        self.addTeardownBlock { let _ = other.close() }
        other.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "U230")])
        other.seedChat(peerId: peer)
        other.transaction { transaction -> Void in
            let _ = transaction.addMessages(Array(oldRows.prefix(2)), location: .UpperHistoryBlock)
            let otherPage = ayuDeletedMessageArchivePage(transaction: transaction, peerId: peer, earlierThan: nil, mediaBox: other.postbox.mediaBox)
            XCTAssertEqual(otherPage.entries.map(\.text), ["Message 2"])
            XCTAssertFalse(otherPage.entries.contains(where: { $0.hasAttachment }))
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: legacyPhoto.id, legacyPhotoId: 913, mediaBox: other.postbox.mediaBox))
            XCTAssertNil(ayuLegacyArchivedFile(transaction: transaction, id: legacyFile.id, fileId: 915, mediaBox: other.postbox.mediaBox))
        }
        self.fixture.transaction { transaction -> Void in
            func file(_ id: Int32, _ fileId: Int64 = 915) -> AyuArchivedFile? {
                return ayuLegacyArchivedFile(transaction: transaction, id: self.messageId(peer, id), fileId: fileId, mediaBox: mediaBox)
            }
            func image(_ id: Int32, _ photoId: Int64 = 913) -> Data? {
                return ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: self.messageId(peer, id), legacyPhotoId: photoId, mediaBox: mediaBox)
            }
            XCTAssertEqual(image(1), bytes)
            XCTAssertEqual(file(2)?.bytes, bytes)
            XCTAssertNil(image(1, 914))
            XCTAssertNil(file(2, 916))
            XCTAssertNil(image(3, 914))
            XCTAssertNil(image(4))
            XCTAssertNil(file(5))
            XCTAssertNil(file(6))
            XCTAssertNil(image(7))
            XCTAssertNil(file(8))
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: otherPeer, id: legacyPhoto.id, legacyPhotoId: 913, mediaBox: mediaBox))
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
            XCTAssertNil(image(1))
            XCTAssertNil(file(2))
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData() }
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer, mediaBox: mediaBox)
            XCTAssertEqual(image(1), bytes)
            XCTAssertEqual(file(2)?.bytes, bytes)
            transaction.deleteMessages([legacyPhoto.id, legacyFile.id], forEachMedia: nil)
            XCTAssertNil(image(1))
            XCTAssertNil(file(2))
        }
    }

    func testOpenArchiveExcludesRestoredSnapshotsFromPhotosSearchAndBothExports() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(251)
        let ids = [self.messageId(peer, 1), self.messageId(peer, 2)]
        let bytes = Data([1, 2, 3, 4])
        let photo = self.cloudPhoto(id: 7251, bytes: bytes)
        self.enableArchive(photos: true)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([
                self.storedMessage(peerId: peer, id: 1, media: [photo], customText: "old caption"),
                self.storedMessage(peerId: peer, id: 2)
            ], location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: account, mediaBox: self.fixture.postbox.mediaBox)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        let changes = self.fixture.observe(ayuArchiveChanges(postbox: self.fixture.postbox, peerId: peer))
        changes.wait { $0 == [true] }
        let before = try XCTUnwrap(self.archive(peer))
        XCTAssertEqual(before.entries.last?.photoData, bytes)
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([self.storedMessage(peerId: peer, id: 1, customText: "back")], location: .UpperHistoryBlock)
            XCTAssertNil(ayuDeletedMessagePhotoData(transaction: transaction, peerId: peer, id: ids[0]))
        }
        changes.wait { $0.count == 2 }
        let after = try XCTUnwrap(self.archive(peer))
        XCTAssertEqual(after.searchableSnapshots.map(\.id), [ids[1]])
        XCTAssertEqual(after.entries.map(\.id), [ids[1]])
        XCTAssertEqual(after.replacingSnapshots(in: before.entries, previous: before.searchableSnapshots, through: nil), after.entries)
        for full in [false, true] {
            let data = try XCTUnwrap(self.fixture.transaction { transaction in
                ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer, full: full, includeEdits: full)
            }).get()
            _ = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let records = try XCTUnwrap(document["records"] as? [[String: Any]])
            XCTAssertEqual(records.compactMap { $0["text"] as? String }, ["Message 2"])
        }
        self.fixture.transaction { transaction -> Void in
            let marker = AyuDeletedMessageAttribute(date: self.baseDate + 90)
            let _ = transaction.addMessages([self.storedMessage(peerId: peer, id: 2, attributes: [marker], customText: "legacy")], location: .UpperHistoryBlock)
        }
        changes.wait { $0.count == 3 }
        let legacy = try XCTUnwrap(self.archive(peer))
        XCTAssertTrue(legacy.hasLocalSnapshots)
        XCTAssertTrue(legacy.searchableSnapshots.isEmpty)
        XCTAssertEqual(legacy.replacingSnapshots(in: after.entries, previous: after.searchableSnapshots, through: nil).map(\.text), ["legacy"])
        self.fixture.transaction { transaction -> Void in
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        changes.wait { $0.count == 4 }
        XCTAssertEqual(self.archive(peer)?.entries, before.entries)
    }

    func testOpenArchiveDrops4033RowsOnRemovalReplacementAndLossOfAccess() {
        let peer = self.seedUserChat(234)
        let other = self.seedUserChat(235)
        let marker = AyuDeletedMessageAttribute(date: self.baseDate + 90)
        let first = self.messageId(peer, 81)
        let second = self.messageId(peer, 82)
        let unrelated = self.messageId(other, 83)
        let rows = [first, second, unrelated].map {
            self.storedMessage(peerId: $0.peerId, id: $0.id, attributes: [marker])
        }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
        }
        let observed = self.fixture.observe(ayuObservedLegacyArchiveRows(
            postbox: self.fixture.postbox, peerId: peer, ids: [first, second, unrelated]
        ))
        observed.wait { $0.last?.count == 2 }
        XCTAssertNil(observed.values.last?[unrelated])
        self.fixture.transaction { transaction -> Void in
            transaction.deleteMessages([first], forEachMedia: nil)
        }
        observed.wait { $0.last?.count == 1 && $0.last?[second]?.text == "Message 82" }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
        }
        observed.wait { $0.last?.isEmpty == true }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData() }
        }
        observed.wait { $0.last?[second]?.text == "Message 82" }
        let live = self.storedMessage(peerId: peer, id: second.id)
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(second) { _ in .update(live) }
        }
        observed.wait { $0.last?.isEmpty == true }
        XCTAssertEqual(observed.values.map { $0.count }, [2, 1, 0, 1, 0])
    }

    func testExplicitArchiveScansBeyondThePageWithoutEnablingChatSearch() throws {
        let peer = self.seedUserChat(252)
        let marker = AyuDeletedMessageAttribute(date: self.baseDate + 400)
        let rows = (Int32(1) ... 300).map { number in
            return self.storedMessage(peerId: peer, id: number, attributes: [1, 128, 300].contains(number) ? [marker] : [])
        }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
        }
        let page = try XCTUnwrap(self.archive(peer))
        XCTAssertNotNil(page.nextAnchor)
        XCTAssertEqual(page.entries.map(\.id.id), [300, 128])
        let index = AyuArchiveSearchIndex()
        let expected = Set([1, 128, 300].map { self.messageId(peer, Int32($0)) })
        let archive = self.fixture.observe(index.markerIds(postbox: self.fixture.postbox, peerId: peer, scope: .archive))
        archive.wait { $0 == [expected] }
        let chat = self.fixture.observe(index.markerIds(postbox: self.fixture.postbox, peerId: peer, scope: .chatSearch))
        chat.wait { $0 == [Set<MessageId>()] }
        let observed = self.fixture.observe(ayuObservedLegacyArchiveRows(postbox: self.fixture.postbox, peerId: peer, ids: expected))
        observed.wait { $0.last?.count == 3 }
        XCTAssertEqual(observed.values.last?[self.messageId(peer, 1)]?.text, "Message 1")
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
        }
        observed.wait { $0.last?.isEmpty == true }
        let restricted = self.fixture.observe(index.markerIds(postbox: self.fixture.postbox, peerId: peer, scope: .archive))
        restricted.wait { $0 == [Set<MessageId>()] }
    }

    func test4033SearchResumesAcrossPagesAndSeparatesPostboxesWithIdenticalIds() throws {
        let peer = self.seedUserChat(232)
        let marker = AyuDeletedMessageAttribute(date: self.baseDate + 400)
        let id = self.messageId(peer, 1)
        let snapshot = self.messageId(peer, 260)
        let rows = (Int32(1) ... 260).map { number in
            self.storedMessage(peerId: peer, id: number, attributes: [1, 130, 259].contains(number) ? [marker] : [])
        }
        let index = AyuArchiveSearchIndex()
        func search(_ fixture: StateSyncFixture) -> SignalRecorder<[AyuArchiveSearchHit]> {
            return fixture.observe(ayuArchiveSearchResults(postbox: fixture.postbox, peerId: peer, threadId: nil, authorId: peer,
                                                           term: "message", types: nil, legacyIndex: index))
        }
        func enable(_ fixture: StateSyncFixture, excluded: Bool = false) {
            var settings = AyuSettings.default
            settings.saveDeletedTextArchive = true
            settings.archiveSearchInChats = true
            if excluded { settings.deletedTextArchiveExcludedPeers = [peer] }
            let entry = PreferencesEntry(settings)
            fixture.transaction { transaction -> Void in
                transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: entry)
            }
        }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
        }
        let a = search(self.fixture)
        a.wait { $0.last == [] }
        enable(self.fixture)
        // There is no 13.5 archive collection yet. The oldest marker lies
        // beyond both the initial 200-row UI page and two search batches.
        a.wait { $0.last?.map { $0.index.id.id } == [1, 130, 259] }
        self.fixture.transaction { transaction -> Void in
            ayuRecordDeletedMessageText(transaction: transaction, ids: [snapshot], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([snapshot], forEachMedia: nil)
        }
        a.wait { $0.last?.map { $0.index.id.id } == [1, 130, 259, 260] }
        let other = try StateSyncFixture(name: "archive-search-other")
        self.addTeardownBlock { let _ = other.close() }
        other.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "U232")])
        other.seedChat(peerId: peer)
        let otherRows = [rows[0], self.storedMessage(peerId: peer, id: 2, attributes: [marker]), rows[129]]
        other.transaction { transaction -> Void in
            let _ = transaction.addMessages(otherRows, location: .UpperHistoryBlock)
        }
        enable(other)
        let b = search(other)
        b.wait { $0.last?.map { $0.index.id.id } == [1, 2, 130] }
        other.transaction { transaction -> Void in
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        b.wait { $0.last?.map { $0.index.id.id } == [2, 130] }
        XCTAssertEqual(a.values.last?.map { $0.index.id.id }, [1, 130, 259, 260])
        enable(self.fixture, excluded: true)
        a.wait { $0.last == [] }
        enable(self.fixture)
        a.wait { $0.last?.map { $0.index.id.id } == [1, 130, 259, 260] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
        }
        a.wait { $0.last == [] }
        XCTAssertEqual(b.values.last?.map { $0.index.id.id }, [2, 130])
    }

    func testNewSnapshotsAndLegacyMarkersShareOneStrictPageBoundary() throws {
        let peer = self.seedUserChat(201)
        let messages = (Int32(1) ... 204).map { id in
            return self.storedMessage(peerId: peer, id: id, attributes: [2, 4, 203].contains(id) ? [AyuDeletedMessageAttribute(date: self.baseDate + 205)] : [])
        }
        let deleted = [self.messageId(peer, 1), self.messageId(peer, 204)]
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: deleted, accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(deleted, forEachMedia: nil)
        }

        let first = try XCTUnwrap(self.archive(peer))
        XCTAssertEqual(first.entries.map(\.id.id), [204, 203, 4])
        XCTAssertTrue(first.isReadable)
        XCTAssertEqual(Set(first.searchableSnapshots.map(\.id)), Set(deleted))
        let anchor = try XCTUnwrap(first.nextAnchor)
        XCTAssertEqual(anchor.id.id, 4)
        let second = try XCTUnwrap(self.archive(peer, earlierThan: anchor))
        XCTAssertEqual(second.entries.map(\.id.id), [2, 1])
        XCTAssertNil(second.nextAnchor)
        XCTAssertEqual(first.replacingSnapshots(in: first.entries, previous: first.searchableSnapshots, through: anchor), first.entries)
        let combined = second.replacingSnapshots(in: first.entries + second.entries, previous: first.searchableSnapshots, through: nil)
        XCTAssertEqual(combined.map(\.id.id), [204, 203, 4, 2, 1])
        let cleared = try XCTUnwrap(self.fixture.transaction { transaction in
            return ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        })
        let legacy = cleared.replacingSnapshots(in: combined, previous: second.searchableSnapshots, through: nil)
        XCTAssertEqual(legacy.map(\.id.id), [203, 4, 2])
        let wrongPeer = self.seedUserChat(202)
        XCTAssertEqual(self.archive(wrongPeer, earlierThan: anchor)?.entries, [])
        XCTAssertEqual(self.archive(wrongPeer, earlierThan: anchor)?.searchableSnapshots, [])
    }

    func testNewSnapshotsAreDeduplicatedAndBoundedPerChat() throws {
        let peer = self.seedUserChat(203)
        let otherPeer = self.seedUserChat(204)
        let messages = (Int32(1) ... 101).map { self.storedMessage(peerId: peer, id: $0) }
        let ids = (Int32(1) ... 101).map { self.messageId(peer, $0) }
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: StateSyncFixture.accountPeerId)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [ids[1], ids[100]], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(ids, forEachMedia: nil)
        }
        let page = try XCTUnwrap(self.archive(peer))
        XCTAssertEqual(page.entries.map(\.id.id), Array((Int32(2) ... 101).reversed()))
        XCTAssertEqual(self.archive(otherPeer)?.entries, [])
    }

    func testArchiveModesRetainIndependentListsAndDecodeLegacySettings() throws {
        struct Legacy: Codable {
            var deletedTextArchiveExcludedPeers: [PeerId]
            var saveDeletedMedia = false
        }
        let peer = StateSyncFixture.userPeerId(274)
        let user = StateSyncFixture.makeUser(id: peer, firstName: "User")
        var settings = try XCTUnwrap(PreferencesEntry(Legacy(deletedTextArchiveExcludedPeers: [peer]))?.get(AyuSettings.self))
        XCTAssertFalse(settings.archiveSelection.onlySelected)
        XCTAssertEqual(settings.archiveSelection.activePeers, [peer])
        XCTAssertFalse(ayuArchiveIncludesMedia(user, settings: settings))
        XCTAssertEqual(settings.archiveMediaLimitBytes, ayuDeletedPhotoDataLimitPerChat)
        XCTAssertEqual(ayuArchiveCoverage(user, settings: settings, deletions: false), .none)
        settings.archiveSelection.activeTypes = [.publicGroups, .privateChannels]
        settings.archiveSelection.onlySelected = true
        XCTAssertTrue(settings.archiveSelection.activePeers.isEmpty)
        XCTAssertTrue(settings.archiveSelection.activeTypes.isEmpty)
        XCTAssertEqual(ayuArchiveCoverage(user, settings: settings, deletions: true), .none)
        settings.saveDeletedInPrivateChats = false
        settings.archiveSelection.activePeers.insert(peer)
        settings.archiveSelection.activeTypes = [.privateGroups, .botsInGroups]
        XCTAssertEqual(ayuArchiveCoverage(user, settings: settings, deletions: true), .all)
        XCTAssertEqual(ayuArchiveCoverage(user, settings: settings, deletions: false), .all)
        settings.archiveMediaLimitMB = 8
        settings.archiveMediaInPublicChannels = false
        let saved = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(saved, settings)
        XCTAssertEqual(try JSONDecoder().decode(AyuSettings.self, from: JSONEncoder().encode(settings)), settings)
        XCTAssertEqual(saved.archiveMediaLimitBytes, 8 * 1024 * 1024)
        settings.archiveMediaLimitMB = Int32.max
        XCTAssertEqual(settings.archiveMediaLimitBytes, ayuDeletedPhotoDataLimitPerChat)
        XCTAssertEqual(try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self)).archiveMediaLimitMB, 32)
        settings.archiveSelection.onlySelected = false
        XCTAssertEqual(settings.archiveSelection.activeTypes, [.publicGroups, .privateChannels])
        XCTAssertEqual(ayuArchiveCoverage(user, settings: settings, deletions: false), .none)
    }

    func testArchiveMediaScopesAndGroupBotSelectionAreIndependent() {
        let user = StateSyncFixture.makeUser(id: StateSyncFixture.userPeerId(275), firstName: "User")
        let group = StateSyncFixture.makeChannel(id: StateSyncFixture.channelPeerId(276), accessHash: 1, title: "Group", isBroadcast: false)
        let channel = StateSyncFixture.makeChannel(id: StateSyncFixture.channelPeerId(277), accessHash: 1, title: "Posts")
        let publicGroup = group.withUpdatedAddressName("test_group")
        let publicChannel = channel.withUpdatedAddressName("test_channel")
        let peers: [Peer] = [user, group, publicGroup, channel, publicChannel]
        let keys: [WritableKeyPath<AyuSettings, Bool>] = [
            \.archiveMediaInPrivateChats, \.archiveMediaInPrivateGroups, \.archiveMediaInPublicGroups,
            \.archiveMediaInPrivateChannels, \.archiveMediaInPublicChannels
        ]
        for (index, key) in keys.enumerated() {
            var settings = AyuSettings.default
            settings[keyPath: key] = false
            for (position, peer) in peers.enumerated() {
                XCTAssertEqual(ayuArchiveIncludesMedia(peer, settings: settings), index != position)
            }
            settings.saveDeletedMedia = false
            XCTAssertTrue(peers.allSatisfy { !ayuArchiveIncludesMedia($0, settings: settings) })
        }
        var settings = AyuSettings.default
        settings.archiveSelection.excludedTypes = [.botsInGroups, .privateGroups]
        settings.archiveSelection.includedTypes = [.botsInGroups, .publicChannels]
        XCTAssertEqual(ayuArchiveCoverage(group, settings: settings, deletions: true), .none)
        XCTAssertEqual(ayuArchiveCoverage(publicGroup, settings: settings, deletions: false), .exceptBots)
        XCTAssertEqual(ayuArchiveCoverage(publicChannel, settings: settings, deletions: true), .all)
        settings.archiveSelection.onlySelected = true
        for peer in [group, publicGroup] {
            let coverage = ayuArchiveCoverage(peer, settings: settings, deletions: true)
            XCTAssertTrue(coverage.includes(isBot: true))
            XCTAssertFalse(coverage.includes(isBot: false))
        }
        XCTAssertEqual(ayuArchiveCoverage(publicChannel, settings: settings, deletions: true), .all)
        XCTAssertEqual(ayuArchiveCoverage(channel, settings: settings, deletions: true), .none)
    }

    func testArchiveSelectedChatsAffectEditsAndDeletionsWhileMediaOffKeepsCaptions() throws {
        let peer = self.seedUserChat(278)
        let id = self.messageId(peer, 1)
        let photo = self.cloudPhoto(id: 278, bytes: Data([2, 4, 6]), declaredSize: 3)
        let original = self.storedMessage(peerId: peer, id: 1, media: [photo])
        let edit = self.storedMessage(peerId: peer, id: 1, customText: "New text")
        let mediaBox = self.fixture.postbox.mediaBox
        self.fixture.transaction { transaction -> Void in
            var settings = AyuSettings.default
            settings.saveDeletedTextArchive = true
            settings.saveDeletedPhotos = true
            settings.saveEditPhotos = true
            settings.saveEditHistory = true
            settings.archiveSelection.onlySelected = true
            settings.archiveMediaInPrivateChats = false
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            let _ = transaction.addMessages([original], location: .UpperHistoryBlock)
            guard let previous = transaction.getMessage(id) else { return XCTFail("Missing message") }
            ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edit, mediaBox: mediaBox)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: StateSyncFixture.accountPeerId, mediaBox: mediaBox)
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            XCTAssertNil(transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peer)))
            settings.archiveSelection.activePeers.insert(peer)
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edit, mediaBox: mediaBox)
            let versions = ayuReadableEditHistory(transaction: transaction, id: id)
            XCTAssertEqual(versions.map(\.text), ["Message 1"])
            XCTAssertNil(versions.first?.photo)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: StateSyncFixture.accountPeerId, mediaBox: mediaBox)
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        let entry = try XCTUnwrap(self.archive(peer)?.entries.first)
        XCTAssertEqual(entry.text, "Message 1")
        XCTAssertFalse(entry.hasAttachment)
    }

    func testReducedArchiveQuotaRechecksImportAndRetainsText() throws {
        let peer = self.seedUserChat(242)
        let db = try self.androidArchive("""
            INSERT INTO DeletedMessage(messageId,date,text,documentType,mediaPath) VALUES
                (27,100,'large',3,'/archive/large.pdf'), (28,101,'small',3,'/archive/small.pdf');
            """)
        let archive = try AyuDeletedMessageArchiveImport(data: db, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer)
        let limit = 4 * 1024 * 1024
        let selected = try archive.selectingAndroidFiles(names: ["large.pdf", "small.pdf"]) { index, _, _ in
            return Data("%PDF".utf8) + Data(count: index == 0 ? limit - 4 : 4)
        }
        let before = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(before.attachmentCount, 2)
        self.fixture.transaction { transaction -> Void in
            var settings = AyuSettings.default
            settings.archiveMediaLimitMB = 4
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
        }
        XCTAssertThrowsError(try self.applyArchive(selected, to: peer, confirmed: before))
        XCTAssertEqual(self.archive(peer)?.entries, [])
        let reduced = try self.applyArchive(selected, to: peer)
        XCTAssertEqual(reduced.attachmentCount, 1)
        XCTAssertEqual(reduced.overCapacityCount, 1)
        XCTAssertEqual(try self.applyArchive(selected, to: peer, confirmed: reduced), reduced)
        let text = try self.applyArchive(archive, to: peer)
        XCTAssertEqual(text.addedCount, 1)
        XCTAssertEqual(try self.applyArchive(archive, to: peer, confirmed: text), text)
        XCTAssertEqual(self.archive(peer)?.entries.map(\.text), ["small", "large"])
    }

    func testChatExclusionSkipsNewSnapshotsUntilRemoved() {
        let excluded = self.seedUserChat(205)
        let included = self.seedUserChat(206)
        self.enableArchive()
        let first = self.messageId(excluded, 1)
        let second = self.messageId(excluded, 2)
        let third = self.messageId(excluded, 3)
        let other = self.messageId(included, 4)
        let messages = [first, second, third, other].map { self.storedMessage(peerId: $0.peerId, id: $0.id) }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [first], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([first], forEachMedia: nil)
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { entry in
                var settings = entry?.get(AyuSettings.self) ?? .default
                settings.deletedTextArchiveExcludedPeers.insert(excluded)
                return PreferencesEntry(settings)
            }
            ayuRecordDeletedMessageText(transaction: transaction, ids: [second, other], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([second, other], forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(excluded)?.entries.map(\.id), [first])
        XCTAssertEqual(self.archive(included)?.entries.map(\.id), [other])
        XCTAssertNil(self.fixture.message(second))

        self.fixture.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { entry in
                var settings = entry?.get(AyuSettings.self) ?? .default
                settings.deletedTextArchiveExcludedPeers.remove(excluded)
                return PreferencesEntry(settings)
            }
            ayuRecordDeletedMessageText(transaction: transaction, ids: [third], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([third], forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(excluded)?.entries.map(\.id), [third, first])
    }

    func testClearingOneChatKeepsLegacyMarkersAndOtherSnapshots() throws {
        let peer = self.seedUserChat(207)
        let otherPeer = self.seedUserChat(208)
        let legacy = self.messageId(peer, 1)
        let selected = self.messageId(peer, 2)
        let other = self.messageId(otherPeer, 3)
        let next = self.messageId(peer, 4)
        let messages = [
            self.storedMessage(peerId: peer, id: legacy.id, attributes: [AyuDeletedMessageAttribute(date: self.baseDate + 10)]),
            self.storedMessage(peerId: peer, id: selected.id),
            self.storedMessage(peerId: otherPeer, id: other.id),
            self.storedMessage(peerId: peer, id: next.id)
        ]
        self.enableArchive()
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [selected, other], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([selected, other], forEachMedia: nil)
        }
        let before = try XCTUnwrap(self.archive(peer))
        XCTAssertTrue(before.hasLocalSnapshots)
        XCTAssertEqual(before.entries.map(\.id), [selected, legacy])

        for _ in 0 ..< 2 {
            let after = try XCTUnwrap(self.fixture.transaction { transaction in
                return ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
            })
            XCTAssertFalse(after.hasLocalSnapshots)
            XCTAssertEqual(after.entries.map(\.id), [legacy])
        }
        XCTAssertNotNil(self.fixture.message(legacy))
        XCTAssertEqual(self.archive(otherPeer)?.entries.map(\.id), [other])

        self.fixture.transaction { transaction -> Void in
            ayuRecordDeletedMessageText(transaction: transaction, ids: [next], accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages([next], forEachMedia: nil)
        }
        XCTAssertEqual(self.archive(peer)?.entries.map(\.id), [next, legacy])
    }

    func testFullArchiveRoundTripKeepsOnlyApprovedDeletedTextVersions() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(250)
        let id = self.messageId(peer, 1)
        let photo = self.cloudPhoto(id: 7250, bytes: Data([1, 2, 3, 4]))
        self.enableArchive(photos: true)
        self.fixture.transaction { transaction -> Void in
            let first = self.storedMessage(peerId: peer, id: 1, media: [photo], customText: "old caption")
            let _ = transaction.addMessages([first], location: .UpperHistoryBlock)
            for (offset, text) in ["middle", "current"].enumerated() {
                guard let previous = transaction.getMessage(id) else { return XCTFail("Missing photo") }
                let date = self.baseDate + Int32(10 + offset)
                let next = self.storedMessage(peerId: peer, id: 1, attributes: [EditedMessageAttribute(date: date, isHidden: false)],
                                              media: [photo], customText: text)
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: next)
                transaction.updateMessage(id) { _ in .update(next) }
            }
            ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: account, mediaBox: self.fixture.postbox.mediaBox)
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        func export(_ full: Bool, edits: Bool) throws -> Data {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer, full: full, includeEdits: edits)
            }).get()
        }
        func records(_ data: Data) throws -> [[String: Any]] {
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(document["records"] as? [[String: Any]])
        }
        XCTAssertNil(try records(export(false, edits: true)).first?["edits"])
        XCTAssertNil(try records(export(true, edits: false)).first?["edits"])
        let data = try export(true, edits: true)
        let row = try XCTUnwrap(try records(data).first)
        let versions = try XCTUnwrap(row["edits"] as? [[String: Any]])
        XCTAssertEqual(versions.compactMap { $0["text"] as? String }, ["old caption", "middle"])
        XCTAssertTrue(versions.allSatisfy { Set($0.keys) == Set(["text", "date"]) })
        let archive = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let changes = self.fixture.observe(TelegramEngine.ayuObserveArchivedEditIds(postbox: self.fixture.postbox, peerId: peer, legacyIds: []))
        changes.wait { $0.last == Set([id]) }
        self.fixture.transaction { transaction -> Void in
            _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
            XCTAssertNil(transaction.retrieveItemCacheEntry(id: AyuDetachedEdits.key(peer)))
            // Reset the source's separate live edit cache before reusing its
            // message ID in the import destination.
            ayuRemoveEditHistory(transaction: transaction, id: id)
        }
        changes.wait { $0.last == Set<MessageId>() }
        func apply(_ confirmation: AyuDeletedMessageArchiveImportSummary?) throws -> AyuDeletedMessageArchiveImportSummary {
            return try XCTUnwrap(self.fixture.transaction { transaction in
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer,
                                                     archive: archive, confirmed: confirmation)
            }).get()
        }
        let preview = try apply(nil)
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(preview.attachmentCount, 1)
        XCTAssertEqual(preview.editCount, 2)
        XCTAssertEqual(self.archive(peer)?.entries, [])
        // An ordinary message appearing between preview and confirmation
        // must never receive the snapshot's edits.
        self.fixture.transaction { transaction -> Void in
            let live = self.storedMessage(peerId: peer, id: 1, attributes: [EditedMessageAttribute(date: self.baseDate + 90, isHidden: false)])
            let _ = transaction.addMessages([live], location: .UpperHistoryBlock)
            XCTAssertNotNil(transaction.getMessage(id))
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
        }
        XCTAssertThrowsError(try apply(preview)) { error in
            guard case .previewChanged? = error as? AyuDeletedMessageArchiveExchangeError else {
                return XCTFail("Expected a stale preview, got \(error)")
            }
        }
        XCTAssertEqual(try apply(nil).editCount, 0)
        self.fixture.transaction { transaction -> Void in
            XCTAssertNotNil(transaction.getMessage(id))
            XCTAssertTrue(ayuReadableEditHistory(transaction: transaction, id: id).isEmpty)
            XCTAssertNil(transaction.retrieveItemCacheEntry(id: AyuDetachedEdits.key(peer)))
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        XCTAssertEqual(try apply(preview), preview)
        changes.wait { $0.last == Set([id]) }
        XCTAssertEqual(try apply(nil).editCount, 0)
        XCTAssertEqual(self.archive(peer)?.entries.first?.photoData, Data([1, 2, 3, 4]))
        self.fixture.transaction { transaction -> Void in
            XCTAssertEqual(ayuReadableEditHistory(transaction: transaction, id: id).map(\.text), ["old caption", "middle"])
            ayuRemoveEditHistory(transaction: transaction, id: id)
        }
        changes.wait { $0.last == Set<MessageId>() }
        XCTAssertNil(try records(export(true, edits: true)).first?["edits"])
    }

    func testArchiveRejectsInvalidVersionsAndReservesSpaceForEntireSnapshot() throws {
        let peer = self.seedUserChat(251)
        let owner = StateSyncFixture.accountPeerId
        func parse(_ edits: [[String: Any]], full: Bool = true) throws -> AyuDeletedMessageArchiveImport {
            var row: [String: Any] = ["messageId": 15, "text": "latest", "messageDate": 100, "deletionDate": 200, "edits": edits]
            if full { row["details"] = [String: Any]() }
            let document: [String: Any] = [
                "format": full ? "goldagram.deleted-archive" : "goldagram.deleted-text-archive", "version": full ? 2 : 1,
                "accountId": String(owner.toInt64()), "chatId": String(peer.toInt64()), "records": [row]
            ]
            return try AyuDeletedMessageArchiveImport(data: JSONSerialization.data(withJSONObject: document), accountPeerId: owner, peerId: peer)
        }
        let first: [String: Any] = ["text": "а", "date": 100]
        let second: [String: Any] = ["text": "b", "date": 101]
        XCTAssertNoThrow(try parse([first, second]))
        XCTAssertThrowsError(try parse([first], full: false))
        XCTAssertThrowsError(try parse([second, first]))
        XCTAssertThrowsError(try parse([["text": "a", "date": 99]]))
        XCTAssertThrowsError(try parse([["text": "a", "date": 201]]))
        XCTAssertThrowsError(try parse([["text": "", "date": 100]]))
        XCTAssertThrowsError(try parse([["text": String(repeating: "а", count: 8193), "date": 100]]))
        XCTAssertThrowsError(try parse(Array(repeating: first, count: 51)))
        let row = AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 15), text: "latest", deletionDate: 200, messageDate: 100)
        let other = AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 14), text: "other", deletionDate: 190, messageDate: 99)
        let versions = [row.id: [AyuEditHistoryEntry(text: "а", date: 100), AyuEditHistoryEntry(text: "b", date: 101)]]
        XCTAssertEqual(ayuArchiveImportAdditions([row, other], snapshots: [], snapshotEdits: versions, editBudget: 2), [other])
        XCTAssertEqual(ayuArchiveImportAdditions([row], snapshots: [other], snapshotEdits: versions, editBudget: 3), [row])
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let photo = AyuArchivedEditPhoto(id: AyuArchivedFile.localId(jpeg), bytes: jpeg, selectedInFiles: true)
        let withMedia = [row.id: [AyuEditHistoryEntry(text: "а", date: 100, photo: photo)]]
        XCTAssertEqual(ayuArchiveImportAdditions([row, other], snapshots: [], byteLimit: 3, snapshotEdits: withMedia, editBudget: 2), [other])
        XCTAssertEqual(ayuArchiveImportAdditions([row, other], snapshots: [], byteLimit: 4, snapshotEdits: withMedia, editBudget: 1), [other])
        XCTAssertEqual(ayuArchiveImportAdditions([row], snapshots: [], byteLimit: 4, snapshotEdits: withMedia, editBudget: 2), [row])
    }

    func testLoadedLegacyHistoryButtonsObserveClearAndMessageReplacement() throws {
        let peer = self.seedUserChat(252)
        let other = self.seedUserChat(253)
        let ids = [self.messageId(peer, 1), self.messageId(peer, 2), self.messageId(other, 1)]
        self.fixture.transaction { transaction -> Void in
            for id in ids {
                let first = self.storedMessage(peerId: id.peerId, id: id.id)
                let _ = transaction.addMessages([first], location: .UpperHistoryBlock)
                guard let previous = transaction.getMessage(id) else { return XCTFail("Missing row") }
                let edited = self.storedMessage(peerId: id.peerId, id: id.id, customText: "new")
                ayuRecordEdit(transaction: transaction, previousMessage: previous, updatedMessage: edited)
                let marker = self.storedMessage(peerId: id.peerId, id: id.id,
                    attributes: [AyuDeletedMessageAttribute(date: self.baseDate + 40)], customText: "new")
                transaction.updateMessage(id) { _ in .update(marker) }
            }
        }
        let changes = self.fixture.observe(TelegramEngine.ayuObserveArchivedEditIds(postbox: self.fixture.postbox, peerId: peer, legacyIds: Set(ids)))
        changes.wait { $0.last == Set(ids.prefix(2)) }
        self.fixture.transaction { transaction -> Void in
            ayuRemoveEditHistory(transaction: transaction, id: ids[0])
        }
        changes.wait { $0.last == Set([ids[1]]) }
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(ids[1]) { _ in .update(self.storedMessage(peerId: peer, id: ids[1].id)) }
        }
        changes.wait { $0.last == Set<MessageId>() }
    }

    func testArchiveFileRoundTripIsScopedAndPreviewDoesNotWrite() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(209)
        let other = self.seedUserChat(210)
        let updates = self.fixture.observe(ayuArchiveChanges(postbox: self.fixture.postbox, peerId: peer))
        let unrelated = self.fixture.observe(ayuArchiveChanges(postbox: self.fixture.postbox, peerId: other))
        updates.wait { $0 == [true] }
        unrelated.wait { $0 == [true] }
        let id = self.messageId(peer, 10)
        let message = self.storedMessage(peerId: peer, id: id.id)
        self.enableArchive()
        let exported = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages([message], location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: account)
            transaction.deleteMessages([id], forEachMedia: nil)
            return ayuDeletedMessageArchiveExportData(transaction: transaction, accountPeerId: account, peerId: peer)
        }).get()
        let imported = try AyuDeletedMessageArchiveImport(data: exported, accountPeerId: account, peerId: peer)
        updates.wait { $0 == [true, true] }
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: exported, accountPeerId: account, peerId: other))
        XCTAssertThrowsError(try AyuDeletedMessageArchiveImport(data: exported, accountPeerId: other, peerId: peer))
        self.fixture.transaction { transaction -> Void in
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        }
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 1)
        XCTAssertEqual(self.archive(peer)?.entries, [])
        updates.wait { $0 == [true, true, true] }

        let results = try XCTUnwrap(self.fixture.transaction { transaction in
            return [
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: preview),
                ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
            ]
        }).map { try $0.get() }
        XCTAssertEqual(results.map(\.addedCount), [1, 0])
        XCTAssertEqual(results.map(\.skippedCount), [0, 1])
        let repeated = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: results[1])
        }).get()
        XCTAssertEqual(repeated.addedCount, 0)
        XCTAssertEqual(repeated.skippedCount, 1)
        XCTAssertEqual(self.archive(peer)?.entries.map(\.text), ["Message 10"])
        XCTAssertNil(self.fixture.message(id))
        updates.wait { $0 == [true, true, true, true] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
        }
        updates.wait { $0.last == false }
        let restricted = try XCTUnwrap(self.archive(peer))
        XCTAssertFalse(restricted.isReadable)
        let stale = AyuDeletedMessageArchiveEntry(id: id, text: "old", deletionDate: self.baseDate, messageDate: self.baseDate)
        XCTAssertTrue(restricted.replacingSnapshots(in: [stale], previous: [], through: nil).isEmpty)
        XCTAssertEqual(updates.values, [true, true, true, true, false])
        XCTAssertEqual(unrelated.values, [true])
    }

    func testArchiveImportRejectsDifferentRowsEvenIfPreviewCountsAreIdentical() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(236)
        let records = [91, 92].map { id in
            return ["messageId": id, "messageDate": self.baseDate + Int32(id), "deletionDate": self.baseDate + 200, "text": "Imported \(id)"] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "goldagram.deleted-text-archive", "version": 1,
            "accountId": String(account.toInt64()), "chatId": String(peer.toInt64()), "records": records
        ])
        let archive = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        let first = self.storedMessage(peerId: peer, id: 91)
        let second = self.storedMessage(peerId: peer, id: 92)
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages([first], location: .UpperHistoryBlock)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: archive, confirmed: nil)
        }).get()
        XCTAssertEqual(preview.addedCount, 1)
        let stale = try XCTUnwrap(self.fixture.transaction { transaction in
            transaction.deleteMessages([self.messageId(peer, 91)], forEachMedia: nil)
            let _ = transaction.addMessages([second], location: .UpperHistoryBlock)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: archive, confirmed: preview)
        })
        guard case .failure(.previewChanged) = stale else { return XCTFail("Stale import accepted") }
        XCTAssertEqual(self.archive(peer)?.entries, [])
        let updated = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: archive, confirmed: nil)
        }).get()
        XCTAssertEqual(updated.addedCount, preview.addedCount)
        XCTAssertEqual(updated.skippedCount, preview.skippedCount)
        XCTAssertNotEqual(updated, preview)
        let applied = try XCTUnwrap(self.fixture.transaction { transaction in
            ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: archive, confirmed: updated)
        }).get()
        XCTAssertEqual(applied, updated)
        XCTAssertEqual(self.archive(peer)?.entries.map(\.text), ["Imported 91"])
    }

    func testArchiveFileDoesNotReplaceOrEvictSnapshotsAndSkipsLiveIds() throws {
        let account = StateSyncFixture.accountPeerId
        let peer = self.seedUserChat(211)
        let messages = (Int32(1) ... 100).map { self.storedMessage(peerId: peer, id: $0) }
        let ids = (Int32(1) ... 99).map { self.messageId(peer, $0) }
        let records = [99, 100, 101, 102, 102].map { id in
            return ["messageId": id, "messageDate": self.baseDate + Int32(id), "deletionDate": self.baseDate + 200, "text": "Imported \(id)"] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "goldagram.deleted-text-archive", "version": 1,
            "accountId": String(account.toInt64()), "chatId": String(peer.toInt64()), "records": records
        ])
        let imported = try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peer)
        self.enableArchive()
        let preview = try XCTUnwrap(self.fixture.transaction { transaction in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            ayuRecordDeletedMessageText(transaction: transaction, ids: ids, accountPeerId: account)
            transaction.deleteMessages(ids, forEachMedia: nil)
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: nil)
        }).get()
        let result = try XCTUnwrap(self.fixture.transaction { transaction in
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: account, peerId: peer, archive: imported, confirmed: preview)
        }).get()
        XCTAssertEqual(result.addedCount, 1)
        XCTAssertEqual(result.skippedCount, 3)
        XCTAssertEqual(result.overCapacityCount, 1)
        let page = try XCTUnwrap(self.archive(peer))
        XCTAssertEqual(page.entries.count, 100)
        XCTAssertEqual(page.entries.first?.text, "Imported 102")
        XCTAssertEqual(page.entries.first(where: { $0.id.id == 99 })?.text, "Message 99")
        XCTAssertNotNil(self.fixture.message(self.messageId(peer, 100)))
    }
}
