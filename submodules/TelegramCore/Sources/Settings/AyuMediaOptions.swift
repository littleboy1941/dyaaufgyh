import Postbox

/// Per-account display preferences. They do not change message flags, access or expiry.
public struct AyuMediaOptions: Equatable {
    public let allowScreenCapture: Bool
    public let ignoreCopyRestrictions: Bool
    public let keepSelfDestructingMedia: Bool
    public let dontNotifyScreenshots: Bool
    public let dontNotifyScreenshotsInSecretChats: Bool

    public init(settings: AyuSettings = .default) {
        let enabled = settings.mediaControlsEnabled
        self.allowScreenCapture = enabled && settings.allowScreenCapture
        self.ignoreCopyRestrictions = enabled && settings.ignoreCopyRestrictions
        self.keepSelfDestructingMedia = enabled && settings.keepSelfDestructingMedia
        self.dontNotifyScreenshots = enabled && settings.dontNotifyScreenshots
        self.dontNotifyScreenshotsInSecretChats = enabled && settings.dontNotifyScreenshotsInSecretChats
    }

    private func eligible(_ message: Message) -> Bool {
        let peerId = message.id.peerId
        guard message.id.namespace == Namespaces.Message.Cloud,
              !peerId.isTelegramNotifications, !peerId.isRepliesOrVerificationCodes,
              message.paidContent == nil, message.restrictedContentAttribute == nil,
              !message.media.contains(where: { $0 is TelegramMediaExpiredContent || $0 is TelegramMediaAction }) else { return false }
        switch peerId.namespace {
        case Namespaces.Peer.CloudUser, Namespaces.Peer.CloudGroup, Namespaces.Peer.CloudChannel: return true
        default: return false
        }
    }

    public func permitsLocalCopy(_ message: Message) -> Bool {
        return self.ignoreCopyRestrictions && self.eligible(message) && !message.containsSecretMedia && message.minAutoremoveOrClearTimeout == nil
    }

    public func permitsGalleryCapture(_ message: Message) -> Bool {
        return self.allowScreenCapture && self.eligible(message)
    }

    public func permitsManualExport(_ message: Message) -> Bool {
        return self.keepSelfDestructingMedia && self.eligible(message)
            && message.id.peerId.namespace == Namespaces.Peer.CloudUser
            && message.flags.contains(.Incoming) && message.containsSecretMedia
            && (!message.isCopyProtected() || self.ignoreCopyRestrictions)
    }
}
