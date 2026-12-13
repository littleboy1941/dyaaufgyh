import AccountContext
import Display
import ItemListUI
import LocalizedPeerData
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

private let ayuArchiveCategories: [(AyuArchiveChatTypes, String)] = [
    (.privateChats, "Личные чаты"),
    (.botChats, "Чаты с ботами"),
    (.privateGroups, "Частные группы"),
    (.publicGroups, "Публичные группы"),
    (.privateChannels, "Частные каналы"),
    (.publicChannels, "Публичные каналы"),
    (.botsInGroups, "Боты в группах")
]

private struct AyuArchiveExclusionsArguments {
    let setMode: (Bool) -> Void
    let toggle: (AyuArchiveChatTypes) -> Void
    let add: () -> Void
    let remove: (EnginePeer.Id) -> Void
}

private enum AyuArchiveExclusionsEntry: ItemListNodeEntry {
    case mode(Bool, Bool)
    case info(String)
    case header(Bool)
    case category(AyuArchiveChatTypes, String, Bool)
    case add
    case peer(EnginePeer.Id, String)

    var stableId: Int64 {
        switch self {
        case let .mode(selectedOnly, _): return selectedOnly ? -299 : -300
        case .info: return -298
        case .header: return -297
        case let .category(type, _, _): return -200 + Int64(type.rawValue)
        case .add: return -1
        case let .peer(id, _): return id.toInt64()
        }
    }

    var section: ItemListSectionId {
        switch self {
        case .mode, .info: return 0
        case .header, .category: return 1
        case .add, .peer: return 2
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuArchiveExclusionsArguments
        switch self {
        case let .mode(selectedOnly, checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: selectedOnly ? "Только выбранные чаты" : "Все чаты", style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.setMode(selectedOnly)
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .header(selectedOnly):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: selectedOnly ? "Всегда сохранять" : "Никогда не сохранять", sectionId: self.section)
        case let .category(type, title, checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.toggle(type)
            })
        case .add:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Добавить чат", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.add)
        case let .peer(id, title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Убрать «\(title)» из списка", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.remove(id)
            })
        }
    }
}

func ayuArchiveExclusionsController(context: AccountContext, initial: AyuArchiveSelection) -> ViewController {
    weak var editor: ItemListController?
    var draft = initial
    var committing = false
    var finished = false
    let selection = ValuePromise(initial, ignoreRepeated: true)

    func change(_ update: (inout AyuArchiveSelection) -> Void) {
        guard !committing && !finished else { return }
        update(&draft)
        selection.set(draft)
    }

    func apply() {
        guard !committing && !finished else { return }
        committing = true
        let value = draft
        let _ = (context.engine.ayuUpdateSettings { previous in
            guard previous.archiveSelection == initial else { return previous }
            var settings = previous
            settings.archiveSelection = value
            return settings
        } |> deliverOnMainQueue).startStandalone(completed: {
            let _ = (context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { settings in
                finished = true
                committing = false
                guard settings.archiveSelection == value else {
                    editor?.present(textAlertController(context: context, title: "Список не сохранён", text: "Настройки изменились. Откройте список заново.", actions: [
                        TextAlertAction(type: .defaultAction, title: "Закрыть", action: { editor?.dismiss() })
                    ]), in: .window(.root))
                    return
                }
                editor?.dismiss()
            })
        })
    }

    let arguments = AyuArchiveExclusionsArguments(setMode: { selectedOnly in
        change { $0.onlySelected = selectedOnly }
    }, toggle: { type in
        change { $0.activeTypes.formSymmetricDifference(type) }
    }, add: {
        guard let editor, !committing && !finished else { return }
        let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: context,
            filter: [.excludeSecretChats, .excludeSavedMessages, .excludeRecent, .doNotSearchMessages],
            hasContactSelector: false,
            hasGlobalSearch: false,
            title: "Добавить чат",
            selectForumThreads: false,
            excludedPeerIds: draft.activePeers.union([context.account.peerId])
        ))
        picker.peerSelected = { [weak picker] peer, threadId in
            guard let picker, !picker.inProgress, threadId == nil, peer.id != context.account.peerId else { return }
            switch peer {
            case .user, .legacyGroup, .channel: break
            case .community, .secretChat: return
            }
            picker.inProgress = true
            change { _ = $0.activePeers.insert(peer.id) }
            picker.dismiss()
        }
        editor.push(picker)
    }, remove: { id in
        change { _ = $0.activePeers.remove(id) }
    })

    let state = selection.get()
    |> mapToSignal { value -> Signal<(AyuArchiveSelection, [EnginePeer.Id: EnginePeer?]), NoError> in
        guard !value.activePeers.isEmpty else { return .single((value, [:])) }
        return context.engine.data.subscribe(EngineDataMap(value.activePeers.map(TelegramEngine.EngineData.Item.Peer.Peer.init(id:))))
        |> map { (value, $0) }
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, state)
    |> map { data, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let (value, peers) = state
        let info: String
        if value.onlySelected {
            if value.activeTypes.isEmpty && value.activePeers.isEmpty {
                info = "Новые удаления и правки не сохраняются. Выберите тип чата или добавьте чат."
            } else {
                info = "Новые удаления и правки сохраняются только в выбранных чатах и категориях. Основные переключатели записи и ограничения вложений продолжают действовать."
            }
        } else {
            info = "Выбранные чаты и категории исключены из записи удалений и правок. Для удалений также действуют настройки типов чатов на предыдущем экране."
        }
        var entries: [AyuArchiveExclusionsEntry] = [
            .mode(false, !value.onlySelected), .mode(true, value.onlySelected), .info(info), .header(value.onlySelected)
        ]
        for (type, title) in ayuArchiveCategories {
            entries.append(.category(type, title, value.activeTypes.contains(type)))
        }
        entries.append(.add)
        for id in value.activePeers {
            let title = (peers[id] ?? nil)?.displayTitle(strings: data.strings, displayOrder: data.nameDisplayOrder)
            entries.append(.peer(id, title.flatMap { $0.isEmpty ? nil : $0 } ?? "Чат \(id.toInt64())"))
        }
        let presentation = ItemListPresentationData(data)
        let done = ItemListNavigationButton(content: .text(data.strings.Common_Done), style: .bold, enabled: value != initial, action: apply)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Исключения архива"), leftNavigationButton: nil, rightNavigationButton: done, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: presentation, entries: entries.sorted(), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    editor = controller
    controller.attemptNavigation = { proceed in
        guard !committing else { return false }
        guard !finished, draft != initial else { return true }
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        editor?.present(textAlertController(context: context, title: "Сохранить изменения?", text: "Изменились правила записи удалений и правок.", actions: [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: "Выйти без сохранения", action: proceed),
            TextAlertAction(type: .defaultAction, title: "Сохранить", action: apply)
        ], actionLayout: .vertical), in: .window(.root))
        return false
    }
    return controller
}
