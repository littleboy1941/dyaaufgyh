import Foundation
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import ItemListUI
import TelegramPresentationData
import LocalizedPeerData
import PresentationDataUtils
import LegacyMediaPickerUI

private let ayuFilterImportQueue = Queue(name: "Goldagram.AndroidFilterImport", qos: .userInitiated)

private enum AyuFilterImportFileError: Error {
    case unreadable
}

private func readAyuFilterImportFile(_ url: URL) throws -> Data {
    let hasSecurityAccess = url.startAccessingSecurityScopedResource()
    defer {
        if hasSecurityAccess {
            url.stopAccessingSecurityScopedResource()
        }
    }

    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var result: Result<Data, Error> = .failure(AyuFilterImportFileError.unreadable)
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedUrl in
        result = Result {
            let values = try coordinatedUrl.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw AyuFilterImportFileError.unreadable
            }
            let limit = AyuAndroidFilterImport.maximumFileSize
            if let fileSize = values.fileSize, fileSize > limit {
                throw AyuAndroidFilterImport.Error.fileTooLarge
            }
            let file = try FileHandle(forReadingFrom: coordinatedUrl)
            defer {
                try? file.close()
            }
            var data = Data()
            while data.count <= limit {
                guard let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !chunk.isEmpty else {
                    return data
                }
                data.append(chunk)
            }
            throw AyuAndroidFilterImport.Error.fileTooLarge
        }
    }
    if let coordinationError {
        throw coordinationError
    }
    return try result.get()
}

private func ayuFilterImportErrorText(_ error: Error) -> String {
    guard let importError = error as? AyuAndroidFilterImport.Error else {
        return "Не удалось прочитать файл. Попробуйте выбрать его ещё раз."
    }
    switch importError {
    case .fileTooLarge:
        return "Файл больше 1 МБ."
    case .unsupportedVersion:
        return "Поддерживается формат экспорта фильтров AyuGram Android версии 2."
    case .tooManyRules:
        return "В файле слишком много записей. Выберите меньший файл."
    case .invalidFormat:
        return "В файле не удалось прочитать список фильтров AyuGram Android."
    }
}

func presentAyuAndroidFilterImport(context: AccountContext, from controller: ViewController, finished: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let picker = legacyICloudFilePicker(theme: presentationData.theme, documentTypes: ["public.json", "public.plain-text"], completion: { [weak controller] urls in
        guard let url = urls.first, controller != nil else {
            finished()
            return
        }
        ayuFilterImportQueue.async {
            let imported = Result {
                try AyuAndroidFilterImport(data: readAyuFilterImportFile(url))
            }
            switch imported {
            case let .success(imported):
                Queue.mainQueue().async { [weak controller] in
                    guard let controller, controller.navigationController?.topViewController === controller else {
                        finished()
                        return
                    }
                    if imported.chatGroups.isEmpty {
                        let _ = (ayuAndroidFilterImportPreview(context: context, imported: imported, selectedPeers: [:])
                        |> deliverOnMainQueue).start(next: { [weak controller] preview, _ in
                            finished()
                            guard let controller, controller.navigationController?.topViewController === controller else {
                                return
                            }
                            presentAyuAndroidFilterImportPreview(context: context, from: controller, preview: preview, applied: {})
                        })
                    } else {
                        finished()
                        controller.push(ayuAndroidFilterMappingController(context: context, imported: imported))
                    }
                }
            case let .failure(error):
                let message = ayuFilterImportErrorText(error)
                Queue.mainQueue().async { [weak controller] in
                    finished()
                    guard let controller, controller.viewIfLoaded?.window != nil else {
                        return
                    }
                    controller.present(textAlertController(context: context, title: "Импорт фильтров", text: message, actions: [
                        TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
                    ]), in: .window(.root))
                }
            }
        }
    })
    controller.present(picker, in: .window(.root))
}

private func ayuAndroidFilterImportPreview(context: AccountContext, imported: AyuAndroidFilterImport, selectedPeers: [Int64: EnginePeer]) -> Signal<(AyuAndroidFilterImportPreview, [Int64: EnginePeer]), NoError> {
    let chatIndices = EngineDataMap(selectedPeers.values.map { TelegramEngine.EngineData.Item.Messages.ChatListIndex(id: $0.id) })
    return context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AyuFilters(), chatIndices)
    |> deliverOn(ayuFilterImportQueue)
    |> map { filters, indices in
        let availablePeers = selectedPeers.filter { entry in
            if let index = indices[entry.value.id] {
                return index != nil
            }
            return false
        }
        let peerIdsByDialogId = availablePeers.mapValues { $0.id.toInt64() }
        return (imported.preview(against: filters, peerIdsByDialogId: peerIdsByDialogId), availablePeers)
    }
}

private func presentAyuAndroidFilterImportPreview(context: AccountContext, from controller: ViewController, preview: AyuAndroidFilterImportPreview, applied: @escaping () -> Void) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    let sharedRulesCount = preview.additions.filter { $0.peerId == nil }.count
    let summary = """
    К добавлению
    Общие фильтры — \(sharedRulesCount)
    Фильтры чатов — \(preview.additions.count - sharedRulesCount)
    Исключения для чатов — \(preview.exclusionAdditions.count)

    Пропущено
    Точные повторы — \(preview.duplicateCount)
    Конфликты — \(preview.conflictCount)
    Неподдерживаемые правила — \(preview.invalidCount)
    Фильтры без выбранного чата — \(preview.chatRuleCount)
    Исключения для чатов — \(preview.exclusionCount)
    Команды удаления — \(preview.removalCount)
    """
    let actions: [TextAlertAction]
    if preview.additions.isEmpty && preview.exclusionAdditions.isEmpty {
        actions = [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]
    } else {
        actions = [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .defaultAction, title: "Добавить", action: {
                let _ = (context.engine.ayuUpdateMessageFilters {
                    AyuAndroidFilterImport.applying(preview, to: $0)
                } |> deliverOnMainQueue).start(completed: applied)
            })
        ]
    }
    controller.present(textAlertController(context: context, title: "Импорт фильтров", text: summary, actions: actions), in: .window(.root))
}

private struct AyuAndroidFilterMappingState: Equatable {
    var selectedPeers: [Int64: EnginePeer] = [:]
    var isChecking = false
}

private enum AyuAndroidFilterMappingEntry: ItemListNodeEntry {
    case help
    case chat(index: Int, dialogId: Int64, title: String, detail: String)

    var section: ItemListSectionId {
        return 0
    }

    var stableId: AnyHashable {
        switch self {
        case .help:
            return "help"
        case let .chat(_, dialogId, _, _):
            return dialogId
        }
    }

    private var order: Int {
        switch self {
        case .help:
            return -1
        case let .chat(index, _, _, _):
            return index
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.order < rhs.order
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch self {
        case .help:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Выберите чат Goldagram для каждой строки, которую хотите перенести."), sectionId: self.section)
        case let .chat(_, dialogId, title, detail):
            let selectChat = arguments as! (Int64) -> Void
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: detail, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, action: {
                selectChat(dialogId)
            })
        }
    }
}

private func ayuAndroidFilterMappingController(context: AccountContext, imported: AyuAndroidFilterImport) -> ViewController {
    var state = AyuAndroidFilterMappingState()
    let statePromise = ValuePromise(state, ignoreRepeated: true)
    var chooseChat: (Int64) -> Void = { _ in }
    var checkImport: () -> Void = {}
    let selectChat: (Int64) -> Void = { dialogId in
        chooseChat(dialogId)
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, statePromise.get())
    |> map { presentationData, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let next = ItemListNavigationButton(content: .text(state.isChecking ? "Проверка…" : "Проверить"), style: .bold, enabled: !state.isChecking, action: {
            checkImport()
        })
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Чаты из AyuGram Android"), leftNavigationButton: nil, rightNavigationButton: next, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        var entries: [AyuAndroidFilterMappingEntry] = [.help]
        for (index, group) in imported.chatGroups.enumerated() {
            let dialogTitle = "ID \(group.dialogId)"
            let title = group.usernameHint.map { "\($0) · \(dialogTitle)" } ?? dialogTitle
            let selectedTitle: String
            if let peer = state.selectedPeers[group.dialogId] {
                let name = peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                let selectedId = "ID \(peer.id.id)"
                selectedTitle = name.isEmpty ? selectedId : "\(name) · \(selectedId)"
            } else {
                selectedTitle = "Выбрать чат"
            }
            let detail = "\(selectedTitle)\nФильтры — \(group.ruleCount) · Исключения — \(group.exclusionCount)"
            entries.append(.chat(index: index, dialogId: group.dialogId, title: title, detail: detail))
        }
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (list, selectChat))
    }
    let controller = ItemListController(context: context, state: signal)

    func updateState(_ update: (inout AyuAndroidFilterMappingState) -> Void) {
        update(&state)
        statePromise.set(state)
    }

    chooseChat = { [weak controller] dialogId in
        guard let controller, !state.isChecking else {
            return
        }
        let launchPicker = { [weak controller] in
            guard let controller else {
                return
            }
            let excludedPeers = Set(state.selectedPeers.compactMap { id, peer in id == dialogId ? nil : peer.id })
            let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
                context: context,
                filter: [.excludeSecretChats, .excludeRecent, .doNotSearchMessages],
                hasContactSelector: false,
                hasGlobalSearch: false,
                title: "Чат Goldagram для ID \(dialogId)",
                selectForumThreads: false,
                excludedPeerIds: excludedPeers
            ))
            picker.peerSelected = { [weak picker] peer, threadId in
                guard let picker, !picker.inProgress else {
                    return
                }
                if excludedPeers.contains(peer.id) {
                    presentAyuAndroidFilterMappingError(context: context, from: picker, text: "Этот чат уже выбран для другой строки.")
                    return
                }
                let namespace = peer.id.namespace
                guard threadId == nil, namespace == Namespaces.Peer.CloudUser || namespace == Namespaces.Peer.CloudGroup || namespace == Namespaces.Peer.CloudChannel else {
                    presentAyuAndroidFilterMappingError(context: context, from: picker, text: "Выберите обычный чат, группу или канал.")
                    return
                }
                picker.inProgress = true
                let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Messages.ChatListIndex(id: peer.id))
                |> deliverOnMainQueue).start(next: { [weak picker] chatListIndex in
                    guard let picker, picker.navigationController?.topViewController === picker else {
                        return
                    }
                    picker.inProgress = false
                    guard chatListIndex != nil else {
                        presentAyuAndroidFilterMappingError(context: context, from: picker, text: "Выберите чат из списка уже открытых чатов.")
                        return
                    }
                    updateState { $0.selectedPeers[dialogId] = peer }
                    picker.dismiss()
                })
            }
            controller.push(picker)
        }
        if state.selectedPeers[dialogId] == nil {
            launchPicker()
        } else {
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            controller.present(textAlertController(context: context, title: "Чат для ID \(dialogId)", text: "Можно сменить чат или пропустить эту строку.", actions: [
                TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
                TextAlertAction(type: .genericAction, title: "Пропустить", action: {
                    updateState { $0.selectedPeers[dialogId] = nil }
                }),
                TextAlertAction(type: .defaultAction, title: "Сменить чат", action: launchPicker)
            ], actionLayout: .vertical), in: .window(.root))
        }
    }
    checkImport = { [weak controller] in
        guard let controller, !state.isChecking else {
            return
        }
        updateState { $0.isChecking = true }
        let _ = (ayuAndroidFilterImportPreview(context: context, imported: imported, selectedPeers: state.selectedPeers)
        |> deliverOnMainQueue).start(next: { [weak controller] preview, availablePeers in
            updateState {
                $0.isChecking = false
                $0.selectedPeers = availablePeers
            }
            guard let controller, controller.navigationController?.topViewController === controller else {
                return
            }
            presentAyuAndroidFilterImportPreview(context: context, from: controller, preview: preview, applied: { [weak controller] in
                controller?.dismiss()
            })
        })
    }
    return controller
}

private func presentAyuAndroidFilterMappingError(context: AccountContext, from controller: ViewController, text: String) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: "Выбор чата", text: text, actions: [
        TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
    ]), in: .window(.root))
}
