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

    var title: String {
        switch self {
        case .tvStatic:
            return "ТВ-шум (фронтальная камера)"
        case .blobTrack:
            return "Блоб-трекинг (основная камера)"
        case .saveEditHistory:
            return "Сохранять историю правок"
        }
    }

    var roundEffectKey: String? {
        switch self {
        case .tvStatic:
            return AyuRoundEffects.tvStaticKey
        case .blobTrack:
            return AyuRoundEffects.blobTrackKey
        case .saveEditHistory:
            return nil
        }
    }
}

private struct AyuGoldagramSettingEntry: ItemListNodeEntry {
    let setting: AyuGoldagramSetting
    let value: Bool

    var section: ItemListSectionId {
        return self.setting == .saveEditHistory ? 1 : 0
    }

    var stableId: Int32 {
        return self.setting.rawValue
    }

    static func < (lhs: AyuGoldagramSettingEntry, rhs: AyuGoldagramSettingEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let update = arguments as! ((AyuGoldagramSetting, Bool) -> Void)
        return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: self.setting.title, value: self.value, sectionId: self.section, style: .blocks, updated: { value in
            update(self.setting, value)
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
    let update: (AyuGoldagramSetting, Bool) -> Void = { setting, value in
        if let key = setting.roundEffectKey {
            UserDefaults.standard.set(value, forKey: key)
            roundEntriesPromise.set(roundEntries())
        } else {
            let _ = context.engine.ayuUpdateSettings { settings in
                var settings = settings
                settings.saveEditHistory = value
                return settings
            }.start()
        }
    }
    let signal = combineLatest(
        queue: .mainQueue(),
        context.sharedContext.presentationData,
        roundEntriesPromise.get(),
        context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
    )
    |> map { presentationData, roundEntries, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Goldagram"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let entries = roundEntries + [AyuGoldagramSettingEntry(setting: .saveEditHistory, value: settings.saveEditHistory)]
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, update))
    }
    return ItemListController(context: context, state: signal)
}
