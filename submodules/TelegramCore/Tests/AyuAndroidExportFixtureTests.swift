import Foundation
import Postbox
import XCTest
@testable import TelegramCore

// These are unmodified outputs of AyuData.exportToTemp from AyuGram Android
// 13.1.1 (72379) on API 30, generated with synthetic rows in a separate UID.
final class AyuAndroidExportFixtureTests: XCTestCase {
    private let accounts = [Int64(5_000_000_003), 5_000_000_005].map {
        PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value($0))
    }
    private let direct = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(4_300_000_242))
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(4_300_000_242))
    private let group = PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(30))

    private func check(_ archive: AyuAndroidMessageArchive, peer: PeerId) throws {
        XCTAssertEqual(archive.source, .database)
        XCTAssertEqual(archive.skippedCount, 0)
        XCTAssertEqual(archive.entries.count, 20)
        XCTAssertEqual(archive.revisions.count, 20)
        XCTAssertTrue(archive.attachments.isEmpty)
        XCTAssertTrue(archive.revisionAttachments.isEmpty)
        for number in Int32(1)...20 {
            let id = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: number)
            let entry = try XCTUnwrap(archive.entries.first { $0.id == id })
            let revision = try XCTUnwrap(archive.revisions.first { $0.id == id })
            let date: Int32 = 1_731_000_000 + number
            let sender = peer == direct ? direct : PeerId(
                namespace: number.isMultiple(of: 2) ? Namespaces.Peer.CloudUser : Namespaces.Peer.CloudChannel,
                id: ._internalFromInt64Value(7_000_000_000 + Int64(number))
            )
            let topic: Int64? = peer == direct ? nil : 31
            XCTAssertEqual(entry.authorId, sender)
            XCTAssertEqual(entry.threadId, topic)
            XCTAssertEqual(entry.messageDate, date)
            XCTAssertEqual(entry.deletionDate, date + 3)
            XCTAssertEqual(entry.text, "Текст 'строка'\n🌳\(number)")
            XCTAssertEqual(revision.authorId, sender)
            XCTAssertEqual(revision.threadId, topic)
            XCTAssertEqual(revision.messageDate, date)
            XCTAssertEqual(revision.entry.date, date + 2)
            XCTAssertEqual(revision.entry.text, "Правка 'строка'\n🌳\(number)")
        }
    }

    func testAndroidExportsAndSingleChatRoundTrip() throws {
        let bundle = Bundle(for: AyuAndroidExportFixtureTests.self)
        for version in AyuAndroidRoomVersion.allCases {
            let name = "ayu-room\(version.rawValue)"
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "sqlite"), name)
            let data = try Data(contentsOf: url)
            XCTAssertEqual(data[63], version.rawValue)
            for account in accounts {
                for peer in [direct, channel, group] {
                    let parsed = try AyuAndroidMessageArchive.parse(data, accountPeerId: account, peerId: peer)
                    try self.check(parsed, peer: peer)
                }
            }

            let archive = try AyuAndroidMessageArchive.parse(data, accountPeerId: accounts[0], peerId: group)
            let rows = archive.entries.map { entry in
                let edits = archive.revisions.filter { $0.id == entry.id }.map { $0.entry }
                return AyuAndroidRoomExport.Row(snapshot: entry, edits: edits)
            }
            let output = try AyuAndroidRoomExport.encode(rows, accountId: accounts[0], peerId: group, version: version)
            XCTAssertEqual(output[63], version.rawValue)
            try self.check(AyuAndroidMessageArchive.parse(output, accountPeerId: accounts[0], peerId: group), peer: group)
            XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(output, accountPeerId: accounts[1], peerId: group))
            XCTAssertThrowsError(try AyuAndroidMessageArchive.parse(output, accountPeerId: accounts[0], peerId: channel))
        }
    }
}
