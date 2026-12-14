import Foundation
import XCTest
import Postbox
import sqlcipher
@testable import TelegramCore

final class AyuAndroidMessageArchiveTests: XCTestCase {
    private let owner = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(5_000_000_003))
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(4_300_000_242))

    private func archive(_ rows: String, deletedKey: String = "INTEGER PRIMARY KEY", ownerType: String = "INTEGER") throws -> Data {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(":memory:", &db), SQLITE_OK)
        let fields = """
            userId \(ownerType) DEFAULT 5000000003, dialogId INTEGER DEFAULT -4300000242,
            fromId INTEGER DEFAULT 555, messageId INTEGER DEFAULT 7, date INTEGER DEFAULT 100,
            editDate INTEGER DEFAULT 0, entityCreateDate INTEGER DEFAULT 200, flags INTEGER DEFAULT 0,
            text TEXT, groupedId INTEGER DEFAULT 0, topicId INTEGER DEFAULT 0, documentType INTEGER DEFAULT 0, mediaPath TEXT, hqThumbPath TEXT
            """
        XCTAssertEqual(sqlite3_exec(db, """
            PRAGMA user_version=21;
            CREATE TABLE room_master_table(id INTEGER PRIMARY KEY,identity_hash TEXT);
            INSERT INTO room_master_table VALUES(42,'75ee43cc23a4c250996ef1dd53c63ed0');
            CREATE TABLE DeletedMessage(fakeId \(deletedKey), \(fields));
            CREATE TABLE EditedMessage(fakeId INTEGER PRIMARY KEY, \(fields));
            CREATE TABLE DeletedMessageReaction(fakeReactionId INTEGER PRIMARY KEY, deletedMessageId INTEGER,
                emoticon TEXT, documentId INTEGER, isCustom INTEGER, count INTEGER);
            \(rows)
            """, nil, nil, nil), SQLITE_OK)
        var length: Int64 = 0
        let bytes = try XCTUnwrap(sqlite3_serialize(db, "main", &length, 0))
        defer { sqlite3_free(bytes) }
        return Data(bytes: bytes, count: Int(length))
    }

    func testSameMessageNumberIsScopedByFullAccountAndSignedDialog() throws {
        // The two accounts also have identical low 32 bits.
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(9_294_967_299))
        let user = PeerId(namespace: Namespaces.Peer.CloudUser, id: self.channel.id)
        let data = try self.archive("""
            INSERT INTO DeletedMessage(fakeId,userId,dialogId,fromId,text) VALUES
                (1,5000000003,-4300000242,555,'first'), (2,9294967299,-4300000242,555,'second'),
                (3,5000000003,4300000242,4300000242,'direct');
            INSERT INTO EditedMessage(userId,dialogId,fromId,text)
                SELECT userId,dialogId,fromId,text || '-edit' FROM DeletedMessage;
            INSERT INTO DeletedMessageReaction VALUES (1,1,'👍',0,0,1),(2,2,'👎',0,0,2),(3,3,'❤️',0,0,3);
            """)
        for (account, peer, text, count) in [(self.owner, self.channel, "first", 1), (other, self.channel, "second", 2),
                                             (self.owner, user, "direct", 3)] {
            let result = try AyuAndroidMessageArchive.parse(data, accountPeerId: account, peerId: peer)
            XCTAssertEqual(result.entries.map(\.text), [text])
            XCTAssertEqual(result.entries.first?.reactions?.map(\.count), [Int32(count)])
            XCTAssertEqual(result.revisions.map(\.entry.text), [text + "-edit"])
            XCTAssertEqual(result.skippedCount, 0)
        }
        XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(data, accountPeerId: other, peerId: user))
    }

    func testRetainedRoomHashDoesNotPermitAmbiguousReactionOwners() throws {
        let duplicate = try self.archive("""
            INSERT INTO DeletedMessage(fakeId,userId,text) VALUES (1,5000000003,'first'),(1,9294967299,'second');
            INSERT INTO DeletedMessageReaction VALUES (1,1,'👍',0,0,1),(2,1,'👎',0,0,2);
            """, deletedKey: "INTEGER")
        let textOwner = try self.archive("INSERT INTO DeletedMessage(text) VALUES ('first');", ownerType: "TEXT")
        let shadowed = try self.archive("""
            ALTER TABLE EditedMessage ADD COLUMN rowid INTEGER;
            INSERT INTO DeletedMessage(text) VALUES ('first');
            """)
        for data in [duplicate, textOwner, shadowed] {
            XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)) { error in
                guard case .invalidFormat? = error as? AyuDeletedMessageArchiveExchangeError else {
                    return XCTFail("Unexpected archive error: \(error)")
                }
            }
        }
    }

    func testUnknownVersionAndDifferentRoomHashAreReportedSeparately() throws {
        let future = try self.archive("PRAGMA user_version=277;")
        XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(future, accountPeerId: self.owner, peerId: self.channel)) { error in
            guard case .unsupportedAndroidVersion(277)? = error as? AyuDeletedMessageArchiveExchangeError else {
                return XCTFail("Unexpected version error: \(error)")
            }
        }
        let other = try self.archive("UPDATE room_master_table SET identity_hash='other';")
        XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(other, accountPeerId: self.owner, peerId: self.channel)) { error in
            guard case .differentAndroidSchema(21)? = error as? AyuDeletedMessageArchiveExchangeError else {
                return XCTFail("Unexpected schema error: \(error)")
            }
        }
    }

    func testFileNameAlsoUsedByAnotherAccountsEditIsAmbiguous() throws {
        let data = try self.archive("""
            INSERT INTO DeletedMessage(text,documentType,mediaPath) VALUES ('caption',3,'/download/old.pdf');
            INSERT INTO EditedMessage(userId,text,documentType,mediaPath) VALUES (9294967299,'previous',3,'/history/old.pdf');
            """)
        let result = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        XCTAssertEqual(result.entries.map(\.text), ["caption"])
        XCTAssertTrue(result.attachments.isEmpty)
    }

    func testAndroidExportRequiresSQLiteSignatureAndAyuRoomIdentity() throws {
        var data = try self.archive("")
        XCTAssertTrue(AyuAndroidMessageArchive.resemblesExport(data))
        data[15] = 1
        XCTAssertFalse(AyuAndroidMessageArchive.resemblesExport(data))
        let unrelated = try self.archive("UPDATE room_master_table SET identity_hash='00000000000000000000000000000000';")
        XCTAssertFalse(AyuAndroidMessageArchive.resemblesExport(unrelated))
    }

    func testThumbnailNamesCannotIdentifyOriginalsAcrossAccountsOrTables() throws {
        let data = try self.archive("""
            INSERT INTO DeletedMessage(text,documentType,mediaPath) VALUES ('caption',1,'/download/now.jpg');
            INSERT INTO EditedMessage(text,documentType,mediaPath) VALUES ('before',1,'/history/then.jpg');
            INSERT INTO DeletedMessage(userId,hqThumbPath) VALUES (9294967299,'/thumbs/then.jpg');
            INSERT INTO EditedMessage(dialogId,hqThumbPath) VALUES (55,'/thumbs/now.jpg');
            """)
        let result = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        XCTAssertEqual(result.entries.map(\.text), ["caption"])
        XCTAssertEqual(result.revisions.map(\.entry.text), ["before"])
        XCTAssertTrue(result.attachments.isEmpty)
        XCTAssertTrue(result.revisionAttachments.isEmpty)
    }

    func testEditsOnlyRequireTheExpectedReactionSchema() throws {
        for change in [
            "PRAGMA user_version=39; UPDATE room_master_table SET identity_hash='6257e9eadbe8b9a9c41888424126852b';",
            "ALTER TABLE DeletedMessageReaction ADD COLUMN isPaid INTEGER NOT NULL DEFAULT 0;"
        ] {
            let data = try self.archive("INSERT INTO EditedMessage(text) VALUES ('before'); " + change)
            XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)) { error in
                guard case .differentAndroidSchema(_)? = error as? AyuDeletedMessageArchiveExchangeError else {
                    return XCTFail("Unexpected schema error: \(error)")
                }
            }
        }
    }

    func testDatabaseOnlyImportStillFindsTextBehindCaptionlessFiles() throws {
        let data = try self.archive("""
            INSERT INTO DeletedMessage(messageId,text) VALUES (1,'kept');
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n+1 FROM numbers WHERE n<514)
            INSERT INTO DeletedMessage(messageId,documentType,mediaPath)
                SELECT n,1,'/gallery/' || n || '.jpg' FROM numbers;
            """)
        let result = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        XCTAssertEqual(result.entries.map(\.text), ["kept"])
        XCTAssertEqual(result.attachments.count, 512)
        XCTAssertEqual(result.skippedCount, 513)
    }

    func testRoom39UsesPaidReactionAndReadsFilesFromBothTables() throws {
        let data = try self.archive("""
            PRAGMA user_version=39;
            UPDATE room_master_table SET identity_hash='6257e9eadbe8b9a9c41888424126852b';
            ALTER TABLE DeletedMessageReaction ADD COLUMN isPaid INTEGER NOT NULL DEFAULT false;
            INSERT INTO DeletedMessage(fakeId,text,documentType,mediaPath) VALUES (1,'now',1,'/gallery/new.jpg');
            INSERT INTO EditedMessage(fakeId,text,documentType,mediaPath) VALUES (1,NULL,3,'/saved/before.pdf');
            INSERT INTO DeletedMessageReaction(deletedMessageId,isCustom,documentId,count,isPaid)
                VALUES (1,0,0,4,1),(1,1,888,3,0),(1,1,899,2,1);
            """)
        let parsed = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        let reactions = try XCTUnwrap(parsed.entries.first?.reactions)
        XCTAssertEqual(reactions.count, 2)
        XCTAssertEqual(reactions.first(where: { $0.value == .stars })?.count, 4)
        XCTAssertEqual(reactions.first(where: { $0.value == .custom(888) })?.count, 3)
        XCTAssertEqual(parsed.attachments["new.jpg"]?.text, "now")
        XCTAssertEqual(parsed.revisionAttachments["before.pdf"]?.revision.entry.date, 100)
        XCTAssertTrue(parsed.revisions.isEmpty)
    }

    func testRevisionFilesDoNotShadowOlderTextOrAcceptDuplicateNames() throws {
        let data = try self.archive("""
            INSERT INTO EditedMessage(messageId,text) VALUES(1,'kept');
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n+1 FROM numbers WHERE n<514)
            INSERT INTO EditedMessage(messageId,documentType,mediaPath)
                SELECT n,1,'/old/' || n || '.jpg' FROM numbers;
            INSERT INTO EditedMessage(userId,documentType,mediaPath) VALUES (9294967299,1,'/other/514.jpg');
            """)
        let parsed = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        XCTAssertEqual(parsed.revisions.map(\.entry.text), ["kept"])
        XCTAssertEqual(parsed.revisionAttachments.count, 511)
        XCTAssertNil(parsed.revisionAttachments["514.jpg"])
        XCTAssertEqual(parsed.skippedCount, 513)
    }

    func testInvalidTopicCannotJoinGeneral() throws {
        let data = try self.archive("""
            INSERT INTO DeletedMessage(text,topicId) VALUES ('general',0),('unknown',-1);
            INSERT INTO EditedMessage(text,topicId) VALUES ('general-edit',1),('unknown-edit',-1);
            """)
        let result = try AyuAndroidMessageArchive.parse(data, accountPeerId: self.owner, peerId: self.channel)
        XCTAssertEqual(result.entries.map(\.text), ["general"])
        XCTAssertEqual(result.revisions.map(\.entry.text), ["general-edit"])
        XCTAssertEqual(result.skippedCount, 2)
    }
}
