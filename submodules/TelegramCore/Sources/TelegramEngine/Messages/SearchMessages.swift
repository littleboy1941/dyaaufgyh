import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit


public enum SearchMessagesLocation: Equatable {
    case general(scope: TelegramSearchPeersScope, groupId: PeerGroupId?, tags: MessageTags?, minDate: Int32?, maxDate: Int32?, folderId: Int32?, communityId: PeerId?)
    case peer(peerId: PeerId, fromId: PeerId?, tags: MessageTags?, reactions: [MessageReaction.Reaction]?, threadId: Int64?, minDate: Int32?, maxDate: Int32?)
    case sentMedia(tags: MessageTags?)
}

private struct SearchMessagesPeerState: Equatable {
    let messages: [Message]
    let readStates: [PeerId: CombinedPeerReadState]
    let threadInfo: [MessageId: MessageHistoryThreadData]
    let totalCount: Int32
    let completed: Bool
    let nextRate: Int32?
    
    static func ==(lhs: SearchMessagesPeerState, rhs: SearchMessagesPeerState) -> Bool {
        if lhs.totalCount != rhs.totalCount {
            return false
        }
        if lhs.completed != rhs.completed {
            return false
        }
        if lhs.messages.count != rhs.messages.count {
            return false
        }
        for i in 0 ..< lhs.messages.count {
            if lhs.messages[i].id != rhs.messages[i].id {
                return false
            }
        }
        if lhs.nextRate != rhs.nextRate {
            return false
        }
        return true
    }
}

public struct SearchMessagesResult: Equatable {
    public let messages: [Message]
    public let threadInfo: [MessageId: MessageHistoryThreadData]
    public let readStates: [PeerId: CombinedPeerReadState]
    public let totalCount: Int32
    public let completed: Bool
    
    public init(messages: [Message], readStates: [PeerId: CombinedPeerReadState], threadInfo:[MessageId : MessageHistoryThreadData], totalCount: Int32, completed: Bool) {
        self.messages = messages
        self.threadInfo = threadInfo
        self.readStates = readStates
        self.totalCount = totalCount
        self.completed = completed
    }
    
    public static func ==(lhs: SearchMessagesResult, rhs: SearchMessagesResult) -> Bool {
        if lhs.messages.count != rhs.messages.count {
            return false
        }
        for i in 0 ..< lhs.messages.count {
            if lhs.messages[i].index != rhs.messages[i].index {
                return false
            }
            if lhs.messages[i].stableVersion != rhs.messages[i].stableVersion {
                return false
            }
        }
        return true
    }
}

public struct SearchMessagesState: Equatable {
    fileprivate let main: SearchMessagesPeerState
    fileprivate let additional: SearchMessagesPeerState?
    fileprivate let scope: SearchMessagesScope
}

// Each cursor contains all previously rendered messages. Never seed a new
// query, topic, account or media filter with an unrelated page.
enum SearchMessagesScope: Equatable {
    case messages(owner: PeerId, location: SearchMessagesLocation, query: String)
    case hashtag(owner: PeerId, hashtag: String)
    case localSaved
}

extension SearchMessagesLocation {
    // getMessagesWithCustomTag can only evaluate a single tag. A text query
    // or multiple tags need the regular search path with all conditions.
    func singleSavedTag(owner: PeerId, query: String) -> MessageReaction.Reaction? {
        guard query.isEmpty, case let .peer(peerId, nil, nil, reactions, _, minDate, maxDate) = self,
              peerId == owner, let reactions, reactions.count == 1,
              (minDate ?? 0) == 0, (maxDate ?? 0) == 0 else { return nil }
        return reactions.first
    }
}

// A selected author that cannot be resolved must never turn into "anyone",
// including when requesting a page from the pre-migration group.
struct SearchMessagesAuthor {
    let inputPeer: Api.InputPeer?

    init?(fromId: PeerId?, peer: Peer?) {
        guard let fromId else {
            self.inputPeer = nil
            return
        }
        guard let peer, peer.id == fromId, let inputPeer = apiInputPeer(peer) else { return nil }
        self.inputPeer = inputPeer
    }
}

// Count and row requests must describe the same search. Saved dialogs and
// channel direct messages use a peer id, whereas ordinary topics use topMsgId.
struct SearchMessagesPeerRequest {
    let peer: Api.InputPeer
    let from: Api.InputPeer?
    let savedPeer: Api.InputPeer?
    let topMsgId: Int32?
    let reactions: [Api.Reaction]?
    let filter: Api.MessagesFilter
    let flags: Int32

    init?(location: SearchMessagesLocation, owner: PeerId, getPeer: (PeerId) -> Peer?) {
        guard case let .peer(peerId, fromId, tags, reactions, threadId, _, _) = location,
              let peer = getPeer(peerId), peer.id == peerId, let input = apiInputPeer(peer),
              let author = SearchMessagesAuthor(fromId: fromId, peer: fromId.flatMap(getPeer)) else { return nil }
        self.peer = input
        self.from = author.inputPeer
        self.filter = tags.flatMap(messageFilterForTagMask) ?? .inputMessagesFilterEmpty
        self.reactions = reactions?.map { $0.apiReaction }
        var flags: Int32 = author.inputPeer == nil ? 0 : (1 << 0)
        if let threadId {
            if peerId == owner || peer.isMonoForum {
                let id = PeerId(threadId)
                guard let subPeer = getPeer(id), subPeer.id == id, let savedPeer = apiInputPeer(subPeer) else { return nil }
                self.savedPeer = savedPeer
                self.topMsgId = nil
                flags |= 1 << 2
            } else {
                guard let topMsgId = Int32(exactly: threadId) else { return nil }
                self.topMsgId = topMsgId
                self.savedPeer = nil
                flags |= 1 << 1
            }
        } else {
            self.topMsgId = nil
            self.savedPeer = nil
        }
        if reactions != nil { flags |= 1 << 3 }
        self.flags = flags
    }

    // A group before migration never contained the new channel's topics.
    var includesMigratedGroup: Bool {
        return self.topMsgId == nil && self.savedPeer == nil
    }
}

func renderedSearchMessage(message: StoreMessage, peers: [PeerId: Peer], fromId: PeerId?, associatedThreadInfo: Message.AssociatedThreadInfo? = nil) -> Message? {
    guard fromId == nil || message.authorId == fromId else { return nil }
    // Search displays individual rows, but filters need the original album
    // key to match cached siblings and results split across network pages.
    return locallyRenderedMessage(message: message, peers: peers, associatedThreadInfo: associatedThreadInfo, preserveGroupingKey: true)
}

private func mergedState(transaction: Transaction, seedConfiguration: SeedConfiguration, accountPeerId: PeerId, state: SearchMessagesPeerState?, result: Api.messages.Messages?, fromId: PeerId? = nil) -> SearchMessagesPeerState? {
    guard let result = result else {
        return state
    }
    let messages: [Api.Message]
    let chats: [Api.Chat]
    let users: [Api.User]
    let totalCount: Int32
    let nextRate: Int32?
    switch result {
        case let .channelMessages(channelMessagesData):
            let (_, _, count, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
            messages = apiMessages
            let _ = apiTopics
            chats = apiChats
            users = apiUsers
            totalCount = count
            nextRate = nil
        case let .messages(messagesData):
            let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
            messages = apiMessages
            chats = apiChats
            users = apiUsers
            totalCount = Int32(messages.count)
            nextRate = nil
        case let .messagesSlice(messagesSliceData):
            let (_, count, apiNextRate, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
            messages = apiMessages
            chats = apiChats
            users = apiUsers
            totalCount = count
            nextRate = apiNextRate
        case let .messagesNotModified(messagesNotModifiedData):
            let _ = messagesNotModifiedData.count
            messages = []
            chats = []
            users = []
            totalCount = 0
            nextRate = nil
    }
    
    var peers: [PeerId: Peer] = [:]
    
    for user in users {
        if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
            peers[user.id] = user
        }
    }
    
    for chat in chats {
        if let groupOrChannel = parseTelegramGroupOrChannel(chat: chat) {
            peers[groupOrChannel.id] = groupOrChannel
        }
    }
    
    var peerIdsSet: Set<PeerId> = Set()
    var readStates: [PeerId: CombinedPeerReadState] = [:]
    var threadInfo: [MessageId : MessageHistoryThreadData] = [:]
    if let state = state {
        threadInfo = state.threadInfo
    }
    
    var renderedMessages: [Message] = []
    for message in messages {
        var peerIsForum = false
        if let peerId = message.peerId, let peer = peers[peerId], peer.isForumOrMonoForum {
            peerIsForum = true
        }
        if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peerIsForum) {
            var associatedThreadInfo: Message.AssociatedThreadInfo?
            if let threadId = message.threadId, let threadInfo = transaction.getMessageHistoryThreadInfo(peerId: message.id.peerId, threadId: threadId) {
                associatedThreadInfo = seedConfiguration.decodeMessageThreadInfo(threadInfo.data)
            }
            if let renderedMessage = renderedSearchMessage(message: message, peers: peers, fromId: fromId, associatedThreadInfo: associatedThreadInfo) {
                let peerId = renderedMessage.id.peerId
                renderedMessages.append(renderedMessage)
                peerIdsSet.insert(peerId)
                for attribute in renderedMessage.attributes {
                    if let attribute = attribute as? ReplyMessageAttribute {
                        if let threadMessageId = attribute.threadMessageId {
                            let threadId = Int64(threadMessageId.id)
                            if let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                threadInfo[renderedMessage.id] = data
                                break
                            }
                        }
                    }
                }
            }
        }
    }
    
    for peerId in peerIdsSet {
        if let readState = transaction.getCombinedPeerReadState(peerId) {
            readStates[peerId] = readState
        }
    }
    
    renderedMessages.sort(by: { lhs, rhs in
        return lhs.index > rhs.index
    })
        
    let completed = renderedMessages.isEmpty || renderedMessages.count == totalCount
    if let previous = state {
        var currentIds = Set<MessageId>()
        var mergedMessages: [Message] = []
        for message in previous.messages {
            if currentIds.contains(message.id) {
                continue
            }
            currentIds.insert(message.id)
            mergedMessages.append(message)
        }
        for message in renderedMessages {
            if currentIds.contains(message.id) {
                continue
            }
            currentIds.insert(message.id)
            mergedMessages.append(message)
        }
        mergedMessages.sort(by: { lhs, rhs in
            return lhs.index > rhs.index
        })
        return SearchMessagesPeerState(messages: mergedMessages, readStates: readStates, threadInfo: threadInfo, totalCount: completed ? Int32(mergedMessages.count) : totalCount, completed: completed, nextRate: nextRate)
    } else {
        return SearchMessagesPeerState(messages: renderedMessages, readStates: readStates, threadInfo: threadInfo, totalCount: completed ? Int32(renderedMessages.count) : totalCount, completed: completed, nextRate: nextRate)
    }
}

private func mergedResult(_ state: SearchMessagesState) -> SearchMessagesResult {
    var messages: [Message] = state.main.messages
    if let additional = state.additional {
        if state.main.completed {
            messages.append(contentsOf: additional.messages)
        } else if let lastMessage = state.main.messages.last {
            let earliestIndex = lastMessage.index
            messages.append(contentsOf: additional.messages.filter({ $0.index > earliestIndex }))
        }
    }
    messages.sort(by: { lhs, rhs in
        return lhs.index > rhs.index
    })
    
    var readStates: [PeerId: CombinedPeerReadState] = [:]
    for message in messages {
        let readState = state.main.readStates[message.id.peerId] ?? state.additional?.readStates[message.id.peerId]
        if let readState = readState {
            readStates[message.id.peerId] = readState
        }
    }
    
    var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
    for message in messages {
        let data = state.main.threadInfo[message.id] ?? state.additional?.threadInfo[message.id]
        if let data = data {
            threadInfo[message.id] = data
        }
    }
    
    return SearchMessagesResult(messages: messages, readStates: readStates, threadInfo: threadInfo, totalCount: state.main.totalCount + (state.additional?.totalCount ?? 0), completed: state.main.completed && (state.additional?.completed ?? true))
}

// Resolve local Saved Messages queries before either the count or the results
// can reach a network request. An empty local result is final, not a fallback.
private func withSavedReactionSearch<T>(account: Account, location: SearchMessagesLocation, query: String, result: @escaping ([Message]) -> T, standard: @escaping () -> Signal<T, NoError>) -> Signal<T, NoError> {
    guard case let .peer(peerId, fromId, tags, reactions, threadId, minDate, maxDate) = location,
          peerId == account.peerId, let reactions, !reactions.isEmpty else { return standard() }
    return account.postbox.transaction { transaction -> [Message]? in
        let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self)
        guard let local = settings?.ayuSavedReactions(for: peerId, isPremium: (transaction.getPeer(peerId) as? TelegramUser)?.isPremium) else { return nil }
        return local.search(reactions: reactions, threadId: threadId, query: query, fromId: fromId, tags: tags,
            minDate: minDate, maxDate: maxDate, load: { transaction.getMessage($0) })
    }
    |> mapToSignal { messages -> Signal<T, NoError> in
        guard let messages else { return standard() }
        return .single(result(messages))
    }
}

func _internal_getSearchMessageCount(account: Account, location: SearchMessagesLocation, query: String) -> Signal<Int?, NoError> {
    return withSavedReactionSearch(account: account, location: location, query: query, result: { messages in
        return Optional(messages.count)
    }, standard: {
        return standardSearchMessageCount(account: account, location: location, query: query)
    })
}

private func standardSearchMessageCount(account: Account, location: SearchMessagesLocation, query: String) -> Signal<Int?, NoError> {
    guard case let .peer(_, _, _, _, _, minDate, maxDate) = location else { return .single(nil) }
    return account.postbox.transaction { transaction in
        return SearchMessagesPeerRequest(location: location, owner: account.peerId, getPeer: transaction.getPeer)
    }
    |> mapToSignal { request -> Signal<Int?, NoError> in
        guard let request else { return .single(nil) }
        return account.network.request(Api.functions.messages.search(flags: request.flags, peer: request.peer, q: query, fromId: request.from, savedPeerId: request.savedPeer, savedReaction: request.reactions, topMsgId: request.topMsgId, filter: request.filter, minDate: minDate ?? 0, maxDate: maxDate ?? 0, offsetId: 0, addOffset: 0, limit: 1, maxId: 0, minId: 0, hash: 0))
        |> map { result -> Int? in
            switch result {
            case let .channelMessages(channelMessagesData):
                let count = channelMessagesData.count
                return Int(count)
            case let .messages(messagesData):
                let messages = messagesData.messages
                return messages.count
            case let .messagesNotModified(messagesNotModifiedData):
                let count = messagesNotModifiedData.count
                return Int(count)
            case let .messagesSlice(messagesSliceData):
                let count = messagesSliceData.count
                return Int(count)
            }
        }
        |> `catch` { _ -> Signal<Int?, NoError> in
            return .single(nil)
        }
    }
}

private func savedReactionPage(messages: [Message]) -> (SearchMessagesResult, SearchMessagesState) {
    let count = Int32(clamping: messages.count)
    let page = SearchMessagesPeerState(messages: messages, readStates: [:], threadInfo: [:], totalCount: count, completed: true, nextRate: nil)
    let result = SearchMessagesResult(messages: messages, readStates: [:], threadInfo: [:], totalCount: count, completed: true)
    return (result, SearchMessagesState(main: page, additional: nil, scope: .localSaved))
}

public extension TelegramEngine {
    // ChatController replaces the subscription when tags change. Observe the
    // tagged messages too, so an edit or deletion updates an open result list.
    func ayuObserveSavedReaction(_ local: AyuSavedReactions, reaction: MessageReaction.Reaction, threadId: Int64?, query: String) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
        let owner = self.account.peerId
        guard local.owner == owner else { return .single(savedReactionPage(messages: [])) }
        let ids = local.messageIds(matching: reaction)
        guard !ids.isEmpty else { return .single(savedReactionPage(messages: [])) }
        let key = PostboxViewKey.messages(ids)
        let preferences = PostboxViewKey.preferences(keys: [PreferencesKeys.ayuSettings])
        let user = PostboxViewKey.basicPeer(owner)
        return self.account.postbox.combinedView(keys: [key, preferences, user])
        |> map { view -> (SearchMessagesResult, SearchMessagesState) in
            guard let settings = (view.views[preferences] as? PreferencesView)?.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self),
                  let peer = (view.views[user] as? BasicPeerView)?.peer as? TelegramUser,
                  settings.ayuSavedReactions(for: owner, isPremium: peer.isPremium) == local,
                  let messages = (view.views[key] as? MessagesView)?.messages else {
                return savedReactionPage(messages: [])
            }
            let hits = local.search(reactions: [reaction], threadId: threadId, query: query, load: { messages[$0] })
            return savedReactionPage(messages: hits)
        }
        |> distinctUntilChanged(isEqual: { $0.0 == $1.0 })
    }
}

func _internal_searchMessages(account: Account, location: SearchMessagesLocation, query: String, state: SearchMessagesState?, centerId: MessageId?, limit: Int32 = 100) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    return withSavedReactionSearch(account: account, location: location, query: query, result: savedReactionPage, standard: {
        return standardSearchMessages(account: account, location: location, query: query, state: state, centerId: centerId, limit: limit)
    })
}

// A tap in the scrollable Saved Messages tag history can be much older than
// the newest 500 hits. Keep the selected row and its neighbours in the page
// used by the chat arrows, checking membership in the same tag and topic.
func savedTagSearchPage(transaction: Transaction, peerId: PeerId, threadId: Int64?, reaction: MessageReaction.Reaction, centerId: MessageId?, limit: Int = 500) -> [Message] {
    guard limit > 0 else { return [] }
    let namespace = Namespaces.Message.Cloud
    let upper = MessageIndex.upperBound(peerId: peerId, namespace: namespace)
    let lower = MessageIndex.lowerBound(peerId: peerId, namespace: namespace)
    let tag = ReactionsMessageAttribute.messageTag(reaction: reaction)
    func fetch(_ start: MessageIndex, _ end: MessageIndex, includeStart: Bool, count: Int) -> [Message] {
        guard count > 0 else { return [] }
        return transaction.getMessagesWithCustomTag(peerId: peerId, namespace: namespace, threadId: threadId, customTag: tag, from: start, includeFrom: includeStart, to: end, limit: count)
    }
    guard let centerId else { return fetch(upper, lower, includeStart: false, count: limit) }
    guard centerId.peerId == peerId, centerId.namespace == namespace,
          let center = transaction.getMessage(centerId)?.index else { return [] }
    let olderLimit = limit - limit / 2
    var older = fetch(center, lower, includeStart: true, count: olderLimit)
    guard older.first?.id == centerId else { return [] }
    let newer = fetch(center, upper, includeStart: false, count: limit - older.count)
    let remaining = limit - older.count - newer.count
    if remaining > 0, older.count == olderLimit, let last = older.last {
        older.append(contentsOf: fetch(last.index, lower, includeStart: false, count: remaining))
    }
    return Array(newer.reversed()) + older
}

private func standardSearchMessages(account: Account, location: SearchMessagesLocation, query: String, state: SearchMessagesState?, centerId: MessageId?, limit: Int32) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    let requiredAuthor: PeerId?
    if case let .peer(_, fromId, _, _, _, _, _) = location {
        requiredAuthor = fromId
    } else {
        requiredAuthor = nil
    }
    let scope = SearchMessagesScope.messages(owner: account.peerId, location: location, query: query)
    let state = state?.scope == scope ? state : nil
    if let reaction = location.singleSavedTag(owner: account.peerId, query: query), case let .peer(peerId, _, _, _, threadId, _, _) = location {
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            let messages = savedTagSearchPage(transaction: transaction, peerId: peerId, threadId: threadId, reaction: reaction, centerId: centerId)
            
            return (
                SearchMessagesResult(
                    messages: messages,
                    readStates: [:],
                    threadInfo: [:],
                    totalCount: Int32(messages.count),
                    completed: true
                ),
                SearchMessagesState(
                    main: SearchMessagesPeerState(
                        messages: messages,
                        readStates: [:],
                        threadInfo: [:],
                        totalCount: Int32(messages.count),
                        completed: true,
                        nextRate: nil
                    ),
                    additional: nil, scope: scope
                )
            )
        }
    }
    
    let remoteSearchResult: Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError>
    switch location {
        case let .peer(peerId, fromId, tags, reactions, threadId, minDate, maxDate):
            if peerId.namespace == Namespaces.Peer.SecretChat {
                return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
                    var readStates: [PeerId: CombinedPeerReadState] = [:]
                    var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
                    if let readState = transaction.getCombinedPeerReadState(peerId) {
                        readStates[peerId] = readState
                    }
                    var result = transaction.searchMessages(peerId: peerId, query: query, tags: tags)
                    if let fromId {
                        result.removeAll { $0.author?.id != fromId }
                    }
                    
                    for message in result {
                        for attribute in message.attributes {
                            if let attribute = attribute as? ReplyMessageAttribute {
                                if let threadMessageId = attribute.threadMessageId {
                                    let threadId = Int64(threadMessageId.id)
                                    if let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                        threadInfo[message.id] = data
                                        break
                                    }
                                }
                            }
                        }
                    }
                    
                    return (SearchMessagesResult(messages: result, readStates: readStates, threadInfo: threadInfo, totalCount: Int32(result.count), completed: true), SearchMessagesState(main: SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: nil, scope: scope))
                }
            }
            
            remoteSearchResult = account.postbox.transaction { transaction -> (request: SearchMessagesPeerRequest, migratedPeer: Api.InputPeer?)? in
                guard let request = SearchMessagesPeerRequest(location: location, owner: account.peerId, getPeer: transaction.getPeer) else { return nil }
                var migratedPeer: Api.InputPeer?
                if request.includesMigratedGroup, peerId.namespace == Namespaces.Peer.CloudChannel,
                   let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData,
                   let reference = cachedData.migrationReference {
                    migratedPeer = transaction.getPeer(reference.maxMessageId.peerId).flatMap(apiInputPeer)
                }
                return (request, migratedPeer)
            }
            |> mapToSignal { values -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                guard let (request, migratedPeer) = values else { return .single((nil, nil)) }

                func page(_ input: Api.InputPeer, previous: SearchMessagesPeerState?, history: Bool) -> Signal<Api.messages.Messages?, NoError> {
                    guard previous?.completed != true else { return .single(nil) }
                    let offset = previous?.messages.last?.id.id ?? 0
                    let signal: Signal<Api.messages.Messages, MTRpcError>
                    if history {
                        signal = account.network.request(Api.functions.messages.getHistory(peer: input, offsetId: offset, offsetDate: 0, addOffset: 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
                    } else {
                        signal = account.network.request(Api.functions.messages.search(flags: request.flags, peer: input, q: query, fromId: request.from, savedPeerId: request.savedPeer, savedReaction: request.reactions, topMsgId: request.topMsgId, filter: request.filter, minDate: minDate ?? 0, maxDate: maxDate ?? (Int32.max - 1), offsetId: offset, addOffset: 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
                    }
                    return signal
                    |> map(Optional.init)
                    |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                        return .single(nil)
                    }
                }

                let history = peerId.namespace == Namespaces.Peer.CloudChannel && query.isEmpty && fromId == nil && tags == nil && reactions == nil && minDate == nil && maxDate == nil && threadId == nil
                let peerMessages = page(request.peer, previous: state?.main, history: history)
                let additionalPeerMessages: Signal<Api.messages.Messages?, NoError>
                if let migratedPeer, state?.main.completed == true || state?.additional == nil {
                    additionalPeerMessages = page(migratedPeer, previous: state?.additional, history: false)
                } else {
                    additionalPeerMessages = .single(nil)
                }
                return combineLatest(peerMessages, additionalPeerMessages)
            }
        case let .general(scope, groupId, tags, minDate, maxDate, _, communityId):
            var flags: Int32 = 0
            let folderId: Int32?
            if let groupId {
                folderId = groupId.rawValue
                flags |= (1 << 0)
            } else {
                folderId = nil
            }
        
            if case let .globalPosts(allowPaidStars) = scope {
                remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer) in
                    var lowerBound: MessageIndex?
                    if let state = state, let message = state.main.messages.last {
                        lowerBound = message.index
                    }
                    if let lowerBound = lowerBound, let peer = transaction.getPeer(lowerBound.id.peerId), let inputPeer = apiInputPeer(peer) {
                        return (state?.main.nextRate ?? 0, lowerBound, inputPeer)
                    } else {
                        return (0, lowerBound, .inputPeerEmpty)
                    }
                }
                |> mapToSignal { (nextRate, lowerBound, inputPeer) in
                    var flags: Int32 = 0
                    flags |= 1 << 1
                    if allowPaidStars != nil {
                        flags |= 1 << 2
                    }
                    return account.network.request(Api.functions.channels.searchPosts(flags: flags, hashtag: nil, query: query, offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit, allowPaidStars: allowPaidStars.flatMap(Int64.init)), automaticFloodWait: false)
                    |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
                        return (result, nil)
                    }
                    |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                        return .single((nil, nil))
                    }
                }
            } else {
                switch scope {
                case .everywhere:
                    break
                case .channels:
                    flags |= (1 << 1)
                case .groups:
                    flags |= (1 << 2)
                case .privateChats, .bots:
                    flags |= (1 << 3)
                case .globalPosts:
                    break
                }
                let filter: Api.MessagesFilter = tags.flatMap { messageFilterForTagMask($0) } ?? .inputMessagesFilterEmpty
                remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer, Api.InputChannel?) in
                    var inputCommunity: Api.InputChannel?
                    if let communityId, let community = transaction.getPeer(communityId) {
                        inputCommunity = apiInputChannel(community)
                    }
                    var lowerBound: MessageIndex?
                    if let state = state, let message = state.main.messages.last {
                        lowerBound = message.index
                    }
                    if let lowerBound = lowerBound, let peer = transaction.getPeer(lowerBound.id.peerId), let inputPeer = apiInputPeer(peer) {
                        return (state?.main.nextRate ?? 0, lowerBound, inputPeer, inputCommunity)
                    } else {
                        return (0, lowerBound, .inputPeerEmpty, inputCommunity)
                    }
                }
                |> mapToSignal { (nextRate, lowerBound, inputPeer, inputCommunity) in
                    var flags = flags
                    var folderId = folderId
                    if inputCommunity != nil {
                        flags = 0
                        folderId = nil
                        flags |= (1 << 4)
                    }
                    return account.network.request(Api.functions.messages.searchGlobal(flags: flags, folderId: folderId, community: inputCommunity, q: query, filter: filter, minDate: minDate ?? 0, maxDate: maxDate ?? (Int32.max - 1), offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit), automaticFloodWait: false)
                    |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
                        return (result, nil)
                    }
                    |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
                        return .single((nil, nil))
                    }
                }
            }
        case let .sentMedia(tags):
            let filter: Api.MessagesFilter = tags.flatMap { messageFilterForTagMask($0) } ?? .inputMessagesFilterEmpty
        
            let peerMessages: Signal<Api.messages.Messages?, NoError>
            if let completed = state?.main.completed, completed {
                peerMessages = .single(nil)
            } else {
                peerMessages = account.network.request(Api.functions.messages.searchSentMedia(q: query, filter: filter, limit: limit))
                |> map(Optional.init)
                |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                    return .single(nil)
                }
            }
            remoteSearchResult = combineLatest(peerMessages, .single(nil))
    }
    
    return remoteSearchResult
    |> mapToSignal { result, additionalResult -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> in
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            var additional: SearchMessagesPeerState? = mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.additional, result: additionalResult, fromId: requiredAuthor)
            
            if state?.additional == nil {
                switch location {
                    case let .general(_, _, tags, minDate, maxDate, _, communityId):
                        let secretMessages: [Message]
                        if let _ = communityId {
                            secretMessages = []
                        } else if case let .general(scope, _, _, _, _, _, _) = location, case .channels = scope {
                            secretMessages = []
                        } else {
                            secretMessages = transaction.searchMessages(peerId: nil, query: query, tags: tags)
                        }
                        
                        var filteredMessages: [Message] = []
                        var readStates: [PeerId: CombinedPeerReadState] = [:]
                        var threadInfo: [MessageId: MessageHistoryThreadData] = [:]
                        for message in secretMessages {
                            var match = true
                            if let minDate = minDate, message.timestamp < minDate {
                                match = false
                            }
                            if let maxDate = maxDate, message.timestamp > maxDate {
                                match = false
                            }
                            if match {
                                filteredMessages.append(message)
                                if let readState = transaction.getCombinedPeerReadState(message.id.peerId) {
                                    readStates[message.id.peerId] = readState
                                }
                                for attribute in message.attributes {
                                    if let attribute = attribute as? ReplyMessageAttribute {
                                        if let threadMessageId = attribute.threadMessageId {
                                            let threadId = Int64(threadMessageId.id)
                                            if let data = transaction.getMessageHistoryThreadInfo(peerId: message.id.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                                                threadInfo[message.id] = data
                                                break
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        additional = SearchMessagesPeerState(messages: filteredMessages, readStates: readStates, threadInfo: threadInfo, totalCount: Int32(filteredMessages.count), completed: true, nextRate: nil)
                    default:
                        break
                }
            }
            
            if let result {
                switch result {
                case let .messagesSlice(messagesSliceData):
                    let searchFlood = messagesSliceData.searchFlood
                    if let searchFlood {
                        transaction.updatePreferencesEntry(key: PreferencesKeys.globalPostSearchState(), { _ in
                            switch searchFlood {
                            case let .searchPostsFlood(searchPostsFloodData):
                                let (_, totalDaily, remains, waitTill, starsAmount) = (searchPostsFloodData.flags, searchPostsFloodData.totalDaily, searchPostsFloodData.remains, searchPostsFloodData.waitTill, searchPostsFloodData.starsAmount)
                                return PreferencesEntry(TelegramGlobalPostSearchState(
                                    totalFreeSearches: totalDaily,
                                    remainingFreeSearches: remains,
                                    price: StarsAmount(value: starsAmount, nanos: 0),
                                    unlockTimestamp: waitTill
                                ))
                            }
                        })
                    }
                default:
                    break
                }
            }
            
            let updatedState = SearchMessagesState(main: mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.main, result: result, fromId: requiredAuthor) ?? SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: additional, scope: scope)
            return (mergedResult(updatedState), updatedState)
        }
    }
}

func _internal_searchHashtagPosts(account: Account, hashtag: String, state: SearchMessagesState?, limit: Int32 = 100) -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> {
    let scope = SearchMessagesScope.hashtag(owner: account.peerId, hashtag: hashtag)
    let state = state?.scope == scope ? state : nil
    let remoteSearchResult = account.postbox.transaction { transaction -> (Int32, MessageIndex?, Api.InputPeer) in
        var lowerBound: MessageIndex?
        var peer: Peer?
        if let state = state, let message = state.main.messages.last {
            lowerBound = message.index
            peer = message.peers[message.id.peerId]
        }
        if let lowerBound = lowerBound, let peer, let inputPeer = apiInputPeer(peer) {
            return (state?.main.nextRate ?? 0, lowerBound, inputPeer)
        } else {
            return (0, lowerBound, .inputPeerEmpty)
        }
    }
    |> mapToSignal { (nextRate, lowerBound, inputPeer) in
        return account.network.request(Api.functions.channels.searchPosts(flags: 1 << 0, hashtag: hashtag, query: nil, offsetRate: nextRate, offsetPeer: inputPeer, offsetId: lowerBound?.id.id ?? 0, limit: limit, allowPaidStars: nil), automaticFloodWait: false)
        |> map { result -> (Api.messages.Messages?, Api.messages.Messages?) in
            return (result, nil)
        }
        |> `catch` { _ -> Signal<(Api.messages.Messages?, Api.messages.Messages?), NoError> in
            return .single((nil, nil))
        }
    }
    return remoteSearchResult
    |> mapToSignal { result, additionalResult -> Signal<(SearchMessagesResult, SearchMessagesState), NoError> in
        return account.postbox.transaction { transaction -> (SearchMessagesResult, SearchMessagesState) in
            let updatedState = SearchMessagesState(main: mergedState(transaction: transaction, seedConfiguration: account.postbox.seedConfiguration, accountPeerId: account.peerId, state: state?.main, result: result) ?? SearchMessagesPeerState(messages: [], readStates: [:], threadInfo: [:], totalCount: 0, completed: true, nextRate: nil), additional: nil, scope: scope)
            return (mergedResult(updatedState), updatedState)
        }
    }
}

func _internal_downloadMessage(accountPeerId: PeerId, postbox: Postbox, network: Network, messageId: MessageId) -> Signal<Message?, NoError> {
    return postbox.transaction { transaction -> Message? in
        return transaction.getMessage(messageId)
    } |> mapToSignal { message in
        if let _ = message {
            return .single(message)
        } else {
            return postbox.loadedPeerWithId(messageId.peerId)
            |> mapToSignal { peer -> Signal<Message?, NoError> in
                let signal: Signal<Api.messages.Messages, MTRpcError>
                if messageId.peerId.namespace == Namespaces.Peer.CloudChannel {
                    if let channel = apiInputChannel(peer) {
                        signal = network.request(Api.functions.channels.getMessages(channel: channel, id: [Api.InputMessage.inputMessageID(.init(id: messageId.id))]))
                    } else {
                        signal = .complete()
                    }
                } else {
                    signal = network.request(Api.functions.messages.getMessages(id: [Api.InputMessage.inputMessageID(.init(id: messageId.id))]))
                }
                
                return signal
                |> map(Optional.init)
                |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
                    return .single(nil)
                }
                |> mapToSignal { result -> Signal<Message?, NoError> in
                    guard let result = result else {
                        return .single(nil)
                    }
                    let messages: [Api.Message]
                    let chats: [Api.Chat]
                    let users: [Api.User]
                    switch result {
                        case let .channelMessages(channelMessagesData):
                            let (_, _, _, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                            messages = apiMessages
                            let _ = apiTopics
                            chats = apiChats
                            users = apiUsers
                        case let .messages(messagesData):
                            let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messagesSlice(messagesSliceData):
                            let (_, _, _, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                            messages = apiMessages
                            chats = apiChats
                            users = apiUsers
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                            chats = []
                            users = []
                    }

                    let postboxSignal = postbox.transaction { transaction -> Message? in
                        var peers: [PeerId: Peer] = [:]
                        
                        for user in users {
                            if let user = TelegramUser.merge(transaction.getPeer(user.peerId) as? TelegramUser, rhs: user) {
                                peers[user.id] = user
                            }
                        }
                        
                        for chat in chats {
                            if let groupOrChannel = mergeGroupOrChannel(lhs: transaction.getPeer(chat.peerId), rhs: chat) {
                                peers[groupOrChannel.id] = groupOrChannel
                            }
                        }
                        
                        var renderedMessages: [Message] = []
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum), let renderedMessage = locallyRenderedMessage(message: message, peers: peers) {
                                renderedMessages.append(renderedMessage)
                            }
                        }
                        
                        return renderedMessages.first
                    }
                    
                    return postboxSignal
                }
            }
            |> `catch` { _ -> Signal<Message?, NoError> in
            }
        }
    }
}

func fetchRemoteMessage(accountPeerId: PeerId, postbox: Postbox, source: FetchMessageHistoryHoleSource, message: MessageReference) -> Signal<Message?, NoError> {
    guard case let .message(peer, _, id, _, _, _, threadId) = message.content else {
        return .single(nil)
    }
    let signal: Signal<Api.messages.Messages, MTRpcError>
    if id.namespace == Namespaces.Message.ScheduledCloud {
        signal = source.request(Api.functions.messages.getScheduledMessages(peer: peer.inputPeer, id: [id.id]))
    } else if id.namespace == Namespaces.Message.QuickReplyCloud {
        if let threadId {
            signal = source.request(Api.functions.messages.getQuickReplyMessages(flags: 1 << 0, shortcutId: Int32(clamping: threadId), id: [id.id], hash: 0))
        } else {
            signal = .never()
        }
    } else if id.peerId.namespace == Namespaces.Peer.CloudChannel {
        if let channel = peer.inputChannel {
            signal = source.request(Api.functions.channels.getMessages(channel: channel, id: [Api.InputMessage.inputMessageID(.init(id: id.id))]))
        } else {
            signal = .fail(MTRpcError(errorCode: 400, errorDescription: "Peer Not Found"))
        }
    } else if id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup {
        signal = source.request(Api.functions.messages.getMessages(id: [Api.InputMessage.inputMessageID(.init(id: id.id))]))
    } else {
        signal = .fail(MTRpcError(errorCode: 400, errorDescription: "Invalid Peer"))
    }
    
    return signal
    |> map(Optional.init)
    |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<Message?, NoError> in
        guard let result = result else {
            return .single(nil)
        }
        let messages: [Api.Message]
        let chats: [Api.Chat]
        let users: [Api.User]
        switch result {
            case let .channelMessages(channelMessagesData):
                let (_, _, _, _, apiMessages, apiTopics, apiChats, apiUsers) = (channelMessagesData.flags, channelMessagesData.pts, channelMessagesData.count, channelMessagesData.offsetIdOffset, channelMessagesData.messages, channelMessagesData.topics, channelMessagesData.chats, channelMessagesData.users)
                messages = apiMessages
                let _ = apiTopics
                chats = apiChats
                users = apiUsers
            case let .messages(messagesData):
                let (apiMessages, _, apiChats, apiUsers) = (messagesData.messages, messagesData.topics, messagesData.chats, messagesData.users)
                messages = apiMessages
                chats = apiChats
                users = apiUsers
            case let .messagesSlice(messagesSliceData):
                let (_, _, _, _, _, apiMessages, _, apiChats, apiUsers) = (messagesSliceData.flags, messagesSliceData.count, messagesSliceData.nextRate, messagesSliceData.offsetIdOffset, messagesSliceData.searchFlood, messagesSliceData.messages, messagesSliceData.topics, messagesSliceData.chats, messagesSliceData.users)
                messages = apiMessages
                chats = apiChats
                users = apiUsers
            case let .messagesNotModified(messagesNotModifiedData):
                let _ = messagesNotModifiedData.count
                messages = []
                chats = []
                users = []
        }

        return postbox.transaction { transaction -> Message? in
            let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: users)
            updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
            
            var renderedMessages: [Message] = []
            for message in messages {
                var peerIsForum = false
                if let peerId = message.peerId, let peer = transaction.getPeer(peerId) ?? parsedPeers.get(peerId), peer.isForumOrMonoForum {
                    peerIsForum = true
                }
                if let message = StoreMessage(apiMessage: message, accountPeerId: accountPeerId, peerIsForum: peerIsForum, namespace: id.namespace), case let .Id(updatedId) = message.id {
                    var addedExisting = false
                    if transaction.getMessage(updatedId) != nil {
                        transaction.updateMessage(updatedId, update: { _ in
                            return .update(message)
                        })
                        if let updatedMessage = transaction.getMessage(updatedId) {
                            renderedMessages.append(updatedMessage)
                            addedExisting = true
                        }
                    }
                    
                    var peers: [PeerId: Peer] = [:]
                    for id in parsedPeers.allIds {
                        if let peer = transaction.getPeer(id) {
                            peers[peer.id] = peer
                        }
                    }
                    if !addedExisting, let renderedMessage = locallyRenderedMessage(message: message, peers: peers) {
                        renderedMessages.append(renderedMessage)
                    }
                }
            }
            
            return renderedMessages.first
        }
    }
    |> `catch` { _ -> Signal<Message?, NoError> in
    }
}

func _internal_searchMessageIdByTimestamp(account: Account, peerId: PeerId, threadId: Int64?, timestamp: Int32) -> Signal<MessageId?, NoError> {
    return account.postbox.transaction { transaction -> Signal<MessageId?, NoError> in
        if peerId.namespace == Namespaces.Peer.SecretChat {
            return .single(transaction.findClosestMessageIdByTimestamp(peerId: peerId, timestamp: timestamp))
        } else if let peer = transaction.getPeer(peerId), let inputPeer = apiInputPeer(peer) {
            if let threadId = threadId {
                if peerId.namespace == Namespaces.Peer.CloudChannel {
                    let primaryIndex = account.network.request(Api.functions.messages.getReplies(peer: inputPeer, msgId: Int32(clamping: threadId), offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                    return primaryIndex
                    |> map { primaryIndex -> MessageId? in
                        return primaryIndex?.id
                    }
                } else if peerId == account.peerId {
                    guard let subPeer = transaction.getPeer(PeerId(threadId)), let inputSubPeer = apiInputPeer(subPeer) else {
                        return .single(nil)
                    }
                    var getSavedHistoryFlags: Int32 = 0
                    var parentPeer: Api.InputPeer?
                    if peer.id != account.peerId {
                        getSavedHistoryFlags |= 1 << 0
                        parentPeer = inputPeer
                    }
                    let primaryIndex = account.network.request(Api.functions.messages.getSavedHistory(flags: getSavedHistoryFlags, parentPeer: parentPeer, peer: inputSubPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                    return primaryIndex
                    |> map { primaryIndex -> MessageId? in
                        return primaryIndex?.id
                    }
                } else {
                    return .single(nil)
                }
            } else {
                var secondaryIndex: Signal<MessageIndex?, NoError> = .single(nil)
                if let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData, let migrationReference = cachedData.migrationReference, let secondaryPeer = transaction.getPeer(migrationReference.maxMessageId.peerId), let inputSecondaryPeer = apiInputPeer(secondaryPeer) {
                    secondaryIndex = account.network.request(Api.functions.messages.getHistory(peer: inputSecondaryPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                    |> map { result -> MessageIndex? in
                        let messages: [Api.Message]
                        switch result {
                            case let .messages(messagesData):
                                let apiMessages = messagesData.messages
                                messages = apiMessages
                            case let .channelMessages(channelMessagesData):
                                let apiMessages = channelMessagesData.messages
                                messages = apiMessages
                            case let .messagesSlice(messagesSliceData):
                                let apiMessages = messagesSliceData.messages
                                messages = apiMessages
                            case let .messagesNotModified(messagesNotModifiedData):
                                let _ = messagesNotModifiedData.count
                                messages = []
                        }
                        for message in messages {
                            if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: secondaryPeer.isForumOrMonoForum) {
                                return message.index
                            }
                        }
                        return nil
                    }
                    |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                        return .single(nil)
                    }
                }
                let primaryIndex = account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: 0, offsetDate: timestamp, addOffset: -1, limit: 1, maxId: 0, minId: 0, hash: 0))
                |> map { result -> MessageIndex? in
                    let messages: [Api.Message]
                    switch result {
                        case let .messages(messagesData):
                            let apiMessages = messagesData.messages
                            messages = apiMessages
                        case let .channelMessages(channelMessagesData):
                            let apiMessages = channelMessagesData.messages
                            messages = apiMessages
                        case let .messagesSlice(messagesSliceData):
                            let apiMessages = messagesSliceData.messages
                            messages = apiMessages
                        case let .messagesNotModified(messagesNotModifiedData):
                            let _ = messagesNotModifiedData.count
                            messages = []
                    }
                    for message in messages {
                        if let message = StoreMessage(apiMessage: message, accountPeerId: account.peerId, peerIsForum: peer.isForumOrMonoForum) {
                            return message.index
                        }
                    }
                    return nil
                }
                |> `catch` { _ -> Signal<MessageIndex?, NoError> in
                    return .single(nil)
                }
                return combineLatest(primaryIndex, secondaryIndex)
                |> map { primaryIndex, secondaryIndex -> MessageId? in
                    if let primaryIndex = primaryIndex, let secondaryIndex = secondaryIndex {
                        if abs(primaryIndex.timestamp - timestamp) < abs(secondaryIndex.timestamp - timestamp) {
                            return primaryIndex.id
                        } else {
                            return secondaryIndex.id
                        }
                    } else if let primaryIndex = primaryIndex {
                        return primaryIndex.id
                    } else if let secondaryIndex = secondaryIndex {
                        return secondaryIndex.id
                    } else {
                        return nil
                    }
                }
            }
        } else {
            return .single(nil)
        }
    } |> switchToLatest
}

public enum UpdatedRemotePeerError {
    case generic
}

func _internal_updatedRemotePeer(accountPeerId: PeerId, postbox: Postbox, network: Network, peer: PeerReference) -> Signal<Peer, UpdatedRemotePeerError> {
    if let inputUser = peer.inputUser {
        return network.request(Api.functions.users.getUsers(id: [inputUser]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            guard let apiUser = result.first else {
                return .fail(.generic)
            }
            return postbox.transaction { transaction -> Peer? in
                let parsedPeers = AccumulatedPeers(users: [apiUser])
                updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                
                let peer = transaction.getPeer(apiUser.peerId)
                return peer
            }
            |> castError(UpdatedRemotePeerError.self)
            |> mapToSignal { peer -> Signal<Peer, UpdatedRemotePeerError> in
                if let peer = peer {
                    return .single(peer)
                } else {
                    return .fail(.generic)
                }
            }
        }
    } else if case let .group(id) = peer {
        return network.request(Api.functions.messages.getChats(id: [id]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            return postbox.transaction { transaction -> Signal<Peer, UpdatedRemotePeerError> in
                let chats: [Api.Chat]
                switch result {
                case let .chats(chatsData):
                    let c = chatsData.chats
                    chats = c
                case let .chatsSlice(chatsSliceData):
                    let c = chatsSliceData.chats
                    chats = c
                }

                let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: [])

                if let firstId = chats.first?.peerId, let updatedPeer = parsedPeers.get(firstId), updatedPeer.id == peer.id {
                    return postbox.transaction { transaction -> Peer in
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                        return updatedPeer
                    }
                    |> mapError { _ -> UpdatedRemotePeerError in
                    }
                } else {
                    return .fail(.generic)
                }
            }
            |> castError(UpdatedRemotePeerError.self)
            |> switchToLatest
        }
    } else if let inputChannel = peer.inputChannel {
        return network.request(Api.functions.channels.getChannels(id: [inputChannel]))
        |> mapError { _ -> UpdatedRemotePeerError in
            return .generic
        }
        |> mapToSignal { result -> Signal<Peer, UpdatedRemotePeerError> in
            return postbox.transaction { transaction -> Signal<Peer, UpdatedRemotePeerError> in
                let chats: [Api.Chat]
                switch result {
                case let .chats(chatsData):
                    let c = chatsData.chats
                    chats = c
                case let .chatsSlice(chatsSliceData):
                    let c = chatsSliceData.chats
                    chats = c
                }
                
                let parsedPeers = AccumulatedPeers(transaction: transaction, chats: chats, users: [])
                
                if let firstId = chats.first?.peerId, let updatedPeer = parsedPeers.get(firstId), updatedPeer.id == peer.id {
                    return postbox.transaction { transaction -> Peer in
                        updatePeers(transaction: transaction, accountPeerId: accountPeerId, peers: parsedPeers)
                        return updatedPeer
                    }
                    |> mapError { _ -> UpdatedRemotePeerError in
                    }
                } else {
                    return .fail(.generic)
                }
            }
            |> castError(UpdatedRemotePeerError.self)
            |> switchToLatest
        }
    } else {
        return .fail(.generic)
    }
}

func _internal_refreshGlobalPostSearchState(account: Account) -> Signal<Never, NoError> {
    return account.network.request(Api.functions.channels.checkSearchPostsFlood(flags: 0, query: nil))
    |> map(Optional.init)
    |> `catch` { _ -> Signal<Api.SearchPostsFlood?, NoError> in
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<Never, NoError> in
        return account.postbox.transaction { transaction -> Void in
            guard let result else {
                return
            }
            transaction.updatePreferencesEntry(key: PreferencesKeys.globalPostSearchState(), { _ in
                switch result {
                case let .searchPostsFlood(searchPostsFloodData):
                    let (_, totalDaily, remains, waitTill, starsAmount) = (searchPostsFloodData.flags, searchPostsFloodData.totalDaily, searchPostsFloodData.remains, searchPostsFloodData.waitTill, searchPostsFloodData.starsAmount)
                    return PreferencesEntry(TelegramGlobalPostSearchState(
                        totalFreeSearches: totalDaily,
                        remainingFreeSearches: remains,
                        price: StarsAmount(value: starsAmount, nanos: 0),
                        unlockTimestamp: waitTill
                    ))
                }
            })
        }
        |> ignoreValues
    }
}
