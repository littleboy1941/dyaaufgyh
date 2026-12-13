import Foundation
import Postbox
import SwiftSignalKit
import TelegramApi
import XCTest
@testable import TelegramCore

final class AyuAutomaticChatReadTests: StateSyncTestCase {
    func testGhostLocksKeepOnlySelectedEffectsAcrossMasterChanges() {
        let peer = StateSyncFixture.userPeerId(236)
        let excluded = StateSyncFixture.userPeerId(237)
        let pairs: [(option: WritableKeyPath<AyuSettings, Bool>, lock: WritableKeyPath<AyuSettings, Bool>)] = [
            (\.ghostDontReadMessages, \.ghostLockRead),
            (\.ghostDontReadStories, \.ghostLockStories),
            (\.ghostDontSendOnline, \.ghostLockOnline),
            (\.ghostDontSendTyping, \.ghostLockTyping),
            (\.ghostOfflineAfterSend, \.ghostLockOffline)
        ]
        for choices in 0 ..< 32 {
            for locks in 0 ..< 32 {
                var settings = AyuSettings.default
                settings.ghostReadExceptions = [excluded]
                settings.ghostTypingExceptions = [excluded]
                settings.ghostPinTyping = true
                settings.setGhostOption(\.ghostMode, to: true)
                for (i, pair) in pairs.enumerated() {
                    let value = choices & (1 << i) != 0
                    let locked = locks & (1 << i) != 0
                    settings.setGhostOption(pair.option, to: value)
                    settings.setGhostOption(pair.lock, to: locked)
                    XCTAssertEqual(settings.isGhostOptionLocked(pair.option), locked)
                    if locked {
                        // A shortcut opened before this lock must not mutate it.
                        settings.setGhostOption(pair.option, to: !value)
                    }
                    XCTAssertEqual(settings[keyPath: pair.option], value)
                }
                let before = settings
                for master in [false, true] {
                    settings.setGhostOption(\.ghostMode, to: master)
                    let effective = master ? choices : choices & locks
                    XCTAssertEqual(settings.ghostSuppressesAutomaticChatReadReports(in: peer), effective & 1 != 0)
                    XCTAssertEqual(settings.ghostSuppressesStoryViewReports, effective & 2 != 0)
                    XCTAssertEqual(settings.ghostSuppressesOnline, effective & 4 != 0)
                    XCTAssertEqual(settings.ghostSuppressesTyping(in: peer), effective & 8 != 0)
                    XCTAssertEqual(settings.ghostReturnsOfflineAfterSend, effective & 20 == 20)
                    XCTAssertFalse(settings.ghostSuppressesAutomaticChatReadReports(in: excluded))
                    XCTAssertFalse(settings.ghostSuppressesTyping(in: excluded))
                    XCTAssertTrue(settings.ghostPinTyping)
                    XCTAssertFalse(settings.ghostPinRead || settings.ghostPinOnline || settings.ghostPinStories)
                }
                XCTAssertEqual(settings, before)
            }
        }
    }

    func testGhostLocksPreserveLegacyPreferencesAndSharedProfileBoundaries() throws {
        struct Legacy: Codable {
            var ghostMode = false
            var ghostDontSendOnline = true
            var ghostOfflineAfterSend = false
            var ghostPinRead = true
        }
        let legacy = try XCTUnwrap(PreferencesEntry(Legacy())?.get(AyuSettings.self))
        var local = legacy
        local.setGhostOption(\.ghostLockOnline, to: true)
        XCTAssertEqual(local, legacy)
        XCTAssertFalse(local.ghostSuppressesOnline || local.ghostLockRead)
        local.setGhostOption(\.ghostMode, to: true)
        XCTAssertTrue(local.ghostSuppressesOnline)
        XCTAssertFalse(local.ghostReturnsOfflineAfterSend)
        local.setGhostOption(\.ghostLockOnline, to: true)
        local.setGhostOption(\.ghostLockOffline, to: true)
        local.setGhostOption(\.ghostMode, to: false)
        XCTAssertTrue(local.ghostSuppressesOnline)
        XCTAssertFalse(local.ghostReturnsOfflineAfterSend)
        let saved = try XCTUnwrap(PreferencesEntry(local)?.get(AyuSettings.self))
        XCTAssertEqual(saved, local)
        XCTAssertEqual(try JSONDecoder().decode(AyuSettings.self, from: JSONEncoder().encode(local)), local)

        var shared = AyuSharedGhostProfile(enabled: true, options: legacy.ghostOptions.filter { !$0.name.hasPrefix("ghostLock") })
        local.selectGhostOptions(shared.options)
        XCTAssertFalse(local.ghostLockOnline || local.ghostLockOffline)
        shared.update { settings in
            var settings = settings
            settings.setGhostOption(\.ghostMode, to: true)
            settings.setGhostOption(\.ghostLockRead, to: true)
            settings.setGhostOption(\.ghostLockTyping, to: true)
            settings.setGhostOption(\.ghostLockStories, to: true)
            settings.setGhostOption(\.ghostMode, to: false)
            return settings
        }
        local.selectGhostOptions(shared.options)
        let peer = StateSyncFixture.userPeerId(238)
        XCTAssertTrue(local.ghostSuppressesAutomaticChatReadReports(in: peer))
        XCTAssertTrue(local.ghostSuppressesStoryViewReports)
        XCTAssertTrue(local.ghostSuppressesTyping(in: peer))
        var copied = AyuSettings.default
        copied.applyGhostOptions(from: local)
        XCTAssertEqual(copied.ghostOptions, local.ghostOptions)
        local = try XCTUnwrap(PreferencesEntry(local)?.get(AyuSettings.self))
        local.selectGhostOptions(nil)
        XCTAssertEqual(local, saved)
        local.setGhostOption(\.ghostLockOnline, to: false)
        local.setGhostOption(\.ghostLockOffline, to: false)
        XCTAssertEqual(local, legacy)
    }

    func testSharedUpdatesReachTwoPostboxesAndRestoreIndividualSettings() throws {
        let other = try StateSyncFixture(name: "ghost-second")
        defer { XCTAssertTrue(other.close()) }
        let peer = StateSyncFixture.userPeerId(228)
        var a = AyuSettings.default
        a.ghostMode = true
        a.ghostReadExceptions = [peer]
        var b = AyuSettings.default
        b.ghostTypingExceptions = [peer]
        b.ghostDontSendOnline = false
        for (database, settings) in [(self.fixture!, a), (other, b)] {
            database.transaction { transaction -> Void in
                transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
            }
        }

        let manager = try XCTUnwrap(self.fixture.accountManager)
        func publish(_ entry: PreferencesEntry?) {
            let _ = self.fixture.wait(manager.transaction { transaction -> Void in
                transaction.updateSharedData(AyuSharedGhostProfile.key) { _ in entry }
            })
        }
        var profile = AyuSharedGhostProfile(enabled: true, options: a.ghostOptions)
        publish(PreferencesEntry(profile))
        let first = self.fixture.observe(ayuManagedGhostSettings(accountManager: manager, postbox: self.fixture.postbox))
        let second = other.observe(ayuManagedGhostSettings(accountManager: manager, postbox: other.postbox))
        let firstValue = try XCTUnwrap(first.wait { !$0.isEmpty }.first)
        let secondValue = try XCTUnwrap(second.wait { !$0.isEmpty }.first)
        XCTAssertTrue(firstValue.usesSharedGhostSettings && secondValue.usesSharedGhostSettings)
        XCTAssertTrue(secondValue.ghostMode && secondValue.ghostDontSendOnline)
        XCTAssertFalse(firstValue.ghostSuppressesAutomaticChatReadReports(in: peer))
        XCTAssertTrue(firstValue.ghostSuppressesTyping(in: peer))
        XCTAssertTrue(secondValue.ghostSuppressesAutomaticChatReadReports(in: peer))
        XCTAssertFalse(secondValue.ghostSuppressesTyping(in: peer))

        // A different format under the shared key must not restore B's offline switches.
        publish(PreferencesEntry(AyuGhostSwitch(name: "unknown", value: true)))
        profile.update { previous in
            var next = previous
            next.ghostSchedule = true
            return next
        }
        publish(PreferencesEntry(profile))
        for observer in [first, second] {
            let values = observer.wait { $0.last?.ghostSchedule == true }
            XCTAssertTrue(values.allSatisfy { $0.usesSharedGhostSettings && $0.ghostMode })
        }
        profile.enabled = false
        publish(PreferencesEntry(profile))
        XCTAssertEqual(first.wait { $0.last?.usesSharedGhostSettings == false }.last, a)
        XCTAssertEqual(second.wait { $0.last?.usesSharedGhostSettings == false }.last, b)
    }

    func testLegacyMediaAndPlaybackAreIndependentOfMessageReadSwitch() throws {
        struct Legacy: Codable {
            let ghostMode: Bool
            let ghostDontReadMessages: Bool
            let ghostDontReadMedia: Bool
        }
        let peer = StateSyncFixture.userPeerId(229)
        let other = StateSyncFixture.userPeerId(230)
        let old = Legacy(ghostMode: true, ghostDontReadMessages: false, ghostDontReadMedia: true)
        var settings = try XCTUnwrap(PreferencesEntry(old)?.get(AyuSettings.self))
        XCTAssertTrue(settings.ghostSuppressesPlayback(in: peer))
        XCTAssertFalse(settings.ghostSuppressesAutomaticChatReadReports(in: peer))
        settings.ghostTypingExceptions = [peer]
        XCTAssertTrue(settings.ghostSuppressesPlayback(in: peer))
        settings.ghostReadExceptions = [peer]
        XCTAssertFalse(settings.ghostSuppressesPlayback(in: peer))
        XCTAssertTrue(settings.ghostSuppressesPlayback(in: other))
        settings.ghostMode = false
        XCTAssertFalse(settings.ghostSuppressesPlayback(in: other))
        settings.ghostMode = true
        settings.ghostHidePlayback = false
        let saved = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
        XCTAssertTrue(saved.ghostDontReadMedia)
        XCTAssertFalse(saved.ghostSuppressesPlayback(in: other))
        let legacyOff = Legacy(ghostMode: true, ghostDontReadMessages: true, ghostDontReadMedia: false)
        XCTAssertFalse(try XCTUnwrap(PreferencesEntry(legacyOff)?.get(AyuSettings.self)).ghostHidePlayback)
    }

    func testSharedGhostRestoresSeparateProfilesThroughPostbox() throws {
        let peer = self.seedUserChat(226)
        var first = AyuSettings.default
        first.ghostMode = true
        first.ghostReadExceptions = [peer]
        first.ghostSilentInGhost = true
        var second = AyuSettings.default
        second.ghostDontSendOnline = false
        second.ghostTypingExceptions = [peer]
        second.localStatusEmojiId = 82
        let initial = [first, second]
        var profile = AyuSharedGhostProfile(enabled: true, options: first.ghostOptions)
        profile = try XCTUnwrap(PreferencesEntry(profile)?.get(AyuSharedGhostProfile.self))
        XCTAssertEqual(Set(profile.options.map { $0.name }).count, 24)
        first.selectGhostOptions(profile.options)
        second.selectGhostOptions(profile.options)
        XCTAssertEqual(first.ghostOptions, second.ghostOptions)
        XCTAssertTrue(second.ghostReadExceptions.isEmpty)
        XCTAssertEqual(second.ghostTypingExceptions, [peer])
        XCTAssertNil(first.localStatusEmojiId)
        profile.update { previous in
            var next = previous
            next.ghostDontSendOnline = false
            next.ghostSchedule = true
            next.localStatusEmojiId = 100
            return next
        }
        for (index, account) in [first, second].enumerated() {
            var settings = try XCTUnwrap(PreferencesEntry(account)?.get(AyuSettings.self))
            XCTAssertTrue(settings.usesSharedGhostSettings)
            settings.selectGhostOptions(profile.options)
            XCTAssertTrue(settings.ghostSchedule)
            XCTAssertFalse(settings.ghostDontSendOnline)
            XCTAssertEqual(settings.localStatusEmojiId, initial[index].localStatusEmojiId)
            settings.selectGhostOptions(nil)
            XCTAssertEqual(settings, initial[index])
        }
    }

    func testPostboxRoundTripOfFilterIDsAndLocalAppearance() throws {
        let peer = self.seedUserChat(227)
        let rule = AyuMessageFilterRule(text: "пример", isRegex: true, androidSourceId: UUID())
        let filters = AyuMessageFilters(enableSharedInChats: true, rules: [rule, AyuMessageFilterRule(text: "x")],
            exclusions: [AyuMessageFilterExclusion(filterId: rule.id, peerId: peer.toInt64())])
        XCTAssertEqual(try XCTUnwrap(PreferencesEntry(filters)?.get(AyuMessageFilters.self)), filters)
        XCTAssertEqual(try JSONDecoder().decode(AyuMessageFilters.self, from: JSONEncoder().encode(filters)), filters)
        var settings = AyuSettings.default
        settings.localFolderLabels[2] = try XCTUnwrap(AyuLocalFolderLabel(
            originalTitle: ChatFolderTitle(text: "Группа", entities: [], enableAnimations: true), text: "Друзья", color: nil))
        settings.newsCategories = ["Лента": [peer.toInt64()], "Пусто": []]
        settings.ayuAllChatsPosition = Int.max
        settings.saveEditPhotos = true
        settings.localPremium = true
        settings.localProfileNameColor = .palette(5)
        settings.ghostChatExceptions = [peer]
        settings.ghostReadExceptions = []
        settings.deletedTextArchiveExcludedPeers = [peer]
        XCTAssertEqual(try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self)), settings)
        settings.ayuAllChatsPosition = 2
        settings.localProfileNameColor = .telegram
        XCTAssertEqual(try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self)), settings)
    }

    func testGhostSettingsRoundTripKeepsAccountLocalDataAndDefaults() throws {
        let peer = self.seedUserChat(224)
        var target = try JSONDecoder().decode(AyuSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(target.ghostHidePlayback || target.ghostSchedule || target.archiveSearchInChats)
        XCTAssertFalse(target.saveDeletedFiles || target.saveEditVideos || target.saveEditPhotos || target.dynamicPlayerBackground)
        target.ghostReadExceptions = [peer]
        target.ghostTypingExceptions = []
        target.localStatusEmojiId = 71
        target.newsCategories = ["Test": [peer.toInt64()]]
        var source = AyuSettings.default
        source.ghostMode = true
        source.ghostPinTyping = true
        source.ghostHidePlayback = true
        source.ghostSchedule = true
        source.saveDeletedFiles = true
        target.applyGhostOptions(from: source)
        let decoded = try JSONDecoder().decode(AyuSettings.self, from: JSONEncoder().encode(target))
        XCTAssertTrue(decoded.ghostMode && decoded.ghostPinTyping && decoded.ghostHidePlayback && decoded.ghostSchedule)
        XCTAssertFalse(decoded.saveDeletedFiles)
        XCTAssertEqual(decoded.ghostReadExceptions, [peer])
        XCTAssertTrue(decoded.ghostTypingExceptions.isEmpty)
        XCTAssertEqual(decoded.localStatusEmojiId, 71)
        XCTAssertEqual(decoded.newsCategories, ["Test": [peer.toInt64()]])
    }

    func testSchedulePreservesExplicitTimesAndSkipsExceptions() {
        let peer = self.seedUserChat(225)
        func outgoing(_ attributes: [MessageAttribute] = [], fileSize: Int64? = nil) -> (Bool, EnqueueMessage) {
            let media: AnyMediaReference? = fileSize.map { size in
                .standalone(media: TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 10), partialReference: nil, resource: LocalFileMediaResource(fileId: 10), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "audio/mpeg", size: size, attributes: [], alternativeRepresentations: []))
            }
            return (false, .message(text: "sample", attributes: attributes, inlineStickers: [:], mediaReference: media, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: []))
        }
        var settings = AyuSettings.default
        settings.ghostMode = true
        XCTAssertNil(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing()]))
        settings.ghostSchedule = true
        XCTAssertEqual(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing()]), 12)
        XCTAssertEqual(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing(fileSize: 1)]), 6)
        XCTAssertEqual(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing(fileSize: 1048576), outgoing(fileSize: 2097152)]), 14)
        XCTAssertNil(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing(), outgoing([OutgoingScheduleInfoMessageAttribute(scheduleTime: 12345, repeatPeriod: nil)])]))
        settings.ghostTypingExceptions = [peer]
        XCTAssertNil(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing()]))
        settings.ghostTypingExceptions = []
        settings.ghostReadExceptions = [peer]
        XCTAssertNil(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing()]))
        settings.ghostReadExceptions = []
        settings.ghostLockRead = true
        settings.ghostLockTyping = true
        settings.ghostLockOnline = true
        settings.ghostLockStories = true
        settings.ghostMode = false
        XCTAssertNil(ayuGhostScheduleDelay(settings: settings, peerId: peer, messages: [outgoing()]))
    }

    private func setGhostMode(_ enabled: Bool, suppressReads: Bool = true, readOnInteract: Bool = false, exceptions: Set<PeerId> = []) {
        self.fixture.transaction { transaction -> Void in
            var settings = AyuSettings.default
            settings.ghostMode = enabled
            settings.ghostDontReadMessages = suppressReads
            settings.ghostReadOnInteract = readOnInteract
            settings.ghostChatExceptions = exceptions
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
        }
    }

    func testExceptionsRoundTripAndOpenOnlyTheSelectedChat() throws {
        let excluded = self.seedUserChat(209)
        let protected = self.seedUserChat(210)
        let defaultDecoded = try JSONDecoder().decode(AyuSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(defaultDecoded.ghostChatExceptions.isEmpty)

        self.setGhostMode(true, exceptions: [excluded])
        self.fixture.transaction { transaction -> Void in
            XCTAssertFalse(ayuSuppressAutomaticChatRead(transaction: transaction, peerId: excluded, accountPeerId: StateSyncFixture.accountPeerId))
            XCTAssertTrue(ayuSuppressAutomaticChatRead(transaction: transaction, peerId: protected, accountPeerId: StateSyncFixture.accountPeerId))
            let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self)
            XCTAssertEqual(settings?.ghostChatExceptions, Set([excluded]))
            XCTAssertEqual(settings?.ghostSuppressesTyping(in: excluded), false)
            XCTAssertEqual(settings?.ghostSuppressesTyping(in: protected), true)
        }
    }

    private func readState(_ peerId: PeerId) -> PeerReadState? {
        return self.fixture.transaction { transaction -> PeerReadState? in
            return transaction.getPeerReadStates(peerId)?.first(where: { $0.0 == Namespaces.Message.Cloud })?.1
        } ?? nil
    }

    private func pendingRead(_ peerId: PeerId) -> PeerReadStateSynchronizationOperation? {
        return self.fixture.wait(self.fixture.postbox.synchronizePeerReadStatesView() |> map { $0.operations[peerId] }) ?? nil
    }

    func testVisibleMessageStaysUnreadUntilExplicitMarkReadInGhost() throws {
        let peerId = self.seedUserChat(207)
        let id = self.messageId(peerId, 1)
        self.fixture.storeMessage(peerId: peerId, id: id.id, timestamp: self.baseDate, authorId: peerId, text: "Incoming")
        self.fixture.removeAllHoles(peerId: peerId)
        self.fixture.seedReadState(peerId: peerId, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: id.id, count: 1)
        self.makeStateManager()
        self.setGhostMode(true)
        let index = try XCTUnwrap(self.fixture.message(id)).index
        let result = self.fixture.wait(_internal_applyMaxReadIndexInteractively(postbox: self.fixture.postbox, stateManager: self.stateManager, index: index, automaticAccountPeerId: StateSyncFixture.accountPeerId))
        XCTAssertNotNil(result)
        XCTAssertEqual(self.readState(peerId)?.count, 1)
        XCTAssertNil(self.pendingRead(peerId))

        self.fixture.transaction { transaction -> Void in
            guard let peer = transaction.getPeer(peerId) else {
                XCTFail("Missing fixture peer")
                return
            }
            _internal_readPeerHistoryToTopInteractively(transaction: transaction, peer: peer, principalNamespace: Namespaces.Message.Cloud)
        }
        XCTAssertEqual(self.readState(peerId)?.count, 0)
        if case .Push? = self.pendingRead(peerId) {
        } else {
            XCTFail("Explicit mark did not schedule a read push")
        }
    }

    func testGhostReadLockRemainsEffectiveUntilUnlockedInPostbox() {
        let hidden = self.seedUserChat(239)
        let excluded = self.seedUserChat(240)
        for peer in [hidden, excluded] {
            self.fixture.removeAllHoles(peerId: peer)
            self.fixture.storeMessage(peerId: peer, id: 1, timestamp: self.baseDate, authorId: peer, text: "Unread")
            self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 1, count: 1)
        }
        self.makeStateManager()
        self.fixture.transaction { transaction -> Void in
            var settings = AyuSettings.default
            settings.ghostReadExceptions = [excluded]
            settings.setGhostOption(\.ghostMode, to: true)
            settings.setGhostOption(\.ghostLockRead, to: true)
            settings.setGhostOption(\.ghostMode, to: false)
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
        }
        func readAutomatically(_ peer: PeerId) -> Bool? {
            return self.fixture.wait(_internal_applyMaxReadMessageIdInteractively(
                postbox: self.fixture.postbox, stateManager: self.stateManager, messageId: self.messageId(peer, 1),
                automaticAccountPeerId: StateSyncFixture.accountPeerId))
        }
        XCTAssertEqual(readAutomatically(hidden), false)
        XCTAssertEqual(self.readState(hidden)?.count, 1)
        XCTAssertNil(self.pendingRead(hidden))
        XCTAssertEqual(readAutomatically(excluded), true)
        XCTAssertEqual(self.readState(excluded)?.count, 0)

        self.fixture.transaction { transaction -> Void in
            guard var settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self) else {
                return XCTFail("Missing locked settings")
            }
            XCTAssertFalse(settings.ghostMode)
            XCTAssertTrue(settings.ghostLockRead)
            settings.setGhostOption(\.ghostLockRead, to: false)
            XCTAssertTrue(settings.ghostDontReadMessages)
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: PreferencesEntry(settings))
        }
        XCTAssertEqual(readAutomatically(hidden), true)
        XCTAssertEqual(self.readState(hidden)?.count, 0)
        guard case .Push? = self.pendingRead(hidden) else {
            return XCTFail("Unlocking did not restore automatic reads")
        }
    }

    func testNotificationRepliesRespectGhostButExplicitReadByIdStillWorks() {
        let hidden = self.seedUserChat(233)
        let allowed = self.seedUserChat(234)
        let regular = self.seedUserChat(235)
        for peer in [hidden, allowed, regular] {
            self.fixture.removeAllHoles(peerId: peer)
            self.fixture.storeMessage(peerId: peer, id: 1, timestamp: self.baseDate, authorId: peer, text: "Unread")
            self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 1, count: 1)
        }
        self.makeStateManager()
        func readFromNotification(_ peer: PeerId) -> Bool? {
            return self.fixture.wait(_internal_applyMaxReadMessageIdInteractively(
                postbox: self.fixture.postbox, stateManager: self.stateManager, messageId: self.messageId(peer, 1),
                automaticAccountPeerId: StateSyncFixture.accountPeerId))
        }
        self.setGhostMode(true, exceptions: [allowed])
        XCTAssertEqual(readFromNotification(hidden), false)
        XCTAssertEqual(readFromNotification(allowed), true)
        XCTAssertEqual(self.readState(allowed)?.count, 0)
        // A visible local item with a later date would also read the cloud item in Postbox.
        let local = MessageIndex(id: MessageId(peerId: hidden, namespace: Namespaces.Message.Local, id: 8), timestamp: self.baseDate + 3)
        let _ = self.fixture.wait(_internal_applyMaxReadIndexInteractively(
            postbox: self.fixture.postbox, stateManager: self.stateManager, index: local, automaticAccountPeerId: StateSyncFixture.accountPeerId))
        XCTAssertEqual(self.readState(hidden)?.count, 1)
        XCTAssertNil(self.pendingRead(hidden))
        XCTAssertEqual(self.fixture.wait(_internal_applyMaxReadMessageIdInteractively(
            postbox: self.fixture.postbox, stateManager: self.stateManager, messageId: self.messageId(hidden, 1))), true)
        XCTAssertEqual(self.readState(hidden)?.count, 0)
        self.setGhostMode(false)
        XCTAssertEqual(readFromNotification(regular), true)
        XCTAssertEqual(self.readState(regular)?.count, 0)
    }

    func testNotificationReplyReadsOnlyOnConfirmedDeliveryWithInteractionEnabled() throws {
        let failed = self.seedUserChat(236)
        let noRead = self.seedUserChat(237)
        let delivered = self.seedUserChat(238)
        for peer in [failed, noRead, delivered] {
            self.fixture.removeAllHoles(peerId: peer)
            self.fixture.storeMessage(peerId: peer, id: 1, timestamp: self.baseDate, authorId: peer, text: "Unread")
            self.fixture.seedReadState(peerId: peer, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 1, count: 1)
        }
        self.launchIdle()
        for (i, peer) in [failed, noRead, delivered].enumerated() {
            self.setGhostMode(true, readOnInteract: peer != noRead)
            XCTAssertEqual(self.fixture.wait(_internal_applyMaxReadMessageIdInteractively(
                postbox: self.fixture.postbox, stateManager: self.stateManager, messageId: self.messageId(peer, 1),
                automaticAccountPeerId: StateSyncFixture.accountPeerId)), false)
            let randomId = 8100 + Int64(i)
            let message = StoreMessage(peerId: peer, namespace: Namespaces.Message.Local, customStableId: nil,
                globallyUniqueId: randomId, groupingKey: nil, threadId: nil, timestamp: self.baseDate + 3,
                flags: peer == failed ? [.Failed] : [.Unsent], tags: [], globalTags: [], localTags: [], forwardInfo: nil,
                authorId: StateSyncFixture.accountPeerId, text: "Reply",
                attributes: [OutgoingMessageInfoAttribute(uniqueId: randomId, flags: [], acknowledged: false,
                    correlationId: nil, bubbleUpEmojiOrStickersets: [], partialReference: nil)], media: [])
            let ids = self.fixture.transaction { transaction in
                return transaction.addMessages([message], location: .Random)
            } ?? [:]
            let local = try XCTUnwrap(self.fixture.message(try XCTUnwrap(ids[randomId])))
            XCTAssertEqual(self.readState(peer)?.count, 1)
            XCTAssertNil(self.pendingRead(peer))
            if peer == failed {
                continue
            }
            let result = StateSyncApi.updateShortSentMessage(id: 2, pts: 100 + Int32(i), date: self.baseDate + 4)
            let _ = self.fixture.wait(applyUpdateMessage(postbox: self.fixture.postbox, stateManager: self.stateManager,
                message: local, cacheReferenceKey: nil, result: result, accountPeerId: StateSyncFixture.accountPeerId,
                pendingMessageEvent: { _ in }))
            self.drainOperationQueue()
        }
        for peer in [failed, noRead] {
            XCTAssertEqual(self.readState(peer)?.count, 1)
            XCTAssertNil(self.pendingRead(peer))
        }
        XCTAssertEqual(self.readState(delivered)?.count, 0)
        guard case .Push? = self.pendingRead(delivered) else {
            return XCTFail("No read queued for the confirmed interaction")
        }
    }

    func testAnOpenChatResumesReadingNewArrivalsAfterTurningOffTheOption() {
        let peerId = self.seedUserChat(208)
        self.fixture.removeAllHoles(peerId: peerId)
        self.fixture.seedReadState(peerId: peerId, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 0, count: 0)
        self.makeStateManager()
        self.setGhostMode(true)
        let installed = _internal_installInteractiveReadMessagesAction(postbox: self.fixture.postbox, stateManager: self.stateManager, accountPeerId: StateSyncFixture.accountPeerId, peerId: peerId, threadId: nil)
        defer { installed.dispose() }

        self.fixture.storeMessage(peerId: peerId, id: 1, timestamp: self.baseDate, authorId: peerId, text: "Still unread")
        XCTAssertEqual(self.readState(peerId)?.count, 1)
        XCTAssertNil(self.pendingRead(peerId))

        self.setGhostMode(true, suppressReads: false)
        self.fixture.storeMessage(peerId: peerId, id: 2, timestamp: self.baseDate + 1, authorId: peerId, text: "Read again")
        XCTAssertEqual(self.readState(peerId)?.count, 0)
        if case .Push? = self.pendingRead(peerId) {
        } else {
            XCTFail("Resumed automatic read did not schedule a push")
        }
    }

    func testAnOpenForumHonorsTheReadExceptionOfItsParentChat() {
        let forum = StateSyncFixture.channelPeerId(231)
        let channel = StateSyncFixture.makeChannel(id: forum, accessHash: 1, title: "Forum", isBroadcast: false).withUpdatedFlags([.isForum])
        self.fixture.seedChannel(channel, state: ChannelState(pts: 50, invalidatedPts: nil, synchronizedUntilMessageId: nil))
        self.fixture.seedChat(peerId: forum)
        self.fixture.storeMessage(peerId: forum, id: 1, timestamp: self.baseDate, authorId: nil, text: "First")
        // The parent and General have separate read states. Without a parent
        // snapshot Postbox queues .Validate for the first incoming message.
        self.fixture.seedReadState(peerId: forum, maxIncomingReadId: 1, maxOutgoingReadId: 0, maxKnownId: 1, count: 0)
        self.fixture.transaction { transaction -> Void in
            transaction.removeHole(peerId: forum, threadId: 1, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... (Int32.max - 1))
            let topic = MessageHistoryThreadData(creationDate: 1, isOwnedByMe: false, author: StateSyncFixture.accountPeerId,
                info: EngineMessageHistoryThread.Info(title: "General", icon: nil, iconColor: 0), incomingUnreadCount: 0,
                isMarkedUnread: false, maxIncomingReadId: 1, maxKnownMessageId: 1, maxOutgoingReadId: 0, isClosed: false,
                isHidden: false, notificationSettings: TelegramPeerNotificationSettings.defaultSettings, isMessageFeeRemoved: false)
            transaction.setMessageHistoryThreadInfo(peerId: forum, threadId: 1, info: StoredMessageHistoryThreadInfo(topic))
        }
        func readMarker() -> Int32? {
            return self.fixture.transaction { transaction -> Int32? in
                transaction.getMessageHistoryThreadInfo(peerId: forum, threadId: 1)?.data.get(MessageHistoryThreadData.self)?.maxIncomingReadId
            } ?? nil
        }
        self.makeStateManager()
        self.setGhostMode(true)
        let installed = _internal_installInteractiveReadMessagesAction(postbox: self.fixture.postbox, stateManager: self.stateManager, accountPeerId: StateSyncFixture.accountPeerId, peerId: forum, threadId: 1)
        defer { installed.dispose() }
        XCTAssertNil(self.pendingRead(forum))
        self.fixture.storeMessage(peerId: forum, id: 2, timestamp: self.baseDate + 1, authorId: nil, text: "Hidden")
        XCTAssertEqual(readMarker(), 1)
        XCTAssertEqual(self.readState(forum)?.count, 1)
        XCTAssertNil(self.pendingRead(forum))
        self.setGhostMode(true, exceptions: [forum])
        self.fixture.storeMessage(peerId: forum, id: 3, timestamp: self.baseDate + 2, authorId: nil, text: "Visible")
        XCTAssertEqual(readMarker(), 3)
    }

    func testAnInteractionWithAChannelPostDoesNotQueueAFakeGeneralTopic() {
        let channel = self.seedChannel(232, pts: 4, storedMessageId: 2)
        self.fixture.removeAllHoles(peerId: channel)
        self.fixture.seedReadState(peerId: channel, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 2, count: 1)
        self.makeStateManager()
        self.setGhostMode(true, readOnInteract: true)
        self.fixture.transaction { transaction -> Void in
            let message = self.messageId(channel, 2)
            XCTAssertEqual(transaction.getMessage(message)?.threadId, 1)
            ayuGhostReadAfterInteraction(transaction: transaction, stateManager: self.stateManager, messageId: message)
            XCTAssertNil(transaction.getPreferencesEntry(key: PreferencesKeys.pendingThreadReads))
        }
        XCTAssertEqual(self.readState(channel)?.count, 0)
        if case .Push? = self.pendingRead(channel) {
        } else {
            XCTFail("No ordinary channel read queued")
        }
    }

    func testAConfirmedInteractionReadsOnlyItsEligibleCloudChat() {
        let selected = self.seedUserChat(211)
        let other = self.seedUserChat(212)
        for peerId in [selected, other] {
            self.fixture.removeAllHoles(peerId: peerId)
            self.fixture.storeMessage(peerId: peerId, id: 1, timestamp: self.baseDate, authorId: peerId, text: "Unread")
            self.fixture.seedReadState(peerId: peerId, maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 1, count: 1)
        }
        self.makeStateManager()

        func interact() {
            self.fixture.transaction { transaction -> Void in
                ayuGhostReadAfterInteraction(transaction: transaction, stateManager: self.stateManager, messageId: self.messageId(selected, 1))
            }
        }

        self.setGhostMode(true)
        interact()
        XCTAssertEqual(self.readState(selected)?.count, 1)
        XCTAssertNil(self.pendingRead(selected))

        self.setGhostMode(true, readOnInteract: true, exceptions: [selected])
        interact()
        XCTAssertEqual(self.readState(selected)?.count, 1)
        XCTAssertNil(self.pendingRead(selected))

        self.setGhostMode(true, readOnInteract: true)
        interact()
        XCTAssertEqual(self.readState(selected)?.count, 0)
        XCTAssertEqual(self.readState(other)?.count, 1)
        XCTAssertNil(self.pendingRead(other))
        if case .Push? = self.pendingRead(selected) {
        } else {
            XCTFail("Confirmed interaction did not queue a read push")
        }

        self.fixture.transaction { transaction -> Void in
            transaction.confirmSynchronizedIncomingReadState(selected)
        }
        interact()
        XCTAssertNil(self.pendingRead(selected))
    }
}
