import XCTest
import Postbox
import TelegramApi
@testable import TelegramCore

final class AyuSearchMessagesTests: XCTestCase {
    private let chat = StateSyncFixture.channelPeerId(100)
    private let author = StateSyncFixture.userPeerId(200)
    private let other = StateSyncFixture.userPeerId(201)

    private func message(id: Int32, author: PeerId?, chat: PeerId? = nil, thread: Int64? = nil, caption: String = "") -> StoreMessage {
        return StoreMessage(
            id: MessageId(peerId: chat ?? self.chat, namespace: Namespaces.Message.Cloud, id: id),
            customStableId: nil, globallyUniqueId: nil, groupingKey: 123, threadId: thread,
            timestamp: 1000 + id, flags: [.Incoming], tags: [], globalTags: [], localTags: [],
            forwardInfo: nil, authorId: author, text: caption, attributes: [], media: []
        )
    }

    func testUnavailableAuthorDoesNotBecomeAnySender() throws {
        let absent = StateSyncFixture.makeUser(id: self.author, firstName: "A")
        let selected = StateSyncFixture.makeUser(id: self.author, accessHash: 1, firstName: "A")
        let different = StateSyncFixture.makeUser(id: self.other, accessHash: 2, firstName: "B")
        let anyone = try XCTUnwrap(SearchMessagesAuthor(fromId: nil, peer: nil))
        XCTAssertNil(anyone.inputPeer)
        XCTAssertNil(SearchMessagesAuthor(fromId: self.author, peer: nil))
        XCTAssertNil(SearchMessagesAuthor(fromId: self.author, peer: absent))
        XCTAssertNil(SearchMessagesAuthor(fromId: self.author, peer: different))
        let resolved = try XCTUnwrap(SearchMessagesAuthor(fromId: self.author, peer: selected))
        XCTAssertNotNil(resolved.inputPeer)
    }

    func testCursorScopeIncludesAccountPeerTopicMediaAndText() {
        let account = StateSyncFixture.userPeerId(300)
        func scope(owner: PeerId? = nil, chat: PeerId? = nil, thread: Int64 = 10, tags: MessageTags = .photo, query: String = "report") -> SearchMessagesScope {
            return .messages(owner: owner ?? account, location: .peer(peerId: chat ?? self.chat, fromId: self.author, tags: tags, reactions: nil, threadId: thread, minDate: nil, maxDate: nil), query: query)
        }
        let initial = scope()
        XCTAssertEqual(initial, scope())
        XCTAssertNotEqual(initial, scope(owner: self.other))
        XCTAssertNotEqual(initial, scope(chat: StateSyncFixture.channelPeerId(101)))
        XCTAssertNotEqual(initial, scope(thread: 11))
        XCTAssertNotEqual(initial, scope(tags: .video))
        XCTAssertNotEqual(initial, scope(query: "other"))
        XCTAssertNotEqual(initial, .hashtag(owner: account, hashtag: "report"))
        XCTAssertNotEqual(initial, .localSaved)
    }

    func testTopicRequestKeepsAuthorAndMediaWithoutSearchingThePreviousGroup() throws {
        let channel = StateSyncFixture.makeChannel(id: self.chat, accessHash: 1, title: "Test", isBroadcast: false).withUpdatedFlags([.isForum])
        let user = StateSyncFixture.makeUser(id: self.author, accessHash: 2, firstName: "A")
        let peers: [PeerId: Peer] = [self.chat: channel, self.author: user]
        func request(thread: Int64?) -> SearchMessagesPeerRequest? {
            let location = SearchMessagesLocation.peer(peerId: self.chat, fromId: self.author, tags: .file, reactions: nil, threadId: thread, minDate: nil, maxDate: nil)
            return SearchMessagesPeerRequest(location: location, owner: self.other, getPeer: { peers[$0] })
        }
        let topic = try XCTUnwrap(request(thread: 10))
        XCTAssertEqual(topic.flags, 3)
        XCTAssertNotNil(topic.from)
        XCTAssertEqual(topic.topMsgId, 10)
        XCTAssertNil(topic.savedPeer)
        guard case .inputMessagesFilterDocument = topic.filter else { return XCTFail("Missing file filter") }
        XCTAssertFalse(topic.includesMigratedGroup)
        XCTAssertTrue(try XCTUnwrap(request(thread: nil)).includesMigratedGroup)
        XCTAssertNil(request(thread: Int64(Int32.max) + 1))
    }

    func testSavedDialogFailsClosedAndTextIsNotDiscardedForASavedTag() throws {
        let tag = MessageReaction.Reaction.builtin("⭐")
        let location = SearchMessagesLocation.peer(peerId: self.author, fromId: nil, tags: nil, reactions: [tag], threadId: self.other.toInt64(), minDate: nil, maxDate: nil)
        XCTAssertEqual(location.singleSavedTag(owner: self.author, query: ""), tag)
        XCTAssertNil(location.singleSavedTag(owner: self.other, query: ""))
        XCTAssertNil(location.singleSavedTag(owner: self.author, query: "report"))
        let owner = StateSyncFixture.makeUser(id: self.author, accessHash: 1, firstName: "A")
        let source = StateSyncFixture.makeUser(id: self.other, accessHash: 2, firstName: "B")
        var peers: [PeerId: Peer] = [self.author: owner]
        XCTAssertNil(SearchMessagesPeerRequest(location: location, owner: self.author, getPeer: { peers[$0] }))
        peers[self.other] = source
        let request = try XCTUnwrap(SearchMessagesPeerRequest(location: location, owner: self.author, getPeer: { peers[$0] }))
        XCTAssertEqual(request.flags, 12)
        XCTAssertNotNil(request.savedPeer)
        XCTAssertNil(request.topMsgId)
        XCTAssertEqual(request.reactions?.count, 1)
        XCTAssertFalse(request.includesMigratedGroup)
        let multiple = SearchMessagesLocation.peer(peerId: self.author, fromId: nil, tags: nil, reactions: [tag, .custom(7)], threadId: nil, minDate: nil, maxDate: nil)
        XCTAssertNil(multiple.singleSavedTag(owner: self.author, query: ""))
    }

    func testSavedTagTapCentresOlderSelectionAndRejectsStaleRows() throws {
        let box = try StateSyncFixture(name: "saved-tag-centre")
        defer { XCTAssertTrue(box.close()) }
        let owner = StateSyncFixture.accountPeerId
        let topic = self.author.toInt64()
        let star = MessageReaction.Reaction.builtin("⭐")
        box.seedPeers([StateSyncFixture.makeUser(id: owner, accessHash: 1, firstName: "A")])
        box.seedChat(peerId: owner)
        func key(_ id: Int32) -> MessageId {
            MessageId(peerId: owner, namespace: Namespaces.Message.Cloud, id: id)
        }
        let rows = (Int32(1) ... 8).map { id -> StoreMessage in
            let reaction = MessageReaction(value: id == 7 ? .custom(7) : star, count: 1, chosenOrder: 0)
            let tags = ReactionsMessageAttribute(canViewList: false, isTags: true, reactions: [reaction], recentPeers: [], topPeers: [])
            return StoreMessage(id: key(id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil,
                threadId: id == 6 ? self.other.toInt64() : topic, timestamp: 1000, flags: [],
                tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: owner, text: "", attributes: [tags], media: [])
        }
        box.transaction { transaction in
            let _ = transaction.addMessages(rows, location: .UpperHistoryBlock)
        }
        func page(_ center: MessageId?, limit: Int = 3) throws -> [Int32] {
            return try XCTUnwrap(box.transaction { transaction in
                savedTagSearchPage(transaction: transaction, peerId: owner, threadId: topic, reaction: star, centerId: center, limit: limit).map { $0.id.id }
            })
        }
        XCTAssertEqual(try page(nil), [8, 5, 4])
        XCTAssertEqual(try page(key(2)), [3, 2, 1])
        XCTAssertEqual(try page(key(1)), [3, 2, 1])
        XCTAssertEqual(try page(key(8)), [8, 5, 4])
        XCTAssertEqual(try page(key(4), limit: 4), [8, 5, 4, 3])
        XCTAssertEqual(try page(key(2), limit: 1), [2])
        XCTAssertEqual(try page(key(3), limit: 0), [])
        XCTAssertEqual(try page(key(6)), [])
        XCTAssertEqual(try page(key(7)), [])
        XCTAssertEqual(try page(key(9)), [])
        XCTAssertEqual(try page(MessageId(peerId: self.other, namespace: Namespaces.Message.Cloud, id: 2)), [])
        XCTAssertEqual(try page(MessageId(peerId: owner, namespace: Namespaces.Message.ScheduledCloud, id: 2)), [])
    }

    func testFilteredPageRejectsMissingAndDifferentAuthors() {
        let selected = StateSyncFixture.makeUser(id: self.author, firstName: "A")
        let peers: [PeerId: Peer] = [self.author: selected]
        let rows = [self.message(id: 1, author: nil), self.message(id: 2, author: self.author), self.message(id: 3, author: self.other)]
        let filtered = rows.compactMap { renderedSearchMessage(message: $0, peers: peers, fromId: self.author) }
        XCTAssertEqual(filtered.map { $0.id.id }, [2])
        XCTAssertEqual(filtered.first?.author?.id, self.author)
        XCTAssertEqual(rows.compactMap { renderedSearchMessage(message: $0, peers: peers, fromId: nil) }.count, 3)
    }

    func testAlbumSplitAcrossPagesAndLocalSiblingsStaysInItsChatAndTopic() throws {
        let source = self.message(id: 5, author: self.author)
        let caption = self.message(id: 4, author: self.author, thread: 1, caption: "block")
        let otherTopic = self.message(id: 3, author: self.author, thread: 2)
        let otherChat = self.message(id: 5, author: self.author, chat: StateSyncFixture.channelPeerId(101))
        let hits = try [source, caption, otherTopic, otherChat].map { row in
            EngineMessage(try XCTUnwrap(renderedSearchMessage(message: row, peers: [:], fromId: self.author)))
        }
        XCTAssertNil(locallyRenderedMessage(message: source, peers: [:])?.groupingKey)
        XCTAssertEqual(hits[0].groupingKey, source.groupingKey)
        // No broadcast peer was supplied. Shared rules only apply to these hits
        // after enabling them in chats, including the General topic.
        var filters = AyuMessageFilters(rules: [AyuMessageFilterRule(text: "block")])
        var defaultEvaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        XCTAssertTrue(defaultEvaluation.hiddenMessageIds(in: hits).isEmpty)
        filters.enableSharedInChats = true
        var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        XCTAssertTrue(evaluation.hiddenMessageIds(in: [hits[0]]).isEmpty)
        XCTAssertEqual(evaluation.hiddenMessageIds(in: [hits[0]], localAlbums: [hits[0].id: [hits[1]]]), [hits[0].id])
        XCTAssertEqual(evaluation.hiddenMessageIds(in: hits), [hits[0].id, hits[1].id])
        XCTAssertEqual(evaluation.hiddenMessageIds(in: Array(hits.reversed())), [hits[0].id, hits[1].id])
    }
}
