import Foundation
import XCTest
import Postbox
@testable import TelegramCore

final class AyuAndroidRoomExportTests: XCTestCase {
    private let owner = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(5_000_000_003))
    private let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(4_300_000_242))
    private let sender = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(123))

    private func row(peer: PeerId, text: String = "Цитата ' и 🌲\nстрока", from: PeerId? = nil) -> AyuAndroidRoomExport.Row {
        let id = MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: 8)
        return .init(snapshot: AyuDeletedMessageArchiveEntry(id: id, text: text,
            deletionDate: 700, messageDate: 100, threadId: peer == channel ? 15 : nil, authorId: from),
            edits: [AyuEditHistoryEntry(text: "Первая", date: 100), AyuEditHistoryEntry(text: "Вторая", date: 200)])
    }

    func testEveryExportVersionRoundTripsInTheReader() throws {
        for version in AyuAndroidRoomVersion.allCases {
            for peer in [sender, channel, PeerId(namespace: Namespaces.Peer.CloudGroup, id: ._internalFromInt64Value(17))] {
                let value = row(peer: peer, from: sender)
                let data = try AyuAndroidRoomExport.encode([value], accountId: owner, peerId: peer, version: version)
                XCTAssertEqual(data[63], version.rawValue)
                let archive = try AyuAndroidMessageArchive.parse(data, accountPeerId: owner, peerId: peer)
                XCTAssertEqual(archive.entries.count, 1)
                let item = try XCTUnwrap(archive.entries.first)
                XCTAssertEqual(item.id, value.snapshot.id)
                XCTAssertEqual(item.authorId, sender)
                XCTAssertEqual(item.threadId, value.snapshot.threadId)
                XCTAssertEqual(item.text, value.snapshot.text)
                XCTAssertEqual(item.messageDate, 100)
                XCTAssertEqual(item.deletionDate, 700)
                XCTAssertEqual(archive.revisions.map { $0.entry.date }.sorted(), [100, 200])
                XCTAssertEqual(Set(archive.revisions.map { $0.entry.text }), ["Первая", "Вторая"])
                XCTAssertTrue(archive.attachments.isEmpty)
                XCTAssertTrue(archive.revisionAttachments.isEmpty)
            }
        }
    }

    func testWrongScopeDuplicatesAndInvalidTextFail() {
        let value = row(peer: channel)
        for rows in [[value, value], [row(peer: sender)], [row(peer: channel, from: owner)],
                     [row(peer: channel, text: " \n")], [row(peer: channel, text: "a\0b")]] {
            XCTAssertThrowsError(try AyuAndroidRoomExport.encode(rows, accountId: owner, peerId: channel, version: .current))
        }
        XCTAssertThrowsError(try AyuAndroidRoomExport.encode([row(peer: sender, from: channel)], accountId: owner, peerId: sender, version: .current))
    }
}
