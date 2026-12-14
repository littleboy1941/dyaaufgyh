import AccountContext
import Display
import ItemListUI
import LocalizedPeerData
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

private struct AyuChatExclusionsArguments {
    let addTitle: String
    let managesSenders: Bool
    let add: (Set<EnginePeer.Id>) -> Void
    let select: (EnginePeer.Id, String) -> Void
}

private enum AyuChatExclusionsEntry: ItemListNodeEntry {
    enum Id: Hashable, Comparable {
        case add
        case peer(EnginePeer.Id)
        case info

        static func < (lhs: Id, rhs: Id) -> Bool {
            switch (lhs, rhs) {
            case (.add, .peer), (.add, .info), (.peer, .info):
                return true
            case let (.peer(lhs), .peer(rhs)):
                return lhs < rhs
            default:
                return false
            }
        }
    }

    case add(Set<EnginePeer.Id>)
    case peer(EnginePeer.Id, String)
    case info(String)

    var stableId: Id {
        switch self {
        case .add: return .add
        case let .peer(id, _): return .peer(id)
        case .info: return .info
        }
    }

    var section: ItemListSectionId { return 0 }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuChatExclusionsArguments
        switch self {
        case let .add(excludedPeers):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: arguments.addTitle, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.add(excludedPeers)
            })
        case let .peer(id, title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: arguments.managesSenders ? title : "Убрать «\(title)» из исключений", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.select(id, title)
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

func ayuChatExclusionsController(context: AccountContext, title: String, info: String, key: WritableKeyPath<AyuSettings, Set<EnginePeer.Id>>) -> ViewController {
    let ids = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
    |> map { $0[keyPath: key] }
    return ayuPeerSelectionList(context: context, title: title, info: info, ids: ids, allowsSecretChats: key == \AyuSettings.ghostTypingExceptions, managesSenders: false) { id, add in
        let _ = context.engine.ayuUpdateSettings { settings in
            var settings = settings
            if add {
                settings[keyPath: key].insert(id)
            } else {
                settings[keyPath: key].remove(id)
            }
            return settings
        }.startStandalone()
    }
}

func ayuHiddenSendersController(context: AccountContext) -> ViewController {
    let ids = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
    |> map { filters -> Set<EnginePeer.Id> in
        return Set(filters.hiddenSenderIds.compactMap { raw -> EnginePeer.Id? in
            guard raw > 0, raw <= 0x07ff_ffff_ffff_ffff, ((raw >> 32) & 7) <= 2 else { return nil }
            return EnginePeer.Id(raw)
        })
    }
    let info = "Когда фильтры включены, скрываются сообщения выбранных авторов в других чатах, пересылки с известным автором и ответы через выбранных ботов. Прямой диалог остаётся видимым. Блокировки Telegram не меняются."
    return ayuPeerSelectionList(context: context, title: "Скрытые отправители", info: info, ids: ids, allowsSecretChats: false, managesSenders: true) { id, add in
        let _ = context.engine.ayuUpdateMessageFilters { filters in
            var filters = filters
            if add {
                filters.hiddenSenderIds.insert(id.toInt64())
            } else {
                filters.hiddenSenderIds.remove(id.toInt64())
            }
            return filters
        }.startStandalone()
    }
}

private func ayuPeerSelectionList(context: AccountContext, title: String, info: String, ids: Signal<Set<EnginePeer.Id>, NoError>, allowsSecretChats: Bool, managesSenders: Bool, update: @escaping (EnginePeer.Id, Bool) -> Void) -> ViewController {
    weak var controller: ItemListController?
    let addTitle = managesSenders ? "Добавить отправителя" : "Исключить чат"
    let arguments = AyuChatExclusionsArguments(addTitle: addTitle, managesSenders: managesSenders, add: { excludedPeers in
        guard let controller else {
            return
        }
        let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: context,
            filter: allowsSecretChats
                ? [.excludeSavedMessages, .excludeRecent, .doNotSearchMessages]
                : [.excludeSecretChats, .excludeSavedMessages, .excludeRecent, .doNotSearchMessages],
            hasContactSelector: false,
            hasGlobalSearch: managesSenders,
            title: addTitle,
            selectForumThreads: false,
            excludedPeerIds: excludedPeers.union([context.account.peerId])
        ))
        picker.peerSelected = { [weak picker] peer, threadId in
            guard let picker, !picker.inProgress, threadId == nil, peer.id != context.account.peerId else {
                return
            }
            switch peer {
            case .user, .legacyGroup, .channel:
                break
            case .secretChat:
                guard allowsSecretChats else { return }
            case .community:
                return
            }
            picker.inProgress = true
            update(peer.id, true)
            picker.dismiss()
        }
        controller.push(picker)
    }, select: { peerId, title in
        guard managesSenders else {
            update(peerId, false)
            return
        }
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        |> deliverOnMainQueue).startStandalone(next: { peer in
            guard let controller else { return }
            var actions: [TextAlertAction] = []
            if let peer {
                if case .user = peer {
                    actions.append(TextAlertAction(type: .genericAction, title: "Открыть профиль", action: { [weak controller] in
                        Task { @MainActor [weak controller] in
                            guard let controller else { return }
                            context.sharedContext.pushPeerInfoController(context: context, peer: peer, source: controller, push: { [weak controller] info in
                                controller?.push(info)
                            })
                        }
                    }))
                } else {
                    actions.append(TextAlertAction(type: .genericAction, title: "Открыть чат", action: { [weak controller] in
                        guard let navigation = controller?.navigationController as? NavigationController else { return }
                        context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigation, context: context, chatLocation: .peer(peer)))
                    }))
                }
            }
            actions.append(TextAlertAction(type: .genericAction, title: "Убрать из скрытых", action: { update(peerId, false) }))
            actions.append(TextAlertAction(type: .genericAction, title: "Отмена", action: {}))
            controller.present(textAlertController(context: context, title: nil, text: title, actions: actions), in: .window(.root))
        })
    })

    let excludedPeers = ids
    |> distinctUntilChanged
    |> mapToSignal { ids -> Signal<(Set<EnginePeer.Id>, [EnginePeer.Id: EnginePeer?]), NoError> in
        if ids.isEmpty {
            return .single((ids, [:]))
        }
        return context.engine.data.subscribe(EngineDataMap(ids.map(TelegramEngine.EngineData.Item.Peer.Peer.init(id:))))
        |> map { (ids, $0) }
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, excludedPeers)
    |> map { presentationData, excluded -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let (ids, peers) = excluded
        var entries: [AyuChatExclusionsEntry] = [.add(ids)]
        for id in ids.sorted() {
            let title = (peers[id] ?? nil)?.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
            entries.append(.peer(id, title.flatMap { $0.isEmpty ? nil : $0 } ?? "Чат \(id.toInt64())"))
        }
        entries.append(.info(info))
        let presentation = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}
