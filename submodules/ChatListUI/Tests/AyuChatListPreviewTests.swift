import XCTest
import Postbox
import TelegramCore
@testable import ChatListUI

final class AyuChatListPreviewTests: XCTestCase {
    private let accountId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(10))
    private let groupId = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(20))

    private var group: EnginePeer {
        return EnginePeer(TelegramGroup(id: self.groupId, title: "Test", photo: [], participantCount: 2, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0))
    }

    private func folder(_ id: Int32) -> ChatListFilter {
        let title = ChatFolderTitle(text: String(id), entities: [], enableAnimations: false)
        let data = ChatListFilterData(isShared: false, hasSharedLinks: false, categories: [], excludeMuted: false, excludeRead: false, excludeArchived: false, includePeers: ChatListFilterIncludePeers(), excludePeers: [], color: nil)
        return .filter(id: id, title: title, emoticon: nil, data: data)
    }

    func testAllChatsPlacementIsLocalAndAlwaysReachable() {
        XCTAssertNil(ayuChatListFolderLimit(isPremium: nil, position: nil, maxFolders: 2))
        XCTAssertNil(ayuChatListFolderLimit(isPremium: true, position: 4, maxFolders: 2))
        XCTAssertEqual(ayuChatListFolderLimit(isPremium: nil, position: 4, maxFolders: 2), 2)
        XCTAssertEqual(ayuChatListFolderLimit(isPremium: false, position: nil, maxFolders: -1), 0)
        let items: [(ChatListFilter, Int, Bool)] = [(self.folder(2), 3, true), (.allChats, 0, false), (self.folder(3), 4, false), (self.folder(4), 1, false)]
        func order(_ position: Int?, _ limit: Int32?) -> [Int32] {
            return ayuOrderedChatListFilterItems(items, position: position, folderLimit: limit).map { $0.0.id }
        }
        XCTAssertEqual(order(nil, nil), [2, 0, 3, 4])
        XCTAssertEqual(order(nil, 2), [0, 2, 3, 4])
        XCTAssertEqual(order(-1, 2), [0, 2, 3, 4])
        XCTAssertEqual(order(1, nil), [2, 0, 3, 4])
        XCTAssertEqual(order(2, nil), [2, 3, 0, 4])
        XCTAssertEqual(order(Int.max, nil), [2, 3, 4, 0])
        XCTAssertEqual(order(Int.max, 2), [2, 3, 0, 4])
        XCTAssertEqual(order(3, 0), [0, 2, 3, 4])
        XCTAssertEqual(ayuOrderedChatListFilterItems([], position: Int.max, folderLimit: 2).map { $0.0.id }, [0])
        XCTAssertEqual(ayuOrderedChatListFilterItems([(self.folder(3), 9, true)], position: nil, folderLimit: nil).map { $0.0.id }, [0, 3])
        let duplicate = items + [(.allChats, 0, false)]
        let normalized = ayuOrderedChatListFilterItems(duplicate, position: 2, folderLimit: 1)
        XCTAssertEqual(normalized.map { $0.0.id }, [2, 0, 3, 4])
        XCTAssertEqual(normalized.map { $0.1 }, [3, 0, 4, 1])
        XCTAssertEqual(normalized.map { $0.2 }, [true, false, false, false])
    }

    func testAllChatsDragNeedsAnExplicitPositionOrLocalMode() {
        let visible: [Int32] = [2, 3, 0]
        let moved = ayuFolderDragOrder(visible: visible, reordered: [2, 0, 3, 4], movedAllChats: true, position: Int.max)
        XCTAssertEqual(moved.position, 1)
        XCTAssertEqual(moved.ids, [2, 0, 3])
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [0, 2, 3], movedAllChats: false, position: Int.max).position, Int.max)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [0, 2, 3], movedAllChats: true, position: nil).position, nil)
        XCTAssertEqual(ayuFolderDragOrder(visible: [0, 2, 3], reordered: [2, 0, 3], movedAllChats: true, position: nil, allowFirstLocalMove: true).position, 1)
        XCTAssertNil(ayuFolderDragOrder(visible: [0, 2, 3], reordered: [2, 0, 3], movedAllChats: false, position: nil, allowFirstLocalMove: true).position)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [2, 3, 4, 0], movedAllChats: true, position: Int.max).position, Int.max)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [2, 3, 4, 0], movedAllChats: true, position: 5).position, 5)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [0, 2], movedAllChats: true, position: 2).position, 2)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: [4, 3, 3, 0, 2], movedAllChats: true, position: 2).ids, [3, 0, 2])
    }

    func testFolderEditorKeepsLocalAndSyncedMovesSeparate() {
        let moveAll = AyuFolderOrderDraft(previous: nil, initial: [0, 2, 3, 4], reordered: [2, 3, 4, 0], draggedId: 0, local: true, limit: 2)
        XCTAssertEqual(moveAll.ids, [2, 3, 0, 4])
        XCTAssertNil(ayuFolderSyncOrder(original: moveAll.original, reordered: moveAll.ids, keepAllChats: true))
        let moveFolder = AyuFolderOrderDraft(previous: moveAll, initial: moveAll.ids, reordered: [3, 0, 2, 4], draggedId: 2, local: true, limit: 2)
        XCTAssertEqual(moveFolder.original, [0, 2, 3, 4])
        XCTAssertEqual(moveFolder.ids, [3, 2, 0, 4])
        XCTAssertEqual(ayuFolderSyncOrder(original: moveFolder.original, reordered: moveFolder.ids, keepAllChats: true), [3, 2, 4])
        XCTAssertTrue(moveFolder.movedAllChats)
        let filters: [ChatListFilter] = [.allChats, self.folder(2), self.folder(3), self.folder(4)]
        XCTAssertEqual(ayuServerFolderOrder(filters, reorderedIds: moveFolder.ids, keepAllChats: true).map(\.id), [0, 3, 2, 4])
        let synced = AyuFolderOrderDraft(previous: nil, initial: [2, 0, 3], reordered: [0, 3, 2], draggedId: 2, local: false, limit: nil)
        XCTAssertEqual(synced.ids, [0, 3, 2])
        XCTAssertFalse(synced.movedAllChats)
    }

    func testFolderCrossingAllChatsAndReturningToStart() throws {
        let editor = AyuFolderOrderDraft(previous: nil, initial: [0, 2, 3], reordered: [2, 0, 3], draggedId: 2, local: false, limit: nil)
        XCTAssertFalse(editor.movedAllChats)
        XCTAssertEqual(ayuFolderSyncOrder(original: editor.original, reordered: editor.ids, keepAllChats: false), [2, 0, 3])
        XCTAssertNil(ayuFolderSyncOrder(original: editor.original, reordered: editor.ids, keepAllChats: true))
        // Drag out and back. Another device can change the order while this editor is open.
        let all = AnyHashable(Int32.min)
        let a = AnyHashable(Int32(2))
        let b = AnyHashable(Int32(3))
        var session = AyuFolderTabReordering()
        session.update(isEditing: true, tabs: [all, a, b])
        session.beginDrag()
        session.updateDrag([all, b, a])
        session.endDrag(a)
        session.update(isEditing: true, tabs: [b, all, a])
        session.beginDrag()
        session.updateDrag([all, a, b])
        session.endDrag(a)
        let moves = try XCTUnwrap(ayuFolderTabMoves(session))
        XCTAssertEqual(moves.original, [0, 2, 3])
        XCTAssertNil(ayuFolderSyncOrder(original: moves.original, reordered: moves.ids, keepAllChats: false))
        XCTAssertNil(ayuFolderSyncOrder(original: moves.original, reordered: moves.ids, keepAllChats: true))
        XCTAssertNil(ayuFolderSyncOrder(original: [0, 2, 3], reordered: [9, 0, 3], keepAllChats: false))
        XCTAssertEqual(ayuFolderSyncOrder(original: [0, 2, 3, 4], reordered: [9, 3, 3, 0, 2], keepAllChats: true), [3, 2])
    }

    func testFolderTabsKeepExplicitAllChatsDropAcrossGesturesAndClearWhenDone() throws {
        let all = AnyHashable(Int32.min)
        let a = AnyHashable(Int32(2))
        let b = AnyHashable(Int32(3))
        let c = AnyHashable(Int32(4))
        let start = [all, a, b, c]
        var session = AyuFolderTabReordering()
        session.update(isEditing: true, tabs: start)
        session.beginDrag()
        session.updateDrag([a, b, all, c])
        session.endDrag(all)
        session.update(isEditing: true, tabs: start)
        session.beginDrag()
        session.updateDrag([b, all, a, c])
        session.endDrag(a)
        // A tap without a move must not replace the first explicit drop.
        session.beginDrag()
        session.endDrag(all)
        let moves = try XCTUnwrap(ayuFolderTabMoves(session))
        XCTAssertEqual(moves.ids, [3, 0, 2, 4])
        XCTAssertEqual(moves.allChatsDrop, [2, 3, 0, 4])
        XCTAssertEqual(moves.original, [0, 2, 3, 4])
        let visible: [Int32] = [0, 2, 3, 4]
        let local = ayuFolderDragOrder(visible: visible, reordered: moves.ids, movedAllChats: true, position: nil, allowFirstLocalMove: true, allChatsDrop: moves.allChatsDrop)
        XCTAssertEqual(local.position, 2)
        let initial: [ChatListFilter] = [.allChats, self.folder(2), self.folder(3), self.folder(4)]
        let updated = ayuServerFolderOrder(initial, reorderedIds: local.ids, keepAllChats: true)
        XCTAssertEqual(updated.map(\.id), [0, 3, 2, 4])
        let shown = ayuOrderedChatListFilterItems(updated.map { ($0, 0, false) }, position: local.position, folderLimit: 2)
        XCTAssertEqual(shown.map { $0.0.id }, [3, 2, 0, 4])
        let synced = ayuFolderDragOrder(visible: visible, reordered: moves.ids, movedAllChats: true, position: nil, allChatsDrop: moves.allChatsDrop)
        XCTAssertNil(synced.position)
        XCTAssertEqual(ayuServerFolderOrder(initial, reorderedIds: synced.ids, keepAllChats: false).map(\.id), [3, 0, 2, 4])

        session.beginDrag()
        session.updateDrag([b, a, c, all])
        session.endDrag(all)
        XCTAssertEqual(ayuFolderTabMoves(session)?.allChatsDrop, [3, 2, 4, 0])
        session.beginDrag()
        session.update(isEditing: false, tabs: start)
        session.updateDrag([a, b, all, c])
        session.endDrag(all)
        XCTAssertNil(session.ids)
        XCTAssertNil(session.initialIds)
        XCTAssertTrue(session.lastDropOrders.isEmpty)
        XCTAssertNil(ayuFolderTabMoves(session))
        session.update(isEditing: true, tabs: [c, a, b, all])
        XCTAssertEqual(session.ids, [c, a, b, all])
        session.beginDrag()
        session.updateDrag([a, b, all, c])
        session.endDrag(c)
        let next = try XCTUnwrap(ayuFolderTabMoves(session))
        XCTAssertEqual(next.original, [4, 2, 3, 0])
        XCTAssertEqual(ayuFolderSyncOrder(original: next.original, reordered: next.ids, keepAllChats: true), [2, 3, 4])
        XCTAssertNil(next.allChatsDrop)
    }

    func testLastAllChatsDropDiscardsRemovedTabsAndRejectsAnIncompleteSnapshot() {
        let visible: [Int32] = [0, 2, 3]
        let reordered: [Int32] = [3, 0, 2, 4]
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: reordered, movedAllChats: true, position: 0, allChatsDrop: [2, 3, 4, 0]).position, 2)
        XCTAssertEqual(ayuFolderDragOrder(visible: visible, reordered: reordered, movedAllChats: true, position: 0, allChatsDrop: [2, 0, 4]).position, 0)
    }

    func testReorderingDoesNotSyncLocalOrHiddenSlots() {
        let current: [ChatListFilter] = [self.folder(2), .allChats, self.folder(3), self.folder(4)]
        XCTAssertEqual(ayuServerFolderOrder(current, reorderedIds: [2, 3, 4, 0], keepAllChats: true), current)
        XCTAssertEqual(ayuServerFolderOrder(current, reorderedIds: [4, 9, 0, 4, 2], keepAllChats: true).map(\.id), [4, 0, 3, 2])
        XCTAssertEqual(ayuServerFolderOrder(current, reorderedIds: [4, 0, 2], keepAllChats: false).map(\.id), [4, 0, 3, 2])
        XCTAssertEqual(ayuServerFolderOrder(current, reorderedIds: [0, 4, 3, 2], keepAllChats: false).map(\.id), [0, 4, 3, 2])
    }

    func testProxySponsorAndPublicServiceAnnouncementsAreDistinct() {
        XCTAssertFalse(ayuShowsChatListPromotion(.proxy, disableAds: true))
        XCTAssertTrue(ayuShowsChatListPromotion(.proxy, disableAds: false))
        for hide in [false, true] {
            XCTAssertTrue(ayuShowsChatListPromotion(.psa(type: "alert", message: nil), disableAds: hide))
            XCTAssertTrue(ayuShowsChatListPromotion(.psa(type: "info", message: "test"), disableAds: hide))
        }
    }

    private func message(peer: EnginePeer? = nil, id: Int32 = 1, incoming: Bool = true, album: Int64? = nil, topic: Int64? = nil, text: String = "", attributes: [EngineMessage.Attribute] = [], media: [EngineMedia] = []) -> EngineMessage {
        let chat = peer ?? self.group
        return EngineMessage(
            stableId: UInt32(id), stableVersion: 0, id: MessageId(peerId: chat.id, namespace: Namespaces.Message.Cloud, id: id),
            globallyUniqueId: nil, groupingKey: album, groupInfo: nil, threadId: topic, timestamp: 0,
            flags: incoming ? [.Incoming] : [], tags: [], globalTags: [], localTags: [], customTags: [],
            forwardInfo: nil, author: nil, text: text, attributes: attributes, media: media, peers: [chat.id: chat],
            associatedMessages: [:], associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:]
        )
    }

    private func placeholder(_ message: EngineMessage, rule: String, row: EngineRenderedPeer? = nil) -> String? {
        let filters = AyuMessageFilters(rules: [AyuMessageFilterRule(peerId: self.groupId.toInt64(), text: rule)])
        var evaluation: AyuMessageFilterEvaluation? = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        return ayuChatListPreviewPlaceholder(messages: [message], peer: row ?? EngineRenderedPeer(peer: self.group), accountPeerId: self.accountId, evaluation: &evaluation)
    }

    func testEmojiSelectorsAndOrdinaryText() {
        let rule = "<type>19</type>"
        let emoji = self.message(text: "😃")
        XCTAssertEqual(self.placeholder(emoji, rule: rule), ayuChatListFilterPlaceholder)
        XCTAssertEqual(self.placeholder(emoji, rule: "😃"), ayuChatListFilterPlaceholder)
        XCTAssertNil(self.placeholder(emoji, rule: "<type>0</type>"))
        XCTAssertEqual(self.placeholder(self.message(text: "😃 \n👩🏾‍💻"), rule: rule), ayuChatListFilterPlaceholder)
        XCTAssertNil(self.placeholder(self.message(text: "Фото 😃"), rule: rule))
        XCTAssertNil(self.placeholder(self.message(text: "  "), rule: rule))
        XCTAssertNil(self.placeholder(self.message(text: "123"), rule: rule))
        let custom = TextEntitiesMessageAttribute(entities: [MessageTextEntity(range: 0 ..< 2, type: .CustomEmoji(stickerPack: nil, fileId: 42))])
        XCTAssertEqual(self.placeholder(self.message(text: "😃", attributes: [custom]), rule: rule), ayuChatListFilterPlaceholder)
        let bold = TextEntitiesMessageAttribute(entities: [MessageTextEntity(range: 0 ..< 2, type: .Bold)])
        XCTAssertNil(self.placeholder(self.message(text: "😃", attributes: [bold]), rule: rule))
        let dice = self.message(media: [.dice(TelegramMediaDice(emoji: "🎲"))])
        XCTAssertEqual(self.placeholder(dice, rule: "<type>15</type>"), ayuChatListFilterPlaceholder)
        XCTAssertNil(self.placeholder(dice, rule: rule))
    }

    func testPhotoWithoutCaptionKeepsOriginalMedia() {
        let image = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: 42), representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        let photo = self.message(media: [.image(image)])
        let captioned = self.message(text: "😃", media: [.image(image)])
        XCTAssertNil(self.placeholder(captioned, rule: "<type>19</type>"))
        XCTAssertEqual(self.placeholder(captioned, rule: "<type>1</type>"), ayuChatListFilterPlaceholder)
        XCTAssertEqual(self.placeholder(photo, rule: "<type>1</type>"), ayuChatListFilterPlaceholder)
        XCTAssertNil(self.placeholder(photo, rule: "1"))
        XCTAssertNil(self.placeholder(self.message(incoming: false, media: [.image(image)]), rule: "<type>1</type>"))
        XCTAssertEqual(self.placeholder(self.message(album: 7, media: [.image(image)]), rule: "<type>1</type>"), ayuChatListFilterPlaceholder)
        XCTAssertTrue((photo.media.first as? TelegramMediaImage) === image)
    }

    func testAlbumVisibilityFollowsCaptionEditsAndSearchPages() {
        let first = self.message(id: 1, album: 7)
        let edited = self.message(id: 2, album: 7, text: "ok")
        let hit = self.message(id: 2, album: 7, text: "block")
        let otherAlbum = self.message(id: 3, album: 8)
        let outgoing = self.message(id: 4, incoming: false, album: 7)
        let standalone = self.message(id: 5)
        let filters = AyuMessageFilters(rules: [AyuMessageFilterRule(peerId: self.groupId.toInt64(), text: "block")])
        let matcher = AyuMessageFilterMatcher(filters: filters)
        var evaluation = AyuMessageFilterEvaluation(matcher: matcher)
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [first]).isEmpty)
        for page in [[first, hit], [hit, first], [edited, first, hit, first, otherAlbum, outgoing, standalone]] {
            XCTAssertEqual(evaluation.hiddenMessageIds(in: page), Set([first.id, hit.id]))
        }
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [first, edited]).isEmpty)
        let cached = [first.id: [first, hit]]
        XCTAssertEqual(evaluation.hiddenMessageIds(in: [first], localAlbums: cached), Set([first.id]))
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [first, edited], localAlbums: cached).isEmpty)
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [first], localAlbums: cached, ignoreSibling: { $0 == hit.id }).isEmpty)
        var preview: AyuMessageFilterEvaluation? = AyuMessageFilterEvaluation(matcher: matcher)
        let row = EngineRenderedPeer(peer: self.group)
        XCTAssertEqual(ayuChatListPreviewPlaceholder(messages: [hit, first], peer: row, accountPeerId: self.accountId, evaluation: &preview), ayuChatListFilterPlaceholder)
        XCTAssertEqual(ayuChatListPreviewPlaceholder(messages: [first], peer: row, accountPeerId: self.accountId, albums: [first.id: [hit, first]], evaluation: &preview), ayuChatListFilterPlaceholder)
        XCTAssertNil(ayuChatListPreviewPlaceholder(messages: [first], peer: row, accountPeerId: self.accountId, albums: [first.id: [edited, first]], evaluation: &preview))
        XCTAssertEqual(hit.text, "block")
    }

    func testForumFiltersUseParentExclusionsAndIsolateTopicAlbums() {
        let id = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(50))
        let forum = EnginePeer(TelegramChannel(id: id, accessHash: nil, title: "Test", username: nil, photo: [], creationDate: 0, version: 0, participationStatus: .member, info: .group(TelegramChannelGroupInfo(flags: [])), flags: [.isForum], restrictionInfo: nil, adminRights: nil, bannedRights: nil, defaultBannedRights: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, emojiStatus: nil, approximateBoostLevel: nil, subscriptionUntilDate: nil, verificationIconFileId: nil, sendPaidMessageStars: nil, linkedMonoforumId: nil))
        let row = EngineRenderedPeer(peer: forum)
        let hit = self.message(peer: forum, id: 1, album: 7, topic: 42, text: "block")
        let same = self.message(peer: forum, id: 2, album: 7, topic: 42)
        let other = self.message(peer: forum, id: 3, album: 7, topic: 43)
        let differentPeer = self.message(id: 2, album: 7, topic: 42)
        let general = self.message(peer: forum, id: 4, album: 7, topic: 1, text: "block")
        let implicit = self.message(peer: forum, id: 5, album: 7)
        let rule = AyuMessageFilterRule(text: "block")
        let filters = AyuMessageFilters(enableSharedInChats: true, rules: [rule])
        let matcher = AyuMessageFilterMatcher(filters: filters)
        var evaluation = AyuMessageFilterEvaluation(matcher: matcher)
        XCTAssertEqual(evaluation.hiddenMessageIds(in: [hit, same, other, differentPeer]), Set([hit.id, same.id]))
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [other], localAlbums: [other.id: [hit, other]]).isEmpty)
        XCTAssertEqual(evaluation.hiddenMessageIds(in: [other, general, implicit]), Set([general.id, implicit.id]))
        var preview: AyuMessageFilterEvaluation? = AyuMessageFilterEvaluation(matcher: matcher)
        XCTAssertEqual(ayuChatListPreviewPlaceholder(messages: [hit, same], peer: row, accountPeerId: self.accountId, topicId: 42, evaluation: &preview), ayuChatListFilterPlaceholder)
        XCTAssertNil(ayuChatListPreviewPlaceholder(messages: [hit, other], peer: row, accountPeerId: self.accountId, topicId: 43, evaluation: &preview))
        XCTAssertNil(ayuChatListPreviewPlaceholder(messages: [hit], peer: row, accountPeerId: self.accountId, topicId: 43, evaluation: &preview))
        let excluded = AyuMessageFilters(enableSharedInChats: true, rules: [rule], exclusions: [AyuMessageFilterExclusion(filterId: rule.id, peerId: id.toInt64())])
        for scope in [nil, id.toInt64()] {
            var disabled = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: excluded, peerId: scope))
            XCTAssertTrue(disabled.hiddenMessageIds(in: [hit, same, general, implicit]).isEmpty)
        }
    }

    func testCollapsedCommunityUsesSourceChatForButtonRules() {
        let id = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(30))
        let community = TelegramCommunity(id: id, accessHash: nil, title: "Community", photo: [], creationDate: 0, participationStatus: .member, flags: [], collapsedInDialogs: true, adminRights: nil, defaultBannedRights: nil)
        let row = EngineRenderedPeer(peer: EnginePeer(community))
        let button = ReplyMarkupButton(title: "Go", titleWhenForwarded: nil, action: .url("https://example.org"), style: nil)
        let markup = ReplyMarkupMessageAttribute(rows: [ReplyMarkupRow(buttons: [button])], flags: [.inline], placeholder: nil)
        let message = self.message(attributes: [markup])
        XCTAssertEqual(self.placeholder(message, rule: "<button>Go https://example.org</button>", row: row), ayuChatListFilterPlaceholder)
        XCTAssertNil(self.placeholder(message, rule: "example.org", row: row))
        XCTAssertNil(self.placeholder(message, rule: "Go", row: row))
    }
}
