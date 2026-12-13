import Foundation
import Postbox
import SwiftSignalKit

public struct AyuChatAppearance: Equatable {
    public let replaceEditedWithIcon: Bool
    public let showForwardsCount: Bool
    public let hideShareButton: Bool

    public init(settings: AyuSettings = .default) {
        self.replaceEditedWithIcon = settings.replaceEditedWithIcon
        self.showForwardsCount = settings.showForwardsCount
        self.hideShareButton = settings.hideShareButton
    }
}

public struct AyuChatInputOptions: Equatable {
    public let addCommaAfterMention: Bool
    public let hideKeyboardOnScroll: Bool

    public init(settings: AyuSettings = .default) {
        self.addCommaAfterMention = settings.addCommaAfterMention
        self.hideKeyboardOnScroll = settings.hideKeyboardOnScroll
    }
}

public struct AyuDeletedAppearance: Equatable {
    public enum Mark: Int32, CaseIterable {
        case legacy, none, trash, cross, hidden

        public var symbol: String {
            switch self {
            case .legacy, .none: return ""
            case .trash: return "🗑︎"
            case .cross: return "✕"
            case .hidden: return "👁︎\u{0338}"
            }
        }
    }

    public enum Tint: Int32, CaseIterable {
        case theme, red, orange, green, blue, purple
    }

    public var mark: Mark = .legacy
    public var tint: Tint = .theme
    public var translucent = false

    public init() {}

    public func archiveTitle(time: String) -> String {
        let label = self.mark == .legacy ? "Удалено" : self.mark.symbol
        return label.isEmpty ? time : "\(label) · \(time)"
    }
}

public struct AyuArchiveChatTypes: OptionSet, Hashable {
    public let rawValue: Int32

    public init(rawValue: Int32) {
        self.rawValue = rawValue
    }

    public static let privateChats = Self(rawValue: 1 << 0)
    public static let botChats = Self(rawValue: 1 << 1)
    public static let privateGroups = Self(rawValue: 1 << 2)
    public static let publicGroups = Self(rawValue: 1 << 3)
    public static let privateChannels = Self(rawValue: 1 << 4)
    public static let publicChannels = Self(rawValue: 1 << 5)
    public static let botsInGroups = Self(rawValue: 1 << 6)
}

public struct AyuArchiveSelection: Equatable {
    public var onlySelected = false
    public var excludedPeers: Set<EnginePeer.Id> = []
    public var includedPeers: Set<EnginePeer.Id> = []
    public var excludedTypes: AyuArchiveChatTypes = []
    public var includedTypes: AyuArchiveChatTypes = []

    public var activePeers: Set<EnginePeer.Id> {
        get { return self.onlySelected ? self.includedPeers : self.excludedPeers }
        set {
            if self.onlySelected { self.includedPeers = newValue }
            else { self.excludedPeers = newValue }
        }
    }

    public var activeTypes: AyuArchiveChatTypes {
        get { return self.onlySelected ? self.includedTypes : self.excludedTypes }
        set {
            if self.onlySelected { self.includedTypes = newValue }
            else { self.excludedTypes = newValue }
        }
    }
}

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
    // Keep existing opt-ins per file type. A scope can only narrow them.
    public var archiveMediaInPrivateChats: Bool = true
    public var archiveMediaInPrivateGroups: Bool = true
    public var archiveMediaInPublicGroups: Bool = true
    public var archiveMediaInPrivateChannels: Bool = true
    public var archiveMediaInPublicChannels: Bool = true
    public static let archiveMediaLimitsMB: [Int32] = [4, 8, 16, 24, 32]
    public var archiveMediaLimitMB: Int32 = 32
    // Independent opt-ins. Never reinterpret the existing local archive limit
    // as consent to fetch missing attachments over either network.
    public static let archiveDownloadLimitsMB: [Int32] = [0, 1, 4, 8, 12]
    public var archiveDownloadWiFiMB: Int32 = 0
    public var archiveDownloadCellularMB: Int32 = 0

    var archiveMediaLimitBytes: Int {
        let value = Self.archiveMediaLimitsMB.contains(self.archiveMediaLimitMB) ? self.archiveMediaLimitMB : 32
        return min(ayuDeletedPhotoDataLimitPerChat, Int(value) * 1024 * 1024)
    }

    public var saveDeletedTextArchive: Bool = false
    public var showDeletedInChat: Bool = false
    public var saveDeletedPhotoPreviews: Bool = false
    public var saveDeletedPhotos: Bool = false
    public var disableNextChannelSwipe: Bool = false
    public var hideStoryHeader: Bool = false
    public var showFolderIcons: Bool = false
    public var compactFolderTitles: Bool = false
    public var hideMutedFolderBadges: Bool = false
    public var disableFolderSwipes: Bool = false
    public var disableStorySwipe: Bool = false
    public var disableTabSwipes: Bool = false
    public var dynamicPlayerBackground: Bool = false
    public var ghostHidePlayback: Bool = false
    public var ghostSchedule: Bool = false
    public var ghostPinRead: Bool = false
    public var ghostPinTyping: Bool = false
    public var ghostPinOnline: Bool = false
    public var ghostPinStories: Bool = false
    public var ghostLockRead: Bool = false
    public var ghostLockStories: Bool = false
    public var ghostLockOnline: Bool = false
    public var ghostLockTyping: Bool = false
    public var ghostLockOffline: Bool = false
    public var archiveSearchInChats: Bool = false
    public var saveDeletedFiles: Bool = false
    public var saveEditVideos: Bool = false
    public var saveEditPhotos: Bool = false
    public var archiveSelection = AyuArchiveSelection()
    public var deletedTextArchiveExcludedPeers: Set<EnginePeer.Id> {
        get { return self.archiveSelection.excludedPeers }
        set { self.archiveSelection.excludedPeers = newValue }
    }

    public var saveEditHistory: Bool = true

    public var keepSelfDestructingMedia: Bool = true
    // 4033 defaults several of these preferences to true. Require a deliberate opt-in on 13.5.
    public var mediaControlsEnabled: Bool = false

    public var allowScreenCapture: Bool = true
    public var dontNotifyScreenshots: Bool = true
    public var dontNotifyScreenshotsInSecretChats: Bool = false
    public var ignoreCopyRestrictions: Bool = true

    public var disableAds: Bool = true
    public var hideSimilarChannels: Bool = true
    public var showMessageSeconds: Bool = false
    public var addCommaAfterMention: Bool = false
    public var hideKeyboardOnScroll: Bool = false
    public var replaceEditedWithIcon: Bool = false
    public var showForwardsCount: Bool = false
    public var hideShareButton: Bool = false
    public var showMessageDetails: Bool = false
    public var deletedAppearance = AyuDeletedAppearance()
    public var savePrivateReadDates = false
    public var showLastIncomingDate = false
    public var translucentDeletedMessages: Bool {
        get { self.deletedAppearance.translucent }
        set { self.deletedAppearance.translucent = newValue }
    }
    public var improveLinkPreviews: Bool = true
    // The old key defaults to true, so using a mirror needs its own opt-in.
    public var usePublicPostPreviewMirrors: Bool = false
    public var hideMessagesFromBlockedUsers: Bool = false

    public var localPremium: Bool = false
    public var ayuDeviceTranslationAvailable: Bool {
        if #available(iOS 18.0, macCatalyst 26.0, *) {
            return self.localPremium
        }
        return false
    }
    public var localProfileCoverColor: Int32? = nil
    public var newsCategories: [String: [Int64]]? = nil
    public var localStatusEmojiId: Int64? = nil
    public internal(set) var localStatusExpiresAt: Int32? = nil
    // A picker shortcut follows Local Premium. The profile editor is independent.
    var pickerStatus: AyuPickerStatus? = nil
    public var localCoverEmojiId: Int64? = nil
    public internal(set) var localReplyEmojiId: Int64? = nil
    // An explicit reset in 13.5 must suppress the 4033 fallback.
    var statusEmojiReset = false
    var coverEmojiReset = false
    var replyEmojiReset = false
    var coverColorReset = false
    public var localProfileNameColor: AyuOwnProfileNameColorOverride? = nil
    public var ayuAllChatsPosition: Int? = nil
    public var hideFolderUnreadBadges: Bool = false
    public var localFolderLabels: [Int32: AyuLocalFolderLabel] = [:]
    public var keepLocalRecentStickers: Bool = false
    public var hideGreetingStickers: Bool = false
    var ayuLocalProfile: AyuLocalProfile? = nil
    var ayuLocalSavedTags: AyuLocalSavedTags? = nil

    public var ghostMode: Bool = false
    public var ghostShowIndicator: Bool = true
    public var ghostDontReadMessages: Bool = true
    public var ghostDontReadMedia: Bool = true
    public var ghostDontCountViews: Bool = true
    public var ghostDontReadStories: Bool = true
    public var ghostDontSendTyping: Bool = true
    public var ghostDontSendOnline: Bool = true
    public var ghostOfflineAfterSend: Bool = true
    public var ghostReadOnInteract: Bool = false
    public var ghostSilentAlways: Bool = false
    public var ghostSilentInGhost: Bool = false
    public var ghostWarnBeforeStory: Bool = false
    public var ghostChatExceptions: Set<EnginePeer.Id> = []
    private var ghostReadExceptionsOverride: Set<EnginePeer.Id>?
    private var ghostTypingExceptionsOverride: Set<EnginePeer.Id>?
    // The regular fields always hold the effective values read in Postbox transactions.
    private var individualGhostOptions: [AyuGhostSwitch]?

    public var usesSharedGhostSettings: Bool {
        return self.individualGhostOptions != nil
    }

    public var ghostReadExceptions: Set<EnginePeer.Id> {
        get { return self.ghostReadExceptionsOverride ?? self.ghostChatExceptions }
        set { self.ghostReadExceptionsOverride = newValue }
    }

    public var ghostTypingExceptions: Set<EnginePeer.Id> {
        get { return self.ghostTypingExceptionsOverride ?? self.ghostChatExceptions }
        set { self.ghostTypingExceptionsOverride = newValue }
    }

    // Keep the 4033 choices intact. A lock freezes the current choice across
    // master changes, including when that choice is off. Pins only add shortcuts.
    private static let ghostLocks: [(option: WritableKeyPath<AyuSettings, Bool>, lock: WritableKeyPath<AyuSettings, Bool>)] = [
        (\.ghostDontReadMessages, \.ghostLockRead),
        (\.ghostDontReadStories, \.ghostLockStories),
        (\.ghostDontSendOnline, \.ghostLockOnline),
        (\.ghostDontSendTyping, \.ghostLockTyping),
        (\.ghostOfflineAfterSend, \.ghostLockOffline)
    ]

    public func isGhostOptionLocked(_ key: WritableKeyPath<AyuSettings, Bool>) -> Bool {
        guard let pair = Self.ghostLocks.first(where: { $0.option == key }) else { return false }
        return self[keyPath: pair.lock]
    }

    /// Check the current profile inside the update transaction. A menu left open
    /// on another account may predate a lock or a change to the master switch.
    public mutating func setGhostOption(_ key: WritableKeyPath<AyuSettings, Bool>, to value: Bool) {
        guard Self.isGhostOption(key) else { return }
        if let pair = Self.ghostLocks.first(where: { $0.option == key || $0.lock == key }) {
            if pair.option == key {
                guard self.ghostMode, !self[keyPath: pair.lock] else { return }
            } else if value && !self.ghostMode {
                // A stored preference may be on even when its effect is off.
                // Never activate it just by locking it while the master is off.
                return
            }
        }
        self[keyPath: key] = value
    }

    public var ghostSuppressesMessageReadReports: Bool {
        return (self.ghostMode || self.ghostLockRead) && self.ghostDontReadMessages
    }

    public var ghostSuppressesStoryViewReports: Bool {
        return (self.ghostMode || self.ghostLockStories) && self.ghostDontReadStories
    }

    public var ghostSuppressesOnline: Bool {
        return (self.ghostMode || self.ghostLockOnline) && self.ghostDontSendOnline
    }

    /// Only the switches are portable. Read and typing exceptions refer to this account's chats.
    public mutating func applyGhostOptions(from source: AyuSettings) {
        for (_, key) in Self.ghostKeys {
            self[keyPath: key] = source[keyPath: key]
        }
    }

    // Only these switches travel between accounts. Keys also identify older profiles
    // when a later version adds a switch. Peer ids never enter the shared store.
    private static let ghostKeys: [(String, WritableKeyPath<AyuSettings, Bool>)] = [
        ("ghostMode", \.ghostMode),
        ("ghostShowIndicator", \.ghostShowIndicator),
        ("ghostDontReadMessages", \.ghostDontReadMessages),
        ("ghostDontReadMedia", \.ghostDontReadMedia),
        ("ghostDontCountViews", \.ghostDontCountViews),
        ("ghostDontReadStories", \.ghostDontReadStories),
        ("ghostDontSendTyping", \.ghostDontSendTyping),
        ("ghostDontSendOnline", \.ghostDontSendOnline),
        ("ghostOfflineAfterSend", \.ghostOfflineAfterSend),
        ("ghostReadOnInteract", \.ghostReadOnInteract),
        ("ghostSilentAlways", \.ghostSilentAlways),
        ("ghostSilentInGhost", \.ghostSilentInGhost),
        ("ghostWarnBeforeStory", \.ghostWarnBeforeStory),
        ("ghostHidePlayback", \.ghostHidePlayback),
        ("ghostSchedule", \.ghostSchedule),
        ("ghostPinRead", \.ghostPinRead),
        ("ghostPinTyping", \.ghostPinTyping),
        ("ghostPinOnline", \.ghostPinOnline),
        ("ghostPinStories", \.ghostPinStories),
        ("ghostLockRead", \.ghostLockRead),
        ("ghostLockStories", \.ghostLockStories),
        ("ghostLockOnline", \.ghostLockOnline),
        ("ghostLockTyping", \.ghostLockTyping),
        ("ghostLockOffline", \.ghostLockOffline)
    ]

    public static func isGhostOption(_ key: WritableKeyPath<AyuSettings, Bool>) -> Bool {
        return Self.ghostKeys.contains(where: { $0.1 == key })
    }

    var ghostOptions: [AyuGhostSwitch] {
        get {
            return Self.ghostKeys.map { AyuGhostSwitch(name: $0.0, value: self[keyPath: $0.1]) }
        }
        set {
            let options = Dictionary(newValue.map { ($0.name, $0.value) }, uniquingKeysWith: { _, new in new })
            for (name, key) in Self.ghostKeys {
                self[keyPath: key] = options[name] ?? Self.default[keyPath: key]
            }
        }
    }

    mutating func selectGhostOptions(_ shared: [AyuGhostSwitch]?) {
        if let shared {
            if self.individualGhostOptions == nil {
                self.individualGhostOptions = self.ghostOptions
            }
            self.ghostOptions = shared
        } else if let individual = self.individualGhostOptions {
            self.ghostOptions = individual
            self.individualGhostOptions = nil
        }
    }

    public func ghostSuppressesAutomaticChatReadReports(in peerId: EnginePeer.Id) -> Bool {
        return self.ghostSuppressesMessageReadReports && !self.ghostReadExceptions.contains(peerId)
    }

    public func ghostSuppressesPlayback(in peerId: EnginePeer.Id) -> Bool {
        return self.ghostMode && self.ghostHidePlayback && !self.ghostReadExceptions.contains(peerId)
    }

    public func ghostSuppressesTyping(in peerId: EnginePeer.Id) -> Bool {
        return (self.ghostMode || self.ghostLockTyping) && self.ghostDontSendTyping && !self.ghostTypingExceptions.contains(peerId)
    }

    public var ghostSuppressesChannelViewReports: Bool {
        return self.ghostMode && self.ghostDontCountViews
    }

    public var ghostReturnsOfflineAfterSend: Bool {
        return self.ghostSuppressesOnline && (self.ghostMode || self.ghostLockOffline) && self.ghostOfflineAfterSend
    }

    public func ayuSendsSilentlyByDefault(in peerId: EnginePeer.Id) -> Bool {
        return self.ghostSilentAlways || (self.ghostMode && self.ghostSilentInGhost && !self.ghostReadExceptions.contains(peerId) && !self.ghostTypingExceptions.contains(peerId))
    }

    public var ghostSuppressesAutomaticLiveLocationViewReports: Bool {
        return self.ghostMode && self.ghostDontReadMedia
    }

    public init() {
    }

    // Postbox cannot enumerate keyed dictionaries or encode mixed arrays.
    private struct NewsCategory: Codable {
        let name: String
        let channelIds: [Int64]
    }

    private struct FolderLabel: Codable {
        let id: Int32
        let label: AyuLocalFolderLabel
    }

    private enum CodingKeys: String, CodingKey {
        case saveDeletedMessages
        case saveDeletedInPrivateChats
        case saveDeletedInGroups
        case saveDeletedInChannels
        case saveDeletedFromBots
        case saveDeletedMedia
        case archiveMediaInPrivateChats
        case archiveMediaInPrivateGroups
        case archiveMediaInPublicGroups
        case archiveMediaInPrivateChannels
        case archiveMediaInPublicChannels
        case archiveMediaLimitMB
        case archiveDownloadWiFiMB
        case archiveDownloadCellularMB
        case saveDeletedTextArchive
        case showDeletedInChat
        case saveDeletedPhotoPreviews
        case saveDeletedPhotos
        case disableNextChannelSwipe
        case hideStoryHeader
        case showFolderIcons
        case compactFolderTitles
        case hideMutedFolderBadges
        case disableFolderSwipes
        case disableStorySwipe
        case disableTabSwipes
        case dynamicPlayerBackground
        case ghostHidePlayback
        case ghostSchedule
        case ghostPinRead
        case ghostPinTyping
        case ghostPinOnline
        case ghostPinStories
        case ghostLockRead
        case ghostLockStories
        case ghostLockOnline
        case ghostLockTyping
        case ghostLockOffline
        case archiveSearchInChats
        case saveDeletedFiles
        case saveEditVideos
        case saveEditPhotos
        case deletedTextArchiveExcludedPeers
        case archiveOnlySelected
        case archiveIncludedPeers
        case archiveExcludedTypes
        case archiveIncludedTypes
        case saveEditHistory
        case keepSelfDestructingMedia
        case mediaControlsEnabled
        case allowScreenCapture
        case dontNotifyScreenshots
        case dontNotifyScreenshotsInSecretChats
        case ignoreCopyRestrictions
        case disableAds
        case hideSimilarChannels
        case showMessageSeconds
        case addCommaAfterMention
        case hideKeyboardOnScroll
        case replaceEditedWithIcon
        case showForwardsCount
        case hideShareButton
        case showMessageDetails
        case deletedMark, deletedMarkTint, translucentDeletedMessages
        case savePrivateReadDates, showLastIncomingDate
        case improveLinkPreviews
        case usePublicPostPreviewMirrors
        case hideMessagesFromBlockedUsers
        case localPremium
        case localProfileCoverColor
        case newsCategories
        case localStatusEmojiId
        case localStatusExpiresAt
        case pickerStatus
        case localCoverEmojiId
        case localReplyEmojiId
        case statusEmojiReset
        case coverEmojiReset
        case replyEmojiReset
        case coverColorReset
        case localProfileNameColor
        case ayuAllChatsPosition
        case hideFolderUnreadBadges
        case localFolderLabels
        case keepLocalRecentStickers
        case hideGreetingStickers
        case ayuLocalProfile
        case ayuLocalSavedTags
        case ghostMode
        case ghostShowIndicator
        case ghostDontReadMessages
        case ghostDontReadMedia
        case ghostDontCountViews
        case ghostDontReadStories
        case ghostDontSendTyping
        case ghostDontSendOnline
        case ghostOfflineAfterSend
        case ghostReadOnInteract
        case ghostSilentAlways
        case ghostSilentInGhost
        case ghostWarnBeforeStory
        case ghostChatExceptions
        case ghostReadExceptions
        case ghostTypingExceptions
        case individualGhostOptions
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
        self.archiveMediaInPrivateChats = try container.decodeIfPresent(Bool.self, forKey: .archiveMediaInPrivateChats) ?? defaults.archiveMediaInPrivateChats
        self.archiveMediaInPrivateGroups = try container.decodeIfPresent(Bool.self, forKey: .archiveMediaInPrivateGroups) ?? defaults.archiveMediaInPrivateGroups
        self.archiveMediaInPublicGroups = try container.decodeIfPresent(Bool.self, forKey: .archiveMediaInPublicGroups) ?? defaults.archiveMediaInPublicGroups
        self.archiveMediaInPrivateChannels = try container.decodeIfPresent(Bool.self, forKey: .archiveMediaInPrivateChannels) ?? defaults.archiveMediaInPrivateChannels
        self.archiveMediaInPublicChannels = try container.decodeIfPresent(Bool.self, forKey: .archiveMediaInPublicChannels) ?? defaults.archiveMediaInPublicChannels
        if let limit = try container.decodeIfPresent(Int32.self, forKey: .archiveMediaLimitMB), Self.archiveMediaLimitsMB.contains(limit) {
            self.archiveMediaLimitMB = limit
        }
        if let limit = try container.decodeIfPresent(Int32.self, forKey: .archiveDownloadWiFiMB), Self.archiveDownloadLimitsMB.contains(limit) {
            self.archiveDownloadWiFiMB = limit
        }
        if let limit = try container.decodeIfPresent(Int32.self, forKey: .archiveDownloadCellularMB), Self.archiveDownloadLimitsMB.contains(limit) {
            self.archiveDownloadCellularMB = limit
        }
        self.saveDeletedTextArchive = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedTextArchive) ?? defaults.saveDeletedTextArchive
        self.showDeletedInChat = try container.decodeIfPresent(Bool.self, forKey: .showDeletedInChat) ?? defaults.showDeletedInChat
        self.saveDeletedPhotoPreviews = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedPhotoPreviews) ?? defaults.saveDeletedPhotoPreviews
        self.saveDeletedPhotos = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedPhotos) ?? defaults.saveDeletedPhotos
        self.disableNextChannelSwipe = try container.decodeIfPresent(Bool.self, forKey: .disableNextChannelSwipe) ?? defaults.disableNextChannelSwipe
        self.hideStoryHeader = try container.decodeIfPresent(Bool.self, forKey: .hideStoryHeader) ?? defaults.hideStoryHeader
        self.showFolderIcons = try container.decodeIfPresent(Bool.self, forKey: .showFolderIcons) ?? defaults.showFolderIcons
        self.compactFolderTitles = try container.decodeIfPresent(Bool.self, forKey: .compactFolderTitles) ?? defaults.compactFolderTitles
        self.hideMutedFolderBadges = try container.decodeIfPresent(Bool.self, forKey: .hideMutedFolderBadges) ?? defaults.hideMutedFolderBadges
        self.disableFolderSwipes = try container.decodeIfPresent(Bool.self, forKey: .disableFolderSwipes) ?? defaults.disableFolderSwipes
        self.disableStorySwipe = try container.decodeIfPresent(Bool.self, forKey: .disableStorySwipe) ?? defaults.disableStorySwipe
        self.disableTabSwipes = try container.decodeIfPresent(Bool.self, forKey: .disableTabSwipes) ?? defaults.disableTabSwipes
        self.dynamicPlayerBackground = try container.decodeIfPresent(Bool.self, forKey: .dynamicPlayerBackground) ?? defaults.dynamicPlayerBackground
        self.ghostSchedule = try container.decodeIfPresent(Bool.self, forKey: .ghostSchedule) ?? defaults.ghostSchedule
        self.ghostPinRead = try container.decodeIfPresent(Bool.self, forKey: .ghostPinRead) ?? defaults.ghostPinRead
        self.ghostPinTyping = try container.decodeIfPresent(Bool.self, forKey: .ghostPinTyping) ?? defaults.ghostPinTyping
        self.ghostPinOnline = try container.decodeIfPresent(Bool.self, forKey: .ghostPinOnline) ?? defaults.ghostPinOnline
        self.ghostPinStories = try container.decodeIfPresent(Bool.self, forKey: .ghostPinStories) ?? defaults.ghostPinStories
        self.ghostLockRead = try container.decodeIfPresent(Bool.self, forKey: .ghostLockRead) ?? defaults.ghostLockRead
        self.ghostLockStories = try container.decodeIfPresent(Bool.self, forKey: .ghostLockStories) ?? defaults.ghostLockStories
        self.ghostLockOnline = try container.decodeIfPresent(Bool.self, forKey: .ghostLockOnline) ?? defaults.ghostLockOnline
        self.ghostLockTyping = try container.decodeIfPresent(Bool.self, forKey: .ghostLockTyping) ?? defaults.ghostLockTyping
        self.ghostLockOffline = try container.decodeIfPresent(Bool.self, forKey: .ghostLockOffline) ?? defaults.ghostLockOffline
        self.archiveSearchInChats = try container.decodeIfPresent(Bool.self, forKey: .archiveSearchInChats) ?? defaults.archiveSearchInChats
        self.saveDeletedFiles = try container.decodeIfPresent(Bool.self, forKey: .saveDeletedFiles) ?? defaults.saveDeletedFiles
        self.saveEditVideos = try container.decodeIfPresent(Bool.self, forKey: .saveEditVideos) ?? defaults.saveEditVideos
        self.saveEditPhotos = try container.decodeIfPresent(Bool.self, forKey: .saveEditPhotos) ?? defaults.saveEditPhotos
        self.archiveSelection.excludedPeers = Set(try container.decodeIfPresent([EnginePeer.Id].self, forKey: .deletedTextArchiveExcludedPeers) ?? [])
        self.archiveSelection.onlySelected = try container.decodeIfPresent(Bool.self, forKey: .archiveOnlySelected) ?? false
        self.archiveSelection.includedPeers = Set(try container.decodeIfPresent([EnginePeer.Id].self, forKey: .archiveIncludedPeers) ?? [])
        self.archiveSelection.excludedTypes = AyuArchiveChatTypes(rawValue: try container.decodeIfPresent(Int32.self, forKey: .archiveExcludedTypes) ?? 0)
        self.archiveSelection.includedTypes = AyuArchiveChatTypes(rawValue: try container.decodeIfPresent(Int32.self, forKey: .archiveIncludedTypes) ?? 0)
        self.saveEditHistory = try container.decodeIfPresent(Bool.self, forKey: .saveEditHistory) ?? defaults.saveEditHistory
        self.keepSelfDestructingMedia = try container.decodeIfPresent(Bool.self, forKey: .keepSelfDestructingMedia) ?? defaults.keepSelfDestructingMedia
        self.mediaControlsEnabled = try container.decodeIfPresent(Bool.self, forKey: .mediaControlsEnabled) ?? defaults.mediaControlsEnabled
        self.allowScreenCapture = try container.decodeIfPresent(Bool.self, forKey: .allowScreenCapture) ?? defaults.allowScreenCapture
        self.dontNotifyScreenshots = try container.decodeIfPresent(Bool.self, forKey: .dontNotifyScreenshots) ?? defaults.dontNotifyScreenshots
        self.dontNotifyScreenshotsInSecretChats = try container.decodeIfPresent(Bool.self, forKey: .dontNotifyScreenshotsInSecretChats) ?? defaults.dontNotifyScreenshotsInSecretChats
        self.ignoreCopyRestrictions = try container.decodeIfPresent(Bool.self, forKey: .ignoreCopyRestrictions) ?? defaults.ignoreCopyRestrictions
        self.disableAds = try container.decodeIfPresent(Bool.self, forKey: .disableAds) ?? defaults.disableAds
        self.hideSimilarChannels = try container.decodeIfPresent(Bool.self, forKey: .hideSimilarChannels) ?? defaults.hideSimilarChannels
        self.showMessageSeconds = try container.decodeIfPresent(Bool.self, forKey: .showMessageSeconds) ?? defaults.showMessageSeconds
        self.addCommaAfterMention = try container.decodeIfPresent(Bool.self, forKey: .addCommaAfterMention) ?? defaults.addCommaAfterMention
        self.hideKeyboardOnScroll = try container.decodeIfPresent(Bool.self, forKey: .hideKeyboardOnScroll) ?? defaults.hideKeyboardOnScroll
        self.replaceEditedWithIcon = try container.decodeIfPresent(Bool.self, forKey: .replaceEditedWithIcon) ?? defaults.replaceEditedWithIcon
        self.showForwardsCount = try container.decodeIfPresent(Bool.self, forKey: .showForwardsCount) ?? defaults.showForwardsCount
        self.hideShareButton = try container.decodeIfPresent(Bool.self, forKey: .hideShareButton) ?? defaults.hideShareButton
        self.showMessageDetails = try container.decodeIfPresent(Bool.self, forKey: .showMessageDetails) ?? defaults.showMessageDetails
        self.deletedAppearance.mark = AyuDeletedAppearance.Mark(rawValue: try container.decodeIfPresent(Int32.self, forKey: .deletedMark) ?? 0) ?? .legacy
        self.deletedAppearance.tint = AyuDeletedAppearance.Tint(rawValue: try container.decodeIfPresent(Int32.self, forKey: .deletedMarkTint) ?? 0) ?? .theme
        self.deletedAppearance.translucent = try container.decodeIfPresent(Bool.self, forKey: .translucentDeletedMessages) ?? false
        self.savePrivateReadDates = try container.decodeIfPresent(Bool.self, forKey: .savePrivateReadDates) ?? false
        self.showLastIncomingDate = try container.decodeIfPresent(Bool.self, forKey: .showLastIncomingDate) ?? false
        self.improveLinkPreviews = try container.decodeIfPresent(Bool.self, forKey: .improveLinkPreviews) ?? defaults.improveLinkPreviews
        self.usePublicPostPreviewMirrors = try container.decodeIfPresent(Bool.self, forKey: .usePublicPostPreviewMirrors) ?? defaults.usePublicPostPreviewMirrors
        self.hideMessagesFromBlockedUsers = try container.decodeIfPresent(Bool.self, forKey: .hideMessagesFromBlockedUsers) ?? defaults.hideMessagesFromBlockedUsers
        self.localPremium = try container.decodeIfPresent(Bool.self, forKey: .localPremium) ?? defaults.localPremium
        self.localProfileCoverColor = try container.decodeIfPresent(Int32.self, forKey: .localProfileCoverColor)
        self.newsCategories = try container.decodeIfPresent([NewsCategory].self, forKey: .newsCategories).map { categories in
            Dictionary(categories.map { ($0.name, $0.channelIds) }, uniquingKeysWith: { _, new in new })
        }
        self.localStatusEmojiId = try container.decodeIfPresent(Int64.self, forKey: .localStatusEmojiId)
        self.localStatusExpiresAt = try container.decodeIfPresent(Int32.self, forKey: .localStatusExpiresAt)
        self.pickerStatus = try container.decodeIfPresent(AyuPickerStatus.self, forKey: .pickerStatus)
        self.localCoverEmojiId = try container.decodeIfPresent(Int64.self, forKey: .localCoverEmojiId)
        self.localReplyEmojiId = try container.decodeIfPresent(Int64.self, forKey: .localReplyEmojiId)
        self.statusEmojiReset = try container.decodeIfPresent(Bool.self, forKey: .statusEmojiReset) ?? false
        self.coverEmojiReset = try container.decodeIfPresent(Bool.self, forKey: .coverEmojiReset) ?? false
        self.replyEmojiReset = try container.decodeIfPresent(Bool.self, forKey: .replyEmojiReset) ?? false
        self.coverColorReset = try container.decodeIfPresent(Bool.self, forKey: .coverColorReset) ?? false
        if let nameColor = try container.decodeIfPresent(Int32.self, forKey: .localProfileNameColor) {
            self.localProfileNameColor = nameColor == -1 ? .telegram : .palette(nameColor)
        }
        if let position = try container.decodeIfPresent(Int32.self, forKey: .ayuAllChatsPosition) {
            self.ayuAllChatsPosition = position == Int32.max ? Int.max : Int(position)
        }
        self.hideFolderUnreadBadges = try container.decodeIfPresent(Bool.self, forKey: .hideFolderUnreadBadges) ?? defaults.hideFolderUnreadBadges
        let labels = try container.decodeIfPresent([FolderLabel].self, forKey: .localFolderLabels) ?? []
        self.localFolderLabels = Dictionary(labels.map { ($0.id, $0.label) }, uniquingKeysWith: { _, new in new })
        self.keepLocalRecentStickers = try container.decodeIfPresent(Bool.self, forKey: .keepLocalRecentStickers) ?? defaults.keepLocalRecentStickers
        self.hideGreetingStickers = try container.decodeIfPresent(Bool.self, forKey: .hideGreetingStickers) ?? defaults.hideGreetingStickers
        self.ayuLocalProfile = try container.decodeIfPresent(AyuLocalProfile.self, forKey: .ayuLocalProfile)
        self.ayuLocalSavedTags = try container.decodeIfPresent(AyuLocalSavedTags.self, forKey: .ayuLocalSavedTags)
        self.ghostMode = try container.decodeIfPresent(Bool.self, forKey: .ghostMode) ?? defaults.ghostMode
        self.ghostShowIndicator = try container.decodeIfPresent(Bool.self, forKey: .ghostShowIndicator) ?? defaults.ghostShowIndicator
        self.ghostDontReadMessages = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadMessages) ?? defaults.ghostDontReadMessages
        // 4033 used one switch for live locations and playback. Only inherit a
        // stored value, so a fresh install still gets the new playback default.
        let media = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadMedia)
        self.ghostDontReadMedia = media ?? defaults.ghostDontReadMedia
        self.ghostHidePlayback = try container.decodeIfPresent(Bool.self, forKey: .ghostHidePlayback) ?? media ?? defaults.ghostHidePlayback
        self.ghostDontCountViews = try container.decodeIfPresent(Bool.self, forKey: .ghostDontCountViews) ?? defaults.ghostDontCountViews
        self.ghostDontReadStories = try container.decodeIfPresent(Bool.self, forKey: .ghostDontReadStories) ?? defaults.ghostDontReadStories
        self.ghostDontSendTyping = try container.decodeIfPresent(Bool.self, forKey: .ghostDontSendTyping) ?? defaults.ghostDontSendTyping
        self.ghostDontSendOnline = try container.decodeIfPresent(Bool.self, forKey: .ghostDontSendOnline) ?? defaults.ghostDontSendOnline
        self.ghostOfflineAfterSend = try container.decodeIfPresent(Bool.self, forKey: .ghostOfflineAfterSend) ?? defaults.ghostOfflineAfterSend
        self.ghostReadOnInteract = try container.decodeIfPresent(Bool.self, forKey: .ghostReadOnInteract) ?? defaults.ghostReadOnInteract
        self.ghostSilentAlways = try container.decodeIfPresent(Bool.self, forKey: .ghostSilentAlways) ?? defaults.ghostSilentAlways
        self.ghostSilentInGhost = try container.decodeIfPresent(Bool.self, forKey: .ghostSilentInGhost) ?? defaults.ghostSilentInGhost
        self.ghostWarnBeforeStory = try container.decodeIfPresent(Bool.self, forKey: .ghostWarnBeforeStory) ?? defaults.ghostWarnBeforeStory
        self.ghostChatExceptions = Set(try container.decodeIfPresent([EnginePeer.Id].self, forKey: .ghostChatExceptions) ?? [])
        self.ghostReadExceptionsOverride = try container.decodeIfPresent([Int64].self, forKey: .ghostReadExceptions).map { Set($0.map { EnginePeer.Id($0) }) }
        self.ghostTypingExceptionsOverride = try container.decodeIfPresent([Int64].self, forKey: .ghostTypingExceptions).map { Set($0.map { EnginePeer.Id($0) }) }
        self.individualGhostOptions = try container.decodeIfPresent([AyuGhostSwitch].self, forKey: .individualGhostOptions)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.saveDeletedMessages, forKey: .saveDeletedMessages)
        try container.encode(self.saveDeletedInPrivateChats, forKey: .saveDeletedInPrivateChats)
        try container.encode(self.saveDeletedInGroups, forKey: .saveDeletedInGroups)
        try container.encode(self.saveDeletedInChannels, forKey: .saveDeletedInChannels)
        try container.encode(self.saveDeletedFromBots, forKey: .saveDeletedFromBots)
        try container.encode(self.saveDeletedMedia, forKey: .saveDeletedMedia)
        try container.encode(self.archiveMediaInPrivateChats, forKey: .archiveMediaInPrivateChats)
        try container.encode(self.archiveMediaInPrivateGroups, forKey: .archiveMediaInPrivateGroups)
        try container.encode(self.archiveMediaInPublicGroups, forKey: .archiveMediaInPublicGroups)
        try container.encode(self.archiveMediaInPrivateChannels, forKey: .archiveMediaInPrivateChannels)
        try container.encode(self.archiveMediaInPublicChannels, forKey: .archiveMediaInPublicChannels)
        try container.encode(self.archiveMediaLimitMB, forKey: .archiveMediaLimitMB)
        try container.encode(self.archiveDownloadWiFiMB, forKey: .archiveDownloadWiFiMB)
        try container.encode(self.archiveDownloadCellularMB, forKey: .archiveDownloadCellularMB)
        try container.encode(self.saveDeletedTextArchive, forKey: .saveDeletedTextArchive)
        try container.encode(self.showDeletedInChat, forKey: .showDeletedInChat)
        try container.encode(self.saveDeletedPhotoPreviews, forKey: .saveDeletedPhotoPreviews)
        try container.encode(self.saveDeletedPhotos, forKey: .saveDeletedPhotos)
        try container.encode(self.disableNextChannelSwipe, forKey: .disableNextChannelSwipe)
        try container.encode(self.hideStoryHeader, forKey: .hideStoryHeader)
        try container.encode(self.showFolderIcons, forKey: .showFolderIcons)
        try container.encode(self.compactFolderTitles, forKey: .compactFolderTitles)
        try container.encode(self.hideMutedFolderBadges, forKey: .hideMutedFolderBadges)
        try container.encode(self.disableFolderSwipes, forKey: .disableFolderSwipes)
        try container.encode(self.disableStorySwipe, forKey: .disableStorySwipe)
        try container.encode(self.disableTabSwipes, forKey: .disableTabSwipes)
        try container.encode(self.dynamicPlayerBackground, forKey: .dynamicPlayerBackground)
        try container.encode(self.ghostHidePlayback, forKey: .ghostHidePlayback)
        try container.encode(self.ghostSchedule, forKey: .ghostSchedule)
        try container.encode(self.ghostPinRead, forKey: .ghostPinRead)
        try container.encode(self.ghostPinTyping, forKey: .ghostPinTyping)
        try container.encode(self.ghostPinOnline, forKey: .ghostPinOnline)
        try container.encode(self.ghostPinStories, forKey: .ghostPinStories)
        try container.encode(self.ghostLockRead, forKey: .ghostLockRead)
        try container.encode(self.ghostLockStories, forKey: .ghostLockStories)
        try container.encode(self.ghostLockOnline, forKey: .ghostLockOnline)
        try container.encode(self.ghostLockTyping, forKey: .ghostLockTyping)
        try container.encode(self.ghostLockOffline, forKey: .ghostLockOffline)
        try container.encode(self.archiveSearchInChats, forKey: .archiveSearchInChats)
        try container.encode(self.saveDeletedFiles, forKey: .saveDeletedFiles)
        try container.encode(self.saveEditVideos, forKey: .saveEditVideos)
        try container.encode(self.saveEditPhotos, forKey: .saveEditPhotos)
        if !self.deletedTextArchiveExcludedPeers.isEmpty {
            try container.encode(self.deletedTextArchiveExcludedPeers.sorted(), forKey: .deletedTextArchiveExcludedPeers)
        }
        try container.encode(self.archiveSelection.onlySelected, forKey: .archiveOnlySelected)
        if !self.archiveSelection.includedPeers.isEmpty {
            try container.encode(self.archiveSelection.includedPeers.sorted(), forKey: .archiveIncludedPeers)
        }
        try container.encode(self.archiveSelection.excludedTypes.rawValue, forKey: .archiveExcludedTypes)
        try container.encode(self.archiveSelection.includedTypes.rawValue, forKey: .archiveIncludedTypes)
        try container.encode(self.saveEditHistory, forKey: .saveEditHistory)
        try container.encode(self.keepSelfDestructingMedia, forKey: .keepSelfDestructingMedia)
        try container.encode(self.mediaControlsEnabled, forKey: .mediaControlsEnabled)
        try container.encode(self.allowScreenCapture, forKey: .allowScreenCapture)
        try container.encode(self.dontNotifyScreenshots, forKey: .dontNotifyScreenshots)
        try container.encode(self.dontNotifyScreenshotsInSecretChats, forKey: .dontNotifyScreenshotsInSecretChats)
        try container.encode(self.ignoreCopyRestrictions, forKey: .ignoreCopyRestrictions)
        try container.encode(self.disableAds, forKey: .disableAds)
        try container.encode(self.hideSimilarChannels, forKey: .hideSimilarChannels)
        try container.encode(self.showMessageSeconds, forKey: .showMessageSeconds)
        try container.encode(self.addCommaAfterMention, forKey: .addCommaAfterMention)
        try container.encode(self.hideKeyboardOnScroll, forKey: .hideKeyboardOnScroll)
        try container.encode(self.replaceEditedWithIcon, forKey: .replaceEditedWithIcon)
        try container.encode(self.showForwardsCount, forKey: .showForwardsCount)
        try container.encode(self.hideShareButton, forKey: .hideShareButton)
        try container.encode(self.showMessageDetails, forKey: .showMessageDetails)
        try container.encode(self.deletedAppearance.mark.rawValue, forKey: .deletedMark)
        try container.encode(self.deletedAppearance.tint.rawValue, forKey: .deletedMarkTint)
        try container.encode(self.deletedAppearance.translucent, forKey: .translucentDeletedMessages)
        try container.encode(self.savePrivateReadDates, forKey: .savePrivateReadDates)
        try container.encode(self.showLastIncomingDate, forKey: .showLastIncomingDate)
        try container.encode(self.improveLinkPreviews, forKey: .improveLinkPreviews)
        try container.encode(self.usePublicPostPreviewMirrors, forKey: .usePublicPostPreviewMirrors)
        try container.encode(self.hideMessagesFromBlockedUsers, forKey: .hideMessagesFromBlockedUsers)
        try container.encode(self.localPremium, forKey: .localPremium)
        try container.encodeIfPresent(self.localProfileCoverColor, forKey: .localProfileCoverColor)
        if let categories = self.newsCategories {
            let records = categories.map { NewsCategory(name: $0.key, channelIds: $0.value) }.sorted { $0.name < $1.name }
            try container.encode(records, forKey: .newsCategories)
        }
        try container.encodeIfPresent(self.localStatusEmojiId, forKey: .localStatusEmojiId)
        try container.encodeIfPresent(self.localStatusExpiresAt, forKey: .localStatusExpiresAt)
        try container.encodeIfPresent(self.pickerStatus, forKey: .pickerStatus)
        try container.encodeIfPresent(self.localCoverEmojiId, forKey: .localCoverEmojiId)
        try container.encodeIfPresent(self.localReplyEmojiId, forKey: .localReplyEmojiId)
        try container.encode(self.statusEmojiReset, forKey: .statusEmojiReset)
        try container.encode(self.coverEmojiReset, forKey: .coverEmojiReset)
        try container.encode(self.replyEmojiReset, forKey: .replyEmojiReset)
        try container.encode(self.coverColorReset, forKey: .coverColorReset)
        switch self.localProfileNameColor {
        case .telegram?: try container.encode(Int32(-1), forKey: .localProfileNameColor)
        case let .palette(value)?: try container.encode(value, forKey: .localProfileNameColor)
        case nil: break
        }
        try container.encodeIfPresent(self.ayuAllChatsPosition.map { Int32(clamping: $0) }, forKey: .ayuAllChatsPosition)
        try container.encode(self.hideFolderUnreadBadges, forKey: .hideFolderUnreadBadges)
        if !self.localFolderLabels.isEmpty {
            let labels = self.localFolderLabels.map { FolderLabel(id: $0.key, label: $0.value) }.sorted { $0.id < $1.id }
            try container.encode(labels, forKey: .localFolderLabels)
        }
        try container.encode(self.keepLocalRecentStickers, forKey: .keepLocalRecentStickers)
        try container.encode(self.hideGreetingStickers, forKey: .hideGreetingStickers)
        try container.encodeIfPresent(self.ayuLocalProfile, forKey: .ayuLocalProfile)
        try container.encodeIfPresent(self.ayuLocalSavedTags, forKey: .ayuLocalSavedTags)
        try container.encode(self.ghostMode, forKey: .ghostMode)
        try container.encode(self.ghostShowIndicator, forKey: .ghostShowIndicator)
        try container.encode(self.ghostDontReadMessages, forKey: .ghostDontReadMessages)
        try container.encode(self.ghostDontReadMedia, forKey: .ghostDontReadMedia)
        try container.encode(self.ghostDontCountViews, forKey: .ghostDontCountViews)
        try container.encode(self.ghostDontReadStories, forKey: .ghostDontReadStories)
        try container.encode(self.ghostDontSendTyping, forKey: .ghostDontSendTyping)
        try container.encode(self.ghostDontSendOnline, forKey: .ghostDontSendOnline)
        try container.encode(self.ghostOfflineAfterSend, forKey: .ghostOfflineAfterSend)
        try container.encode(self.ghostReadOnInteract, forKey: .ghostReadOnInteract)
        try container.encode(self.ghostSilentAlways, forKey: .ghostSilentAlways)
        try container.encode(self.ghostSilentInGhost, forKey: .ghostSilentInGhost)
        try container.encode(self.ghostWarnBeforeStory, forKey: .ghostWarnBeforeStory)
        if !self.ghostChatExceptions.isEmpty {
            try container.encode(self.ghostChatExceptions.sorted(), forKey: .ghostChatExceptions)
        }
        try container.encodeIfPresent(self.ghostReadExceptionsOverride?.sorted().map { $0.toInt64() }, forKey: .ghostReadExceptions)
        try container.encodeIfPresent(self.ghostTypingExceptionsOverride?.sorted().map { $0.toInt64() }, forKey: .ghostTypingExceptions)
        try container.encodeIfPresent(self.individualGhostOptions, forKey: .individualGhostOptions)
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

// 4033 used [Int32: Entry]. Non-empty dictionaries of alternating scalars
// and objects cannot be re-encoded by Postbox's homogeneous array writer.
extension AyuLocalSavedTags {
    private struct Record: Codable {
        let id: Int32
        let entry: Entry
    }

    private enum CodingKeys: String, CodingKey {
        case peerId, messages, records, titles, serverTags
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.peerId = try container.decode(Int64.self, forKey: .peerId)
        if let records = try container.decodeIfPresent([Record].self, forKey: .records) {
            self.messages = Dictionary(records.map { ($0.id, $0.entry) }, uniquingKeysWith: { _, last in last })
        } else {
            self.messages = try container.decodeIfPresent([Int32: Entry].self, forKey: .messages) ?? [:]
        }
        self.titles = try container.decodeIfPresent([SavedMessageTags.Tag].self, forKey: .titles) ?? []
        self.serverTags = try container.decodeIfPresent(SavedMessageTags.self, forKey: .serverTags)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.peerId, forKey: .peerId)
        let records = self.messages.map { Record(id: $0.key, entry: $0.value) }.sorted { $0.id < $1.id }
        try container.encode(records, forKey: .records)
        try container.encode(self.titles, forKey: .titles)
        try container.encodeIfPresent(self.serverTags, forKey: .serverTags)
    }
}

public extension TelegramEngine {
    func ayuPreferHighQualityStories(enabled: Signal<Bool, NoError>) -> Signal<Bool, NoError> {
        let quality = self.data.subscribe(
            TelegramEngine.EngineData.Item.Peer.Peer(id: self.account.peerId),
            TelegramEngine.EngineData.Item.Configuration.Ayu()
        )
        |> map { peer, settings in peer?.isPremium == true || settings.localPremium }
        |> distinctUntilChanged
        return combineLatest(enabled |> distinctUntilChanged, quality)
        |> map { enabled, available in enabled && available }
        |> distinctUntilChanged
    }

    func ayuChatListStories(isHidden: Bool) -> Signal<EngineStorySubscriptions, NoError> {
        return self.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
        |> map { $0.hideStoryHeader }
        |> distinctUntilChanged
        |> mapToSignal { hidden -> Signal<EngineStorySubscriptions, NoError> in
            if hidden {
                return .single(EngineStorySubscriptions(accountItem: nil, items: [], hasMoreToken: nil))
            }
            return self.messages.storySubscriptions(isHidden: isHidden)
        }
    }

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
