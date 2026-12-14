import Foundation
import UIKit
import AccountContext
import Display
import ItemListUI
import PeerNameColorItem
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

private struct AyuFolderPositionEntry: ItemListNodeEntry {
    let position: Int?
    let title: String
    let selected: Bool
    var section: ItemListSectionId { return 0 }
    var stableId: Int { return self.position ?? -1 }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let select = arguments as! (Int?) -> Void
        return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: self.title, style: .left, checked: self.selected, zeroSeparatorInsets: false, sectionId: self.section, action: {
            select(self.position)
        })
    }
}

func ayuAllChatsPositionController(context: AccountContext) -> ViewController {
    let select: (Int?) -> Void = { position in
        let _ = context.engine.ayuUpdateSettings { previous in
            var settings = previous
            settings.ayuAllChatsPosition = position
            return settings
        }.startStandalone()
    }
    let options = context.engine.data.subscribe(
        TelegramEngine.EngineData.Item.Configuration.Ayu(),
        TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId),
        TelegramEngine.EngineData.Item.Configuration.UserLimits(isPremium: false)
    )
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, context.engine.peers.updatedChatListFilters(), options)
    |> map { presentationData, filters, options -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let (settings, peer, limits) = options
        let presentation = ItemListPresentationData(presentationData)
        let folders = filters.compactMap { filter -> String? in
            guard case let .filter(id, title, _, _) = filter else { return nil }
            return settings.localFolderLabels[id]?.replacing(title).text ?? title.text
        }
        let limit = peer?.isPremium == true ? folders.count : min(folders.count, max(0, Int(limits.maxFoldersCount)))
        let selected = settings.ayuAllChatsPosition.map { $0 == Int.max ? Int.max : min(max(0, $0), limit) }
        var entries = [
            AyuFolderPositionEntry(position: nil, title: "Как в Telegram", selected: selected == nil),
            AyuFolderPositionEntry(position: 0, title: "В начале", selected: selected == 0)
        ]
        for (index, title) in folders.prefix(limit).enumerated() {
            entries.append(AyuFolderPositionEntry(position: index + 1, title: "После «\(title)»", selected: selected == index + 1))
        }
        entries.append(AyuFolderPositionEntry(position: Int.max, title: "Всегда в конце", selected: selected == Int.max))
        let state = ItemListControllerState(presentationData: presentation, title: .text("Вкладка «Все чаты»"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (state, (list, select))
    }
    return ItemListController(context: context, state: signal)
}

private enum AyuLocalFolderLabelsEntry: ItemListNodeEntry {
    enum Id: Hashable {
        case folder(Int32)
        case info
    }

    case folder(index: Int, id: Int32, title: ChatFolderTitle, appearance: AyuFolderAppearanceDraft)
    case info(String)

    var stableId: Id {
        switch self {
        case let .folder(_, id, _, _): return .folder(id)
        case .info: return .info
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.folder(lhsIndex, _, _, _), .folder(rhsIndex, _, _, _)):
            return lhsIndex < rhsIndex
        case (.folder, .info):
            return true
        default:
            return false
        }
    }

    var section: ItemListSectionId { return 0 }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch self {
        case let .folder(_, id, title, appearance):
            let open = arguments as! (Int32, ChatFolderTitle, AyuFolderAppearanceDraft) -> Void
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title.text, label: appearance.text, sectionId: self.section, style: .blocks, action: { open(id, title, appearance) })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

private struct AyuFolderAppearanceDraft: Equatable {
    var text: String
    var color: PeerNameColor?
}

private struct AyuFolderAppearanceArguments {
    let updateText: (String) -> Void
    let updateColor: (PeerNameColor?) -> Void
    let save: () -> Void
}

private enum AyuFolderAppearanceEntry: ItemListNodeEntry {
    case text(value: String, placeholder: String)
    case color(PeerNameColors, PeerNameColor?)

    var section: ItemListSectionId {
        return self.stableId
    }

    var stableId: Int32 {
        switch self {
        case .text: return 0
        case .color: return 1
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! AyuFolderAppearanceArguments
        switch self {
        case let .text(value, placeholder):
            return ItemListSingleLineInputItem(
                presentationData: presentationData,
                systemStyle: .glass,
                title: NSAttributedString(),
                text: value,
                placeholder: placeholder,
                type: .regular(capitalization: true, autocorrection: false),
                returnKeyType: .done,
                clearType: .always,
                maxLength: AyuLocalFolderLabel.maximumLength,
                sectionId: self.section,
                textUpdated: actions.updateText,
                action: actions.save
            )
        case let .color(colors, selection):
            return PeerNameColorItem(
                theme: presentationData.theme,
                systemStyle: .glass,
                colors: colors,
                mode: .folderTag,
                displayEmptyColor: true,
                currentColor: selection,
                updated: actions.updateColor,
                sectionId: self.section,
                strings: presentationData.strings
            )
        }
    }
}

private func ayuLocalFolderLabelEditor(context: AccountContext, id: Int32, title: ChatFolderTitle, appearance: AyuFolderAppearanceDraft) -> ViewController {
    weak var controller: ItemListController?
    var draft = appearance
    var saving = false
    let draftValue = ValuePromise(draft, ignoreRepeated: true)
    let save: () -> Void = {
        let normalized = AyuLocalFolderLabel.normalized(draft.text)
        guard !saving, draft != appearance,
              normalized != nil || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        saving = true
        let _ = (context.engine.ayuSetLocalFolderLabel(id: id, originalTitle: title, text: normalized, color: draft.color)
        |> deliverOnMainQueue).startStandalone(next: { applied in
            saving = false
            guard let controller, controller.navigationController?.topViewController === controller else {
                return
            }
            if applied {
                controller.dismiss()
            } else {
                let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
                controller.present(textAlertController(context: context, title: nil, text: "Не удалось сохранить оформление. Откройте папку в списке ещё раз.", actions: [
                    TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
                ]), in: .window(.root))
            }
        })
    }
    let actions = AyuFolderAppearanceArguments(updateText: { value in
        draft.text = value
        draftValue.set(draft)
    }, updateColor: { value in
        draft.color = value
        draftValue.set(draft)
    }, save: save)
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, draftValue.get())
    |> map { presentationData, value -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let strings = presentationData.strings
        let canSave = value != appearance && (AyuLocalFolderLabel.normalized(value.text) != nil || value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let done = ItemListNavigationButton(content: .text(strings.Common_Done), style: .bold, enabled: canSave, action: save)
        let state = ItemListControllerState(presentationData: presentation, title: .text("Оформление вкладки"), leftNavigationButton: nil, rightNavigationButton: done, backNavigationButton: ItemListBackButton(title: strings.Common_Back))
        let entries: [AyuFolderAppearanceEntry] = [.text(value: value.text, placeholder: title.text), .color(context.peerNameColors, value.color)]
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (state, (list, actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

public func ayuLocalFolderLabelsController(context: AccountContext) -> ViewController {
    weak var controller: ItemListController?
    let open: (Int32, ChatFolderTitle, AyuFolderAppearanceDraft) -> Void = { id, title, appearance in
        controller?.push(ayuLocalFolderLabelEditor(context: context, id: id, title: title, appearance: appearance))
    }
    let labels = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
    |> map { $0.localFolderLabels }
    |> distinctUntilChanged
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, context.engine.peers.updatedChatListFilters(), labels)
    |> map { presentationData, folders, labels -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        var entries: [AyuLocalFolderLabelsEntry] = []
        for case let .filter(id, title, _, _) in folders {
            let label = labels[id]
            let text = label?.replacing(title).text ?? title.text
            let appearance = AyuFolderAppearanceDraft(text: text == title.text ? "" : text, color: label?.color(for: title))
            entries.append(.folder(index: entries.count, id: id, title: title, appearance: appearance))
        }
        entries.append(.info(entries.isEmpty ? "Сначала создайте папку чатов." : "Подписи и цвета видны только на этом устройстве. Пустая подпись возвращает название Telegram."))
        let state = ItemListControllerState(presentationData: presentation, title: .text("Подписи и цвета папок"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (state, (list, open))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}
