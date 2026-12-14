import Postbox
import SwiftSignalKit
internal import TelegramApi

// Per Postbox, bounded independently of the size of the user's history.
// Store only dates Telegram actually supplied for outgoing private messages.
struct AyuPrivateReadDates: Codable {
    struct Record: Codable {
        let peer: Int64
        let message: Int32
        let sent: Int32
        let read: Int32
    }

    static var key: ItemCacheEntryId {
        let key = ValueBoxKey(length: 1)
        key.setInt8(0, value: 0)
        return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuPrivateReadDates, key: key)
    }

    private(set) var records: [Record] = []

    func date(_ id: MessageId, sent: Int32) -> Int32? {
        guard id.namespace == Namespaces.Message.Cloud, id.peerId.namespace == Namespaces.Peer.CloudUser else { return nil }
        return self.records.last(where: { $0.peer == id.peerId.toInt64() && $0.message == id.id && $0.sent == sent && $0.read >= sent })?.read
    }

    mutating func record(_ id: MessageId, sent: Int32, read: Int32) {
        guard id.namespace == Namespaces.Message.Cloud, id.peerId.namespace == Namespaces.Peer.CloudUser,
              id.id > 0, sent > 0, read >= sent else { return }
        self.records.removeAll { $0.peer == id.peerId.toInt64() && $0.message == id.id }
        self.records.append(Record(peer: id.peerId.toInt64(), message: id.id, sent: sent, read: read))
        if self.records.count > 512 { self.records.removeFirst(self.records.count - 512) }
    }
}

private func ayuEligiblePrivateDate(_ message: Message, accountId: PeerId) -> Bool {
    return message.id.peerId != accountId && message.id.peerId.namespace == Namespaces.Peer.CloudUser
        && message.id.namespace == Namespaces.Message.Cloud && message.id.id > 0
        && !message.hasMediaViewTimer && !message.isEphemeral && !message.isSelfExpiring
        && !message.containsSecretMedia && !message.isCopyProtected() && message.ayuDeletedDate == nil
        && !message.attributes.contains(where: { $0 is RestrictedContentMessageAttribute })
        && !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaPaidContent })
}

public extension TelegramEngine {
    func ayuPrivateMessageDates(id: EngineMessage.Id) -> Signal<(read: Int32?, incoming: Int32?), NoError> {
        let accountId = self.account.peerId
        guard id.peerId.namespace == Namespaces.Peer.CloudUser, id.namespace == Namespaces.Message.Cloud,
              id.peerId != accountId else { return .single((nil, nil)) }
        return self.account.postbox.transaction { transaction -> (read: Int32?, incoming: Int32?) in
            guard let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
                  settings.savePrivateReadDates || settings.showLastIncomingDate,
                  let message = transaction.getMessage(id), ayuEligiblePrivateDate(message, accountId: accountId) else { return (nil, nil) }
            if !message.flags.contains(.Incoming) {
                guard settings.savePrivateReadDates, message.author?.id == accountId else { return (nil, nil) }
                let cache = transaction.retrieveItemCacheEntry(id: AyuPrivateReadDates.key)?.get(AyuPrivateReadDates.self)
                return (cache?.date(id, sent: message.timestamp), nil)
            }
            guard settings.showLastIncomingDate, let user = transaction.getPeer(id.peerId) as? TelegramUser,
                  user.botInfo == nil, !user.flags.contains(.isSupport) else { return (nil, nil) }
            var incoming: Int32?
            transaction.scanTopMessages(peerId: id.peerId, namespace: Namespaces.Message.Cloud, limit: 50) { candidate in
                guard incoming == nil else { return false }
                if candidate.flags.contains(.Incoming), candidate.author?.id == id.peerId,
                   ayuEligiblePrivateDate(candidate, accountId: accountId) {
                    incoming = candidate.timestamp
                    return false
                }
                return true
            }
            return (nil, incoming)
        }
    }
}

public final class MessageReadStats {
    public let reactionCount: Int
    public let peers: [EnginePeer]
    public let readTimestamps: [EnginePeer.Id: Int32]
    public private(set) var ayuFromCache = false

    public static func ayuCached(peer: EnginePeer, timestamp: Int32) -> MessageReadStats {
        let stats = MessageReadStats(reactionCount: 0, peers: [peer], readTimestamps: [peer.id: timestamp])
        stats.ayuFromCache = true
        return stats
    }

    public init(reactionCount: Int, peers: [EnginePeer], readTimestamps: [EnginePeer.Id: Int32]) {
        self.reactionCount = reactionCount
        self.peers = peers
        self.readTimestamps = readTimestamps
    }
}

func _internal_messageReadStats(account: Account, id: MessageId) -> Signal<MessageReadStats?, NoError> {
    return account.postbox.transaction { transaction -> Peer? in
        return transaction.getPeer(id.peerId)
    }
    |> mapToSignal { peer -> Signal<MessageReadStats?, NoError> in
        guard let peer, let inputPeer = apiInputPeer(peer) else {
            return .single(nil)
        }
        if id.namespace != Namespaces.Message.Cloud {
            return .single(nil)
        }
        
        if id.peerId.namespace == Namespaces.Peer.CloudUser {
            return account.network.request(Api.functions.messages.getOutboxReadDate(peer: inputPeer, msgId: id.id))
            |> map(Optional.init)
            |> `catch` { _ -> Signal<Api.OutboxReadDate?, NoError> in
                return .single(nil)
            }
            |> mapToSignal { result -> Signal<MessageReadStats?, NoError> in
                let date: Int32?
                if case let .outboxReadDate(data)? = result {
                    date = data.date
                } else {
                    date = nil
                }
                return account.postbox.transaction { transaction -> MessageReadStats? in
                    let live = date.map { MessageReadStats(reactionCount: 0, peers: [EnginePeer(peer)], readTimestamps: [peer.id: $0]) }
                        ?? MessageReadStats(reactionCount: 0, peers: [], readTimestamps: [:])
                    guard transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self)?.savePrivateReadDates == true,
                          let message = transaction.getMessage(id), !message.flags.contains(.Incoming), message.author?.id == account.peerId,
                          ayuEligiblePrivateDate(message, accountId: account.peerId) else { return live }
                    var cache = AyuPrivateReadDates()
                    if let entry = transaction.retrieveItemCacheEntry(id: AyuPrivateReadDates.key) {
                        guard let stored = entry.get(AyuPrivateReadDates.self) else { return live }
                        cache = stored
                    }
                    let previous = cache.date(id, sent: message.timestamp)
                    if let date {
                        if previous != date, date >= message.timestamp {
                            cache.record(id, sent: message.timestamp, read: date)
                            if let entry = CodableEntry(cache) {
                                transaction.putItemCacheEntry(id: AyuPrivateReadDates.key, entry: entry)
                            }
                        }
                    } else if let previous {
                        return .ayuCached(peer: EnginePeer(peer), timestamp: previous)
                    }
                    return live
                }
            }
        } else {
            let readPeers: Signal<[(Int64, Int32)]?, NoError> = account.network.request(Api.functions.messages.getMessageReadParticipants(peer: inputPeer, msgId: id.id))
            |> map { result -> [(Int64, Int32)]? in
                var items: [(Int64, Int32)] = []
                for item in result {
                    switch item {
                    case let .readParticipantDate(readParticipantDateData):
                        let (userId, date) = (readParticipantDateData.userId, readParticipantDateData.date)
                        items.append((userId, date))
                    }
                }
                return items
            }
            |> `catch` { _ -> Signal<[(Int64, Int32)]?, NoError> in
                return .single(nil)
            }
            
            let reactionCount: Signal<Int, NoError> = account.network.request(Api.functions.messages.getMessageReactionsList(flags: 0, peer: inputPeer, id: id.id, reaction: nil, offset: nil, limit: 1))
            |> map { result -> Int in
                switch result {
                case let .messageReactionsList(messageReactionsListData):
                    let count = messageReactionsListData.count
                    return Int(count)
                }
            }
            |> `catch` { _ -> Signal<Int, NoError> in
                return .single(0)
            }
            
            return combineLatest(readPeers, reactionCount)
            |> mapToSignal { result, reactionCount -> Signal<MessageReadStats?, NoError> in
                return account.postbox.transaction { transaction -> (peerIds: [PeerId], readTimestamps: [PeerId: Int32], missingPeerIds: [PeerId]) in
                    var peerIds: [PeerId] = []
                    var readTimestamps: [PeerId: Int32] = [:]
                    var missingPeerIds: [PeerId] = []

                    let authorId = transaction.getMessage(id)?.author?.id

                    if let result = result {
                        for (id, timestamp) in result {
                            let peerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(id))
                            readTimestamps[peerId] = timestamp
                            if peerId == account.peerId {
                                continue
                            }
                            if peerId == authorId {
                                continue
                            }
                            peerIds.append(peerId)
                            if transaction.getPeer(peerId) == nil {
                                missingPeerIds.append(peerId)
                            }
                        }
                    }

                    return (peerIds: peerIds, readTimestamps: readTimestamps, missingPeerIds: missingPeerIds)
                }
                |> mapToSignal { peerIds, readTimestamps, missingPeerIds -> Signal<MessageReadStats?, NoError> in
                    if missingPeerIds.isEmpty || id.peerId.namespace != Namespaces.Peer.CloudChannel {
                        return account.postbox.transaction { transaction -> MessageReadStats? in
                            return MessageReadStats(reactionCount: reactionCount, peers: peerIds.compactMap { peerId -> EnginePeer? in
                                return transaction.getPeer(peerId).flatMap(EnginePeer.init)
                            }, readTimestamps: readTimestamps)
                        }
                    } else {
                        return _internal_channelMembers(postbox: account.postbox, network: account.network, accountPeerId: account.peerId, peerId: id.peerId, category: .recent(.all), offset: 0, limit: 50, hash: 0)
                        |> mapToSignal { _ -> Signal<MessageReadStats?, NoError> in
                            return account.postbox.transaction { transaction -> MessageReadStats? in
                                return MessageReadStats(reactionCount: reactionCount, peers: peerIds.compactMap { peerId -> EnginePeer? in
                                    return transaction.getPeer(peerId).flatMap(EnginePeer.init)
                                }, readTimestamps: readTimestamps)
                            }
                        }
                    }
                }
            }
        }
    }
}
