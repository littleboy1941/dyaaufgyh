import Foundation
import XCTest
import Postbox
@testable import TelegramCore

final class AyuChatArchiveRowsTests: StateSyncTestCase {
    private func configure(_ edit: (inout AyuSettings) -> Void) {
        var settings = AyuSettings.default
        settings.saveDeletedTextArchive = true
        settings.showDeletedInChat = true
        edit(&settings)
        let entry = PreferencesEntry(settings)
        self.fixture.transaction { transaction -> Void in
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: entry)
        }
    }

    private func capture(_ peer: PeerId, ids: [Int32]) {
        let messages = ids.map { self.messageId(peer, $0) }
        self.fixture.transaction { transaction -> Void in
            ayuRecordDeletedMessageText(transaction: transaction, ids: messages, accountPeerId: StateSyncFixture.accountPeerId)
            transaction.deleteMessages(messages, forEachMedia: nil)
        }
    }

    func testOpenChatUpdatesOnDeletionRestorationExclusionAndClear() {
        let peer = self.seedUserChat(510)
        let id = self.messageId(peer, 14)
        XCTAssertFalse(AyuSettings.default.showDeletedInChat)
        self.configure { _ in }
        let rows = self.fixture.observe(ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: nil))
        rows.wait { $0.last == [] }
        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "snapshot")
        self.capture(peer, ids: [id.id])
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }
        self.fixture.transaction { transaction -> Void in
            XCTAssertFalse(transaction.messageExists(id: id))
        }
        let ownRows = ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: peer, peerId: peer, threadId: nil)
        XCTAssertEqual(self.fixture.wait(ownRows), [])
        self.configure { $0.showDeletedInChat = false }
        rows.wait { $0.last == [] }
        self.configure { $0.saveDeletedTextArchive = false }
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }
        self.configure { $0.deletedTextArchiveExcludedPeers = [peer] }
        rows.wait { $0.last == [] }
        self.configure { _ in }
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }
        self.configure { $0.saveDeletedInPrivateChats = false }
        rows.wait { $0.last == [] }
        self.configure { _ in }
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }

        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "restored")
        rows.wait { $0.last == [] }
        self.fixture.transaction { transaction -> Void in
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData().withUpdatedFlags([.copyProtectionEnabled]) }
        }
        rows.wait { $0.last == [] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [peer]) { _, _ in CachedUserData() }
        }
        rows.wait { $0.last?.map(\.text) == ["snapshot"] }
        self.fixture.transaction { transaction -> Void in
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        }
        rows.wait { $0.last == [] }
    }

    func testTopicAlbumFilterAndBlockedAuthorRefreshInPlace() {
        let peer = StateSyncFixture.channelPeerId(511)
        let author = self.seedUserChat(512)
        let channel = StateSyncFixture.makeChannel(id: peer, accessHash: 1, title: "Test", isBroadcast: false)
        self.fixture.seedChannel(channel, state: nil)
        self.fixture.seedChat(peerId: peer)
        self.configure {
            $0.hideMessagesFromBlockedUsers = true
            $0.archiveSearchInChats = true
        }
        let ids = [Int32(1), 2, 3, 4]
        let messages = ids.map { id in
            StoreMessage(id: self.messageId(peer, id), customStableId: nil, globallyUniqueId: nil, groupingKey: id == 4 ? nil : 87,
                         threadId: id == 1 ? nil : (id == 3 ? 15 : 1), timestamp: self.baseDate + id, flags: [.Incoming], tags: [], globalTags: [],
                         localTags: [], forwardInfo: nil, authorId: author, text: "Item \(id)", attributes: [], media: [])
        }
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
        }
        self.capture(peer, ids: ids)
        let rows = self.fixture.observe(ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: 1))
        let results = self.fixture.observe(ayuArchiveSearchResults(postbox: self.fixture.postbox, peerId: peer, threadId: 1, authorId: author,
                                                                  term: "Item", types: nil, legacyIndex: AyuArchiveSearchIndex()))
        rows.wait { $0.last?.map(\.text) == ["Item 1", "Item 2", "Item 4"] }
        results.wait { $0.last?.map(\.text) == ["Item 1", "Item 2", "Item 4"] }
        self.fixture.transaction { transaction -> Void in
            // Shared rules only apply to broadcast channels by default.
            let filters = AyuMessageFilters(enableSharedInChats: true, rules: [AyuMessageFilterRule(text: "Item 2")])
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuMessageFilters, value: PreferencesEntry(filters))
        }
        rows.wait { $0.last?.map(\.text) == ["Item 4"] }
        results.wait { $0.last?.map(\.text) == ["Item 4"] }
        let second = ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: 15)
        XCTAssertEqual(self.fixture.wait(second)?.map(\.text), ["Item 3"])
        // A corrected live caption replaces the old "Item 2" filter hit.
        // A raw snapshot-only lookup has no live state and still hides the album.
        let restored = self.messageId(peer, 2)
        let corrected = StoreMessage(id: restored, customStableId: nil, globallyUniqueId: nil, groupingKey: 87,
                                     threadId: 1, timestamp: self.baseDate + 2, flags: [.Incoming], tags: [], globalTags: [],
                                     localTags: [], forwardInfo: nil, authorId: author, text: "corrected", attributes: [], media: [])
        self.fixture.transaction { transaction -> Void in
            let _ = transaction.addMessages([corrected], location: .UpperHistoryBlock)
        }
        rows.wait { $0.last?.map(\.text) == ["Item 1", "Item 4"] }
        results.wait { $0.last?.map(\.text) == ["Item 1", "Item 4"] }
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(restored) { _ in .update(messages[1]) }
        }
        results.wait { $0.last?.map(\.text) == ["Item 4"] }
        self.fixture.transaction { transaction -> Void in
            transaction.updateMessage(restored) { _ in .update(corrected) }
        }
        results.wait { $0.last?.map(\.text) == ["Item 1", "Item 4"] }
        self.fixture.transaction { transaction -> Void in
            let snapshots = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peer))?.get(AyuDeletedTextArchive.self)
            let filters = AyuMessageFilters(enableSharedInChats: true, rules: [AyuMessageFilterRule(text: "Item 2")])
            let hits = ayuArchiveSearchHits(entries: snapshots?.entries ?? [], peerId: peer, threadId: 1, authorId: nil,
                                            term: "Item", types: nil, filters: filters, broadcast: false)
            XCTAssertEqual(hits.map(\.text), ["Item 4"])
            transaction.deleteMessages([restored], forEachMedia: nil)
        }
        rows.wait { $0.last?.map(\.text) == ["Item 4"] }
        results.wait { $0.last?.map(\.text) == ["Item 4"] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [author]) { _, _ in CachedUserData().withUpdatedIsBlocked(true) }
        }
        rows.wait { $0.last == [] }
        results.wait { $0.last == [] }
        self.fixture.transaction { transaction -> Void in
            transaction.updatePeerCachedData(peerIds: [author]) { _, _ in CachedUserData() }
        }
        rows.wait { $0.last?.map(\.text) == ["Item 4"] }
        results.wait { $0.last?.map(\.text) == ["Item 4"] }
    }

    func testOpenArchiveSearchDropsRestoredRowsEvenWhenTheNewTextDoesNotMatch() {
        let peer = self.seedUserChat(519)
        let id = self.messageId(peer, 61)
        self.configure { $0.archiveSearchInChats = true }
        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "original")
        self.capture(peer, ids: [id.id])
        let results = self.fixture.observe(ayuArchiveSearchResults(postbox: self.fixture.postbox, peerId: peer, threadId: nil, authorId: nil,
                                                                  term: "original", types: nil, legacyIndex: AyuArchiveSearchIndex()))
        results.wait { $0.last?.map(\.text) == ["original"] }
        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "changed")
        results.wait { $0.last == [] }
        self.fixture.transaction { transaction -> Void in
            transaction.deleteMessages([id], forEachMedia: nil)
        }
        results.wait { $0.last?.map(\.text) == ["original"] }
        XCTAssertEqual(results.values.map { $0.count }, [1, 0, 1])
    }

    func testImportedGroupBotSelectionTracksLocalPeersInChatAndSearch() throws {
        let group = StateSyncFixture.channelPeerId(521)
        let person = self.seedUserChat(522)
        let botId = StateSyncFixture.userPeerId(523)
        self.fixture.seedChannel(StateSyncFixture.makeChannel(id: group, accessHash: 1, title: "Test", isBroadcast: false), state: nil)
        self.fixture.seedChat(peerId: group)
        let authors: [PeerId?] = [botId, person, nil, group]
        let entries = authors.enumerated().map { index, author in
            AyuDeletedMessageArchiveEntry(id: self.messageId(group, Int32(index + 1)), text: "hit \(index + 1)",
                                          deletionDate: self.baseDate + 10, messageDate: self.baseDate + Int32(index), authorId: author)
        }
        let data = try XCTUnwrap(CodableEntry(AyuDeletedTextArchive(entries: entries)))
        self.fixture.transaction { transaction -> Void in
            transaction.putItemCacheEntry(id: ayuDeletedTextArchiveId(group), entry: data)
        }
        func select(_ onlyBots: Bool) {
            self.configure {
                $0.archiveSearchInChats = true
                $0.archiveSelection.onlySelected = onlyBots
                $0.archiveSelection.activeTypes = .botsInGroups
            }
        }
        select(false)
        let rows = self.fixture.observe(ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId,
                                                                  peerId: group, threadId: nil))
        let search = self.fixture.observe(ayuArchiveSearchResults(postbox: self.fixture.postbox, peerId: group, threadId: nil,
                                                                 authorId: nil, term: "hit", types: nil, legacyIndex: AyuArchiveSearchIndex()))
        func waitForBoth(_ expected: [String]) {
            rows.wait { $0.last?.map(\.text) == expected }
            search.wait { $0.last?.map(\.text) == expected }
        }
        waitForBoth(["hit 2", "hit 4"])
        select(true)
        waitForBoth([])
        let bot = TelegramUser(
            id: botId, accessHash: .personal(1), firstName: "Bot", lastName: nil, username: nil, phone: nil, photo: [],
            botInfo: BotUserInfo(flags: [], inlinePlaceholder: nil), restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [],
            storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil,
            subscriberCount: nil, verificationIconFileId: nil
        )
        self.fixture.seedPeers([bot])
        waitForBoth(["hit 1"])
        select(false)
        waitForBoth(["hit 2", "hit 4"])
        self.configure { $0.archiveSearchInChats = true }
        waitForBoth(["hit 1", "hit 2", "hit 3", "hit 4"])
    }

    func testArchiveSearchAppliesUnknownAuthorPolicyWithoutAnyUserObserver() throws {
        let peer = StateSyncFixture.channelPeerId(520)
        self.fixture.seedChannel(StateSyncFixture.makeChannel(id: peer, accessHash: 1, title: "Test", isBroadcast: false), state: nil)
        self.fixture.seedChat(peerId: peer)
        let entries = [
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 1), text: "hit v1", deletionDate: self.baseDate, messageDate: self.baseDate),
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 2), text: "hit channel", deletionDate: self.baseDate, messageDate: self.baseDate, authorId: peer)
        ]
        let data = try XCTUnwrap(CodableEntry(AyuDeletedTextArchive(entries: entries)))
        self.fixture.transaction { transaction -> Void in
            transaction.putItemCacheEntry(id: ayuDeletedTextArchiveId(peer), entry: data)
        }
        self.configure {
            $0.archiveSearchInChats = true
            $0.hideMessagesFromBlockedUsers = true
        }
        let results = self.fixture.observe(ayuArchiveSearchResults(postbox: self.fixture.postbox, peerId: peer, threadId: nil, authorId: nil,
                                                                  term: "hit", types: nil, legacyIndex: AyuArchiveSearchIndex()))
        results.wait { $0.last?.map(\.text) == ["hit channel"] }
        self.configure {
            $0.archiveSearchInChats = true
            $0.hideMessagesFromBlockedUsers = false
        }
        results.wait { $0.last?.map(\.text) == ["hit v1", "hit channel"] }
    }

    func testArchiveSearchPreservesAttachmentNamesAndTypesWithoutChangingTheStoredBytes() throws {
        let peer = self.seedUserChat(521)
        let payload = Data(repeating: 42, count: 64 * 1024)
        let raw = try JSONSerialization.data(withJSONObject: [
            "id": 17, "kind": "document", "mimeType": "application/pdf", "displayName": "report.pdf",
            "bytes": payload.base64EncodedString()
        ])
        let file = try JSONDecoder().decode(AyuArchivedFile.self, from: raw)
        let entries = [
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 1), text: "", deletionDate: self.baseDate,
                                          messageDate: self.baseDate, authorId: peer, file: file),
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 2), text: "", deletionDate: self.baseDate,
                                          messageDate: self.baseDate, photoData: payload, authorId: peer),
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 3), text: "caption", deletionDate: self.baseDate,
                                          messageDate: self.baseDate, authorId: peer)
        ]
        let data = try XCTUnwrap(CodableEntry(AyuDeletedTextArchive(entries: entries)))
        self.fixture.transaction { transaction -> Void in
            transaction.putItemCacheEntry(id: ayuDeletedTextArchiveId(peer), entry: data)
        }
        self.configure { $0.archiveSearchInChats = true }
        let index = AyuArchiveSearchIndex()
        func search(_ term: String, _ types: MessageTags?) -> [String]? {
            let signal = ayuArchiveSearchResults(postbox: self.fixture.postbox, peerId: peer, threadId: nil, authorId: nil,
                                                 term: term, types: types, legacyIndex: index)
            return self.fixture.wait(signal)?.map(\.text)
        }
        XCTAssertEqual(search("Report", .file), ["report.pdf"])
        XCTAssertEqual(search("", .photoOrVideo), ["Фото"])
        XCTAssertEqual(search("caption", .photo), [])
        self.fixture.transaction { transaction -> Void in
            let stored = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peer))?.get(AyuDeletedTextArchive.self)
            XCTAssertEqual(stored?.entries, entries)
        }
    }

    func testSameChatAndMessageIdsStayInTheirOwnPostboxes() throws {
        let peer = self.seedUserChat(515)
        let id = self.messageId(peer, 17)
        let other = try StateSyncFixture(name: "chat-archive-other")
        self.addTeardownBlock { let _ = other.close() }
        other.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "Second")])
        other.seedChat(peerId: peer)
        for (box, title) in [(self.fixture!, "A"), (other, "B")] {
            var settings = AyuSettings.default
            settings.saveDeletedTextArchive = true
            settings.showDeletedInChat = true
            let entry = PreferencesEntry(settings)
            box.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: title)
            box.transaction { transaction -> Void in
                transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: entry)
                ayuRecordDeletedMessageText(transaction: transaction, ids: [id], accountPeerId: StateSyncFixture.accountPeerId)
                transaction.deleteMessages([id], forEachMedia: nil)
            }
        }
        let firstRows = self.fixture.observe(ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: nil))
        let otherRows = other.observe(ayuObservedChatArchiveRows(postbox: other.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: nil))
        firstRows.wait { $0.last?.map(\.text) == ["A"] }
        otherRows.wait { $0.last?.map(\.text) == ["B"] }
        self.fixture.transaction { transaction -> Void in
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        }
        firstRows.wait { $0.last == [] }
        XCTAssertEqual(otherRows.values.last?.map(\.text), ["B"])
    }

    func testImportedRowsValidateHeaderDatesAndKeysBeforeDisplay() throws {
        let peer = self.seedUserChat(516)
        let other = self.seedUserChat(517)
        self.configure { _ in }
        func snapshot(_ id: MessageId, _ date: Int32, _ text: String) -> AyuDeletedMessageArchiveEntry {
            return AyuDeletedMessageArchiveEntry(id: id, text: text, deletionDate: self.baseDate, messageDate: date, authorId: peer)
        }
        let snapshots = [
            snapshot(self.messageId(peer, 9), self.baseDate, "nine"),
            snapshot(self.messageId(peer, 8), self.baseDate, "eight"),
            snapshot(self.messageId(peer, 8), self.baseDate, "duplicate"),
            snapshot(self.messageId(other, 7), self.baseDate, "other chat"),
            snapshot(MessageId(peerId: peer, namespace: Namespaces.Message.Local, id: 8), self.baseDate, "local"),
            snapshot(self.messageId(peer, 0), self.baseDate, "zero id"),
            snapshot(self.messageId(peer, 4), 0, "missing date"),
            snapshot(self.messageId(peer, 3), Int32.max - 1_001, "offset overflow"),
            snapshot(self.messageId(peer, 2), Int32.max, "scheduled"),
            snapshot(self.messageId(peer, 10), self.baseDate, "  \n\t"),
            snapshot(self.messageId(peer, 11), self.baseDate, String(repeating: "я", count: ayuDeletedTextArchiveTextLimit / 2 + 1)),
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 12), text: "own outgoing", deletionDate: self.baseDate,
                                          messageDate: self.baseDate, authorId: StateSyncFixture.accountPeerId),
            AyuDeletedMessageArchiveEntry(id: self.messageId(peer, 13), text: "invalid topic", deletionDate: self.baseDate,
                                          messageDate: self.baseDate, threadId: 0, authorId: peer)
        ]
        let value = try XCTUnwrap(CodableEntry(AyuDeletedTextArchive(entries: snapshots)))
        self.fixture.transaction { transaction -> Void in
            transaction.putItemCacheEntry(id: ayuDeletedTextArchiveId(peer), entry: value)
        }
        let rows = ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: nil)
        XCTAssertEqual(self.fixture.wait(rows)?.map(\.text), ["eight", "nine"])
        self.fixture.transaction { transaction -> Void in
            let stored = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peer))?.get(AyuDeletedTextArchive.self)
            XCTAssertEqual(stored?.entries, snapshots)
        }
    }

    func testFreshLookupRejectsAStaleTapEvenWhenTheIdIsReused() throws {
        let peer = self.seedUserChat(518)
        let id = self.messageId(peer, 15)
        self.configure { _ in }
        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "first")
        self.capture(peer, ids: [id.id])
        func current(_ threadId: Int64? = nil) throws -> [AyuChatArchiveRow] {
            let rows = ayuObservedChatArchiveRows(postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, peerId: peer, threadId: threadId)
            return try XCTUnwrap(self.fixture.wait(rows))
        }
        let tapped = try XCTUnwrap(current().first)
        XCTAssertFalse(try current(1).contains(tapped))
        self.configure { $0.showDeletedInChat = false }
        XCTAssertFalse(try current().contains(tapped))
        self.configure { _ in }
        XCTAssertTrue(try current().contains(tapped))
        self.fixture.transaction { transaction -> Void in
            let _ = ayuClearDeletedMessageSnapshotsAndReadPage(transaction: transaction, peerId: peer)
        }
        XCTAssertFalse(try current().contains(tapped))
        self.fixture.storeMessage(peerId: peer, id: id.id, timestamp: self.baseDate, authorId: peer, text: "replacement")
        self.capture(peer, ids: [id.id])
        let replacement = try current()
        XCTAssertEqual(replacement.first?.index, tapped.index)
        XCTAssertEqual(replacement.first?.text, "replacement")
        XCTAssertFalse(replacement.contains(tapped))
    }

    func testWindowBoundariesAndPendingRemoval() {
        let peer = self.seedUserChat(513)
        let other = self.seedUserChat(514)
        let id = self.messageId(peer, 42)
        let index = MessageIndex(id: id, timestamp: self.baseDate)
        let row = AyuChatArchiveRow(index: index, text: "Row", author: nil, threadId: 7, groupingKey: nil, hasAttachment: false)
        let older = MessageIndex(id: self.messageId(peer, 41), timestamp: self.baseDate)
        let newer = MessageIndex(id: self.messageId(peer, 43), timestamp: self.baseDate)
        func visible(in chat: PeerId, topic: Int64? = nil, lower: MessageIndex? = nil, upper: MessageIndex? = nil, excluding: Set<MessageId> = [], dates: ClosedRange<Int32>? = nil) -> Bool {
            return row.belongsToWindow(peerId: chat, threadId: topic, lower: lower, upper: upper, excluding: excluding, ignoredDates: dates)
        }
        XCTAssertTrue(visible(in: peer))
        XCTAssertTrue(visible(in: peer, topic: 7, lower: older, upper: newer))
        XCTAssertTrue(visible(in: peer, lower: index, upper: index))
        XCTAssertTrue(visible(in: peer, excluding: [self.messageId(other, id.id)]))
        XCTAssertFalse(visible(in: peer, lower: newer, upper: older))
        XCTAssertFalse(visible(in: other))
        XCTAssertFalse(visible(in: peer, topic: 1))
        XCTAssertFalse(visible(in: peer, lower: newer))
        XCTAssertFalse(visible(in: peer, upper: older))
        XCTAssertFalse(visible(in: peer, excluding: [id]))
        XCTAssertFalse(visible(in: peer, dates: self.baseDate ... self.baseDate))
    }
}
