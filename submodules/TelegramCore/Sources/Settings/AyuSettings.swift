import Foundation
import Postbox
import SwiftSignalKit

// Settings stored per account in the Goldagram 4033 Postbox preferences entry.
// Preserve the legacy keys and defaults when reading or writing that entry.
public struct AyuSettings: Equatable, Codable {
    public static let `default` = AyuSettings()

    public var saveDeletedMessages: Bool = true
    public var saveDeletedInPrivateChats: Bool = true
    public var saveDeletedInGroups: Bool = true
    public var saveDeletedInChannels: Bool = true
    public var saveDeletedFromBots: Bool = false
    public var saveDeletedMedia: Bool = true

    public var saveEditHistory: Bool = true

    public var keepSelfDestructingMedia: Bool = true

    public var allowScreenCapture: Bool = true
    public var dontNotifyScreenshots: Bool = true
    public var dontNotifyScreenshotsInSecretChats: Bool = false
    public var ignoreCopyRestrictions: Bool = true

    public var disableAds: Bool = true
    public var hideSimilarChannels: Bool = true
    public var showMessageSeconds: Bool = false
    public var improveLinkPreviews: Bool = true

    public var localPremium: Bool = false
    var ayuAllChatsPosition: Int? = nil
    var ayuLocalProfile: AyuLocalProfile? = nil
    var ayuLocalSavedTags: AyuLocalSavedTags? = nil

    public var ghostMode: Bool = false
    public var ghostDontReadMessages: Bool = true
    public var ghostDontReadMedia: Bool = true
    public var ghostDontCountViews: Bool = true
    public var ghostDontReadStories: Bool = true
    public var ghostDontSendTyping: Bool = true
    public var ghostDontSendOnline: Bool = true
    public var ghostOfflineAfterSend: Bool = true

    public init() {
    }

    private enum CodingKeys: String, CodingKey {
        case saveDeletedMessages
        case saveDeletedInPrivateChats
        case saveDeletedInGroups
        case saveDeletedInChannels
        case saveDeletedFromBots
        case saveDeletedMedia
        case saveEditHistory
        case keepSelfDestructingMedia
        case allowScreenCapture
        case dontNotifyScreenshots
        case dontNotifyScreenshotsInSecretChats
        case ignoreCopyRestrictions
        case disableAds
        case hideSimilarChannels
        case showMessageSeconds
        case improveLinkPreviews
        case localPremium
        case ayuAllChatsPosition
        case ayuLocalProfile
        case ayuLocalSavedTags
        case ghostMode
        case ghostDontReadMessages
        case ghostDontReadMedia
        case ghostDontCountViews
        case ghostDontReadStories
        case ghostDontSendTyping
        case ghostDontSendOnline
        case ghostOfflineAfterSend
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AyuSettings()
        self.saveDeletedMessages = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedMessages) ?? defaults.saveDeletedMessages
        self.saveDeletedInPrivateChats = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedInPrivateChats) ?? defaults.saveDeletedInPrivateChats
        self.saveDeletedInGroups = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedInGroups) ?? defaults.saveDeletedInGroups
        self.saveDeletedInChannels = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedInChannels) ?? defaults.saveDeletedInChannels
        self.saveDeletedFromBots = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedFromBots) ?? defaults.saveDeletedFromBots
        self.saveDeletedMedia = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedMedia) ?? defaults.saveDeletedMedia
        self.saveEditHistory = try container.decodeIfPresent(Bool.self, forKey: .saveEditHistory) ?? defaults.saveEditHistory
        self.keepSelfDestructingMedia = try container.decodeIfPresent(Bool.self, forKey: .keepSelfDestructingMedia) ?? defaults.keepSelfDestructingMedia
        self.allowScreenCapture = try container.decodeIfPresent(Bool.self, forKey: .allowScreenCapture) ?? defaults.allowScreenCapture
        self.dontNotifyScreenshots = try container.decodeIfPresent(Bool.self, forKey: .dontNotifyScreenshots) ?? defaults.dontNotifyScreenshots
        self.dontNotifyScreenshotsInSecretChats = try container.decodeIfPresent(Bool.self, forKey: .dontNotifyScreenshotsInSecretChats) ?? defaults.dontNotifyScreenshotsInSecretChats
        self.ignoreCopyRestrictions = try container.decodeIfPresent(Bool.self, forKey: .ignoreCopyRestrictions) ?? defaults.ignoreCopyRestrictions
        self.disableAds = try container.decodeIfPresent(Bool.self, forKey: .disableAds) ?? defaults.disableAds
        self.hideSimilarChannels = try container.decodeIfPresent(Bool.self, forKey: .hideSimilarChannels) ?? defaults.hideSimilarChannels
        self.showMessageSeconds = try container.decodeIfPresent(Bool.self, forKey: .showMessageSeconds) ?? defaults.showMessageSeconds
        self.improveLinkPreviews = try container.decodeIfPresent(Bool.self, forKey: .improveLinkPreviews) ?? defaults.improveLinkPreviews
        self.localPremium = try container.decodeIfPresent(Bool.self, forKey: .localPremium) ?? defaults.localPremium
        self.ayuAllChatsPosition = try container.decodeIfPresent(Int.self, forKey: .ayuAllChatsPosition)
        self.ayuLocalProfile = try container.decodeIfPresent(AyuLocalProfile.self, forKey: .ayuLocalProfile)
        self.ayuLocalSavedTags = try container.decodeIfPresent(AyuLocalSavedTags.self, forKey: .ayuLocalSavedTags)
        self.ghostMode = try container.decodeIfPresent(Bool.self, forKey: .ghostMode) ?? defaults.ghostMode
        self.ghostDontReadMessages = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadMessages) ?? defaults.ghostDontReadMessages
        self.ghostDontReadMedia = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadMedia) ?? defaults.ghostDontReadMedia
        self.ghostDontCountViews = try container.decodeIfPresent(Bool.self, forKey: .ghostDontCountViews) ?? defaults.ghostDontCountViews
        self.ghostDontReadStories = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadStories) ?? defaults.ghostDontReadStories
        self.ghostDontSendTyping = try container.decodeIfPresent(Bool.self, forKey: .ghostDontSendTyping) ?? defaults.ghostDontSendTyping
        self.ghostDontSendOnline = try container.decodeIfPresent(Bool.self, forKey: .ghostDontSendOnline) ?? defaults.ghostDontSendOnline
        self.ghostOfflineAfterSend = try container.decodeIfPresent(Bool.self, forKey: .ghostOfflineAfterSend) ?? defaults.ghostOfflineAfterSend
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.saveDeletedMessages, forKey: .saveDeletedMessages)
        try container.encode(self.saveDeletedInPrivateChats, forKey: .saveDeletedInPrivateChats)
        try container.encode(self.saveDeletedInGroups, forKey: .saveDeletedInGroups)
        try container.encode(self.saveDeletedInChannels, forKey: .saveDeletedInChannels)
        try container.encode(self.saveDeletedFromBots, forKey: .saveDeletedFromBots)
        try container.encode(self.saveDeletedMedia, forKey: .saveDeletedMedia)
        try container.encode(self.saveEditHistory, forKey: .saveEditHistory)
        try container.encode(self.keepSelfDestructingMedia, forKey: .keepSelfDestructingMedia)
        try container.encode(self.allowScreenCapture, forKey: .allowScreenCapture)
        try container.encode(self.dontNotifyScreenshots, forKey: .dontNotifyScreenshots)
        try container.encode(self.dontNotifyScreenshotsInSecretChats, forKey: .dontNotifyScreenshotsInSecretChats)
        try container.encode(self.ignoreCopyRestrictions, forKey: .ignoreCopyRestrictions)
        try container.encode(self.disableAds, forKey: .disableAds)
        try container.encode(self.hideSimilarChannels, forKey: .hideSimilarChannels)
        try container.encode(self.showMessageSeconds, forKey: .showMessageSeconds)
        try container.encode(self.improveLinkPreviews, forKey: .improveLinkPreviews)
        try container.encode(self.localPremium, forKey: .localPremium)
        try container.encodeIfPresent(self.ayuAllChatsPosition, forKey: .ayuAllChatsPosition)
        try container.encodeIfPresent(self.ayuLocalProfile, forKey: .ayuLocalProfile)
        try container.encodeIfPresent(self.ayuLocalSavedTags, forKey: .ayuLocalSavedTags)
        try container.encode(self.ghostMode, forKey: .ghostMode)
        try container.encode(self.ghostDontReadMessages, forKey: .ghostDontReadMessages)
        try container.encode(self.ghostDontReadMedia, forKey: .ghostDontReadMedia)
        try container.encode(self.ghostDontCountViews, forKey: .ghostDontCountViews)
        try container.encode(self.ghostDontReadStories, forKey: .ghostDontReadStories)
        try container.encode(self.ghostDontSendTyping, forKey: .ghostDontSendTyping)
        try container.encode(self.ghostDontSendOnline, forKey: .ghostDontSendOnline)
        try container.encode(self.ghostOfflineAfterSend, forKey: .ghostOfflineAfterSend)
    }
}

struct AyuLocalProfile: Equatable, Codable {
    var peerId: Int64
    var serverUserData: Data
    var hasColors: Bool = false
    var nameColor: Int32 = 0
    var backgroundEmojiId: Int64?
    var profileColor: Int32?
    var profileBackgroundEmojiId: Int64?
    var hasStatus: Bool = false
    var emojiStatus: PeerEmojiStatus?
}

struct AyuLocalSavedTags: Equatable, Codable {
    struct Entry: Equatable, Codable {
        var reactions: [MessageReaction.Reaction]
        var serverAttributeData: Data
        var threadId: Int64?
        var timestamp: Int32
    }
    var peerId: Int64
    var messages: [Int32: Entry] = [:]
    var titles: [SavedMessageTags.Tag] = []
    var serverTags: SavedMessageTags?
}

public extension TelegramEngine {
    func ayuUpdateSettings(_ update: @escaping (AyuSettings) -> AyuSettings) -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { entry in
                let previous: AyuSettings
                if let entry {
                    guard let decoded = entry.get(AyuSettings.self) else {
                        return entry
                    }
                    previous = decoded
                } else {
                    previous = .default
                }
                let updated = update(previous)
                return updated == previous ? entry : PreferencesEntry(updated)
            }
        }
        |> ignoreValues
    }
}

public extension TelegramEngine.EngineData.Item.Configuration {
    struct Ayu: TelegramEngineDataItem, PostboxViewDataItem {
        public typealias Result = AyuSettings

        public init() {
        }

        var key: PostboxViewKey {
            return .preferences(keys: Set([PreferencesKeys.ayuSettings]))
        }

        func extract(view: PostboxView) -> Result {
            guard let view = view as? PreferencesView else {
                preconditionFailure()
            }
            return view.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self) ?? .default
        }
    }
}
