import Foundation
import Display
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import AccountContext
import Camera

private enum AyuRoundEffect: Int32, CaseIterable {
    case tvStatic
    case blobTrack

    var title: String {
        switch self {
        case .tvStatic:
            return "ТВ-шум (фронтальная камера)"
        case .blobTrack:
            return "Блоб-трекинг (основная камера)"
        }
    }

    var key: String {
        switch self {
        case .tvStatic:
            return AyuRoundEffects.tvStaticKey
        case .blobTrack:
            return AyuRoundEffects.blobTrackKey
        }
    }
}

private struct AyuRoundEffectsEntry: ItemListNodeEntry {
    let effect: AyuRoundEffect
    let value: Bool

    var section: ItemListSectionId {
        return 0
    }

    var stableId: Int32 {
        return self.effect.rawValue
    }

    static func < (lhs: AyuRoundEffectsEntry, rhs: AyuRoundEffectsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let update = arguments as! ((AyuRoundEffect, Bool) -> Void)
        return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: self.effect.title, value: self.value, sectionId: self.section, style: .blocks, updated: { value in
            update(self.effect, value)
        })
    }
}

public func ayuRoundEffectsController(context: AccountContext) -> ViewController {
    let entries = {
        return AyuRoundEffect.allCases.map { effect in
            return AyuRoundEffectsEntry(effect: effect, value: UserDefaults.standard.bool(forKey: effect.key))
        }
    }
    let entriesPromise = ValuePromise(entries(), ignoreRepeated: true)
    let update: (AyuRoundEffect, Bool) -> Void = { effect, value in
        UserDefaults.standard.set(value, forKey: effect.key)
        entriesPromise.set(entries())
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, entriesPromise.get())
    |> map { presentationData, entries -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Эффекты кружков"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, update))
    }
    return ItemListController(context: context, state: signal)
}
