import Foundation
import Postbox
import SwiftSignalKit

public struct AyuFolderOptions: Equatable {
    public let disableFolderSwipes: Bool
    public let disableTabSwipes: Bool
    public let disableStorySwipe: Bool
    public let hideMutedBadges: Bool
    private let compact: Bool
    private let icons: Bool

    public init(_ settings: AyuSettings = .default) {
        self.disableFolderSwipes = settings.disableFolderSwipes
        self.disableTabSwipes = settings.disableTabSwipes
        self.disableStorySwipe = settings.disableStorySwipe
        self.hideMutedBadges = settings.hideMutedFolderBadges
        self.compact = settings.compactFolderTitles
        self.icons = settings.showFolderIcons
    }

    public func title(_ title: ChatFolderTitle, emoticon: String?) -> ChatFolderTitle {
        let icon = self.icons ? (emoticon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : ""
        if self.compact && !icon.isEmpty {
            return ChatFolderTitle(text: icon, entities: [], enableAnimations: false)
        }
        let prefix = icon.isEmpty || title.text.hasPrefix(icon) ? "" : icon + " "
        let shortened = self.compact && title.text.count > 3
        guard shortened || !prefix.isEmpty else { return title }
        let text = shortened ? String(title.text.prefix(3)) : title.text
        let shift = prefix.utf16.count
        let entities = title.entities.compactMap { entity -> MessageTextEntity? in
            guard entity.range.lowerBound >= 0, entity.range.upperBound <= text.utf16.count else { return nil }
            return MessageTextEntity(range: (entity.range.lowerBound + shift) ..< (entity.range.upperBound + shift), type: entity.type)
        }
        return ChatFolderTitle(text: prefix + text, entities: entities, enableAnimations: title.enableAnimations)
    }
}

public struct AyuLocalFolderLabel: Codable, Equatable {
    public static let maximumLength = 24

    private let originalTitle: ChatFolderTitle
    private let text: String
    private let colorIndex: Int32?

    public init?(originalTitle: ChatFolderTitle, text: String?, color: PeerNameColor?) {
        let label = text.flatMap(Self.normalized)
        let localText = label == originalTitle.text ? nil : label
        let colorIndex = color?.rawValue
        guard text == nil || label != nil,
              colorIndex.map({ (0 ... 6).contains($0) }) ?? true,
              localText != nil || colorIndex != nil else {
            return nil
        }
        self.originalTitle = originalTitle
        self.text = localText ?? ""
        self.colorIndex = colorIndex
    }

    public static func normalized(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 256, text.count <= Self.maximumLength,
              text.rangeOfCharacter(from: .newlines) == nil else {
            return nil
        }
        return text
    }

    private func matches(_ title: ChatFolderTitle) -> Bool {
        // A server folder id can be reused. Also compare the source name and entities.
        return self.originalTitle.text == title.text && self.originalTitle.entities == title.entities
    }

    public func replacing(_ title: ChatFolderTitle) -> ChatFolderTitle {
        guard self.matches(title), let text = Self.normalized(self.text), text != title.text else {
            return title
        }
        return ChatFolderTitle(text: text, entities: [], enableAnimations: false)
    }

    public func color(for title: ChatFolderTitle) -> PeerNameColor? {
        guard self.matches(title), let colorIndex = self.colorIndex, (0 ... 6).contains(colorIndex) else {
            return nil
        }
        return PeerNameColor(rawValue: colorIndex)
    }
}

public extension TelegramEngine {
    func ayuSetLocalFolderLabel(id: Int32, originalTitle: ChatFolderTitle, text: String?, color: PeerNameColor?) -> Signal<Bool, NoError> {
        return self.account.postbox.transaction { transaction in
            guard case let .filter(_, currentTitle, _, _)? = _internal_currentChatListFilters(transaction: transaction).first(where: { $0.id == id }),
                  currentTitle.text == originalTitle.text, currentTitle.entities == originalTitle.entities else {
                return false
            }
            let label: AyuLocalFolderLabel?
            let localText = text == originalTitle.text ? nil : text
            if localText != nil || color != nil {
                guard let value = AyuLocalFolderLabel(originalTitle: originalTitle, text: localText, color: color) else {
                    return false
                }
                label = value
            } else {
                label = nil
            }
            var applied = false
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { entry in
                var settings = AyuSettings.default
                if let entry {
                    guard let stored = entry.get(AyuSettings.self) else {
                        return entry
                    }
                    settings = stored
                }
                applied = true
                if settings.localFolderLabels[id] == label {
                    return entry
                }
                settings.localFolderLabels[id] = label
                return PreferencesEntry(settings)
            }
            return applied
        }
    }
}
