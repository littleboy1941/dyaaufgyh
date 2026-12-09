import Foundation
import Display
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import AccountContext
import Camera
import TelegramCore

private enum AyuGoldagramSetting: Int32 {
    case tvStatic
    case blobTrack
    case saveEditHistory
    case showMessageSeconds
    case hideSimilarChannels
    case messageFilters
    case disableAds

    var title: String {
        switch self {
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
            return "Скрывать рекламу в чатах"
        case .messageFilters:
            return "Фильтры сообщений"
        }
    }

    var roundEffectKey: String? {
        switch self {
        case .tvStatic:
            return AyuRoundEffects.tvStaticKey
        case .blobTrack:
            return AyuRoundEffects.blobTrackKey
        case .saveEditHistory, .showMessageSeconds, .hideSimilarChannels, .disableAds, .messageFilters:
            return nil
        }
    }

    var accountSettingKey: WritableKeyPath<AyuSettings, Bool>? {
        switch self {
        case .saveEditHistory:
            return \.saveEditHistory
        case .showMessageSeconds:
            return \.showMessageSeconds
        case .hideSimilarChannels:
            return \.hideSimilarChannels
        case .disableAds:
            return \.disableAds
        case .tvStatic, .blobTrack, .messageFilters:
            return nil
        }
    }
}

private struct AyuGoldagramSettingsArguments {
    let update: (AyuGoldagramSetting, Bool) -> Void
    let openFilters: () -> Void
}

private struct AyuGoldagramSettingEntry: ItemListNodeEntry {
    let setting: AyuGoldagramSetting
    let value: Bool

    var section: ItemListSectionId {
        switch self.setting {
        case .tvStatic, .blobTrack: return 0
        case .saveEditHistory, .showMessageSeconds, .hideSimilarChannels: return 1
        case .messageFilters, .disableAds: return 2
        }
    }

    var stableId: Int32 {
        return self.setting.rawValue
    }

    static func < (lhs: AyuGoldagramSettingEntry, rhs: AyuGoldagramSettingEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuGoldagramSettingsArguments
        if self.setting == .messageFilters {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, label: "", sectionId: self.section, style: .blocks, action: arguments.openFilters)
        }
        return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, value: self.value, sectionId: self.section, style: .blocks, updated: { value in
            arguments.update(self.setting, value)
        })
    }
}

public func ayuGoldagramSettingsController(context: AccountContext) -> ViewController {
    let roundEntries = {
        return [
            AyuGoldagramSettingEntry(setting: .tvStatic, value: UserDefaults.standard.bool(forKey: AyuRoundEffects.tvStaticKey)),
            AyuGoldagramSettingEntry(setting: .blobTrack, value: UserDefaults.standard.bool(forKey: AyuRoundEffects.blobTrackKey))
        ]
    }
    let roundEntriesPromise = ValuePromise(roundEntries(), ignoreRepeated: true)
    var openFilters: () -> Void = {}
    let arguments = AyuGoldagramSettingsArguments(update: { setting, value in
        if let key = setting.roundEffectKey {
            UserDefaults.standard.set(value, forKey: key)
            roundEntriesPromise.set(roundEntries())
        } else if let key = setting.accountSettingKey {
            let _ = context.engine.ayuUpdateSettings { settings in
                var settings = settings
                settings[keyPath: key] = value
                return settings
            }.start()
        }
    }, openFilters: {
        openFilters()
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
            AyuGoldagramSettingEntry(setting: .hideSimilarChannels, value: settings.hideSimilarChannels),
            AyuGoldagramSettingEntry(setting: .messageFilters, value: false),
            AyuGoldagramSettingEntry(setting: .disableAds, value: settings.disableAds)
        ]
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    openFilters = { [weak controller] in
        controller?.push(ayuMessageFiltersController(context: context))
    }
    return controller
}
