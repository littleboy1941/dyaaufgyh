import Foundation
import Postbox
import XCTest
@testable import TelegramCore

final class AyuSavedReactionTests: XCTestCase {
    private let owner = StateSyncFixture.userPeerId(601)
    private let other = StateSyncFixture.userPeerId(602)
    private let star = MessageReaction.Reaction.builtin("⭐")

    func testProjectionToggleAndSubscriptionPreserveServerAndLegacyValues() throws {
        let box = try StateSyncFixture(name: "local-tag-projection")
        defer { XCTAssertTrue(box.close()) }
        box.seedPeers([StateSyncFixture.makeUser(id: self.owner, accessHash: 1, firstName: "A")])
        box.seedChat(peerId: self.owner)
        box.storeMessage(peerId: self.owner, id: 8, timestamp: 60, authorId: self.owner, text: "Note", incoming: false)
        let id = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: 8)
        let message = try XCTUnwrap(box.message(id))
        var settings = AyuSettings.default
        settings.localPremium = true
        var storage = AyuLocalSavedTags(peerId: self.owner.toInt64())
        storage.messages[8] = .init(reactions: [self.star, self.star, .stars, .custom(7)], serverAttributeData: Data([31]), threadId: nil, timestamp: 60)
        settings.ayuLocalSavedTags = storage
        let reloaded = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertNil(reloaded.ayuSavedReactions(for: self.owner, isPremium: true))
        XCTAssertNil(reloaded.ayuSavedReactions(for: self.owner, isPremium: nil))
        XCTAssertNil(reloaded.ayuSavedReactions(for: self.other, isPremium: false))
        var local = try XCTUnwrap(reloaded.ayuSavedReactions(for: self.owner, isPremium: false))
        XCTAssertEqual(local.reactions(for: message), [self.star, .custom(7)])
        XCTAssertFalse(local.update(.stars, on: message))
        XCTAssertFalse(local.update(.custom(0), on: message))
        XCTAssertFalse(local.update(self.star, on: message, selected: true))
        XCTAssertFalse(local.rename(self.star, title: "1234567890123"))
        XCTAssertTrue(local.rename(self.star, title: "  Учёба  "))
        XCTAssertEqual(local.tags.tags.first(where: { $0.reaction == self.star })?.title, "Учёба")
        XCTAssertEqual(local.tags.tags.first(where: { $0.reaction == self.star })?.count, 1)
        let displayed = local.applying(to: message)
        XCTAssertNotEqual(displayed.stableVersion, message.stableVersion)
        XCTAssertEqual(displayed.stableVersion, local.applying(to: message).stableVersion)
        XCTAssertEqual(displayed.reactionsAttribute?.reactions.map(\.value), [self.star, .custom(7)])
        XCTAssertEqual(displayed.reactionsAttribute?.isTags, true)
        XCTAssertNil(box.message(id)?.reactionsAttribute)
        XCTAssertTrue(local.update(self.star, on: message, selected: false))
        XCTAssertFalse(local.update(self.star, on: message, selected: false))
        XCTAssertEqual(local.reactions(for: message), [.custom(7)])
        XCTAssertTrue(local.update(.custom(7), on: message))
        XCTAssertTrue(local.tags.tags.isEmpty)
        XCTAssertEqual(reloaded.ayuLocalSavedTags, storage)
        settings.localPremium = false
        XCTAssertNil(settings.ayuSavedReactions(for: self.owner, isPremium: false))
    }

    func testSelectionSearchAndCountsOnlyUseMatchingLiveMessages() throws {
        let box = try StateSyncFixture(name: "local-tag-search")
        defer { XCTAssertTrue(box.close()) }
        box.seedPeers([StateSyncFixture.makeUser(id: self.owner, accessHash: 1, firstName: "A")])
        box.seedChat(peerId: self.owner)
        var settings = AyuSettings.default
        settings.localPremium = true
        var local = try XCTUnwrap(settings.ayuSavedReactions(for: self.owner, isPremium: false))
        var messages: [MessageId: Message] = [:]
        for id: Int32 in [1, 2] {
            box.storeMessage(peerId: self.owner, id: id, timestamp: id * 60, authorId: self.owner, text: id == 1 ? "Документ" : "Фото", incoming: false)
            let key = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: id)
            let message = try XCTUnwrap(box.message(key))
            messages[key] = message
            XCTAssertTrue(local.update(self.star, on: message, selected: true))
        }
        let a = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: 1)
        let b = MessageId(peerId: self.other, namespace: Namespaces.Message.Cloud, id: 1)
        let foreign = try XCTUnwrap(messages[a]).withUpdatedId(id: b)
        XCTAssertFalse(local.update(self.star, on: foreign))
        XCTAssertNil(local.selection([a, b], loadGroup: { [messages[$0] ?? foreign] }))
        XCTAssertEqual(local.selection(Set(messages.keys), loadGroup: { [messages[$0] ?? foreign] })?.count, 2)
        XCTAssertTrue(local.search(reactions: [self.star], threadId: self.other.toInt64(), query: "", load: { messages[$0] }).isEmpty)
        XCTAssertEqual(local.search(reactions: [self.star], threadId: self.owner.toInt64(), query: " док ", load: { messages[$0] }).map(\.id), [a])
        XCTAssertEqual(local.search(reactions: [self.star], threadId: nil, query: "", load: { messages[$0] }).map { $0.id.id }, [2, 1])
        XCTAssertTrue(local.search(reactions: [.custom(7)], threadId: nil, query: "", load: { messages[$0] }).isEmpty)
        XCTAssertTrue(local.search(reactions: [.stars], threadId: nil, query: "", load: { messages[$0] }).isEmpty)
        XCTAssertTrue(local.search(reactions: [], threadId: nil, query: "", load: { messages[$0] }).isEmpty)
        XCTAssertTrue(local.search(reactions: [self.star], threadId: nil, query: "", fromId: self.other, load: { messages[$0] }).isEmpty)
        XCTAssertTrue(local.search(reactions: [self.star], threadId: nil, query: "", tags: .file, load: { messages[$0] }).isEmpty)
        XCTAssertEqual(local.search(reactions: [self.star], threadId: nil, query: "", fromId: self.owner, minDate: 60, maxDate: 60, load: { messages[$0] }).map(\.id), [a])
        XCTAssertTrue(local.update(.custom(9), on: try XCTUnwrap(messages[a])))
        XCTAssertEqual(local.search(reactions: [self.star, .custom(9)], threadId: nil, query: "", load: { messages[$0] }).map(\.id), [a])
        XCTAssertEqual(local.tags(threadId: nil, messages: messages).tags.first?.count, 2)
        messages[a] = foreign
        XCTAssertEqual(local.tags(threadId: nil, messages: messages).tags.first?.count, 1)
        messages.removeValue(forKey: a)
        XCTAssertTrue(local.search(reactions: [self.star], threadId: nil, query: "Док", load: { messages[$0] }).isEmpty)
    }

    func testAlbumUsesOneTagRowPerTopicEvenWhenOnlyLastPhotoIsSelected() throws {
        let box = try StateSyncFixture(name: "local-tag-album")
        defer { XCTAssertTrue(box.close()) }
        box.seedPeers([StateSyncFixture.makeUser(id: self.owner, accessHash: 1, firstName: "A")])
        box.seedChat(peerId: self.owner)
        let owner = self.owner
        let other = self.other
        let ids = [Int32(11), 12, 13].map { MessageId(peerId: owner, namespace: Namespaces.Message.Cloud, id: $0) }
        let rows = ids.map { id in
            StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: 88,
                threadId: id.id == 11 ? other.toInt64() : owner.toInt64(), timestamp: id.id, flags: [],
                tags: [.photoOrVideo], globalTags: [], localTags: [], forwardInfo: nil, authorId: owner,
                text: "Альбом", attributes: [], media: [])
        }
        let group = try XCTUnwrap(box.transaction { transaction -> [Message] in
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
            return transaction.getMessageGroup(ids[2]) ?? []
        })
        var settings = AyuSettings.default
        settings.localPremium = true
        var local = try XCTUnwrap(settings.ayuSavedReactions(for: owner, isPremium: false))
        let selected = try XCTUnwrap(local.selection([ids[2]], loadGroup: { _ in group }))
        XCTAssertEqual(selected.map(\.id), [ids[1]])
        XCTAssertEqual(local.selection(Set(ids), loadGroup: { _ in group })?.map(\.id), [ids[0], ids[1]])
        XCTAssertNil(local.selection([ids[2]], loadGroup: { _ in group.filter { $0.id != ids[2] } }))
        let first = try XCTUnwrap(selected.first)
        XCTAssertTrue(local.update(self.star, on: first))
        let messages = Dictionary(uniqueKeysWithValues: group.map { ($0.id, $0) })
        XCTAssertTrue(local.tags(threadId: other.toInt64(), messages: messages).tags.isEmpty)
        XCTAssertEqual(local.tags(threadId: owner.toInt64(), messages: messages).tags.first?.count, 1)
        XCTAssertEqual(local.search(reactions: [self.star], threadId: owner.toInt64(), query: "альбом", tags: .photoOrVideo, load: { messages[$0] }).map(\.id), [ids[1]])
    }

    func testProjectionLeavesRealReactionsAndOtherAccountsUnchanged() throws {
        let box = try StateSyncFixture(name: "local-tag-server")
        defer { XCTAssertTrue(box.close()) }
        box.seedPeers([StateSyncFixture.makeUser(id: self.owner, accessHash: 1, firstName: "A")])
        box.seedChat(peerId: self.owner)
        box.storeMessage(peerId: self.owner, id: 7, timestamp: 60, authorId: self.owner, text: "Test", incoming: false)
        let id = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: 7)
        let base = try XCTUnwrap(box.message(id))
        var settings = AyuSettings.default
        settings.localPremium = true
        var local = try XCTUnwrap(settings.ayuSavedReactions(for: self.owner, isPremium: false))
        XCTAssertTrue(local.update(self.star, on: base))
        let server = ReactionsMessageAttribute(canViewList: false, isTags: false,
            reactions: [MessageReaction(value: .builtin("❤️"), count: 5, chosenOrder: nil)], recentPeers: [], topPeers: [])
        let message = base.withUpdatedAttributes([server])
        XCTAssertTrue(local.applying(to: message) === message)
        XCTAssertFalse(local.update(self.star, on: message))
        let foreign = base.withUpdatedId(id: MessageId(peerId: self.other, namespace: id.namespace, id: id.id))
        XCTAssertTrue(local.applying(to: foreign) === foreign)
        let scheduled = base.withUpdatedId(id: MessageId(peerId: self.owner, namespace: Namespaces.Message.ScheduledCloud, id: id.id))
        XCTAssertTrue(local.applying(to: scheduled) === scheduled)
        XCTAssertFalse(local.update(self.star, on: scheduled))
    }
}
