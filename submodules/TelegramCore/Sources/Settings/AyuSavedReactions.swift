import Foundation
import Postbox
import SwiftSignalKit

private typealias SavedReaction = MessageReaction.Reaction

// 4033 stored the local reactions alongside the original server attributes.
// In 13.5 only the copy passed to the renderer gets a local attribute. Sync,
// edits, deletion and subscription changes never need to rewrite a message.
public struct AyuSavedReactions: Equatable {
    let owner: PeerId
    fileprivate var storage: AyuLocalSavedTags

    private static func valid(_ reaction: SavedReaction) -> Bool {
        switch reaction {
        case let .builtin(value):
            return !value.isEmpty && value.utf8.count <= 255 && !value.contains("\n")
        case let .custom(fileId):
            return fileId != 0
        case .stars:
            return false
        }
    }

    private static func unique(_ reactions: [SavedReaction]) -> [SavedReaction] {
        var seen = Set<SavedReaction>()
        return reactions.filter { Self.valid($0) && seen.insert($0).inserted }
    }

    fileprivate func eligible(_ message: Message) -> Bool {
        return AyuLocalSavedLabel.isEligible(message: message, accountPeerId: self.owner)
            && message.areReactionsTags(accountPeerId: self.owner)
    }

    func reactions(for message: Message) -> [MessageReaction.Reaction] {
        guard self.eligible(message), let entry = self.storage.messages[message.id.id] else { return [] }
        return Self.unique(entry.reactions)
    }

    mutating func update(_ reaction: MessageReaction.Reaction, on message: Message, selected: Bool? = nil) -> Bool {
        guard Self.valid(reaction), self.eligible(message) else { return false }
        var current = self.reactions(for: message)
        if let index = current.firstIndex(of: reaction) {
            guard selected != true else { return false }
            current.remove(at: index)
        } else {
            guard selected != false else { return false }
            current.append(reaction)
        }
        if current.isEmpty {
            self.storage.messages.removeValue(forKey: message.id.id)
        } else {
            self.storage.messages[message.id.id] = AyuLocalSavedTags.Entry(
                reactions: current, serverAttributeData: self.storage.messages[message.id.id]?.serverAttributeData ?? Data(),
                threadId: message.threadId, timestamp: message.timestamp)
        }
        return true
    }

    // The row belongs to the first message even when the user selected only
    // the last photo. Grouping keys alone do not identify a Saved Messages topic.
    func selection(_ ids: Set<MessageId>, loadGroup: (MessageId) -> [Message]) -> [Message]? {
        guard !ids.isEmpty else { return nil }
        var seen = Set<MessageId>()
        var result: [Message] = []
        for id in ids.sorted() {
            guard id.peerId == self.owner, id.namespace == Namespaces.Message.Cloud else { return nil }
            let messages = loadGroup(id)
            guard let message = messages.first(where: { $0.id == id }), self.eligible(message) else { return nil }
            let target: Message
            if let group = message.groupingKey {
                let thread = message.threadId ?? self.owner.toInt64()
                let siblings = messages.filter {
                    $0.id.peerId == self.owner && $0.id.namespace == id.namespace && $0.groupingKey == group
                        && ($0.threadId ?? self.owner.toInt64()) == thread
                }
                guard let first = siblings.min(by: { $0.index < $1.index }), self.eligible(first) else { return nil }
                target = first
            } else {
                target = message
            }
            if seen.insert(target.id).inserted { result.append(target) }
        }
        return result
    }

    mutating func rename(_ reaction: MessageReaction.Reaction, title: String?) -> Bool {
        guard Self.valid(reaction), let title = AyuLocalSavedLabel.normalized(title ?? ""), title.count <= 12,
              self.storage.messages.values.contains(where: { $0.reactions.contains(reaction) }) else { return false }
        self.storage.titles.removeAll(where: { $0.reaction == reaction })
        if !title.isEmpty {
            self.storage.titles.append(SavedMessageTags.Tag(reaction: reaction, title: title, count: 0))
        }
        return true
    }

    private func summary(_ entries: [Int32: AyuLocalSavedTags.Entry]) -> SavedMessageTags {
        var counts: [SavedReaction: Int] = [:]
        for (id, entry) in entries where id > 0 {
            for value in Self.unique(entry.reactions) {
                counts[value, default: 0] += 1
            }
        }
        var titles: [SavedReaction: String] = [:]
        for tag in self.storage.titles {
            titles[tag.reaction] = tag.title
        }
        return SavedMessageTags(hash: 0, tags: counts.keys.sorted().map {
            SavedMessageTags.Tag(reaction: $0, title: titles[$0], count: counts[$0] ?? 0)
        })
    }

    public var tags: SavedMessageTags {
        return self.summary(self.storage.messages)
    }

    fileprivate var messageIds: Set<MessageId> {
        return self.messageIds(matching: nil)
    }

    func messageIds(matching reaction: MessageReaction.Reaction?) -> Set<MessageId> {
        return Set(self.storage.messages.compactMap { id, entry in
            guard id > 0, reaction.map({ entry.reactions.contains($0) }) ?? true else { return nil }
            return MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: id)
        })
    }

    func tags(threadId: Int64?, messages: [MessageId: Message]) -> SavedMessageTags {
        return self.summary(self.storage.messages.filter { id, _ in
            let key = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: id)
            guard let message = messages[key], message.id == key, self.eligible(message) else { return false }
            return threadId == nil || threadId == (message.threadId ?? self.owner.toInt64())
        })
    }

    func search(reactions: [MessageReaction.Reaction], threadId: Int64?, query: String, fromId: PeerId? = nil, tags: MessageTags? = nil, minDate: Int32? = nil, maxDate: Int32? = nil, load: (MessageId) -> Message?) -> [Message] {
        guard !reactions.isEmpty, reactions.allSatisfy(Self.valid) else { return [] }
        let required = Set(reactions)
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [Message] = []
        for (id, entry) in self.storage.messages where id > 0 && required.isSubset(of: entry.reactions) {
            let key = MessageId(peerId: self.owner, namespace: Namespaces.Message.Cloud, id: id)
            guard let message = load(key), message.id == key, self.eligible(message),
                  threadId == nil || threadId == (message.threadId ?? self.owner.toInt64()),
                  fromId == nil || message.author?.id == fromId,
                  tags.map({ $0.isEmpty || !message.tags.intersection($0).isEmpty }) ?? true,
                  minDate.map({ $0 == 0 || message.timestamp >= $0 }) ?? true,
                  maxDate.map({ $0 == 0 || message.timestamp <= $0 }) ?? true,
                  query.isEmpty || message.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { continue }
            result.append(self.applying(to: message))
        }
        return result.sorted { $0.index > $1.index }
    }

    public func applying(to message: EngineRawMessage) -> EngineRawMessage {
        guard self.eligible(message) else { return message }
        let values = self.reactions(for: message)
        var attributes = message.attributes.filter { !($0 is ReactionsMessageAttribute) && !($0 is PendingReactionsMessageAttribute) }
        guard !values.isEmpty || attributes.count != message.attributes.count else { return message }
        if !values.isEmpty {
            let reactions = values.enumerated().map { MessageReaction(value: $0.element, count: 1, chosenOrder: $0.offset) }
            attributes.append(ReactionsMessageAttribute(canViewList: false, isTags: true, reactions: reactions, recentPeers: [], topPeers: []))
        }
        // History rows compare stableVersion, even when the underlying message
        // did not change. Only alter the version of this presentation copy.
        let revision = UInt32(truncatingIfNeeded: values.hashValue) | 1
        return message.withUpdatedAttributes(attributes).withUpdatedStableVersion(stableVersion: message.stableVersion &+ revision)
    }
}

public extension AyuSettings {
    func ayuSavedReactions(for peerId: EnginePeer.Id, isPremium: Bool?) -> AyuSavedReactions? {
        guard self.localPremium, isPremium == false, peerId.namespace == Namespaces.Peer.CloudUser else { return nil }
        let storage = self.ayuLocalSavedTags ?? AyuLocalSavedTags(peerId: peerId.toInt64())
        guard storage.peerId == peerId.toInt64() else { return nil }
        return AyuSavedReactions(owner: peerId, storage: storage)
    }
}

public struct AyuSavedReactionData: Equatable {
    public let counts: [MessageReaction.Reaction: Int]
    public let tags: SavedMessageTags?
    public let isLocal: Bool
}

public extension TelegramEngine {
    func ayuSavedReactionData(threadId: Int64?) -> Signal<AyuSavedReactionData, NoError> {
        let account = self.account
        let owner = account.peerId
        let normal = combineLatest(
            self.data.subscribe(TelegramEngine.EngineData.Item.Messages.SavedMessageTagStats(peerId: owner, threadId: threadId)),
            self.stickers.savedMessageTagData()
        )
        return self.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu(), TelegramEngine.EngineData.Item.Peer.Peer(id: owner))
        |> map { settings, peer in settings.ayuSavedReactions(for: owner, isPremium: peer?.isPremium) }
        |> distinctUntilChanged
        |> mapToSignal { local -> Signal<AyuSavedReactionData, NoError> in
            guard let local else {
                return normal |> map { counts, tags in AyuSavedReactionData(counts: counts, tags: tags, isLocal: false) }
            }
            let ids = local.messageIds
            guard !ids.isEmpty else { return .single(AyuSavedReactionData(counts: [:], tags: local.tags, isLocal: true)) }
            let key = PostboxViewKey.messages(ids)
            return account.postbox.combinedView(keys: [key])
            |> map { view -> AyuSavedReactionData in
                let messages = (view.views[key] as? MessagesView)?.messages ?? [:]
                let tags = local.tags(threadId: threadId, messages: messages)
                return AyuSavedReactionData(counts: Dictionary(uniqueKeysWithValues: tags.tags.map { ($0.reaction, $0.count) }), tags: tags, isLocal: true)
            }
        }
        |> distinctUntilChanged
    }

    func ayuCommonSavedReactions(ids: Set<EngineMessage.Id>) -> Signal<Set<MessageReaction.Reaction>?, NoError> {
        let account = self.account
        let owner = account.peerId
        guard !ids.isEmpty, ids.allSatisfy({ $0.peerId == owner && $0.namespace == Namespaces.Message.Cloud }) else { return .single(nil) }
        let groups = ids.map { PostboxViewKey.messageGroup(id: $0) }
        let preferences = PostboxViewKey.preferences(keys: [PreferencesKeys.ayuSettings])
        let user = PostboxViewKey.basicPeer(owner)
        return account.postbox.combinedView(keys: groups + [preferences, user])
        |> map { view -> Set<MessageReaction.Reaction>? in
            guard let settings = (view.views[preferences] as? PreferencesView)?.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self),
                  let peer = (view.views[user] as? BasicPeerView)?.peer as? TelegramUser,
                  let local = settings.ayuSavedReactions(for: owner, isPremium: peer.isPremium),
                  let selected = local.selection(ids, loadGroup: { id in
                      (view.views[.messageGroup(id: id)] as? MessageGroupView)?.messages ?? []
                  }), let first = selected.first else { return nil }
            var common = Set(local.reactions(for: first))
            for message in selected.dropFirst() {
                common.formIntersection(local.reactions(for: message))
            }
            return common
        }
        |> distinctUntilChanged
    }

    private func ayuEditSavedReactions(_ change: @escaping (Transaction, inout AyuSavedReactions) -> Bool) -> Signal<Bool, NoError> {
        let owner = self.account.peerId
        return self.account.postbox.transaction { transaction -> Bool in
            guard var settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
                  var local = settings.ayuSavedReactions(for: owner, isPremium: (transaction.getPeer(owner) as? TelegramUser)?.isPremium),
                  change(transaction, &local) else { return false }
            settings.ayuLocalSavedTags = local.storage
            guard let entry = PreferencesEntry(settings) else { return false }
            transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: entry)
            return true
        }
    }

    func ayuUpdateSavedReaction(messageId: EngineMessage.Id, value: MessageReaction.Reaction, file: TelegramMediaFile? = nil, removeOnly: Bool = false) -> Signal<Never, NoError> {
        let reaction: UpdateMessageReaction
        switch value {
        case let .builtin(emoji): reaction = .builtin(emoji)
        case let .custom(id): reaction = .custom(fileId: id, file: file)
        case .stars: return .complete()
        }
        return self.ayuSetSavedReaction(ids: [messageId], reaction: reaction, selected: removeOnly ? false : nil)
        |> ignoreValues
    }

    func ayuSetSavedReaction(ids: Set<EngineMessage.Id>, reaction: UpdateMessageReaction, selected: Bool?) -> Signal<Bool, NoError> {
        return self.ayuEditSavedReactions { transaction, local in
            guard let messages = local.selection(ids, loadGroup: { transaction.getMessageGroup($0) ?? [] }) else { return false }
            var changed = false
            for message in messages {
                if local.update(reaction.reaction, on: message, selected: selected) { changed = true }
            }
            guard changed else { return false }
            if case let .custom(id, file?) = reaction, file.fileId.id == id {
                transaction.storeMediaIfNotPresent(media: file)
            }
            return true
        }
    }

    func ayuRenameSavedReaction(_ reaction: MessageReaction.Reaction, title: String?) -> Signal<Never, NoError> {
        return self.ayuEditSavedReactions { _, local in local.rename(reaction, title: title) }
        |> ignoreValues
    }
}
