import Postbox
import SwiftSignalKit
import Emoji

// Match the message itself, independently of the large emoji display setting.
private func ayuIsEmojiMessage(_ message: EngineMessage) -> Bool {
    guard message.media.isEmpty else {
        return false
    }
    var foundEmoji = false
    for character in message.text where !character.isWhitespace {
        guard character.isEmoji else {
            return false
        }
        foundEmoji = true
    }
    guard foundEmoji else {
        return false
    }
    for entity in message.textEntitiesAttribute?.entities ?? [] {
        guard case .CustomEmoji = entity.type else {
            return false
        }
    }
    return true
}

func ayuFilterMessageType(_ message: EngineMessage) -> AyuFilterMessageType? {
    for media in message.media {
        switch media {
        case is TelegramMediaImage:
            return .photo
        case let file as TelegramMediaFile:
            if file.isAnimatedSticker || file.isVideoSticker { return .animatedSticker }
            if file.isSticker { return .sticker }
            if file.isVoice { return .voice }
            if file.isInstantVideo { return .roundVideo }
            if file.isAnimated || file.mimeType == "image/gif" { return .animation }
            if file.isVideo { return .video }
            if file.isMusic { return .music }
            return .file
        case is TelegramMediaMap:
            return .location
        case is TelegramMediaContact:
            return .contact
        case is TelegramMediaPoll:
            return .poll
        case is TelegramMediaDice:
            return .animatedSticker
        case let story as TelegramMediaStory:
            return story.isMention ? .storyMention : .story
        case is TelegramMediaGiveaway:
            return .giveaway
        case is TelegramMediaGiveawayResults:
            return .giveawayResults
        case is TelegramMediaWebpage:
            continue
        default:
            return nil
        }
    }
    return ayuIsEmojiMessage(message) ? .emoji : .text
}

private func ayuFilterButtonText(_ button: ReplyMarkupButton) -> String {
    switch button.action {
    case let .url(url), let .urlAuth(url, _), let .openWebView(url, _):
        return button.title + " " + url
    default:
        return button.title
    }
}

private struct AyuFilterAlbumKey: Hashable {
    let peerId: EnginePeer.Id
    let namespace: EngineMessage.Id.Namespace
    let threadId: Int64?
    let groupingKey: Int64

    init?(_ message: EngineMessage) {
        guard let key = message.groupingKey else {
            return nil
        }
        self.peerId = message.id.peerId
        self.namespace = message.id.namespace
        self.threadId = message.ayuFilterThreadId
        self.groupingKey = key
    }
}

public extension EngineMessage {
    // A channel's General topic may arrive without an explicit thread id.
    // Forum bots, on the other hand, require an explicit id.
    var ayuFilterThreadId: Int64? {
        return self.id.peerId.namespace == Namespaces.Peer.CloudChannel ? (self.threadId ?? 1) : self.threadId
    }

    func ayuSharesFilterAlbum(with other: EngineMessage) -> Bool {
        guard let album = AyuFilterAlbumKey(self) else {
            return false
        }
        return AyuFilterAlbumKey(other) == album
    }

    var ayuCanFilterContent: Bool {
        let message = self
        let rawMessage = self._asMessage()
        guard message.id.namespace == Namespaces.Message.Cloud,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              message.flags.contains(.Incoming),
              !rawMessage.hasMediaViewTimer, !rawMessage.isEphemeral, !rawMessage.isSelfExpiring,
              !rawMessage.containsSecretMedia, !rawMessage.isCopyProtected(),
              !message.attributes.contains(where: { $0 is AyuDeletedMessageAttribute || $0 is RestrictedContentMessageAttribute }),
              !message.media.contains(where: { $0 is TelegramMediaAction || $0 is TelegramMediaPaidContent }) else {
            return false
        }
        return true
    }
}

public extension AyuMessageFilterEvaluation {
    /// Match an incoming message without loading media or changing the stored message.
    mutating func shouldHideMessage(_ message: EngineMessage, isBroadcastChannel: Bool? = nil) -> Bool {
        guard message.ayuCanFilterContent else {
            return false
        }
        if self.hasHiddenSenders {
            let bot = message.attributes.first(where: { $0 is InlineBotMessageAttribute }) as? InlineBotMessageAttribute
            if self.shouldHideSender(authorId: message.author?.id.toInt64(), chatId: message.id.peerId.toInt64(),
                                     forwardedAuthorId: message.forwardInfo?.author?.id.toInt64(), inlineBotId: bot?.peerId?.toInt64()) {
                return true
            }
        }
        let broadcast: Bool
        if let isBroadcastChannel {
            broadcast = isBroadcastChannel
        } else if let channel = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = channel.info {
            broadcast = true
        } else {
            broadcast = false
        }

        let metadata: AyuFilterMetadata?
        if self.needsMetadata {
            let markup = message.attributes.first(where: { $0 is ReplyMarkupMessageAttribute }) as? ReplyMarkupMessageAttribute
            let buttons = markup?.rows.flatMap { $0.buttons }.map(ayuFilterButtonText) ?? []
            metadata = AyuFilterMetadata(type: ayuFilterMessageType(message), buttons: buttons)
        } else {
            metadata = nil
        }
        return self.shouldHide(text: message.text, metadata: metadata, isBroadcastChannel: broadcast, peerId: message.id.peerId.toInt64())
    }

    /// Search can return an album in any order, split between pages or repeated
    /// across sections. Group only the available messages in the same dialog and topic.
    mutating func hiddenMessageIds(in messages: [EngineMessage], localAlbums: [EngineMessage.Id: [EngineMessage]] = [:], ignoreSibling: (EngineMessage.Id) -> Bool = { _ in false }) -> Set<EngineMessage.Id> {
        var hidden = Set<EngineMessage.Id>()
        var albums = Set<AyuFilterAlbumKey>()
        var evaluated = Set<ObjectIdentifier>()
        for message in messages {
            // A public post and a chat hit may have the same id but different
            // media or buttons. Skip only an identical object or a known match.
            if hidden.contains(message.id) || !evaluated.insert(ObjectIdentifier(message._asMessage())).inserted {
                continue
            }
            if let album = AyuFilterAlbumKey(message), albums.contains(album) {
                continue
            }
            if self.shouldHideMessage(message) {
                hidden.insert(message.id)
                if let album = AyuFilterAlbumKey(message) {
                    albums.insert(album)
                }
            }
        }
        if !localAlbums.isEmpty {
            // Only fill gaps in the current window. A cached version must not
            // overrule a newer edit, and its own id is not a displayed result.
            var seen = Set(messages.map { $0.id })
            for hit in messages {
                guard let group = localAlbums[hit.id], let album = AyuFilterAlbumKey(hit),
                      !albums.contains(album), hit.ayuCanFilterContent else {
                    continue
                }
                for member in group where hit.ayuSharesFilterAlbum(with: member) {
                    guard !ignoreSibling(member.id), seen.insert(member.id).inserted else {
                        continue
                    }
                    if self.shouldHideMessage(member) {
                        albums.insert(album)
                        break
                    }
                }
            }
        }
        if !albums.isEmpty {
            for message in messages {
                if let album = AyuFilterAlbumKey(message), albums.contains(album), message.ayuCanFilterContent {
                    hidden.insert(message.id)
                }
            }
        }
        return hidden
    }
}

public extension TelegramEngine {
    func ayuUpdateMessageFilters(_ update: @escaping (AyuMessageFilters) -> AyuMessageFilters) -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuMessageFilters) { entry in
                let previous: AyuMessageFilters
                if let entry {
                    guard let decoded = entry.get(AyuMessageFilters.self) else {
                        return entry
                    }
                    previous = decoded
                } else {
                    previous = AyuMessageFilters()
                }
                let updated = update(previous)
                return updated == previous ? entry : PreferencesEntry(updated)
            }
        }
        |> ignoreValues
    }
}

public extension TelegramEngine.EngineData.Item.Configuration {
    struct AyuFilters: TelegramEngineDataItem, PostboxViewDataItem {
        public typealias Result = AyuMessageFilters

        public init() {}

        var key: PostboxViewKey {
            return .preferences(keys: Set([PreferencesKeys.ayuMessageFilters]))
        }

        func extract(view: PostboxView) -> Result {
            guard let view = view as? PreferencesView else {
                preconditionFailure()
            }
            return view.values[PreferencesKeys.ayuMessageFilters]?.get(AyuMessageFilters.self) ?? AyuMessageFilters()
        }
    }
}
