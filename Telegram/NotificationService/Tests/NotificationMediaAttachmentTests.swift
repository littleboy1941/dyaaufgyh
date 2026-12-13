import Foundation
import XCTest
import Postbox
import TelegramCore
@testable import NotificationServiceExtensionLib

/// A push notification's attachment is drawn in the clear, so a photo sent under a spoiler must not be attached, not
/// even when the server's payload carries it (bugs.telegram.org/c/37234).
final class NotificationMediaAttachmentTests: XCTestCase {
    private let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1))

    private func photo(_ id: Int64) -> TelegramMediaImage {
        return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.CloudImage, id: id), representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
    }

    private func message(_ attributes: [MessageAttribute], media: [Media], peerId: PeerId? = nil, id: Int32 = 1, groupingKey: Int64? = nil, threadId: Int64? = nil, flags: MessageFlags = [.Incoming], text: String = "") -> Message {
        return Message(stableId: 1, stableVersion: 0, id: MessageId(peerId: peerId ?? self.peerId, namespace: Namespaces.Message.Cloud, id: id), globallyUniqueId: nil, groupingKey: groupingKey, groupInfo: nil, threadId: threadId, timestamp: 1_000_000, flags: flags, tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: nil, text: text, attributes: attributes, media: media, peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    func testAyuFilteringIncludesMediaPushesButSkipsReactionsAndStories() {
        for category in ["r", "gr", "c", "m", "gm"] {
            XCTAssertTrue(ayuCanFilterPush(category: category, isReaction: false))
            XCTAssertFalse(ayuCanFilterPush(category: category, isReaction: true))
        }
        for category: String? in ["st", "str", "t", "other", nil] {
            XCTAssertFalse(ayuCanFilterPush(category: category, isReaction: false))
        }
    }

    func testAyuPushTopicMustIdentifyTheStoredForumThread() {
        XCTAssertEqual(AyuPushFilterScope(topicId: nil, hasTopicTitle: false), .ordinary)
        XCTAssertEqual(AyuPushFilterScope(topicId: "42", hasTopicTitle: true), .topic(42))
        XCTAssertEqual(AyuPushFilterScope(topicId: "2147483647", hasTopicTitle: false), .topic(2147483647))
        XCTAssertNil(AyuPushFilterScope(topicId: nil, hasTopicTitle: true))
        let malformed: [Any] = ["", "0", "-1", "+1", "42 ", "2147483648", "1.5", NSNull(), true, 42]
        for value in malformed {
            XCTAssertNil(AyuPushFilterScope(topicId: value, hasTopicTitle: false))
        }
        let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(2))
        for peerId in [self.peerId, channel] {
            let topic = EngineMessage(self.message([], media: [], peerId: peerId, threadId: 42))
            XCTAssertTrue(AyuPushFilterScope.topic(42).matches(topic, isForum: true))
            XCTAssertFalse(AyuPushFilterScope.topic(42).matches(topic, isForum: false))
            XCTAssertFalse(AyuPushFilterScope.topic(41).matches(topic, isForum: true))
            XCTAssertFalse(AyuPushFilterScope.ordinary.matches(topic, isForum: true))
            XCTAssertTrue(AyuPushFilterScope.ordinary.matches(topic, isForum: false))
            let general = EngineMessage(self.message([], media: [], peerId: peerId, threadId: 1))
            XCTAssertTrue(AyuPushFilterScope.topic(1).matches(general, isForum: true))
            XCTAssertTrue(AyuPushFilterScope.ordinary.matches(general, isForum: true))
        }
        let implicit = EngineMessage(self.message([], media: [], peerId: channel))
        XCTAssertTrue(AyuPushFilterScope.topic(1).matches(implicit, isForum: true))
        XCTAssertFalse(AyuPushFilterScope.topic(1).matches(EngineMessage(self.message([], media: [])), isForum: true))
    }

    func testAyuAlbumUsesOnlyEligiblePartsInTheSameChatAndTopic() {
        let photo = self.photo(1)
        let original = self.message([], media: [photo], groupingKey: 77, threadId: 42)
        let match = self.message([], media: [photo], id: 2, groupingKey: 77, threadId: 42, text: "block")
        let other = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(2))
        let excludedParts = [
            self.message([], media: [photo], id: 1, groupingKey: 77, threadId: 42, text: "block"),
            self.message([], media: [photo], peerId: other, id: 3, groupingKey: 77, threadId: 42, text: "block"),
            self.message([], media: [photo], id: 4, groupingKey: 77, threadId: 43, text: "block"),
            self.message([], media: [photo], id: 5, groupingKey: 78, threadId: 42, text: "block"),
            self.message([], media: [photo], id: 6, groupingKey: 77, threadId: 42, flags: [.Incoming, .CopyProtected], text: "block"),
            self.message([], media: [photo], id: 7, groupingKey: 77, threadId: 42, flags: [], text: "block"),
            self.message([AutoclearTimeoutMessageAttribute(timeout: 10, countdownBeginTime: nil)], media: [photo], id: 8, groupingKey: 77, threadId: 42, text: "block")
        ]
        let rule = AyuMessageFilterRule(text: "block")
        let filters = AyuMessageFilters(enableSharedInChats: true, rules: [rule])
        func hides(_ album: [Message]?, scope: AyuPushFilterScope = .topic(42), isForum: Bool = true) -> Bool {
            return ayuShouldHidePush(message: EngineMessage(original), scope: scope, isForum: isForum, isBroadcastChannel: false, filters: filters, messageGroup: { album })
        }
        XCTAssertFalse(hides(nil))
        XCTAssertFalse(hides(excludedParts))
        XCTAssertFalse(hides([match], scope: .topic(43)))
        XCTAssertFalse(hides([match], isForum: false))
        let filtered = hides([original] + excludedParts + [match])
        XCTAssertTrue(filtered)
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: original, isFiltered: filtered))

        let excluded = AyuMessageFilters(enableSharedInChats: true, rules: [rule], exclusions: [AyuMessageFilterExclusion(filterId: rule.id, peerId: self.peerId.toInt64())])
        XCTAssertFalse(ayuShouldHidePush(message: EngineMessage(original), scope: .topic(42), isForum: true, isBroadcastChannel: false, filters: excluded, messageGroup: { [match] }))
        let local = AyuMessageFilters(rules: [AyuMessageFilterRule(peerId: self.peerId.toInt64(), text: "block")])
        XCTAssertTrue(ayuShouldHidePush(message: EngineMessage(original), scope: .topic(42), isForum: true, isBroadcastChannel: false, filters: local, messageGroup: { [match] }))
    }

    func testAyuGeneralAlbumAllowsAnImplicitChannelTopicButNotAnImplicitBotTopic() {
        let channel = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(10))
        let filters = AyuMessageFilters(enableSharedInChats: true, rules: [AyuMessageFilterRule(text: "block")])
        for peer in [channel, self.peerId] {
            let original = self.message([], media: [self.photo(1)], peerId: peer, groupingKey: 9, threadId: 1)
            let caption = self.message([], media: [self.photo(2)], peerId: peer, id: 2, groupingKey: 9, text: "block")
            XCTAssertEqual(ayuShouldHidePush(message: EngineMessage(original), scope: .topic(1), isForum: true, isBroadcastChannel: false, filters: filters, messageGroup: { [caption] }), peer == channel)
        }
    }

    func testAyuPushDoesNotLoadSiblingsForStandaloneProtectedOrAlreadyMatchingOriginals() {
        let messages = [
            self.message([], media: [self.photo(1)]),
            self.message([], media: [self.photo(1)], groupingKey: 10, flags: [.Incoming, .CopyProtected], text: "block"),
            self.message([], media: [self.photo(1)], groupingKey: 10, text: "block")
        ]
        let filters = AyuMessageFilters(rules: [AyuMessageFilterRule(peerId: self.peerId.toInt64(), text: "block")])
        for (index, message) in messages.enumerated() {
            let filtered = ayuShouldHidePush(message: EngineMessage(message), scope: .ordinary, isForum: false, isBroadcastChannel: false, filters: filters, messageGroup: {
                XCTFail("Unexpected group lookup")
                return nil
            })
            XCTAssertEqual(filtered, index == 2)
        }
    }

    func testAyuFilterPreventsPayloadAndStoredPhotoFallback() {
        let photo = self.photo(1)
        let message = self.message([], media: [self.photo(2)])
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: message, isFiltered: true))
        XCTAssertNil(notificationMediaAttachment(payloadMedia: nil, message: message, isFiltered: true))
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: nil, isFiltered: true))
        XCTAssertTrue(notificationMediaAttachment(payloadMedia: photo, message: message, isFiltered: false) === photo)
    }

    func testSpoilerMessageAttachesNothingEvenFromThePayload() {
        let photo = self.photo(1)
        let message = self.message([MediaSpoilerMessageAttribute()], media: [photo])
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: message))
        XCTAssertNil(notificationMediaAttachment(payloadMedia: nil, message: message))
    }

    func testSelfDestructingMessageAttachesNothing() {
        let photo = self.photo(1)
        let message = self.message([AutoclearTimeoutMessageAttribute(timeout: 10, countdownBeginTime: nil)], media: [photo])
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: message))
    }

    func testPaidMediaMessageAttachesNothing() {
        let photo = self.photo(1)
        let message = self.message([], media: [TelegramMediaPaidContent(amount: 10, extendedMedia: [.full(media: photo)])])
        XCTAssertNil(notificationMediaAttachment(payloadMedia: photo, message: message))
    }

    func testPlainMessagePrefersThePayloadsMedia() {
        let payload = self.photo(1)
        let stored = self.photo(2)
        let message = self.message([], media: [stored])
        XCTAssertTrue(notificationMediaAttachment(payloadMedia: payload, message: message) === payload)
        XCTAssertTrue(notificationMediaAttachment(payloadMedia: nil, message: message) === stored)
    }

    func testWithoutAStoredMessageThePayloadsMediaIsAttached() {
        let payload = self.photo(1)
        XCTAssertTrue(notificationMediaAttachment(payloadMedia: payload, message: nil) === payload)
        XCTAssertNil(notificationMediaAttachment(payloadMedia: nil, message: nil))
    }
}
