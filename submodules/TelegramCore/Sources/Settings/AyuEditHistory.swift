import Foundation
import Postbox
import SwiftSignalKit

// Read existing edit history from the Goldagram 4033 per-account item cache.

public struct AyuEditHistoryEntry: Codable, Equatable {
    public let text: String
    // When this version appeared: the message date or the date of the edit that produced it
    public let date: Int32

    public init(text: String, date: Int32) {
        self.text = text
        self.date = date
    }
}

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

private func ayuStoredEditHistory(transaction: Transaction, id: MessageId) -> [AyuEditHistoryEntry] {
    return transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(id))?.get(AyuEditHistory.self)?.entries ?? []
}

public extension TelegramEngine {
    // Previous versions of a message, oldest first (the current text is not included)
    func ayuEditHistory(messageId: EngineMessage.Id) -> Signal<[AyuEditHistoryEntry], NoError> {
        return self.account.postbox.transaction { transaction -> [AyuEditHistoryEntry] in
            return ayuStoredEditHistory(transaction: transaction, id: messageId)
        }
    }
}
