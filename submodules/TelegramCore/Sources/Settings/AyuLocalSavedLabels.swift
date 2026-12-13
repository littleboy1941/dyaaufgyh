import Foundation
import Postbox
import SwiftSignalKit

public struct AyuLocalSavedLabel: Codable, Equatable {
    public let messageId: EngineMessage.Id
    public let messageDate: Int32
    public let text: String

    public static let labelLimit = 500
    public static let maximumLength = 48

    static func key(_ text: String) -> String {
        return text.folding(options: .caseInsensitive, locale: nil)
    }

    public func matches(_ text: String) -> Bool {
        return Self.key(self.text) == Self.key(text)
    }

    public static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.messageDate != rhs.messageDate { return lhs.messageDate > rhs.messageDate }
        if lhs.messageId != rhs.messageId { return lhs.messageId > rhs.messageId }
        return lhs.text < rhs.text
    }

    public static func normalized(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= Self.maximumLength, text.utf8.count <= 256,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              text.rangeOfCharacter(from: .newlines) == nil else {
            return nil
        }
        return text
    }

    public static func isEligible(message: EngineRawMessage, accountPeerId: EnginePeer.Id) -> Bool {
        return message.id.peerId == accountPeerId && message.id.namespace == Namespaces.Message.Cloud
            && message.id.id > 0
            && !message.isCopyProtected() && !message.isSelfExpiring && !message.isEphemeral && !message.hasMediaViewTimer
            && !message.containsSecretMedia
            && !message.attributes.contains(where: { $0 is RestrictedContentMessageAttribute || $0 is AyuDeletedMessageAttribute })
            && !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaPaidContent })
    }

    // A label can outlive its message. Keep it editable in the full list, but
    // only count messages that are still available to the current account.
    static func resolved(_ labels: [Self], for accountPeerId: EnginePeer.Id, messages: [MessageId: Message]) -> [(label: Self, threadId: Int64)] {
        return labels.compactMap { label in
            guard let message = messages[label.messageId], message.id == label.messageId,
                  Self.isEligible(message: message, accountPeerId: accountPeerId) else { return nil }
            return (label, message.threadId ?? accountPeerId.toInt64())
        }
    }
}

public enum AyuLocalSavedLabelUpdateResult: Equatable {
    case saved
    case unavailable
    case invalidLabel
    case storageFull
}

struct AyuLocalSavedLabels: Codable {
    var labels: [AyuLocalSavedLabel]
    var topicLabel: String? = nil
    var hiddenLegacy: [AyuLocalSavedLabel]? = nil

    // Keep 4033 data intact. The new editor can suppress a single inherited
    // label without modifying the saved reaction or any server attribute.
    func visible(accountPeerId: EnginePeer.Id, settings: AyuSettings) -> [AyuLocalSavedLabel] {
        var seen = [EngineMessage.Id: Set<String>]()
        var result: [AyuLocalSavedLabel] = []
        func append(_ label: AyuLocalSavedLabel) {
            guard label.messageId.peerId == accountPeerId, label.messageId.namespace == Namespaces.Message.Cloud,
                  label.messageId.id > 0, !label.text.isEmpty,
                  seen[label.messageId, default: []].insert(AyuLocalSavedLabel.key(label.text)).inserted else { return }
            result.append(label)
        }
        for label in self.labels { append(label) }
        if settings.localPremium, let legacy = settings.ayuLocalSavedTags, legacy.peerId == accountPeerId.toInt64() {
            for label in self.hiddenLegacy ?? [] {
                seen[label.messageId, default: []].insert(AyuLocalSavedLabel.key(label.text))
            }
            var names: [MessageReaction.Reaction: String] = [:]
            for tag in legacy.titles {
                if let title = tag.title.flatMap(AyuLocalSavedLabel.normalized), !title.isEmpty {
                    names[tag.reaction] = title
                }
            }
            for (id, entry) in legacy.messages where id > 0 {
                let messageId = MessageId(peerId: accountPeerId, namespace: Namespaces.Message.Cloud, id: id)
                for reaction in entry.reactions {
                    let fallback: String
                    switch reaction {
                    case let .builtin(emoji): fallback = emoji
                    case let .custom(fileId): fallback = "Эмодзи \(fileId)"
                    case .stars: continue
                    }
                    guard let text = AyuLocalSavedLabel.normalized(names[reaction] ?? fallback) else { continue }
                    append(AyuLocalSavedLabel(messageId: messageId, messageDate: entry.timestamp, text: text))
                }
            }
        }
        return result.sorted(by: AyuLocalSavedLabel.precedes)
    }

    // Apply edits to a copy. A stale editor, missing message or full cache
    // must not suppress the old label when its replacement cannot be saved.
    mutating func update(accountPeerId: EnginePeer.Id, settings: AyuSettings, messageId: EngineMessage.Id, messageDate: Int32?, replacing oldText: String, text: String) -> AyuLocalSavedLabelUpdateResult {
        guard messageId.peerId == accountPeerId, messageId.namespace == Namespaces.Message.Cloud, messageId.id > 0 else {
            return .unavailable
        }
        guard let labelText = AyuLocalSavedLabel.normalized(text), !labelText.isEmpty || !oldText.isEmpty else {
            return .invalidLabel
        }
        var next = self
        if !oldText.isEmpty {
            guard self.visible(accountPeerId: accountPeerId, settings: settings).contains(where: {
                $0.messageId == messageId && $0.text == oldText
            }) else { return .unavailable }
            let oldKey = AyuLocalSavedLabel.key(oldText)
            let matches: (AyuLocalSavedLabel) -> Bool = {
                $0.messageId == messageId && AyuLocalSavedLabel.key($0.text) == oldKey
            }
            next.labels.removeAll(where: matches)
            if let legacy = next.visible(accountPeerId: accountPeerId, settings: settings).first(where: matches) {
                next.hiddenLegacy = (next.hiddenLegacy ?? []) + [legacy]
            }
        }
        if !labelText.isEmpty {
            guard let messageDate else { return .unavailable }
            let key = AyuLocalSavedLabel.key(labelText)
            if !next.visible(accountPeerId: accountPeerId, settings: settings).contains(where: {
                $0.messageId == messageId && AyuLocalSavedLabel.key($0.text) == key
            }) {
                guard next.labels.count < AyuLocalSavedLabel.labelLimit else { return .storageFull }
                next.labels.append(AyuLocalSavedLabel(messageId: messageId, messageDate: messageDate, text: labelText))
            }
        }
        if let selected = next.topicLabel {
            let key = AyuLocalSavedLabel.key(selected)
            if !next.visible(accountPeerId: accountPeerId, settings: settings).contains(where: {
                AyuLocalSavedLabel.key($0.text) == key
            }) {
                next.topicLabel = nil
            }
        }
        self = next
        return .saved
    }
}

private func ayuSavedLabelsView(account: Account) -> Signal<([AyuLocalSavedLabel], String?), NoError> {
    let key = PostboxViewKey.cachedItem(ayuLocalSavedLabelsEntryId())
    let preferences = PostboxViewKey.preferences(keys: [PreferencesKeys.ayuSettings])
    let accountPeerId = account.peerId
    let owner = PostboxViewKey.basicPeer(accountPeerId)
    return account.postbox.combinedView(keys: [key, preferences, owner])
    |> map { view -> ([AyuLocalSavedLabel], String?) in
        let stored = (view.views[key] as? CachedItemView)?.value?.get(AyuLocalSavedLabels.self) ?? AyuLocalSavedLabels(labels: [])
        let settings = (view.views[preferences] as? PreferencesView)?.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self) ?? .default
        let accountUser = (view.views[owner] as? BasicPeerView)?.peer as? TelegramUser
        let display = settings.ayuAppearanceForDisplay(isPremium: accountUser?.isPremium)
        return (stored.visible(accountPeerId: accountPeerId, settings: display), stored.topicLabel)
    }
    |> distinctUntilChanged(isEqual: { $0 == $1 })
}

public struct AyuSavedTopicSelection: Equatable {
    public let label: String
    public let threadIds: Set<Int64>
}

private typealias AyuSavedLabelMatch = (label: AyuLocalSavedLabel, threadId: Int64)

private func ayuResolveSavedLabels(account: Account, matching labels: [AyuLocalSavedLabel]) -> Signal<[AyuSavedLabelMatch], NoError> {
    let accountPeerId = account.peerId
    let messageIds = Set(labels.map(\.messageId).filter { $0.peerId == accountPeerId && $0.namespace == Namespaces.Message.Cloud })
    guard !messageIds.isEmpty else { return .single([]) }
    let messagesKey = PostboxViewKey.messages(messageIds)
    return account.postbox.combinedView(keys: [messagesKey])
    |> map { current -> [AyuSavedLabelMatch] in
        guard let messages = current.views[messagesKey] as? MessagesView else { return [] }
        return AyuLocalSavedLabel.resolved(labels, for: accountPeerId, messages: messages.messages)
    }
}

public func ayuSavedTopicSelection(account: Account) -> Signal<AyuSavedTopicSelection?, NoError> {
    return ayuSavedLabelsView(account: account)
    |> mapToSignal { labels, selection -> Signal<AyuSavedTopicSelection?, NoError> in
        guard let label = selection, !label.isEmpty else { return .single(nil) }
        let matches = labels.filter { $0.matches(label) }
        guard !matches.isEmpty else { return .single(nil) }
        return ayuResolveSavedLabels(account: account, matching: matches)
        |> map { results -> AyuSavedTopicSelection? in
            return AyuSavedTopicSelection(label: label, threadIds: Set(results.map { $0.threadId }))
        }
    }
    |> distinctUntilChanged
}

private func ayuLocalSavedLabelsEntryId() -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 1)
    key.setInt8(0, value: 0)
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuLocalSavedLabels, key: key)
}

public extension TelegramEngine {
    func ayuSelectSavedTopicLabel(_ label: String?) -> Signal<Never, NoError> {
        let key = ayuLocalSavedLabelsEntryId()
        let accountPeerId = self.account.peerId
        return self.account.postbox.transaction { transaction -> Void in
            var stored = AyuLocalSavedLabels(labels: [])
            if let value = transaction.retrieveItemCacheEntry(id: key) {
                guard let decoded = value.get(AyuLocalSavedLabels.self) else { return }
                stored = decoded
            }
            let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self) ?? .default
            let display = settings.ayuAppearanceForDisplay(isPremium: (transaction.getPeer(accountPeerId) as? TelegramUser)?.isPremium)
            if let label, !stored.visible(accountPeerId: accountPeerId, settings: display).contains(where: { $0.text == label }) { return }
            stored.topicLabel = label
            if let entry = CodableEntry(stored) {
                transaction.putItemCacheEntry(id: key, entry: entry)
            }
        }
        |> ignoreValues
    }

    func ayuLocalSavedLabels() -> Signal<[AyuLocalSavedLabel], NoError> {
        return ayuSavedLabelsView(account: self.account)
        |> map { $0.0 }
        |> distinctUntilChanged
    }

    func ayuLocalSavedMessages(matching text: String) -> Signal<[AyuLocalSavedLabel], NoError> {
        let account = self.account
        return self.ayuLocalSavedLabels()
        |> mapToSignal { labels -> Signal<[AyuLocalSavedLabel], NoError> in
            return ayuResolveSavedLabels(account: account, matching: labels.filter { $0.matches(text) })
            |> map { results in results.map { $0.label } }
        }
        |> distinctUntilChanged
    }

    func ayuUpdateLocalSavedLabel(messageId: EngineMessage.Id, replacing oldText: String, text: String) -> Signal<AyuLocalSavedLabelUpdateResult, NoError> {
        let accountPeerId = self.account.peerId
        let key = ayuLocalSavedLabelsEntryId()
        return self.account.postbox.transaction { transaction -> AyuLocalSavedLabelUpdateResult in
            var state = AyuLocalSavedLabels(labels: [])
            if let stored = transaction.retrieveItemCacheEntry(id: key) {
                guard let decoded = stored.get(AyuLocalSavedLabels.self) else {
                    return .unavailable
                }
                state = decoded
            }
            let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self) ?? .default
            var messageDate: Int32?
            if messageId.peerId == accountPeerId, let message = transaction.getMessage(messageId),
               AyuLocalSavedLabel.isEligible(message: message, accountPeerId: accountPeerId) {
                messageDate = message.timestamp
            }
            let display = settings.ayuAppearanceForDisplay(isPremium: (transaction.getPeer(accountPeerId) as? TelegramUser)?.isPremium)
            let result = state.update(accountPeerId: accountPeerId, settings: display, messageId: messageId,
                messageDate: messageDate, replacing: oldText, text: text)
            guard result == .saved else { return result }
            if state.labels.isEmpty && state.hiddenLegacy == nil && state.topicLabel == nil {
                transaction.removeItemCacheEntry(id: key)
            } else {
                guard let entry = CodableEntry(state) else {
                    return .unavailable
                }
                transaction.putItemCacheEntry(id: key, entry: entry)
            }
            return .saved
        }
    }
}
