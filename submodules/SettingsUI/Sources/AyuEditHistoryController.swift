import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import TelegramStringFormatting
import TinyThumbnail

// AyuGram: previous versions of an edited message (message context menu ▸ Edit history)

private struct AyuEditHistoryArguments {
    let updateQuery: (String) -> Void
    let endSearchEditing: () -> Void
    let requestClear: () -> Void
    let openPhoto: (Int32, Int64) -> Void
    let openFile: (Int32, Int64) -> Void
}

private enum AyuEditHistoryListEntry: ItemListNodeEntry {
    case search(query: String)
    case versionHeader(index: Int32, title: String)
    case versionText(index: Int32, text: String)
    case versionReactions(index: Int32, text: String)
    case versionPhoto(index: Int32, date: Int32, photoId: Int64?, thumbnail: Data?)
    case versionFile(index: Int32, date: Int32, fileId: Int64, title: String)
    case notice(String)
    case clear

    var section: ItemListSectionId {
        switch self {
        case let .versionHeader(index, _), let .versionText(index, _), let .versionPhoto(index, _, _, _), let .versionReactions(index, _), let .versionFile(index, _, _, _):
            return index
        case .search:
            return 0
        case .notice:
            return Int32.max - 1
        case .clear:
            return Int32.max
        }
    }

    var stableId: Int32 {
        switch self {
        case let .versionHeader(index, _):
            return index * 5
        case let .versionText(index, _):
            return index * 5 + 1
        case let .versionPhoto(index, _, _, _):
            return index * 5 + 2
        case let .versionFile(index, _, _, _):
            return index * 5 + 3
        case let .versionReactions(index, _):
            return index * 5 + 4
        case .search:
            return 0
        case .notice:
            return Int32.max - 1
        case .clear:
            return Int32.max
        }
    }

    static func <(lhs: AyuEditHistoryListEntry, rhs: AyuEditHistoryListEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuEditHistoryArguments
        switch self {
        case let .search(query):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: query, placeholder: "Поиск по сохранённым версиям", type: .regular(capitalization: false, autocorrection: false), returnKeyType: .search, clearType: .always, sectionId: self.section, textUpdated: arguments.updateQuery, action: arguments.endSearchEditing)
        case let .versionHeader(_, title):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: title, sectionId: self.section)
        case let .versionText(_, text):
            return ItemListMultilineTextItem(presentationData: presentationData, text: text.isEmpty ? "(без текста)" : text, enabledEntityTypes: [], sectionId: self.section, style: .blocks)
        case let .versionPhoto(_, date, photoId, thumbnail):
            if let photoId {
                return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: thumbnail.flatMap(ayuArchivePhotoPreviewIcon), title: "Открыть прежнее фото", label: "", sectionId: self.section, style: .blocks, action: {
                    arguments.openPhoto(date, photoId)
                })
            }
            return ayuArchivePhotoPreviewItem(presentationData: presentationData, thumbnail: thumbnail, title: "Эскиз прежнего фото", section: self.section)
        case let .versionFile(_, date, fileId, title):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openFile(date, fileId)
            })
        case let .versionReactions(_, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .notice(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .clear:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Очистить историю этого сообщения", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.requestClear)
        }
    }
}

private func ayuArchivePhotoPreviewIcon(_ thumbnail: Data) -> UIImage? {
    let image = (3 ... 2048).contains(thumbnail.count) ? decodeTinyThumbnail(data: thumbnail).flatMap { UIImage(data: $0) } : nil
    return image.flatMap { image in
        let size = image.size.aspectFitted(CGSize(width: 32, height: 32))
        return generateScaledImage(image: image, size: size, opaque: false)
    }
}

func ayuArchivePhotoPreviewItem(presentationData: ItemListPresentationData, thumbnail: Data?, title: String, section: ItemListSectionId) -> ListViewItem {
    let icon = thumbnail.flatMap(ayuArchivePhotoPreviewIcon)
    return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: icon, title: title, label: "", sectionId: section, style: .blocks, disclosureStyle: .none, action: nil)
}

func ayuArchiveReactionSummary(_ reactions: [MessageReaction]?) -> String? {
    guard let reactions, !reactions.isEmpty else {
        return nil
    }
    let text = reactions.map { reaction -> String in
        let icon: String
        switch reaction.value {
        case let .builtin(value): icon = value
        case .custom: icon = "Свой эмодзи"
        case .stars: icon = "⭐️"
        }
        return "\(icon) \(reaction.count)"
    }.joined(separator: " · ")
    return "Реакции · \(text)"
}

private func ayuEditHistoryEntries(presentationData: PresentationData, history: [AyuEditHistoryEntry], currentMessage: EngineMessage?, canShowSnapshots: Bool, query: String) -> [AyuEditHistoryListEntry] {
    guard canShowSnapshots else {
        return [.notice("История этого сообщения сейчас недоступна.")]
    }
    if history.isEmpty {
        return [.notice("Сохранённых версий нет.")]
    }

    let searchText = query.trimmingCharacters(in: .whitespacesAndNewlines)
    func matches(_ text: String) -> Bool {
        return searchText.isEmpty || text.range(of: searchText, options: .caseInsensitive) != nil
    }

    var entries: [AyuEditHistoryListEntry] = [.search(query: query)]
    let canShowMedia = currentMessage?.ayuCanShowEditMedia ?? true
    // Show the current text only in the unfiltered list.
    if searchText.isEmpty, let currentMessage {
        var date = currentMessage.timestamp
        if let edited = currentMessage.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute {
            date = edited.date
        }
        let dateString = stringForFullDate(timestamp: date, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
        let version = currentMessage.attributes.contains(where: { $0 is AyuDeletedMessageAttribute }) ? "ДО УДАЛЕНИЯ" : "СЕЙЧАС"
        entries.append(.versionHeader(index: 1, title: "\(version) · \(dateString)".uppercased()))
        entries.append(.versionText(index: 1, text: currentMessage.text))
    }
    for (offset, version) in history.reversed().enumerated() {
        let file = version.file ?? version.video
        guard matches(version.text) || (canShowMedia && matches(file?.displayName ?? "")) else { continue }
        let index = Int32(offset) + 2
        let dateString = stringForFullDate(timestamp: version.date, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
        entries.append(.versionHeader(index: index, title: dateString.uppercased()))
        entries.append(.versionText(index: index, text: version.text))
        if canShowMedia, version.photo != nil || version.photoPreview != nil {
            entries.append(.versionPhoto(index: index, date: version.date, photoId: version.photo?.id, thumbnail: version.photoPreview?.thumbnail))
        }
        if canShowMedia, let file {
            let title = version.file?.displayName ?? "Открыть прежнее видео"
            entries.append(.versionFile(index: index, date: version.date, fileId: file.id, title: title))
        }
        if let summary = ayuArchiveReactionSummary(version.reactions) {
            entries.append(.versionReactions(index: index, text: summary))
        }
    }
    if entries.count == 1 {
        entries.append(.notice("Совпадений нет."))
    }
    entries.append(.clear)
    return entries
}

public func ayuEditHistoryController(context: AccountContext, messageId: EngineMessage.Id) -> ViewController {
    let query = ValuePromise("", ignoreRepeated: true)
    let mediaLoader = AyuArchiveMediaLoader()
    weak var controller: ItemListController?
    let requestClear: () -> Void = {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        controller?.present(textAlertController(context: context, title: "Очистить историю?", text: "С устройства будут удалены только сохранённые правки этого сообщения.", actions: [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: "Очистить", action: {
                mediaLoader.cancel()
                let _ = context.engine.ayuClearEditHistory(messageId: messageId).startStandalone()
            })
        ]), in: .window(.root))
    }
    let arguments = AyuEditHistoryArguments(updateQuery: { value in
        query.set(value)
    }, endSearchEditing: {
        controller?.view.endEditing(true)
    }, requestClear: requestClear, openPhoto: { date, photoId in
        controller?.view.endEditing(true)
        mediaLoader.load(context.engine.ayuEditPhoto(messageId: messageId, date: date, photoId: photoId)) { image in
            guard let controller, controller.navigationController?.topViewController === controller,
                  controller.viewIfLoaded?.window != nil, controller.presentedViewController == nil else { return }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            guard let image, image.size.width > 0, image.size.height > 0 else {
                controller.present(textAlertController(context: context, title: "Фото недоступно", text: "Не удалось открыть прежнее фото.", actions: [
                    TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
                ]), in: .window(.root))
                return
            }
            controller.push(AyuSavedPhotoController(image: image, strings: strings))
        }
    }, openFile: { date, fileId in
        guard let controller else { return }
        controller.view.endEditing(true)
        mediaLoader.openFile(context: context, controller: controller, id: messageId, editDate: date, fileId: fileId)
    })

    let messageAndProtection = context.engine.data.subscribe(
        TelegramEngine.EngineData.Item.Messages.Message(id: messageId),
        TelegramEngine.EngineData.Item.Peer.Peer(id: messageId.peerId),
        TelegramEngine.EngineData.Item.Peer.CopyProtectionEnabled(id: messageId.peerId),
        TelegramEngine.EngineData.Item.Peer.MyCopyProtectionEnabled(id: messageId.peerId)
    )
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.engine.ayuEditHistory(messageId: messageId),
        messageAndProtection,
        query.get()
    )
    |> map { presentationData, history, messageAndProtection, query -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let (currentMessage, peer, isCopyProtected, isMyCopyProtected) = messageAndProtection
        let accessiblePeer: Bool
        switch peer {
        case let .user(user)?: accessiblePeer = !user.isDeleted && user.restrictionInfo == nil
        case let .legacyGroup(group)?: accessiblePeer = group.membership == .Member
        case let .channel(channel)?: accessiblePeer = channel.participationStatus == .member && channel.restrictionInfo == nil
        default: accessiblePeer = false
        }
        // For a removed message the engine rechecks the parent snapshot on every open.
        let canReadVersions = currentMessage?.ayuCanReadEditHistory ?? !history.isEmpty
        let canShowSnapshots = accessiblePeer && !isCopyProtected && !isMyCopyProtected && canReadVersions
        if !canShowSnapshots || history.isEmpty || currentMessage?.ayuCanShowEditMedia == false {
            mediaLoader.cancel()
        }
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("История правок"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: ayuEditHistoryEntries(presentationData: presentationData, history: history, currentMessage: currentMessage, canShowSnapshots: canShowSnapshots, query: query), style: .blocks, animateChanges: false)

        return (controllerState, (listState, arguments))
    }

    let itemListController = ItemListController(context: context, state: signal)
    controller = itemListController
    return itemListController
}

func presentAyuClearAllEditHistory(context: AccountContext, from controller: ViewController) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(
        context: context,
        title: "Очистить всю историю правок?",
        text: "Goldagram удалит с этого устройства сохранённые версии сообщений для текущего аккаунта.",
        actions: [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: "Очистить", action: { [weak controller] in
                let _ = (context.engine.ayuClearAllEditHistory()
                |> deliverOnMainQueue).startStandalone(completed: { [weak controller] in
                    guard let controller, controller.viewIfLoaded?.window != nil else {
                        return
                    }
                    controller.present(textAlertController(
                        context: context,
                        title: nil,
                        text: "История правок очищена.",
                        actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]
                    ), in: .window(.root))
                })
            })
        ]
    ), in: .window(.root))
}
