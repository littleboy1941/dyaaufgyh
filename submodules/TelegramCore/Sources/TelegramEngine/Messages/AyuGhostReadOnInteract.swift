import Postbox

// An acknowledged action can be retried after reconnecting. Resolving the current
// settings, chat, and read marker in the same transaction keeps the read scoped.
func ayuGhostReadAfterInteraction(transaction: Transaction, stateManager: AccountStateManager, peerId: PeerId, threadId: Int64?) {
    let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self) ?? .default
    guard settings.ghostReadOnInteract, settings.ghostSuppressesAutomaticChatReadReports(in: peerId),
          peerId != stateManager.accountPeerId,
          let peer = transaction.getPeer(peerId),
          apiInputPeer(peer) != nil else {
        return
    }

    switch peer {
    case let user as TelegramUser where !user.isDeleted && user.restrictionInfo == nil && !user.id.isTelegramNotifications && !user.id.isRepliesOrVerificationCodes:
        break
    case let group as TelegramGroup where group.membership == .Member:
        break
    case let channel as TelegramChannel where channel.participationStatus == .member && !channel.isMonoForum && channel.restrictionInfo == nil:
        break
    default:
        return
    }

    // StoreMessage_Telegram assigns 1 even to posts without a thread. Only
    // forums have a General topic. Ordinary posts use the peer's read state.
    let placeholder = threadId == 1 && peer is TelegramChannel && !peer.isForumOrMonoForum
    if let threadId, !placeholder {
        guard peer is TelegramChannel, threadId > 0, threadId <= Int64(Int32.max),
              let index = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: [Namespaces.Message.Cloud]) else {
            return
        }
        if var data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
            guard index.id.id > data.maxIncomingReadId else {
                return
            }
            if index.id.id >= data.maxKnownMessageId,
               transaction.getThreadIndexHole(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, containing: index.id.id)[.everywhere] == nil {
                // The first read often has no starting message to count from.
                data.incomingUnreadCount = 0
            } else if let count = transaction.getThreadMessageCount(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, fromIdExclusive: data.maxIncomingReadId, toIndex: index) {
                data.incomingUnreadCount = max(0, data.incomingUnreadCount - Int32(clamping: count))
            }
            data.maxIncomingReadId = index.id.id
            data.maxKnownMessageId = max(data.maxKnownMessageId, index.id.id)
            if data.incomingUnreadCount == 0 {
                data.isMarkedUnread = false
            }
            if let entry = StoredMessageHistoryThreadInfo(data) {
                transaction.setMessageHistoryThreadInfo(peerId: peerId, threadId: threadId, info: entry)
            }
        }
        addPendingThreadRead(transaction: transaction, peerId: peerId, threadId: threadId, maxId: index.id.id)
        return
    }

    guard !peer.isForumOrMonoForum,
          let index = transaction.getTopPeerMessageIndex(peerId: peerId, namespace: Namespaces.Message.Cloud),
          case let .idBased(previousMark, _, _, _, _)? = transaction.getPeerReadStates(peerId)?.first(where: { $0.0 == Namespaces.Message.Cloud })?.1,
          index.id.id > previousMark else {
        return
    }
    // The usual interactive read also advances linked and migrated chats. Here the
    // gesture selects one chat, so write and push only that peer's cloud state.
    let previousOperation = transaction.getIncomingReadStateSynchronizationOperation(peerId)
    transaction.applyIncomingReadMaxId(index.id)
    let thenSync: Bool
    if case .Validate? = transaction.getIncomingReadStateSynchronizationOperation(peerId) {
        thenSync = true
    } else if case let .Push(_, previousValidation)? = previousOperation {
        thenSync = previousValidation
    } else {
        thenSync = false
    }
    transaction.setNeedsIncomingReadStatePush(peerId, thenSync: thenSync)
    stateManager.notifyAppliedIncomingReadMessages([index.id])
}

func ayuGhostReadAfterInteraction(transaction: Transaction, stateManager: AccountStateManager, messageId: MessageId) {
    guard messageId.namespace == Namespaces.Message.Cloud, let message = transaction.getMessage(messageId),
          message.ayuDeletedDate == nil, !message.isEphemeral,
          ayuGhostCanReadAfterInteraction(attributes: message.attributes, media: message.media) else {
        return
    }
    ayuGhostReadAfterInteraction(transaction: transaction, stateManager: stateManager, peerId: messageId.peerId, threadId: message.threadId)
}

func ayuGhostCanReadAfterInteraction(attributes: [MessageAttribute], media: [Media]) -> Bool {
    return !attributes.contains(where: {
        $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute
            || $0 is OutgoingQuickReplyMessageAttribute || $0 is PendingProcessingMessageAttribute
            || $0 is RestrictedContentMessageAttribute || $0 is EphemeralReplacementMessageAttribute
            || $0 is EphemeralMessageAttribute || $0 is GuestChatMessageAttribute
    }) && !media.contains(where: {
        $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent || ($0 as? TelegramMediaMap)?.liveBroadcastingTimeout != nil
    })
}
