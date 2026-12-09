import Foundation
import Postbox
import SwiftSignalKit

// Preserve text revisions in the Goldagram 4033 per-account item cache.

public struct AyuEditHistoryEntry: Codable, Equatable {
    public let text: String
    // When this version appeared: the message date or the date of the edit that produced it
    public let date: Int32

    public init(text: String, date: Int32) {
        self.text = text
        self.date = date
    }
}

private let ayuEditHistoryLimit = 50

private struct AyuEditHistory: Codable {
    let entries: [AyuEditHistoryEntry]
}

private func ayuEditHistoryEntryId(_ id: MessageId) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8 + 4 + 4)
    key.setInt64(0, value: id.peerId.toInt64())
    key.setInt32(8, value: id.namespace)
    key.setInt32(12, value: id.id)
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuEditHistory, key: key)
}

private func ayuCanArchiveEdit(_ attributes: [MessageAttribute]) -> Bool {
    return !attributes.contains { attribute in
        return attribute is AutoremoveTimeoutMessageAttribute
            || attribute is AutoclearTimeoutMessageAttribute
            || attribute is EphemeralMessageAttribute
            || attribute is EphemeralReplacementMessageAttribute
            || attribute is EphemeralOutgoingMessageAttribute
            || attribute is RestrictedContentMessageAttribute
            || attribute is AyuDeletedMessageAttribute
    }
}

// Called before an authoritative edit replaces an already stored message.
func ayuRecordEdit(transaction: Transaction, previousMessage: Message, updatedMessage: StoreMessage) {
    let id = previousMessage.id
    let peerNamespace = id.peerId.namespace
    guard id.namespace == Namespaces.Message.Cloud,
          peerNamespace == Namespaces.Peer.CloudUser || peerNamespace == Namespaces.Peer.CloudGroup || peerNamespace == Namespaces.Peer.CloudChannel,
          previousMessage.flags.contains(.Incoming),
          previousMessage.text != updatedMessage.text,
          !previousMessage.flags.contains(.CopyProtected),
          !updatedMessage.flags.contains(.CopyProtected),
          ayuCanArchiveEdit(previousMessage.attributes),
          ayuCanArchiveEdit(updatedMessage.attributes) else {
        return
    }

    let previousEdit = previousMessage.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute
    let updatedEdit = updatedMessage.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute
    if let previousEdit, let updatedEdit, updatedEdit.date < previousEdit.date {
        return
    }

    if let storedSettings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings) {
        guard storedSettings.get(AyuSettings.self)?.saveEditHistory == true else {
            return
        }
    } else if !AyuSettings.default.saveEditHistory {
        return
    }

    let cacheId = ayuEditHistoryEntryId(id)
    var entries: [AyuEditHistoryEntry] = []
    if let entry = transaction.retrieveItemCacheEntry(id: cacheId) {
        guard let storedHistory = entry.get(AyuEditHistory.self) else {
            return
        }
        entries = storedHistory.entries
    }
    guard entries.last?.text != previousMessage.text else {
        return
    }
    entries.append(AyuEditHistoryEntry(text: previousMessage.text, date: previousEdit?.date ?? previousMessage.timestamp))
    if entries.count > ayuEditHistoryLimit {
        entries.removeFirst(entries.count - ayuEditHistoryLimit)
    }
    if let entry = CodableEntry(AyuEditHistory(entries: entries)) {
        transaction.putItemCacheEntry(id: cacheId, entry: entry)
    }
}

public extension TelegramEngine {
    // Previous versions of a message, oldest first (the current text is not included)
    func ayuEditHistory(messageId: EngineMessage.Id) -> Signal<[AyuEditHistoryEntry], NoError> {
        return self.account.postbox.transaction { transaction -> [AyuEditHistoryEntry] in
            return transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(messageId))?.get(AyuEditHistory.self)?.entries ?? []
        }
    }
}
