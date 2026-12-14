import Foundation
import TelegramCore

func ayuCanFilterPush(category: String?, isReaction: Bool) -> Bool {
    guard !isReaction, let category else {
        return false
    }
    switch category {
    case "r", "gr", "c", "m", "gm":
        return true
    default:
        return false
    }
}

enum AyuPushFilterScope: Equatable {
    case ordinary
    case topic(Int64)

    init?(topicId: Any?, hasTopicTitle: Bool) {
        guard let topicId else {
            guard !hasTopicTitle else { return nil }
            self = .ordinary
            return
        }
        // Use the original payload, not the clamped threadId used for navigation.
        guard let value = topicId as? String, value.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let id = Int32(value), id > 0 else {
            return nil
        }
        self = .topic(Int64(id))
    }

    func matches(_ message: EngineMessage, isForum: Bool) -> Bool {
        switch self {
        case .ordinary:
            return !isForum || message.threadId == nil || message.threadId == 1
        case let .topic(id):
            guard isForum else { return false }
            return message.ayuFilterThreadId == id
        }
    }
}

/// A single push may stand for the whole album. Read siblings only when the original is eligible.
func ayuShouldHidePush(message: EngineMessage, scope: AyuPushFilterScope, isForum: Bool, isBroadcastChannel: Bool, filters: AyuMessageFilters, messageGroup: () -> [EngineRawMessage]?) -> Bool {
    guard message.ayuCanFilterContent, scope.matches(message, isForum: isForum) else {
        return false
    }
    let matcher = AyuMessageFilterMatcher(filters: filters, peerId: message.id.peerId.toInt64())
    var evaluation = AyuMessageFilterEvaluation(matcher: matcher)
    if evaluation.shouldHideMessage(message, isBroadcastChannel: isBroadcastChannel) {
        return true
    }
    guard message.groupingKey != nil, let album = messageGroup() else {
        return false
    }
    for item in album where item.id != message.id {
        let member = EngineMessage(item)
        if message.ayuSharesFilterAlbum(with: member), evaluation.shouldHideMessage(member, isBroadcastChannel: isBroadcastChannel) {
            return true
        }
    }
    return false
}

/// The media a message's push notification attaches, drawn in the clear by the system.
///
/// `payloadMedia` is the server's `attachb64`, `message` the stored message once the poll has read it (nil when it
/// has not, e.g. the poll gave up). A photo or video does not say whether it was sent under a spoiler, its message does,
/// so a stored message that hides its media outside the bubble (a spoiler, a timer, paid media) attaches nothing, not
/// even the payload's media (bugs.telegram.org/c/37234). Without a stored message only the payload's media is known.
func notificationMediaAttachment(payloadMedia: EngineRawMedia?, message: EngineRawMessage?, isFiltered: Bool = false) -> EngineRawMedia? {
    guard !isFiltered else {
        return nil
    }
    guard let message else {
        return payloadMedia
    }
    if message.hidesMediaInNotifications {
        return nil
    }
    return payloadMedia ?? message.media.first
}
