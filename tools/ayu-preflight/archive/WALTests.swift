import Foundation
import Postbox
import XCTest
import sqlcipher
@testable import TelegramCore

final class WALTests: XCTestCase {
    func testCommittedEditAndTruncatedJournalOnEveryAndroidVersion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(5_000_000_003))
        let group = PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(30))
        for version in AyuAndroidRoomVersion.allCases {
            let name = "ayu-room\(version.rawValue)"
            let url = directory.appendingPathComponent(name)
            let fixture = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "sqlite"))
            try FileManager.default.copyItem(at: fixture, to: url)
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db, """
                PRAGMA journal_mode=WAL;
                PRAGMA wal_autocheckpoint=0;
                UPDATE DeletedMessage SET text='WAL change'
                WHERE userId=5000000003 AND dialogId=-30 AND messageId=1;
                """, nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_changes(db), 1)
            let data = try Data(contentsOf: url)
            let journal = try Data(contentsOf: directory.appendingPathComponent(name + "-wal"))
            let baseline = try AyuAndroidMessageArchive.parse(data, accountPeerId: account, peerId: group)
            XCTAssertEqual(baseline.source, .checkpointOnly)
            XCTAssertEqual(baseline.entries.first(where: { $0.id.id == 1 })?.text, "Текст 'строка'\n🌳1")
            let latest = try AyuAndroidMessageArchive.parse(data, accountPeerId: account, peerId: group, writeAheadLog: journal)
            XCTAssertEqual(latest.source, .databaseAndJournal)
            XCTAssertEqual(latest.entries.first(where: { $0.id.id == 1 })?.text, "WAL change")
            XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(data, accountPeerId: account, peerId: group,
                                                                    writeAheadLog: Data(journal.dropLast())))
        }
    }
}
