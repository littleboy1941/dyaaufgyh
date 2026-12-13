import Foundation
import Postbox
import XCTest
@testable import TelegramCore

final class AyuLocalAppearanceTests: XCTestCase {
    private let a = StateSyncFixture.userPeerId(301)
    private let b = StateSyncFixture.userPeerId(302)

    func testReadDateCacheIsBoundedAndDisambiguatesMessages() throws {
        var dates = AyuPrivateReadDates()
        let first = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 1)
        let other = MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: 1)
        dates.record(first, sent: 50, read: 49)
        XCTAssertNil(dates.date(first, sent: 50))
        dates.record(first, sent: 50, read: 60)
        dates.record(first, sent: 50, read: 61)
        XCTAssertNil(dates.date(other, sent: 50))
        XCTAssertNil(dates.date(first, sent: 51))
        XCTAssertEqual(dates.records.count, 1)
        dates = try XCTUnwrap(CodableEntry(dates)?.get(AyuPrivateReadDates.self))
        XCTAssertEqual(dates.date(first, sent: 50), 61)
        for id: Int32 in 1...512 {
            dates.record(MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: id), sent: 50, read: 70)
        }
        XCTAssertEqual(dates.records.count, 512)
        XCTAssertNil(dates.date(first, sent: 50))
        XCTAssertEqual(dates.date(other, sent: 50), 70)
    }

    func testDeletedAppearancePreservesDefaultsAndRoundTripsInPostbox() throws {
        struct Previous: Encodable { let showMessageSeconds: Bool }
        var settings = try XCTUnwrap(PreferencesEntry(Previous(showMessageSeconds: true))?.get(AyuSettings.self))
        XCTAssertEqual(settings.deletedAppearance.archiveTitle(time: "12:34"), "Удалено · 12:34")
        for mark in AyuDeletedAppearance.Mark.allCases {
            for tint in AyuDeletedAppearance.Tint.allCases {
                for translucent in [true, false] {
                    settings.deletedAppearance.mark = mark
                    settings.deletedAppearance.tint = tint
                    settings.translucentDeletedMessages = translucent
                    let decoded = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
                    XCTAssertEqual(decoded.deletedAppearance, settings.deletedAppearance)
                    XCTAssertTrue(decoded.showMessageSeconds)
                    XCTAssertEqual(decoded.deletedAppearance.archiveTitle(time: "12:34") == "12:34", mark == .none)
                }
            }
        }
    }

    func testProfile4033ExpiryOverrideAndResetDoNotRewriteTheOldProfile() throws {
        let profile = AyuLocalProfile(peerId: self.a.toInt64(), serverUserData: Data([1, 2]),
            hasColors: true, nameColor: 5, profileColor: 3, profileBackgroundEmojiId: 37,
            hasStatus: true, emojiStatus: PeerEmojiStatus(content: .emoji(fileId: 43), expirationDate: 100))
        struct Previous: Encodable {
            let localPremium: Bool
            let ayuLocalProfile: AyuLocalProfile
        }
        let old = Previous(localPremium: true, ayuLocalProfile: profile)
        var settings = try XCTUnwrap(PreferencesEntry(old)?.get(AyuSettings.self))
        XCTAssertEqual(settings.ayuOwnProfileNameColor(for: self.a), .blue)
        XCTAssertEqual(settings.ayuOwnProfileCoverColor(for: self.a), .green)
        XCTAssertEqual(settings.ayuOwnProfileStatus(for: self.a, now: 99)?.fileId, 43)
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 100))
        XCTAssertEqual(settings.ayuOwnProfilePattern(for: self.a), 37)
        XCTAssertNil(settings.ayuOwnProfileNameColor(for: self.b))
        XCTAssertNil(settings.ayuOwnProfileCoverColor(for: self.b))
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.b, now: 99))
        XCTAssertNil(settings.ayuOwnProfilePattern(for: self.b))
        settings.localPremium = false
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 99))
        XCTAssertNil(settings.ayuOwnProfilePattern(for: self.a))
        settings.ayuSetProfileEmoji(status: true, id: 64)
        settings.ayuSetProfileEmoji(status: false, id: 65)
        settings.ayuSetProfileCoverColor(.orange)
        settings = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(settings.ayuOwnProfileStatus(for: self.a, now: 110)?.fileId, 64)
        XCTAssertEqual(settings.ayuOwnProfilePattern(for: self.a), 65)
        XCTAssertEqual(settings.ayuOwnProfileCoverColor(for: self.a), .orange)
        settings.ayuSetProfileEmoji(status: true, id: nil)
        settings.ayuSetProfileEmoji(status: false, id: nil)
        settings.ayuSetProfileCoverColor(nil)
        settings.localProfileNameColor = .telegram
        settings.localPremium = true
        settings = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertNil(settings.ayuOwnProfileNameColor(for: self.a))
        XCTAssertNil(settings.ayuOwnProfileCoverColor(for: self.a))
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 99))
        XCTAssertNil(settings.ayuOwnProfilePattern(for: self.a))
        XCTAssertEqual(settings.ayuLocalProfile, profile)
    }

    func testSubscriptionChangeOnlyHidesThe4033Overlay() throws {
        var stored = AyuSettings.default
        stored.localPremium = true
        stored.ayuLocalProfile = AyuLocalProfile(peerId: self.a.toInt64(), serverUserData: Data(),
            hasColors: true, nameColor: 5, profileColor: 3)
        stored.ayuLocalSavedTags = AyuLocalSavedTags(peerId: self.a.toInt64())
        stored.ayuSetProfileEmoji(status: false, id: 64)
        let before = try XCTUnwrap(PreferencesEntry(stored)?.get(AyuSettings.self))
        for subscribed in [true, nil] as [Bool?] {
            let display = before.ayuAppearanceForDisplay(isPremium: subscribed)
            XCTAssertNil(display.ayuOwnProfileNameColor(for: self.a))
            XCTAssertNil(display.ayuOwnProfileCoverColor(for: self.a))
            XCTAssertNil(display.ayuLocalSavedTags)
            XCTAssertEqual(display.ayuOwnProfilePattern(for: self.a), 64)
        }
        let restored = before.ayuAppearanceForDisplay(isPremium: false)
        XCTAssertEqual(restored.ayuOwnProfileNameColor(for: self.a), .blue)
        XCTAssertEqual(restored.ayuOwnProfileCoverColor(for: self.a), .green)
        XCTAssertEqual(restored.ayuLocalSavedTags, stored.ayuLocalSavedTags)
        XCTAssertEqual(before, stored)
    }

    func testReplyPattern4033UsesTheOriginalAuthorAndResetsIndependently() throws {
        let me = StateSyncFixture.makeUser(id: self.a, firstName: "A").withUpdatedBackgroundEmojiId(10)
        let other = StateSyncFixture.makeUser(id: self.b, firstName: "B")
        var settings = AyuSettings.default
        let old = AyuLocalProfile(peerId: self.a.toInt64(), serverUserData: Data(),
            hasColors: true, nameColor: 5, backgroundEmojiId: 31, profileBackgroundEmojiId: 37)
        settings.ayuLocalProfile = old
        XCTAssertNil(settings.ayuOwnReplyAppearance(for: self.a, isPremium: false))
        settings.localPremium = true
        XCTAssertNil(settings.ayuOwnReplyAppearance(for: self.a, isPremium: true))
        XCTAssertNil(settings.ayuOwnReplyAppearance(for: self.a, isPremium: nil))
        XCTAssertNil(settings.ayuOwnReplyAppearance(for: self.b, isPremium: false))
        let inherited = try XCTUnwrap(settings.ayuOwnReplyAppearance(for: self.a, isPremium: false))
        let display = inherited.displayAuthor(me, accountPeerId: self.a)
        XCTAssertEqual(display.backgroundEmojiId, 31)
        XCTAssertEqual(display.nameColor, .preset(.blue))
        XCTAssertEqual(me.backgroundEmojiId, 10)
        XCTAssertNil(me.nameColor)
        XCTAssertTrue(inherited.displayAuthor(other, accountPeerId: self.a) === other)
        XCTAssertTrue(inherited.displayAuthor(me, accountPeerId: self.b) === me)
        settings.ayuSetReplyPattern(48)
        settings = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(settings.ayuOwnReplyPattern(for: self.a), 48)
        XCTAssertEqual(settings.ayuOwnProfilePattern(for: self.a), 37)
        settings.ayuSetReplyPattern(nil)
        settings = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        let reset = try XCTUnwrap(settings.ayuOwnReplyAppearance(for: self.a, isPremium: false))
        XCTAssertNil(settings.ayuOwnReplyPattern(for: self.a))
        XCTAssertEqual(reset.displayAuthor(me, accountPeerId: self.a).backgroundEmojiId, 10)
        XCTAssertEqual(settings.ayuOwnProfilePattern(for: self.a), 37)
        settings.localProfileNameColor = .telegram
        XCTAssertNil(settings.ayuOwnReplyAppearance(for: self.a, isPremium: false))
        XCTAssertEqual(settings.ayuLocalProfile, old)
    }

    func testTemporaryStatusExpiresWithoutRevealingOlderOverride() throws {
        var settings = AyuSettings.default
        settings.localPremium = true
        settings.ayuLocalProfile = AyuLocalProfile(peerId: self.a.toInt64(), serverUserData: Data(),
            hasStatus: true, emojiStatus: PeerEmojiStatus(content: .emoji(fileId: 55), expirationDate: nil))
        settings.ayuSetProfileEmoji(status: true, id: 64, expiresAt: 200)
        settings.ayuSetProfileEmoji(status: false, id: 65)
        settings = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(settings.ayuOwnProfileStatus(for: self.a, now: 199)?.expirationDate, 200)
        XCTAssertEqual(settings.ayuOwnProfileStatus(for: self.a, now: 199)?.fileId, 64)
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 200))
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 201))
        XCTAssertEqual(settings.ayuOwnProfilePattern(for: self.a), 65)
        settings.ayuSetProfileEmoji(status: true, id: 66)
        XCTAssertNil(settings.localStatusExpiresAt)
        XCTAssertEqual(settings.ayuOwnProfileStatus(for: self.a, now: 201)?.fileId, 66)
        settings.ayuSetProfileEmoji(status: true, id: nil)
        XCTAssertNil(settings.ayuOwnProfileStatus(for: self.a, now: 201))
    }

    func testLabels4033EditOneAndKeepSiblingAfterReload() throws {
        struct PreviousTags: Encodable {
            let peerId: Int64
            let messages: [Int32: AyuLocalSavedTags.Entry]
            let titles: [SavedMessageTags.Tag]
        }
        let entry = AyuLocalSavedTags.Entry(reactions: [.builtin("⭐"), .custom(32), .builtin("⭐"), .stars],
            serverAttributeData: Data([3, 5]), threadId: 79, timestamp: 60)
        let old = PreviousTags(peerId: self.a.toInt64(), messages: [9: entry],
            titles: [SavedMessageTags.Tag(reaction: .builtin("⭐"), title: "Важное", count: 1)])
        // The legacy mixed dictionary is decoded from a synthetic Codable fixture.
        // All 13.5 round trips below use the real Postbox encoder.
        var settings = AyuSettings.default
        settings.localPremium = true
        settings.ayuLocalSavedTags = try JSONDecoder().decode(AyuLocalSavedTags.self, from: JSONEncoder().encode(old))
        let reloaded = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertEqual(reloaded, settings)
        XCTAssertEqual(reloaded.ayuLocalSavedTags?.messages[9], entry)
        let id = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 9)
        var state = AyuLocalSavedLabels(labels: [], topicLabel: "важное")
        XCTAssertEqual(state.visible(accountPeerId: self.a, settings: reloaded).map(\.text), ["Важное", "Эмодзи 32"])
        XCTAssertTrue(state.visible(accountPeerId: self.b, settings: reloaded).isEmpty)
        settings.localPremium = false
        XCTAssertTrue(state.visible(accountPeerId: self.a, settings: settings).isEmpty)
        XCTAssertEqual(state.update(accountPeerId: self.b, settings: reloaded, messageId: id, messageDate: 60, replacing: "", text: "B"), .unavailable)
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: 60, replacing: "", text: "  Учёба  "), .saved)
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: 60, replacing: "", text: "учёба"), .saved)
        XCTAssertEqual(state.labels.count, 1)
        XCTAssertEqual(state.topicLabel, "важное")
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: nil, replacing: "Важное", text: "Новое"), .unavailable)
        XCTAssertNil(state.hiddenLegacy)
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: 60, replacing: "Важное", text: "Новое"), .saved)
        XCTAssertNil(state.topicLabel)
        state = try XCTUnwrap(CodableEntry(state)?.get(AyuLocalSavedLabels.self))
        XCTAssertEqual(state.visible(accountPeerId: self.a, settings: reloaded).map(\.text), ["Новое", "Учёба", "Эмодзи 32"])
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: nil, replacing: "Важное", text: ""), .unavailable)
        XCTAssertEqual(state.update(accountPeerId: self.a, settings: reloaded, messageId: id, messageDate: nil, replacing: "Учёба", text: ""), .saved)
        XCTAssertEqual(state.visible(accountPeerId: self.a, settings: reloaded).map(\.text), ["Новое", "Эмодзи 32"])
        XCTAssertTrue(state.visible(accountPeerId: self.b, settings: reloaded).isEmpty)
    }

    func testSameMessageNumberInTwoAccountsAndMissingSavedMessage() throws {
        let first = try StateSyncFixture(name: "label-a")
        defer { XCTAssertTrue(first.close()) }
        let second = try StateSyncFixture(name: "label-b")
        defer { XCTAssertTrue(second.close()) }
        for (box, peer) in [(first, self.a), (second, self.b)] {
            box.seedPeers([StateSyncFixture.makeUser(id: peer, accessHash: 1, firstName: "Local")])
            box.seedChat(peerId: peer)
            box.storeMessage(peerId: peer, id: 7, timestamp: 60, authorId: peer, text: "Test", incoming: false)
        }
        let idA = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 7)
        let idB = MessageId(peerId: self.b, namespace: Namespaces.Message.Cloud, id: 7)
        let a = AyuLocalSavedLabel(messageId: idA, messageDate: 60, text: "Дом")
        let b = AyuLocalSavedLabel(messageId: idB, messageDate: 60, text: "дом")
        let labels = [a, b].filter { $0.matches("ДОМ") }
        XCTAssertEqual(labels.count, 2)
        XCTAssertFalse(a.matches("До"))
        let msgA = try XCTUnwrap(first.message(idA))
        let msgB = try XCTUnwrap(second.message(idB))
        let both = [idA: msgA, idB: msgB]
        XCTAssertEqual(AyuLocalSavedLabel.resolved(labels, for: self.a, messages: both).map { $0.label }, [a])
        XCTAssertEqual(AyuLocalSavedLabel.resolved(labels, for: self.b, messages: both).map { $0.label }, [b])
        XCTAssertTrue(AyuLocalSavedLabel.resolved(labels, for: self.a, messages: [idB: msgB]).isEmpty)
        XCTAssertTrue(AyuLocalSavedLabel.resolved(labels, for: self.a, messages: [idA: msgB]).isEmpty)
        XCTAssertTrue(AyuLocalSavedLabel.resolved(labels, for: self.a, messages: [:]).isEmpty)
    }

    func testFullLabelStoreAllowsRenameAndRejectsAnExtraRow() {
        let id = MessageId(peerId: self.a, namespace: Namespaces.Message.Cloud, id: 7)
        var labels = AyuLocalSavedLabels(labels: (0 ..< AyuLocalSavedLabel.labelLimit).map {
            AyuLocalSavedLabel(messageId: id, messageDate: 60, text: String($0))
        })
        XCTAssertEqual(labels.update(accountPeerId: self.a, settings: .default, messageId: id, messageDate: 60, replacing: "", text: "extra"), .storageFull)
        XCTAssertEqual(labels.update(accountPeerId: self.a, settings: .default, messageId: id, messageDate: 60, replacing: "0", text: "bad\nname"), .invalidLabel)
        XCTAssertEqual(labels.update(accountPeerId: self.a, settings: .default, messageId: id, messageDate: 60, replacing: "0", text: "new"), .saved)
        XCTAssertEqual(labels.labels.count, AyuLocalSavedLabel.labelLimit)
        XCTAssertEqual(labels.labels.last?.text, "new")
    }
}
