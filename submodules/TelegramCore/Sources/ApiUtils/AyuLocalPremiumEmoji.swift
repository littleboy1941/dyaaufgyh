import Foundation
import Postbox
import Emoji
internal import TelegramApi

// Goldagram 4033 used an ordinary TextUrl over the original Unicode emoji.
// Only the request and a temporary display copy are adapted, never the stored user or message.
public enum AyuEmojiLinks {
    private static let prefix = "tg://emoji?id="

    private static func fileId(_ url: String) -> Int64? {
        guard url.hasPrefix(self.prefix) else { return nil }
        let digits = url.dropFirst(self.prefix.count)
        guard (1 ... 19).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let id = Int64(digits), id > 0 else { return nil }
        return id
    }

    // Messages cached by 4033 can have both the original link and an extra rendering
    // entity. Remove only the exact pair, also when the local setting has changed.
    static func hasLegacyLink(_ entity: MessageTextEntity, in entities: [MessageTextEntity]) -> Bool {
        guard case let .CustomEmoji(_, id) = entity.type, id > 0, !entity.range.isEmpty else { return false }
        return entities.contains { other in
            guard entity.range == other.range, case let .TextUrl(url) = other.type else { return false }
            return self.fileId(url) == id
        }
    }

    // Both directions use complete graphemes and Telegram's UTF-16 offsets.
    private static func emojiRanges(_ text: String) -> Set<Range<Int>> {
        var ranges = Set<Range<Int>>()
        var offset = 0
        for character in text {
            let end = offset + character.utf16.count
            if character.isEmoji { ranges.insert(offset ..< end) }
            offset = end
        }
        return ranges
    }

    private static func conflicts(_ index: Int, in entities: [MessageTextEntity]) -> Bool {
        let range = entities[index].range
        return entities.enumerated().contains { otherIndex, other in
            guard index != otherIndex, other.range.overlaps(range) else { return false }
            switch other.type {
            case .CustomEmoji, .TextUrl, .Url, .Code, .Pre, .TextMention, .Mention, .Email, .PhoneNumber:
                return true
            default:
                return false
            }
        }
    }

    public static func display(text: String, entities: [MessageTextEntity]) -> [MessageTextEntity] {
        var links: [(index: Int, id: Int64)] = []
        for (index, entity) in entities.enumerated() {
            guard case let .TextUrl(url) = entity.type, let id = self.fileId(url) else { continue }
            links.append((index, id))
        }
        guard !links.isEmpty else { return entities }
        let ranges = self.emojiRanges(text)
        var result = entities
        for link in links {
            let range = entities[link.index].range
            guard ranges.contains(range), !self.conflicts(link.index, in: entities) else { continue }
            result[link.index] = MessageTextEntity(range: range, type: .CustomEmoji(stickerPack: nil, fileId: link.id))
        }
        return result
    }

    static func outgoing(transaction: Transaction, accountPeerId: PeerId, peerId: PeerId, text: String, entities: [MessageTextEntity]) -> [MessageTextEntity] {
        guard !text.isEmpty, peerId != accountPeerId,
              [Namespaces.Peer.CloudUser, Namespaces.Peer.CloudGroup, Namespaces.Peer.CloudChannel].contains(peerId.namespace),
              entities.contains(where: { if case .CustomEmoji = $0.type { return true }; return false }),
              transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self)?.localPremium == true,
              let owner = transaction.getPeer(accountPeerId) as? TelegramUser, !owner.flags.contains(.isPremium) else {
            return entities
        }
        let ranges = self.emojiRanges(text)
        let groupPack = (transaction.getPeerCachedData(peerId: peerId) as? CachedChannelData)?.emojiPack
        func isGroupPack(_ reference: StickerPackReference?) -> Bool {
            guard let groupPack, case let .id(id, _)? = reference else { return false }
            return groupPack.id.id == id
        }
        return entities.enumerated().compactMap { index, entity -> MessageTextEntity? in
            guard case let .CustomEmoji(pack, id) = entity.type, id > 0, ranges.contains(entity.range) else { return entity }
            if self.hasLegacyLink(entity, in: entities) { return nil }
            // Unknown files may be free. Keep their native representation until metadata is available.
            guard !self.conflicts(index, in: entities), !isGroupPack(pack),
                  let file = transaction.getMedia(MediaId(namespace: Namespaces.Media.CloudFile, id: id)) as? TelegramMediaFile,
                  file.isPremiumEmoji, !file.attributes.contains(where: { attribute in
                      if case let .CustomEmoji(_, _, _, reference) = attribute { return isGroupPack(reference) }
                      return false
                  }) else { return entity }
            return MessageTextEntity(range: entity.range, type: .TextUrl(url: self.prefix + String(id)))
        }
    }
}

func ayuApiTextAttributeEntities(_ attribute: TextEntitiesMessageAttribute, transaction: Transaction, accountPeerId: PeerId, peerId: PeerId, text: String, associatedPeers: SimpleDictionary<PeerId, Peer>) -> [Api.MessageEntity] {
    let entities = AyuEmojiLinks.outgoing(transaction: transaction, accountPeerId: accountPeerId, peerId: peerId, text: text, entities: attribute.entities)
    return apiEntitiesFromMessageTextEntities(entities, associatedPeers: associatedPeers)
}
