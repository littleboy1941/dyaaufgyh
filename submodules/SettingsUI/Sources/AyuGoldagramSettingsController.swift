import Foundation
import Display
import SwiftSignalKit
import TelegramPresentationData
import PresentationDataUtils
import ItemListUI
import AccountContext
import Camera
import TelegramCore

private extension AyuDeletedAppearance.Mark {
    var title: String {
        switch self {
        case .legacy: return "Удалено"
        case .none: return "Без метки"
        case .trash: return "Корзина"
        case .cross: return "Крестик"
        case .hidden: return "Перечёркнутый глаз"
        }
    }
}

private extension AyuDeletedAppearance.Tint {
    var title: String {
        switch self {
        case .theme: return "Цвет темы"
        case .red: return "Красный"
        case .orange: return "Оранжевый"
        case .green: return "Зелёный"
        case .blue: return "Синий"
        case .purple: return "Фиолетовый"
        }
    }
}

enum AyuGoldagramSetting: Int32, CaseIterable {
    case tvStatic
    case blobTrack
    case saveEditHistory
    case showMessageSeconds
    case hideSimilarChannels
    case messageFilters
    case disableAds
    case ghostMode
    case ghostDontSendTyping
    case ghostDontSendOnline
    case clearEditHistory
    case improveLinkPreviews
    case hideMessagesFromBlockedUsers
    case allChatsAtEnd
    case ghostWarnBeforeStory
    case saveDeletedTextArchive
    case openDeletedTextArchive
    case saveDeletedInPrivateChats
    case saveDeletedInGroups
    case saveDeletedInChannels
    case saveDeletedFromBots
    case deletedTextArchiveExclusions
    case ghostDontReadStories
    case ghostDontReadMessages
    case localProfileCoverColor
    case ghostDontCountViews
    case ghostChatExceptions
    case ghostOfflineAfterSend
    case ghostDontReadMedia
    case localFolderLabels
    case localSavedLabels
    case keepLocalRecentStickers
    case saveDeletedPhotoPreviews
    case hideFolderUnreadBadges
    case ghostShowIndicator
    case hideGreetingStickers
    case ghostReadOnInteract
    case ghostSilentAlways
    case ghostSilentInGhost
    case ghostTypingExceptions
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
    case archiveSearchInChats
    case saveDeletedFiles
    case saveEditVideos
    case copyGhost
    case sharedGhost
    case localPremium
    case saveEditPhotos
    case showDeletedInChat
    case mediaControlsEnabled
    case keepSelfDestructingMedia
    case ignoreCopyRestrictions
    case allowScreenCapture
    case dontNotifyScreenshots
    case dontNotifyScreenshotsInSecretChats
    case pluginCatalog
    case ghostLockRead
    case ghostLockStories
    case ghostLockOnline
    case ghostLockTyping
    case ghostLockOffline
    case saveDeletedMedia
    case archiveMediaInPrivateChats
    case archiveMediaInPrivateGroups
    case archiveMediaInPublicGroups
    case archiveMediaInPrivateChannels
    case archiveMediaInPublicChannels
    case archiveMediaLimitMB

    case deletedMark
    case deletedMarkTint
    case translucentDeletedMessages
    case savePrivateReadDates
    case showLastIncomingDate
    case addCommaAfterMention
    case hideKeyboardOnScroll
    case replaceEditedWithIcon
    case showForwardsCount
    case hideShareButton
    case archiveDownloadWiFiMB
    case archiveDownloadCellularMB
    case showMessageDetails

    var title: String {
        switch self {
        case .deletedMark: return "Метка удалённого сообщения"
        case .deletedMarkTint: return "Цвет метки удаления"
        case .translucentDeletedMessages: return "Полупрозрачные удалённые сообщения"
        case .savePrivateReadDates: return "Сохранять даты прочтения"
        case .showLastIncomingDate: return "Последнее входящее сообщение"
        case .addCommaAfterMention: return "Запятая после упоминания"
        case .hideKeyboardOnScroll: return "Скрывать клавиатуру при прокрутке"
        case .replaceEditedWithIcon: return "Значок вместо «изменено»"
        case .showForwardsCount: return "Показывать число пересылок"
        case .showMessageDetails: return "Сведения о сообщении"
        case .hideShareButton: return "Скрыть боковую кнопку «Поделиться»"
        case .disableNextChannelSwipe: return "Не переходить в следующий канал"
        case .hideStoryHeader: return "Скрыть истории над чатами"
        case .showFolderIcons: return "Эмодзи папок"
        case .compactFolderTitles: return "Компактные папки"
        case .hideMutedFolderBadges: return "Скрыть счётчики тихих папок"
        case .disableFolderSwipes: return "Отключить свайп между папками"
        case .disableStorySwipe: return "Отключить свайп к камере историй"
        case .disableTabSwipes: return "Отключить свайп между вкладками из чатов"
        case .dynamicPlayerBackground: return "Динамический фон плеера"
        case .copyGhost: return "Скопировать режим на другие аккаунты"
        case .sharedGhost: return "Общий режим призрака для всех аккаунтов"
        case .localPremium: return "Локальный Premium"
        case .ghostHidePlayback: return "Скрывать прослушивание и просмотр кружков"
        case .ghostSchedule: return "Отправлять через отложенные"
        case .ghostPinRead: return "Закрепить прочтение"
        case .ghostPinTyping: return "Закрепить индикатор ввода"
        case .ghostPinOnline: return "Закрепить статус в сети"
        case .ghostPinStories: return "Закрепить просмотр историй"
        case .ghostLockRead: return "Зафиксировать настройку прочтения"
        case .ghostLockStories: return "Зафиксировать просмотр историй"
        case .ghostLockOnline: return "Зафиксировать статус в сети"
        case .ghostLockTyping: return "Зафиксировать индикатор ввода"
        case .ghostLockOffline: return "Зафиксировать уход в офлайн"
        case .archiveSearchInChats: return "Показывать архив в поиске чата"
        case .saveDeletedMedia: return "Сохранять вложения в архив"
        case .archiveMediaInPrivateChats: return "Вложения в личных чатах"
        case .archiveMediaInPrivateGroups: return "Вложения в частных группах"
        case .archiveMediaInPublicGroups: return "Вложения в публичных группах"
        case .archiveMediaInPrivateChannels: return "Вложения в частных каналах"
        case .archiveMediaInPublicChannels: return "Вложения в публичных каналах"
        case .archiveMediaLimitMB: return "Лимит вложений на чат"
        case .archiveDownloadWiFiMB: return "Загрузка для архива по Wi-Fi"
        case .archiveDownloadCellularMB: return "Загрузка для архива по мобильной сети"
        case .saveDeletedFiles: return "Сохранять видео, аудио и файлы"
        case .saveEditVideos: return "Сохранять прежние видео"
        case .saveEditPhotos: return "Сохранять прежние фото"
        case .showDeletedInChat: return "Удалённые сообщения в чате"
        case .mediaControlsEnabled: return "Применять настройки медиа"
        case .keepSelfDestructingMedia: return "Кнопка «Сохранить» при просмотре"
        case .ignoreCopyRestrictions: return "Локальное копирование"
        case .allowScreenCapture: return "Снимки экрана в галерее"
        case .dontNotifyScreenshots: return "Не сообщать о снимке в просмотрщике"
        case .dontNotifyScreenshotsInSecretChats: return "Не сообщать о снимке в секретном чате"
        case .pluginCatalog: return "Каталог расширений"
        case .tvStatic:
            return "ТВ-шум (фронтальная камера)"
        case .blobTrack:
            return "Блоб-трекинг (основная камера)"
        case .saveEditHistory:
            return "Сохранять историю правок"
        case .showMessageSeconds:
            return "Показывать секунды"
        case .hideSimilarChannels:
            return "Скрыть похожие каналы"
        case .disableAds:
            return "Скрывать рекламу"
        case .messageFilters:
            return "Фильтры сообщений"
        case .ghostMode:
            return "Режим призрака"
        case .ghostShowIndicator:
            return "Показывать индикатор призрака"
        case .ghostDontSendTyping:
            return "Скрывать «печатает…»"
        case .ghostDontSendOnline:
            return "Не отправлять статус «онлайн»"
        case .ghostDontReadStories:
            return "Не отправлять просмотры историй"
        case .ghostDontReadMessages:
            return "Не отправлять отметки о прочтении"
        case .ghostDontCountViews:
            return "Не отправлять просмотры постов"
        case .ghostChatExceptions:
            return "Исключения для прочтения"
        case .ghostTypingExceptions:
            return "Исключения для активности ввода"
        case .ghostOfflineAfterSend:
            return "Уходить офлайн после отправки"
        case .ghostReadOnInteract:
            return "Отмечать прочитанным после действия"
        case .ghostSilentAlways:
            return "Всегда отправлять без звука"
        case .ghostSilentInGhost:
            return "Отправлять без звука в режиме призрака"
        case .ghostDontReadMedia:
            return "Скрывать просмотр геопозиции"
        case .localFolderLabels:
            return "Подписи и цвета папок"
        case .hideFolderUnreadBadges:
            return "Скрывать счётчики папок"
        case .localSavedLabels:
            return "Метки в «Избранном»"
        case .keepLocalRecentStickers:
            return "Расширенная история стикеров"
        case .hideGreetingStickers:
            return "Скрывать приветственные стикеры"
        case .saveDeletedPhotoPreviews:
            return "Сохранять эскизы удалённых фото"
        case .saveDeletedPhotos:
            return "Сохранять загруженные удалённые фото"
        case .localProfileCoverColor:
            return "Цвет своего профиля"
        case .clearEditHistory:
            return "Очистить всю историю правок"
        case .improveLinkPreviews:
            return "Превью публикаций X и Reddit"
        case .hideMessagesFromBlockedUsers:
            return "Скрывать текст заблокированных"
        case .allChatsAtEnd:
            return "Положение вкладки «Все чаты»"
        case .ghostWarnBeforeStory:
            return "Спрашивать перед открытием истории"
        case .saveDeletedTextArchive:
            return "Сохранять удалённый текст"
        case .openDeletedTextArchive:
            return "Архив удалённых"
        case .saveDeletedInPrivateChats:
            return "Сохранять в личных чатах"
        case .saveDeletedInGroups:
            return "Сохранять в группах"
        case .saveDeletedInChannels:
            return "Сохранять в каналах"
        case .saveDeletedFromBots:
            return "Сохранять в чатах с ботами"
        case .deletedTextArchiveExclusions:
            return "Исключения архива"
        }
    }

    var ghostLockSetting: AyuGoldagramSetting? {
        switch self {
        case .ghostDontReadMessages: return .ghostLockRead
        case .ghostDontReadStories: return .ghostLockStories
        case .ghostDontSendOnline: return .ghostLockOnline
        case .ghostDontSendTyping: return .ghostLockTyping
        case .ghostOfflineAfterSend: return .ghostLockOffline
        default: return nil
        }
    }

    var roundEffectKey: String? {
        switch self {
        case .tvStatic:
            return AyuRoundEffects.tvStaticKey
        case .blobTrack:
            return AyuRoundEffects.blobTrackKey
        default:
            return nil
        }
    }

    var accountSettingKey: WritableKeyPath<AyuSettings, Bool>? {
        switch self {
        case .disableNextChannelSwipe: return \.disableNextChannelSwipe
        case .hideStoryHeader: return \.hideStoryHeader
        case .showFolderIcons: return \.showFolderIcons
        case .compactFolderTitles: return \.compactFolderTitles
        case .hideMutedFolderBadges: return \.hideMutedFolderBadges
        case .disableFolderSwipes: return \.disableFolderSwipes
        case .disableStorySwipe: return \.disableStorySwipe
        case .disableTabSwipes: return \.disableTabSwipes
        case .dynamicPlayerBackground: return \.dynamicPlayerBackground
        case .copyGhost, .sharedGhost: return nil
        case .localPremium: return \.localPremium
        case .ghostHidePlayback: return \.ghostHidePlayback
        case .ghostSchedule: return \.ghostSchedule
        case .ghostPinRead: return \.ghostPinRead
        case .ghostPinTyping: return \.ghostPinTyping
        case .ghostPinOnline: return \.ghostPinOnline
        case .ghostPinStories: return \.ghostPinStories
        case .ghostLockRead: return \.ghostLockRead
        case .ghostLockStories: return \.ghostLockStories
        case .ghostLockOnline: return \.ghostLockOnline
        case .ghostLockTyping: return \.ghostLockTyping
        case .ghostLockOffline: return \.ghostLockOffline
        case .archiveSearchInChats: return \.archiveSearchInChats
        case .saveDeletedMedia: return \.saveDeletedMedia
        case .archiveMediaInPrivateChats: return \.archiveMediaInPrivateChats
        case .archiveMediaInPrivateGroups: return \.archiveMediaInPrivateGroups
        case .archiveMediaInPublicGroups: return \.archiveMediaInPublicGroups
        case .archiveMediaInPrivateChannels: return \.archiveMediaInPrivateChannels
        case .archiveMediaInPublicChannels: return \.archiveMediaInPublicChannels
        case .archiveMediaLimitMB: return nil
        case .archiveDownloadWiFiMB, .archiveDownloadCellularMB: return nil
        case .saveDeletedFiles: return \.saveDeletedFiles
        case .saveEditVideos: return \.saveEditVideos
        case .saveEditPhotos: return \.saveEditPhotos
        case .showDeletedInChat: return \.showDeletedInChat
        case .mediaControlsEnabled: return \.mediaControlsEnabled
        case .keepSelfDestructingMedia: return \.keepSelfDestructingMedia
        case .ignoreCopyRestrictions: return \.ignoreCopyRestrictions
        case .allowScreenCapture: return \.allowScreenCapture
        case .dontNotifyScreenshots: return \.dontNotifyScreenshots
        case .dontNotifyScreenshotsInSecretChats: return \.dontNotifyScreenshotsInSecretChats
        case .pluginCatalog: return nil
        case .saveEditHistory:
            return \.saveEditHistory
        case .showMessageSeconds:
            return \.showMessageSeconds
        case .deletedMark, .deletedMarkTint: return nil
        case .translucentDeletedMessages: return \.translucentDeletedMessages
        case .savePrivateReadDates: return \.savePrivateReadDates
        case .showLastIncomingDate: return \.showLastIncomingDate
        case .addCommaAfterMention: return \.addCommaAfterMention
        case .hideKeyboardOnScroll: return \.hideKeyboardOnScroll
        case .replaceEditedWithIcon: return \.replaceEditedWithIcon
        case .showForwardsCount: return \.showForwardsCount
        case .showMessageDetails: return \.showMessageDetails
        case .hideShareButton: return \.hideShareButton
        case .hideSimilarChannels:
            return \.hideSimilarChannels
        case .disableAds:
            return \.disableAds
        case .ghostMode:
            return \.ghostMode
        case .ghostShowIndicator:
            return \.ghostShowIndicator
        case .ghostDontSendTyping:
            return \.ghostDontSendTyping
        case .ghostDontSendOnline:
            return \.ghostDontSendOnline
        case .ghostDontReadStories:
            return \.ghostDontReadStories
        case .ghostDontReadMessages:
            return \.ghostDontReadMessages
        case .ghostDontCountViews:
            return \.ghostDontCountViews
        case .ghostOfflineAfterSend:
            return \.ghostOfflineAfterSend
        case .ghostReadOnInteract:
            return \.ghostReadOnInteract
        case .ghostSilentAlways:
            return \.ghostSilentAlways
        case .ghostSilentInGhost:
            return \.ghostSilentInGhost
        case .ghostDontReadMedia:
            return \.ghostDontReadMedia
        case .keepLocalRecentStickers:
            return \.keepLocalRecentStickers
        case .hideGreetingStickers:
            return \.hideGreetingStickers
        case .hideFolderUnreadBadges:
            return \.hideFolderUnreadBadges
        case .saveDeletedPhotoPreviews:
            return \.saveDeletedPhotoPreviews
        case .saveDeletedPhotos:
            return \.saveDeletedPhotos
        case .ghostWarnBeforeStory:
            return \.ghostWarnBeforeStory
        case .saveDeletedTextArchive:
            return \.saveDeletedTextArchive
        case .saveDeletedInPrivateChats:
            return \.saveDeletedInPrivateChats
        case .saveDeletedInGroups:
            return \.saveDeletedInGroups
        case .saveDeletedInChannels:
            return \.saveDeletedInChannels
        case .saveDeletedFromBots:
            return \.saveDeletedFromBots
        case .improveLinkPreviews:
            return \.usePublicPostPreviewMirrors
        case .hideMessagesFromBlockedUsers:
            return \.hideMessagesFromBlockedUsers
        case .tvStatic, .blobTrack, .messageFilters, .clearEditHistory, .allChatsAtEnd, .openDeletedTextArchive, .deletedTextArchiveExclusions, .localProfileCoverColor, .ghostChatExceptions, .ghostTypingExceptions, .localFolderLabels, .localSavedLabels:
            return nil
        }
    }
}

private struct AyuGoldagramSettingsArguments {
    let update: (AyuGoldagramSetting, Bool) -> Void
    let copyGhost: () -> Void
    let openFilters: () -> Void
    let clearEditHistory: () -> Void
    let openDeletedTextArchive: () -> Void
    let openDeletedTextArchiveExclusions: () -> Void
    let chooseArchiveMediaLimit: (Int32) -> Void
    let chooseArchiveDownloadLimit: (AyuGoldagramSetting, Int32) -> Void
    let openLocalProfileCoverColor: () -> Void
    let chooseDeletedAppearance: (AyuGoldagramSetting, AyuDeletedAppearance) -> Void
    let openGhostChatExceptions: (Bool) -> Void
    let openAllChatsPosition: () -> Void
    let openLocalFolderLabels: () -> Void
    let openLocalSavedLabels: () -> Void
    let openPluginCatalog: () -> Void
}

private struct AyuGoldagramSettingEntry: ItemListNodeEntry {
    let setting: AyuGoldagramSetting
    let value: Bool
    var enabled: Bool = true
    var locked: Bool = false
    var limitMB: Int32 = 0
    var deletedAppearance = AyuDeletedAppearance()

    var section: ItemListSectionId {
        switch self.setting {
        case .disableNextChannelSwipe: return 5
        case .hideStoryHeader: return 5
        case .showFolderIcons: return 5
        case .compactFolderTitles: return 5
        case .hideMutedFolderBadges: return 5
        case .disableFolderSwipes: return 5
        case .disableStorySwipe: return 5
        case .disableTabSwipes: return 5
        case .dynamicPlayerBackground: return 5
        case .copyGhost, .sharedGhost: return 3
        case .ghostHidePlayback: return 3
        case .ghostSchedule: return 3
        case .ghostPinRead: return 3
        case .ghostPinTyping: return 3
        case .ghostPinOnline: return 3
        case .ghostPinStories: return 3
        case .ghostLockRead, .ghostLockStories, .ghostLockOnline, .ghostLockTyping, .ghostLockOffline: return 3
        case .archiveSearchInChats: return 6
        case .saveDeletedMedia, .archiveMediaInPrivateChats, .archiveMediaInPrivateGroups, .archiveMediaInPublicGroups, .archiveMediaInPrivateChannels, .archiveMediaInPublicChannels, .archiveMediaLimitMB: return 6
        case .archiveDownloadWiFiMB, .archiveDownloadCellularMB: return 6
        case .saveDeletedFiles, .showDeletedInChat: return 6
        case .saveEditVideos, .saveEditPhotos: return 1
        case .tvStatic, .blobTrack: return 0
        case .saveEditHistory, .showMessageSeconds, .hideSimilarChannels: return 1
        case .addCommaAfterMention, .hideKeyboardOnScroll, .replaceEditedWithIcon, .showForwardsCount, .hideShareButton, .showMessageDetails: return 1
        case .deletedMark, .deletedMarkTint, .translucentDeletedMessages: return 6
        case .savePrivateReadDates, .showLastIncomingDate: return 6
        case .messageFilters, .disableAds: return 2
        case .ghostMode, .ghostDontSendTyping, .ghostDontSendOnline, .ghostWarnBeforeStory, .ghostDontReadStories, .ghostDontReadMessages, .ghostDontCountViews, .ghostChatExceptions, .ghostTypingExceptions, .ghostOfflineAfterSend, .ghostDontReadMedia, .ghostShowIndicator, .ghostReadOnInteract, .ghostSilentAlways, .ghostSilentInGhost: return 3
        case .clearEditHistory: return 4
        case .improveLinkPreviews, .hideMessagesFromBlockedUsers, .allChatsAtEnd, .localFolderLabels, .hideFolderUnreadBadges: return 5
        case .saveDeletedTextArchive, .openDeletedTextArchive, .saveDeletedInPrivateChats, .saveDeletedInGroups, .saveDeletedInChannels, .saveDeletedFromBots, .deletedTextArchiveExclusions, .saveDeletedPhotoPreviews, .saveDeletedPhotos: return 6
        case .localProfileCoverColor, .localPremium: return 7
        case .localSavedLabels, .keepLocalRecentStickers, .hideGreetingStickers: return 8
        case .mediaControlsEnabled, .keepSelfDestructingMedia, .ignoreCopyRestrictions, .allowScreenCapture, .dontNotifyScreenshots, .dontNotifyScreenshotsInSecretChats: return 9
        case .pluginCatalog: return 10
        }
    }

    var stableId: Int32 {
        return self.setting.rawValue
    }

    static func < (lhs: AyuGoldagramSettingEntry, rhs: AyuGoldagramSettingEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuGoldagramSettingsArguments
        if self.setting == .pluginCatalog {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openPluginCatalog)
        }
        if self.setting == .allChatsAtEnd {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openAllChatsPosition)
        }
        if self.setting == .copyGhost {
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.copyGhost)
        }
        if self.setting == .messageFilters {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openFilters)
        }
        if self.setting == .clearEditHistory {
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.clearEditHistory)
        }
        if self.setting == .openDeletedTextArchive {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openDeletedTextArchive)
        }
        if self.setting == .deletedTextArchiveExclusions {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openDeletedTextArchiveExclusions)
        }
        if self.setting == .deletedMark || self.setting == .deletedMarkTint {
            let appearance = self.deletedAppearance
            let label = self.setting == .deletedMark ? appearance.mark.title : appearance.tint.title
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.chooseDeletedAppearance(self.setting, appearance)
            })
        }
        if self.setting == .archiveDownloadWiFiMB || self.setting == .archiveDownloadCellularMB {
            let label = self.limitMB == 0 ? "Выкл." : "до \(self.limitMB) МБ"
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: label, sectionId: self.section, style: .blocks, action: {
                arguments.chooseArchiveDownloadLimit(self.setting, self.limitMB)
            })
        }
        if self.setting == .archiveMediaLimitMB {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "\(self.limitMB) МБ", sectionId: self.section, style: .blocks, action: {
                arguments.chooseArchiveMediaLimit(self.limitMB)
            })
        }
        if self.setting == .localProfileCoverColor {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openLocalProfileCoverColor)
        }
        if self.setting == .ghostChatExceptions || self.setting == .ghostTypingExceptions {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openGhostChatExceptions(self.setting == .ghostTypingExceptions)
            })
        }
        if self.setting == .localFolderLabels {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openLocalFolderLabels)
        }
        if self.setting == .localSavedLabels {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openLocalSavedLabels)
        }
        let detail: String?
        switch self.setting {
        case .sharedGhost: detail = "При первом включении берутся настройки этого аккаунта. При выключении вернутся личные настройки каждого. Исключения чатов всегда раздельные."
        case .localPremium: detail = "Четвёртый аккаунт, стикеры, звезда профиля, иконки, выбор качества историй и перевод чатов с iOS 18. В обычном Telegram платные эмодзи из облачных чатов видны как эмодзи со ссылкой. Подписка Telegram не меняется."
        case .disableNextChannelSwipe: detail = "В конце ленты прокрутка не открывает другую тему или канал."
        case .addCommaAfterMention: detail = "При выборе имени или @username добавляет запятую и пробел. Для вызова inline-бота остаётся пробел."
        case .hideKeyboardOnScroll: detail = "Сворачивает клавиатуру в начале прокрутки истории чата."
        case .replaceEditedWithIcon: detail = "Рядом со временем правки появится карандаш."
        case .showForwardsCount: detail = "Рядом со временем показывает число пересылок, когда оно доступно и больше нуля."
        case .showMessageDetails: detail = "В меню одного сообщения можно посмотреть даты и свойства вложения. Файл не скачивается."
        case .hideShareButton: detail = "Пересылка остаётся в меню сообщения. Кнопки комментариев и перехода к оригиналу сохраняются."
        case .hideStoryHeader: detail = "Прячет ленту историй над чатами и в архиве. Сами истории остаются доступны из профилей."
        case .showFolderIcons: detail = "Показывать эмодзи папки перед названием, если он задан."
        case .compactFolderTitles: detail = "До трёх символов. С включёнными эмодзи остаётся только значок папки, если он задан."
        case .hideMutedFolderBadges: detail = "Прятать число, когда все непрочитанные чаты в папке без звука."
        case .disableFolderSwipes: detail = "В списке чатов переключать папки нажатием."
        case .disableStorySwipe: detail = "Камеру можно открыть кнопкой."
        case .disableTabSwipes: detail = "При пролистывании списка чатов оставаться на этой вкладке."
        case .dynamicPlayerBackground: detail = "Цвета обложки меняются вместе с треком. На паузе и при экономии энергии фон неподвижен."
        case .ghostHidePlayback: detail = "Для обычных голосовых и кружков с учётом исключений прочтения. Таймеры и секретные чаты работают как обычно."
        case .ghostSchedule: detail = "В полном режиме призрака текст задерживается на 12 с, медиа от 6 с по размеру. Для обычных чатов. На медленной сети отправка может задержаться."
        case .ghostPinRead: detail = "Показывать переключатель прочтения в меню вкладки «Чаты»."
        case .ghostPinTyping: detail = "Показывать переключатель набора текста в меню вкладки «Чаты»."
        case .ghostPinOnline: detail = "Показывать переключатель статуса в меню вкладки «Чаты»."
        case .ghostPinStories: detail = "Показывать переключатель просмотра историй в меню вкладки «Чаты»."
        case .ghostMode: detail = "Удерживайте название настройки, чтобы зафиксировать её при переключении режима. Зафиксированные настройки действуют и после выключения режима."
        case .ghostLockRead: detail = "Не менять отправку отметок при переключении режима. Исключения чатов сохраняются."
        case .ghostLockStories: detail = "Не менять отправку просмотров историй при переключении режима."
        case .ghostLockOnline: detail = "Не менять отправку статуса «онлайн» при переключении режима."
        case .ghostLockTyping: detail = "Не менять показ «печатает…» при переключении режима. Исключения чатов сохраняются."
        case .ghostLockOffline: detail = "Не менять уход в офлайн после отправки. Действует только при скрытом статусе «онлайн»."
        case .archiveSearchInChats: detail = "Добавляет совпадения из локального архива в список результатов."
        case .showDeletedInChat: detail = "Показывает локальные записи архива на месте удалённых сообщений."
        case .mediaControlsEnabled: detail = "Включает выбранные ниже действия только для этого аккаунта. Используйте с разрешения автора."
        case .keepSelfDestructingMedia: detail = "Для открытых одноразовых фото и видео в личных облачных чатах. Таймер остаётся включён."
        case .ignoreCopyRestrictions: detail = "Разрешает копировать в буфер доступные текст и фото. Пересылка остаётся штатной."
        case .allowScreenCapture: detail = "Для облачных фото и видео. Платные материалы и секретные чаты исключены."
        case .dontNotifyScreenshots: detail = "Для одноразовых фото и видео в личных облачных чатах."
        case .dontNotifyScreenshotsInSecretChats: detail = "Отдельная настройка для секретных чатов и их галереи."
        case .saveDeletedMedia: detail = "Для новых удалений и правок. Типы файлов выбираются отдельно. Уже сохранённые вложения и ручной импорт доступны."
        case .archiveMediaInPrivateChats: detail = "Включая чаты с ботами, если их сохранение разрешено."
        case .saveDeletedFiles: detail = "Только загруженные вложения до 12 МБ в пределах лимита на чат."
        case .saveEditVideos: detail = "Уже загруженные видео до 12 МБ. Вместе с фото до 24 МБ на историю одного сообщения."
        case .saveEditPhotos: detail = "Уже загруженные фото до 12 МБ. Вместе с видео до 24 МБ на историю одного сообщения."
        case .improveLinkPreviews:
            detail = "Если Telegram не создаёт превью, запрашивает карточку через внешнее зеркало."
        case .savePrivateReadDates:
            detail = "До 512 открытых дат в личных чатах. При отключении кэш остаётся скрытым."
        case .showLastIncomingDate:
            detail = "В меню входящего сообщения. Среди 50 последних сообщений личного чата."
        case .hideMessagesFromBlockedUsers:
            detail = "Скрывает обычный текст и индикатор набора в группах."
        case .ghostWarnBeforeStory:
            detail = "При открытии с аватара, по ссылке или из карточки истории."
        case .ghostDontReadStories:
            detail = "Ответы и реакции могут раскрыть просмотр."
        case .ghostDontReadMessages:
            detail = "При просмотре обычного чата."
        case .ghostDontCountViews:
            detail = "При открытии публикаций в каналах."
        case .ghostOfflineAfterSend:
            detail = "После отправки статус может кратко стать «онлайн»."
        case .ghostReadOnInteract:
            detail = "После успешной отправки, реакции или голосования."
        case .ghostDontReadMedia:
            detail = "Для трансляций геопозиции в истории чата."
        case .keepLocalRecentStickers:
            detail = "Добавляет отдельную подборку стикеров на устройстве."
        case .saveDeletedTextArchive:
            detail = "Хранит на устройстве текст удалённых входящих сообщений."
        case .saveDeletedPhotoPreviews:
            detail = "Сохраняет маленький эскиз из полученного сообщения."
        case .saveDeletedPhotos:
            detail = "Сохраняет уже загруженные фото на этом устройстве."
        default:
            detail = nil
        }
        let explanation: String?
        if self.locked {
            explanation = "Зафиксировано. Удерживайте название или снимите фиксацию ниже." + (detail.map { " " + $0 } ?? "")
        } else {
            explanation = detail
        }
        let item = ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, text: explanation, value: self.value, enableInteractiveChanges: !self.locked, enabled: self.enabled && !self.locked, displayLocked: self.locked, maximumNumberOfLines: 2, sectionId: self.section, style: .blocks, updated: { value in
            arguments.update(self.setting, value)
        })
        if let lock = self.setting.ghostLockSetting, self.enabled || self.locked {
            item.longTapAction = {
                arguments.update(lock, !self.locked)
            }
        }
        return item
    }
}

public func ayuGoldagramSettingsController(context: AccountContext, showSaving: Bool = false) -> ViewController {
    return ayuGoldagramSettingsController(context: context, focus: showSaving ? .saveDeletedTextArchive : nil)
}

func ayuGoldagramSettingsController(context: AccountContext, focus: AyuGoldagramSetting?) -> ViewController {
    let roundEntries = {
        return [
            AyuGoldagramSettingEntry(setting: .tvStatic, value: UserDefaults.standard.bool(forKey: AyuRoundEffects.tvStaticKey)),
            AyuGoldagramSettingEntry(setting: .blobTrack, value: UserDefaults.standard.bool(forKey: AyuRoundEffects.blobTrackKey))
        ]
    }
    let roundEntriesPromise = ValuePromise(roundEntries(), ignoreRepeated: true)
    weak var settingsController: ItemListController?
    let arguments = AyuGoldagramSettingsArguments(update: { setting, value in
        if let key = setting.roundEffectKey {
            UserDefaults.standard.set(value, forKey: key)
            roundEntriesPromise.set(roundEntries())
        } else if setting == .sharedGhost {
            let _ = context.engine.ayuSetSharedGhostMode(accountManager: context.sharedContext.accountManager, enabled: value).startStandalone()
        } else if let key = setting.accountSettingKey {
            let change: (AyuSettings) -> AyuSettings = { settings in
                var settings = settings
                if AyuSettings.isGhostOption(key) {
                    settings.setGhostOption(key, to: value)
                } else {
                    settings[keyPath: key] = value
                }
                if value && setting == .ghostSilentAlways {
                    settings.ghostSilentInGhost = false
                } else if value && setting == .ghostSilentInGhost {
                    settings.ghostSilentAlways = false
                }
                return settings
            }
            if AyuSettings.isGhostOption(key) {
                let _ = context.engine.ayuUpdateGhostSettings(accountManager: context.sharedContext.accountManager, change).startStandalone()
            } else {
                let _ = context.engine.ayuUpdateSettings(change).startStandalone()
            }
        }
    }, copyGhost: {
        let _ = (combineLatest(queue: .mainQueue(), context.sharedContext.activeAccountContexts, context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu()))
        |> take(1)).startStandalone(next: { active, source in
            guard !source.usesSharedGhostSettings else { return }
            let others = active.accounts.map { $0.1 }.filter { $0.account.id != context.account.id }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            guard !others.isEmpty else {
                settingsController?.present(textAlertController(context: context, title: "Режим призрака", text: "На этом устройстве открыт только один аккаунт.", actions: [
                    TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
                ]), in: .window(.root))
                return
            }
            settingsController?.present(textAlertController(context: context, title: "Скопировать настройки?", text: "Других аккаунтов на устройстве — \(others.count). В них изменятся режим призрака, тихая отправка, задержка, фиксация настроек и закреплённые команды. Исключения чатов сохранятся. Копирование однократное.", actions: [
                TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
                TextAlertAction(type: .defaultAction, title: "Скопировать", action: {
                    for other in others {
                        let _ = other.engine.ayuUpdateSettings { previous in
                            guard !previous.usesSharedGhostSettings else { return previous }
                            var settings = previous
                            settings.applyGhostOptions(from: source)
                            return settings
                        }.startStandalone()
                    }
                })
            ]), in: .window(.root))
        })
    }, openFilters: {
        settingsController?.push(ayuMessageFiltersController(context: context))
    }, clearEditHistory: {
        if let settingsController {
            presentAyuClearAllEditHistory(context: context, from: settingsController)
        }
    }, openDeletedTextArchive: {
        if let settingsController {
            openAyuDeletedMessagesPicker(context: context, from: settingsController)
        }
    }, openDeletedTextArchiveExclusions: {
        let _ = (context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { settings in
            settingsController?.push(ayuArchiveExclusionsController(context: context, initial: settings.archiveSelection))
        })
    }, chooseArchiveMediaLimit: { selected in
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        var choices: [TextAlertAction] = []
        for limit in AyuSettings.archiveMediaLimitsMB {
            let title = limit == selected ? "\(limit) МБ ✓" : "\(limit) МБ"
            choices.append(TextAlertAction(type: .genericAction, title: title, action: {
                guard limit != selected else { return }
                let _ = context.engine.ayuUpdateSettings { previous in
                    var settings = previous
                    settings.archiveMediaLimitMB = limit
                    return settings
                }.startStandalone()
            }))
        }
        choices.append(TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}))
        settingsController?.present(textAlertController(context: context, title: AyuGoldagramSetting.archiveMediaLimitMB.title, text: "Для фото и файлов удалённых сообщений и их правок, включая импорт. При следующей записи удаления старые вложения сверх лимита могут исчезнуть. Эскизы в лимит не входят.", actions: choices, actionLayout: .vertical), in: .window(.root))
    }, chooseArchiveDownloadLimit: { setting, selected in
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let cellular = setting == .archiveDownloadCellularMB
        let network = cellular ? "по мобильной сети" : "по Wi-Fi"
        func save(_ value: Int32) {
            let _ = context.engine.ayuUpdateSettings { previous in
                var settings = previous
                if cellular { settings.archiveDownloadCellularMB = value }
                else { settings.archiveDownloadWiFiMB = value }
                return settings
            }.startStandalone()
        }
        var choices: [TextAlertAction] = []
        for limit in AyuSettings.archiveDownloadLimitsMB {
            let label = limit == 0 ? "Выкл." : "до \(limit) МБ"
            choices.append(TextAlertAction(type: .genericAction, title: limit == selected ? label + " ✓" : label, action: {
                guard limit != selected else { return }
                guard limit > 0 else { save(0); return }
                settingsController?.present(textAlertController(context: context, title: "Загружать вложения \(network)?", text: "При открытом приложении Goldagram будет заранее загружать в кэш вложения до \(limit) МБ каждое. Это дополнительный трафик. В минуту запрашивается до 8 файлов общим размером до 24 МБ.", actions: [
                    TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
                    TextAlertAction(type: .defaultAction, title: "Сохранить", action: { save(limit) })
                ]), in: .window(.root))
            }))
        }
        choices.append(TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}))
        settingsController?.present(textAlertController(context: context, title: setting.title, text: "Только новые входящие сообщения. Действуют настройки архива, типы вложений и исключения чатов. На уже скачанные файлы лимит сети не влияет.", actions: choices, actionLayout: .vertical), in: .window(.root))
    }, openLocalProfileCoverColor: {
        settingsController?.push(ayuLocalProfileColorController(context: context))
    }, chooseDeletedAppearance: { setting, current in
        var choices: [TextAlertAction] = []
        func add(_ title: String, selected: Bool, change: @escaping (inout AyuDeletedAppearance) -> Void) {
            choices.append(TextAlertAction(type: .genericAction, title: selected ? title + " ✓" : title, action: {
                let _ = context.engine.ayuUpdateSettings { previous in
                    var settings = previous
                    change(&settings.deletedAppearance)
                    return settings
                }.startStandalone()
            }))
        }
        if setting == .deletedMark {
            for mark in AyuDeletedAppearance.Mark.allCases {
                let title = mark.symbol.isEmpty ? mark.title : mark.symbol + "  " + mark.title
                add(title, selected: mark == current.mark) { $0.mark = mark }
            }
        } else {
            for tint in AyuDeletedAppearance.Tint.allCases {
                add(tint.title, selected: tint == current.tint) { $0.tint = tint }
            }
        }
        choices.append(TextAlertAction(type: .genericAction, title: "Отмена", action: {}))
        let preview = current.archiveTitle(time: "12:34") + "\nТак выглядит заголовок записи из архива в чате."
        settingsController?.present(textAlertController(context: context, title: setting.title, text: preview, actions: choices, actionLayout: .vertical), in: .window(.root))
    }, openGhostChatExceptions: { typing in
        settingsController?.push(ayuChatExclusionsController(
            context: context,
            title: typing ? AyuGoldagramSetting.ghostTypingExceptions.title : AyuGoldagramSetting.ghostChatExceptions.title,
            info: typing ? "В выбранных чатах индикаторы ввода отправляются как обычно." : "В выбранных чатах отметки прочтения отправляются как обычно.",
            key: typing ? \.ghostTypingExceptions : \.ghostReadExceptions
        ))
    }, openAllChatsPosition: {
        settingsController?.push(ayuAllChatsPositionController(context: context))
    }, openLocalFolderLabels: {
        settingsController?.push(ayuLocalFolderLabelsController(context: context))
    }, openLocalSavedLabels: {
        settingsController?.push(ayuLocalSavedLabelsController(context: context))
    }, openPluginCatalog: {
        settingsController?.push(ayuPluginCatalogController(context: context))
    })
    let signal = combineLatest(
        queue: .mainQueue(),
        context.sharedContext.presentationData,
        roundEntriesPromise.get(),
        context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
    )
    |> map { presentationData, roundEntries, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Goldagram"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let entries = roundEntries + [
            AyuGoldagramSettingEntry(setting: .saveEditHistory, value: settings.saveEditHistory),
            AyuGoldagramSettingEntry(setting: .showMessageSeconds, value: settings.showMessageSeconds),
            AyuGoldagramSettingEntry(setting: .replaceEditedWithIcon, value: settings.replaceEditedWithIcon),
            AyuGoldagramSettingEntry(setting: .showForwardsCount, value: settings.showForwardsCount),
            AyuGoldagramSettingEntry(setting: .showMessageDetails, value: settings.showMessageDetails),
            AyuGoldagramSettingEntry(setting: .hideShareButton, value: settings.hideShareButton),
            AyuGoldagramSettingEntry(setting: .addCommaAfterMention, value: settings.addCommaAfterMention),
            AyuGoldagramSettingEntry(setting: .hideKeyboardOnScroll, value: settings.hideKeyboardOnScroll),
            AyuGoldagramSettingEntry(setting: .deletedMark, value: false, deletedAppearance: settings.deletedAppearance),
            AyuGoldagramSettingEntry(setting: .deletedMarkTint, value: false, deletedAppearance: settings.deletedAppearance),
            AyuGoldagramSettingEntry(setting: .translucentDeletedMessages, value: settings.translucentDeletedMessages),
            AyuGoldagramSettingEntry(setting: .savePrivateReadDates, value: settings.savePrivateReadDates),
            AyuGoldagramSettingEntry(setting: .showLastIncomingDate, value: settings.showLastIncomingDate),
            AyuGoldagramSettingEntry(setting: .hideSimilarChannels, value: settings.hideSimilarChannels),
            AyuGoldagramSettingEntry(setting: .messageFilters, value: false),
            AyuGoldagramSettingEntry(setting: .disableAds, value: settings.disableAds),
            AyuGoldagramSettingEntry(setting: .ghostMode, value: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .ghostShowIndicator, value: settings.ghostShowIndicator, enabled: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .ghostDontSendTyping, value: settings.ghostDontSendTyping, enabled: settings.ghostMode || settings.ghostLockTyping, locked: settings.ghostLockTyping),
            AyuGoldagramSettingEntry(setting: .ghostDontSendOnline, value: settings.ghostDontSendOnline, enabled: settings.ghostMode || settings.ghostLockOnline, locked: settings.ghostLockOnline),
            AyuGoldagramSettingEntry(setting: .ghostWarnBeforeStory, value: settings.ghostWarnBeforeStory),
            AyuGoldagramSettingEntry(setting: .ghostDontReadStories, value: settings.ghostDontReadStories, enabled: settings.ghostMode || settings.ghostLockStories, locked: settings.ghostLockStories),
            AyuGoldagramSettingEntry(setting: .ghostDontReadMessages, value: settings.ghostDontReadMessages, enabled: settings.ghostMode || settings.ghostLockRead, locked: settings.ghostLockRead),
            AyuGoldagramSettingEntry(setting: .ghostDontCountViews, value: settings.ghostDontCountViews, enabled: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .ghostChatExceptions, value: false),
            AyuGoldagramSettingEntry(setting: .ghostTypingExceptions, value: false),
            AyuGoldagramSettingEntry(setting: .ghostOfflineAfterSend, value: settings.ghostOfflineAfterSend, enabled: settings.ghostSuppressesOnline && (settings.ghostMode || settings.ghostLockOffline), locked: settings.ghostLockOffline),
            AyuGoldagramSettingEntry(setting: .ghostReadOnInteract, value: settings.ghostReadOnInteract, enabled: settings.ghostSuppressesMessageReadReports),
            AyuGoldagramSettingEntry(setting: .ghostSilentAlways, value: settings.ghostSilentAlways),
            AyuGoldagramSettingEntry(setting: .ghostSilentInGhost, value: settings.ghostSilentInGhost),
            AyuGoldagramSettingEntry(setting: .ghostDontReadMedia, value: settings.ghostDontReadMedia, enabled: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .clearEditHistory, value: false),
            AyuGoldagramSettingEntry(setting: .improveLinkPreviews, value: settings.usePublicPostPreviewMirrors),
            AyuGoldagramSettingEntry(setting: .hideMessagesFromBlockedUsers, value: settings.hideMessagesFromBlockedUsers),
            AyuGoldagramSettingEntry(setting: .allChatsAtEnd, value: false),
            AyuGoldagramSettingEntry(setting: .localPremium, value: settings.localPremium),
            AyuGoldagramSettingEntry(setting: .localFolderLabels, value: false),
            AyuGoldagramSettingEntry(setting: .hideFolderUnreadBadges, value: settings.hideFolderUnreadBadges),
            AyuGoldagramSettingEntry(setting: .saveDeletedTextArchive, value: settings.saveDeletedTextArchive),
            AyuGoldagramSettingEntry(setting: .openDeletedTextArchive, value: false),
            AyuGoldagramSettingEntry(setting: .saveDeletedInPrivateChats, value: settings.saveDeletedInPrivateChats, enabled: settings.saveDeletedTextArchive && !settings.archiveSelection.onlySelected),
            AyuGoldagramSettingEntry(setting: .saveDeletedInGroups, value: settings.saveDeletedInGroups, enabled: settings.saveDeletedTextArchive && !settings.archiveSelection.onlySelected),
            AyuGoldagramSettingEntry(setting: .saveDeletedInChannels, value: settings.saveDeletedInChannels, enabled: settings.saveDeletedTextArchive && !settings.archiveSelection.onlySelected),
            AyuGoldagramSettingEntry(setting: .saveDeletedFromBots, value: settings.saveDeletedFromBots, enabled: settings.saveDeletedTextArchive && !settings.archiveSelection.onlySelected),
            AyuGoldagramSettingEntry(setting: .deletedTextArchiveExclusions, value: false),
            AyuGoldagramSettingEntry(setting: .saveDeletedPhotoPreviews, value: settings.saveDeletedPhotoPreviews, enabled: settings.saveDeletedTextArchive && settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .saveDeletedPhotos, value: settings.saveDeletedPhotos, enabled: settings.saveDeletedTextArchive && settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .disableNextChannelSwipe, value: settings.disableNextChannelSwipe),
            AyuGoldagramSettingEntry(setting: .hideStoryHeader, value: settings.hideStoryHeader),
            AyuGoldagramSettingEntry(setting: .showFolderIcons, value: settings.showFolderIcons),
            AyuGoldagramSettingEntry(setting: .compactFolderTitles, value: settings.compactFolderTitles),
            AyuGoldagramSettingEntry(setting: .hideMutedFolderBadges, value: settings.hideMutedFolderBadges),
            AyuGoldagramSettingEntry(setting: .disableFolderSwipes, value: settings.disableFolderSwipes),
            AyuGoldagramSettingEntry(setting: .disableStorySwipe, value: settings.disableStorySwipe),
            AyuGoldagramSettingEntry(setting: .disableTabSwipes, value: settings.disableTabSwipes),
            AyuGoldagramSettingEntry(setting: .dynamicPlayerBackground, value: settings.dynamicPlayerBackground),
            AyuGoldagramSettingEntry(setting: .ghostHidePlayback, value: settings.ghostHidePlayback, enabled: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .ghostSchedule, value: settings.ghostSchedule, enabled: settings.ghostMode),
            AyuGoldagramSettingEntry(setting: .ghostPinRead, value: settings.ghostPinRead),
            AyuGoldagramSettingEntry(setting: .ghostPinTyping, value: settings.ghostPinTyping),
            AyuGoldagramSettingEntry(setting: .ghostPinOnline, value: settings.ghostPinOnline),
            AyuGoldagramSettingEntry(setting: .ghostPinStories, value: settings.ghostPinStories),
            AyuGoldagramSettingEntry(setting: .ghostLockRead, value: settings.ghostLockRead, enabled: settings.ghostMode || settings.ghostLockRead),
            AyuGoldagramSettingEntry(setting: .ghostLockStories, value: settings.ghostLockStories, enabled: settings.ghostMode || settings.ghostLockStories),
            AyuGoldagramSettingEntry(setting: .ghostLockOnline, value: settings.ghostLockOnline, enabled: settings.ghostMode || settings.ghostLockOnline),
            AyuGoldagramSettingEntry(setting: .ghostLockTyping, value: settings.ghostLockTyping, enabled: settings.ghostMode || settings.ghostLockTyping),
            AyuGoldagramSettingEntry(setting: .ghostLockOffline, value: settings.ghostLockOffline, enabled: settings.ghostMode || settings.ghostLockOffline),
            AyuGoldagramSettingEntry(setting: .copyGhost, value: false),
            AyuGoldagramSettingEntry(setting: .sharedGhost, value: settings.usesSharedGhostSettings),
            AyuGoldagramSettingEntry(setting: .archiveSearchInChats, value: settings.archiveSearchInChats),
            AyuGoldagramSettingEntry(setting: .showDeletedInChat, value: settings.showDeletedInChat),
            AyuGoldagramSettingEntry(setting: .mediaControlsEnabled, value: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .keepSelfDestructingMedia, value: settings.keepSelfDestructingMedia, enabled: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .ignoreCopyRestrictions, value: settings.ignoreCopyRestrictions, enabled: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .allowScreenCapture, value: settings.allowScreenCapture, enabled: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .dontNotifyScreenshots, value: settings.dontNotifyScreenshots, enabled: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .dontNotifyScreenshotsInSecretChats, value: settings.dontNotifyScreenshotsInSecretChats, enabled: settings.mediaControlsEnabled),
            AyuGoldagramSettingEntry(setting: .pluginCatalog, value: false),
            AyuGoldagramSettingEntry(setting: .saveDeletedFiles, value: settings.saveDeletedFiles, enabled: settings.saveDeletedTextArchive && settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .saveEditVideos, value: settings.saveEditVideos, enabled: settings.saveEditHistory && settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .saveEditPhotos, value: settings.saveEditPhotos, enabled: settings.saveEditHistory && settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .saveDeletedMedia, value: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaInPrivateChats, value: settings.archiveMediaInPrivateChats, enabled: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaInPrivateGroups, value: settings.archiveMediaInPrivateGroups, enabled: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaInPublicGroups, value: settings.archiveMediaInPublicGroups, enabled: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaInPrivateChannels, value: settings.archiveMediaInPrivateChannels, enabled: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaInPublicChannels, value: settings.archiveMediaInPublicChannels, enabled: settings.saveDeletedMedia),
            AyuGoldagramSettingEntry(setting: .archiveMediaLimitMB, value: false, limitMB: settings.archiveMediaLimitMB),
            AyuGoldagramSettingEntry(setting: .archiveDownloadWiFiMB, value: false, limitMB: settings.archiveDownloadWiFiMB),
            AyuGoldagramSettingEntry(setting: .archiveDownloadCellularMB, value: false, limitMB: settings.archiveDownloadCellularMB),
            AyuGoldagramSettingEntry(setting: .localProfileCoverColor, value: false),
            AyuGoldagramSettingEntry(setting: .localSavedLabels, value: false),
            AyuGoldagramSettingEntry(setting: .keepLocalRecentStickers, value: settings.keepLocalRecentStickers),
            AyuGoldagramSettingEntry(setting: .hideGreetingStickers, value: settings.hideGreetingStickers)
        ]
        let sortedEntries = entries.filter { $0.setting != .copyGhost || !settings.usesSharedGhostSettings }.sorted()
        let initialScroll: ListViewScrollToItem?
        let target = focus == .copyGhost && settings.usesSharedGhostSettings ? AyuGoldagramSetting.sharedGhost : focus
        if let target, let index = sortedEntries.firstIndex(where: { $0.setting == target }) {
            initialScroll = ListViewScrollToItem(index: index, position: .top(0.0), animated: false, curve: .Default(duration: 0.0), directionHint: .Down)
        } else {
            initialScroll = nil
        }
        let listState = ItemListNodeState(presentationData: presentation, entries: sortedEntries, style: .blocks, initialScrollToItem: initialScroll, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    settingsController = controller
    return controller
}
