import Foundation
import Postbox
import SwiftSignalKit

struct AyuPickerStatus: Equatable, Codable {
    let peerId: Int64
    let fileId: Int64
}

public enum AyuPickerStatusResult: Equatable {
    case local
    case telegram

    public func confirmationText(russian: Bool, telegramText: String) -> String {
        switch self {
        case .local:
            return russian ? "Статус виден только на этом устройстве" : "Status is visible only on this device"
        case .telegram:
            return telegramText
        }
    }
}

public enum AyuOwnProfileNameColorOverride: Codable, Equatable {
    case telegram
    case palette(Int32)
}

// Only the reply renderer receives this projection. No peer in Postbox is changed.
public struct AyuOwnReplyAppearance: Equatable {
    let owner: EnginePeer.Id
    let nameColor: PeerNameColor?
    let pattern: Int64?

    public func displayAuthor(_ user: TelegramUser, accountPeerId: EnginePeer.Id) -> TelegramUser {
        guard self.owner == accountPeerId, user.id == self.owner else { return user }
        var display = user
        if let nameColor = self.nameColor { display = display.withUpdatedNameColor(.preset(nameColor)) }
        if let pattern = self.pattern { display = display.withUpdatedBackgroundEmojiId(pattern) }
        return display
    }
}

public extension AyuSettings {
    // 4033 only overlaid the profile and reactions of a non-subscribed account.
    // Work on a display copy so a subscription change never discards the saved choices.
    internal func ayuAppearanceForDisplay(isPremium: Bool?) -> AyuSettings {
        guard isPremium != false else { return self }
        var display = self
        display.ayuLocalProfile = nil
        display.ayuLocalSavedTags = nil
        display.pickerStatus = nil
        return display
    }

    func ayuOwnProfileStatus(for peerId: EnginePeer.Id, now: Int32) -> PeerEmojiStatus? {
        if self.localPremium, let picker = self.pickerStatus, picker.peerId == peerId.toInt64(), picker.fileId != 0 {
            return PeerEmojiStatus(content: .emoji(fileId: picker.fileId), expirationDate: nil)
        }
        if let fileId = self.localStatusEmojiId {
            // Expiration returns to Telegram's own status. It must not
            // resurrect a previously overridden 4033 status.
            if let expiry = self.localStatusExpiresAt, expiry <= now { return nil }
            return PeerEmojiStatus(content: .emoji(fileId: fileId), expirationDate: self.localStatusExpiresAt)
        }
        guard self.localPremium, !self.statusEmojiReset, let profile = self.ayuLocalProfile,
              profile.peerId == peerId.toInt64(), profile.hasStatus,
              let status = profile.emojiStatus, case .emoji = status.content else { return nil }
        if let expiry = status.expirationDate, expiry <= now { return nil }
        return status
    }

    func ayuOwnProfilePattern(for peerId: EnginePeer.Id) -> Int64? {
        if let fileId = self.localCoverEmojiId { return fileId }
        guard self.localPremium, !self.coverEmojiReset, let profile = self.ayuLocalProfile,
              profile.peerId == peerId.toInt64(), profile.hasColors else { return nil }
        return profile.profileBackgroundEmojiId
    }

    func ayuOwnReplyPattern(for peerId: EnginePeer.Id) -> Int64? {
        if let fileId = self.localReplyEmojiId { return fileId }
        guard self.localPremium, !self.replyEmojiReset, let profile = self.ayuLocalProfile,
              profile.peerId == peerId.toInt64(), profile.hasColors else { return nil }
        return profile.backgroundEmojiId
    }

    mutating func ayuSetReplyPattern(_ id: Int64?) {
        self.localReplyEmojiId = id
        self.replyEmojiReset = id == nil
    }

    func ayuOwnReplyAppearance(for peerId: EnginePeer.Id, isPremium: Bool?) -> AyuOwnReplyAppearance? {
        let display = self.ayuAppearanceForDisplay(isPremium: isPremium)
        let nameColor = display.ayuOwnProfileNameColor(for: peerId)
        let pattern = display.ayuOwnReplyPattern(for: peerId)
        guard nameColor != nil || pattern != nil else { return nil }
        return AyuOwnReplyAppearance(owner: peerId, nameColor: nameColor, pattern: pattern)
    }

    mutating func ayuSetProfileEmoji(status: Bool, id: Int64?, expiresAt: Int32? = nil) {
        if status {
            self.pickerStatus = nil
            self.localStatusEmojiId = id
            self.localStatusExpiresAt = id == nil ? nil : expiresAt
            self.statusEmojiReset = id == nil
        } else {
            self.localCoverEmojiId = id
            self.coverEmojiReset = id == nil
        }
    }

    func ayuOwnProfileNameColor(for peerId: EnginePeer.Id) -> PeerNameColor? {
        switch self.localProfileNameColor {
        case .telegram?:
            return nil
        case let .palette(value)?:
            return PeerNameColor(rawValue: value)
        case nil:
            guard self.localPremium, let profile = self.ayuLocalProfile,
                  profile.peerId == peerId.toInt64(), profile.hasColors else {
                return nil
            }
            return PeerNameColor(rawValue: profile.nameColor)
        }
    }

    func ayuOwnProfileCoverColor(for peerId: EnginePeer.Id) -> PeerNameColor? {
        if let localProfileCoverColor = self.localProfileCoverColor {
            return PeerNameColor(rawValue: localProfileCoverColor)
        }
        guard self.localPremium, !self.coverColorReset, let profile = self.ayuLocalProfile,
              profile.peerId == peerId.toInt64(), profile.hasColors else {
            return nil
        }
        return profile.profileColor.map(PeerNameColor.init(rawValue:))
    }

    internal mutating func ayuSetProfileCoverColor(_ color: PeerNameColor?) {
        self.localProfileCoverColor = color?.rawValue
        self.coverColorReset = color == nil
    }
}

// Decide and persist in one transaction. A menu can remain open across a
// subscription or settings change, so the UI's earlier snapshot is not enough.
func ayuPreparePickerStatus(transaction: Transaction, owner: PeerId, fileId: Int64) -> AyuPickerStatusResult? {
    guard fileId != 0, let peer = transaction.getPeer(owner) as? TelegramUser, peer.id == owner else { return nil }
    if peer.isPremium { return .telegram }
    guard var settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
          settings.localPremium else { return nil }
    settings.pickerStatus = AyuPickerStatus(peerId: owner.toInt64(), fileId: fileId)
    guard let entry = PreferencesEntry(settings) else { return nil }
    transaction.setPreferencesEntry(key: PreferencesKeys.ayuSettings, value: entry)
    return .local
}

func ayuConfirmedPickerStatus(_ request: Signal<Never, SetEmojiStatusError>) -> Signal<AyuPickerStatusResult, NoError> {
    return Signal { subscriber in
        return request.start(error: { _ in
            subscriber.putCompletion()
        }, completed: {
            subscriber.putNext(.telegram)
            subscriber.putCompletion()
        })
    }
}

public extension TelegramEngine {
    /// Emit a confirmation only after a local write or a successful Telegram response.
    func ayuSetPickerStatus(file: TelegramMediaFile) -> Signal<AyuPickerStatusResult, NoError> {
        guard file.isCustomEmoji, file.fileId.namespace == Namespaces.Media.CloudFile else { return .complete() }
        let owner = self.account.peerId
        return self.account.postbox.transaction { transaction -> AyuPickerStatusResult? in
            let result = ayuPreparePickerStatus(transaction: transaction, owner: owner, fileId: file.fileId.id)
            if result == .local { transaction.storeMediaIfNotPresent(media: file) }
            return result
        }
        |> mapToSignal { result -> Signal<AyuPickerStatusResult, NoError> in
            guard let result else { return .complete() }
            if result == .local { return .single(.local) }
            return ayuConfirmedPickerStatus(self.accountData.setEmojiStatusWithResult(file: file, expirationDate: nil))
        }
    }

    // Both 4033 and current statuses may expire while the profile is visible.
    func ayuOwnProfileSettings() -> Signal<(AyuSettings, Int64?, Int64?), NoError> {
        let peerId = self.account.peerId
        return self.data.subscribe(
            TelegramEngine.EngineData.Item.Configuration.Ayu(),
            TelegramEngine.EngineData.Item.Peer.Peer(id: peerId)
        )
        |> map { settings, peer in
            return settings.ayuAppearanceForDisplay(isPremium: peer?.isPremium)
        }
        |> distinctUntilChanged
        |> mapToSignal { settings -> Signal<(AyuSettings, Int64?, Int64?), NoError> in
            let now = Date().timeIntervalSince1970
            let status = settings.ayuOwnProfileStatus(for: peerId, now: Int32(clamping: Int64(now)))
            let pattern = settings.ayuOwnProfilePattern(for: peerId)
            let initial = Signal<(AyuSettings, Int64?, Int64?), NoError>.single((settings, status?.fileId, pattern))
            guard let expiry = status?.expirationDate else { return initial }
            let expired = Signal<(AyuSettings, Int64?, Int64?), NoError>.single((settings, nil, pattern))
            |> delay(max(0.0, Double(expiry) - now), queue: .mainQueue())
            return initial |> then(expired)
        }
    }

    func ayuUpdateOwnProfileNameColor(_ color: PeerNameColor?) -> Signal<Never, NoError> {
        return self.ayuUpdateSettings { settings in
            var settings = settings
            settings.localProfileNameColor = color.map { .palette($0.rawValue) } ?? .telegram
            return settings
        }
    }

    func ayuUpdateOwnProfileCoverColor(_ color: PeerNameColor?) -> Signal<Never, NoError> {
        return self.ayuUpdateSettings { settings in
            var settings = settings
            settings.ayuSetProfileCoverColor(color)
            return settings
        }
    }
}

public extension EngineAvailableColorOptions {
    var ayuSelectableProfileColors: EngineAvailableColorOptions {
        let visibleOptions = self.options.filter { !$0.value.isHidden && !$0.value.light.background.colors.isEmpty }
        return EngineAvailableColorOptions(hash: self.hash, options: visibleOptions)
    }
}
