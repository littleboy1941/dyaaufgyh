import Foundation
import Postbox
import SwiftSignalKit

// This is an inert local projection, never a Message. Keep media bytes, resource
// references and entities out of the list and resolve them only in the archive.
public struct AyuChatArchiveRow: Equatable {
    public let index: EngineMessage.Index
    public let text: String
    public let author: EnginePeer?
    public let threadId: Int64?
    public let groupingKey: Int64?
    public let hasAttachment: Bool

    // A window ending at either history limit owns that whole tail. A page
    // boundary or a hole instead stops at the last known message on that side.
    public func belongsToWindow(peerId: EnginePeer.Id, threadId: Int64?, lower: EngineMessage.Index?, upper: EngineMessage.Index?, excluding: Set<EngineMessage.Id>, ignoredDates: ClosedRange<Int32>?) -> Bool {
        guard self.index.id.peerId == peerId, self.index.id.namespace == Namespaces.Message.Cloud,
              threadId == nil || self.threadId == threadId,
              !excluding.contains(self.index.id), ignoredDates?.contains(self.index.timestamp) != true else { return false }
        if let lower, self.index < lower { return false }
        if let upper, self.index > upper { return false }
        return true
    }
}

private struct AyuChatArchiveSource {
    let value: CodableEntry
    let filters: AyuMessageFilters
    let broadcast: Bool
    let hideBlocked: Bool
    let coverage: AyuArchiveCoverage
}

private struct AyuChatArchiveCandidate {
    let hit: AyuArchiveSearchHit
    let authorId: PeerId?
    let authorIsBot: Bool?
    let threadId: Int64?
    let groupingKey: Int64?
    let filteredSiblings: Set<MessageId>
    let hasAttachment: Bool
}

private let ayuChatArchiveQueue = Queue(name: "Goldagram.ChatArchive", qos: .userInitiated)

private func ayuChatArchiveCandidates(_ source: AyuChatArchiveSource, accountPeerId: PeerId, peerId: PeerId, threadId: Int64?) -> [AyuChatArchiveCandidate] {
    guard let archive = source.value.get(AyuDeletedTextArchive.self) else { return [] }
    var entries: [MessageId: AyuDeletedMessageArchiveEntry] = [:]
    var ordered: [AyuDeletedMessageArchiveEntry] = []
    for entry in archive.entries {
        // ChatMessageDateHeader adds the local UTC offset in Int32. Imported
        // timestamps near the upper limit can overflow or denote scheduled
        // messages. Leave those records on the standalone archive screen.
        // Old snapshots can lack author and topic metadata. Never attribute a
        // local outgoing message to a contact or turn a blank entry into "Фото".
        guard entry.id.peerId == peerId, entry.id.namespace == Namespaces.Message.Cloud,
              entry.id.id > 0, entry.messageDate > 0, entry.messageDate <= Int32.max - 86_400,
              entry.authorId != accountPeerId, entry.threadId.map({ $0 > 0 }) ?? true,
              entry.text.utf8.count <= ayuDeletedTextArchiveTextLimit,
              entry.hasAttachment || !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              entries[entry.id] == nil else { continue }
        entries[entry.id] = entry
        ordered.append(entry)
    }
    var filteredAlbums: [Int64: [Int64?: Set<MessageId>]] = [:]
    let hits = ayuArchiveSearchHits(entries: ordered, peerId: peerId, threadId: threadId, authorId: nil,
                                    term: "", types: nil, filters: source.filters, broadcast: source.broadcast, includeAll: true,
                                    deferAlbumFiltering: { id in
        guard let entry = entries[id], let key = entry.metadata?.groupingKey else { return }
        filteredAlbums[key, default: [:]][entry.threadId, default: []].insert(id)
    })
    return hits.sorted { $0.index < $1.index }.compactMap { hit in
        guard let entry = entries[hit.index.id], !source.hideBlocked || entry.authorId != nil else { return nil }
        let group = entry.metadata?.groupingKey
        let siblings = group.flatMap { filteredAlbums[$0]?[entry.threadId] } ?? []
        return AyuChatArchiveCandidate(hit: hit, authorId: entry.authorId, authorIsBot: entry.metadata?.authorIsBot, threadId: entry.threadId,
                                       groupingKey: group, filteredSiblings: siblings, hasAttachment: entry.hasAttachment)
    }
}

// Re-read neither the archive nor media on a scroll, a block change or a live
// row being restored. A live row (including a 4033 marker) always takes priority.
private func ayuObserveChatArchiveCandidates(postbox: Postbox, candidates: [AyuChatArchiveCandidate], hideBlocked: Bool, coverage: AyuArchiveCoverage) -> Signal<[AyuChatArchiveRow], NoError> {
    guard !candidates.isEmpty else { return .single([]) }
    var ids = Set(candidates.map { $0.hit.index.id })
    for candidate in candidates { ids.formUnion(candidate.filteredSiblings) }
    let messagesKey = PostboxViewKey.messages(ids)
    var keys: [PostboxViewKey] = [messagesKey]
    for authorId in Set(candidates.compactMap(\.authorId)) {
        keys.append(.basicPeer(authorId))
        if hideBlocked && authorId.namespace == Namespaces.Peer.CloudUser {
            keys.append(.cachedPeerData(peerId: authorId))
        }
    }
    return postbox.combinedView(keys: keys)
    |> map { view -> [AyuChatArchiveRow] in
        guard let live = view.views[messagesKey] as? MessagesView else { return [] }
        return candidates.compactMap { candidate -> AyuChatArchiveRow? in
            // A live sibling's current text is checked by the history window.
            // As long as any matching sibling remains deleted, hide the album.
            guard live.messages[candidate.hit.index.id] == nil,
                  candidate.filteredSiblings.allSatisfy({ live.messages[$0] != nil }) else { return nil }
            var author: Peer?
            if let id = candidate.authorId {
                if hideBlocked, id.namespace == Namespaces.Peer.CloudUser,
                   let data = view.views[.cachedPeerData(peerId: id)] as? CachedPeerDataView,
                   let user = data.cachedPeerData as? CachedUserData, user.isBlocked {
                    return nil
                }
                if let peer = (view.views[.basicPeer(id)] as? BasicPeerView)?.peer {
                    author = peer
                }
            }
            guard coverage.includes(authorId: candidate.authorId, recordedBot: candidate.authorIsBot, peer: author) else { return nil }
            return AyuChatArchiveRow(index: candidate.hit.index, text: candidate.hit.text, author: author.map { EnginePeer($0) },
                                      threadId: candidate.threadId, groupingKey: candidate.groupingKey, hasAttachment: candidate.hasAttachment)
        }
    }
}

func ayuObservedChatArchiveRows(postbox: Postbox, accountPeerId: PeerId, peerId: PeerId, threadId: Int64?) -> Signal<[AyuChatArchiveRow], NoError> {
    guard peerId != accountPeerId, peerId.namespace != Namespaces.Peer.SecretChat else { return .single([]) }
    let preferences = PostboxViewKey.preferences(keys: [PreferencesKeys.ayuSettings, PreferencesKeys.ayuMessageFilters])
    let key = ayuDeletedTextArchiveId(peerId, observer: true)
    // Presence changes must not cause another decode of up to 32 MiB of media.
    var keys: [PostboxViewKey] = [preferences, .cachedItem(key), .basicPeer(peerId)]
    if peerId.namespace == Namespaces.Peer.CloudUser {
        keys.append(.cachedPeerData(peerId: peerId))
    }
    return postbox.combinedView(keys: keys)
    |> mapToSignal { view -> Signal<[AyuChatArchiveRow], NoError> in
        guard let preferencesView = view.views[preferences] as? PreferencesView,
              let settings = preferencesView.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self),
              settings.showDeletedInChat else {
            return .single([])
        }
        return postbox.transaction { transaction -> AyuChatArchiveSource? in
            guard let current = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
                  current.showDeletedInChat,
                  let peer = ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) else { return nil }
            let coverage = ayuArchiveCoverage(peer, settings: current, deletions: true)
            guard coverage != .none, let value = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peerId)) else { return nil }
            var broadcast = false
            if let channel = peer as? TelegramChannel {
                guard !channel.isMonoForum else { return nil }
                if case .broadcast = channel.info { broadcast = true }
            }
            let group = peer is TelegramGroup || (peer is TelegramChannel && !broadcast)
            let storedFilters = transaction.getPreferencesEntry(key: PreferencesKeys.ayuMessageFilters)
            let filters = storedFilters?.get(AyuMessageFilters.self)
            guard storedFilters == nil || filters != nil else { return nil }
            return AyuChatArchiveSource(value: value, filters: filters ?? AyuMessageFilters(), broadcast: broadcast,
                                        hideBlocked: group && current.hideMessagesFromBlockedUsers, coverage: coverage)
        }
        |> deliverOn(ayuChatArchiveQueue)
        |> mapToSignal { source -> Signal<[AyuChatArchiveRow], NoError> in
            guard let source else { return .single([]) }
            let candidates = ayuChatArchiveCandidates(source, accountPeerId: accountPeerId, peerId: peerId, threadId: threadId)
            return ayuObserveChatArchiveCandidates(postbox: postbox, candidates: candidates, hideBlocked: source.hideBlocked, coverage: source.coverage)
        }
    }
    |> distinctUntilChanged
}

public extension TelegramEngine {
    func ayuChatArchiveRows(peerId: EnginePeer.Id, threadId: Int64?) -> Signal<[AyuChatArchiveRow], NoError> {
        return ayuObservedChatArchiveRows(postbox: self.account.postbox, accountPeerId: self.account.peerId, peerId: peerId, threadId: threadId)
    }
}
