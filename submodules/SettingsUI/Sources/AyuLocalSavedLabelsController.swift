import Foundation
import UIKit
import AccountContext
import Display
import ItemListUI
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting

private struct AyuSavedLabelListActions {
    var clearTopic: (() -> Void)? = nil
    let update: (String) -> Void
    let submit: () -> Void
    let open: (AyuLocalSavedLabel) -> Void
}

private enum AyuSavedLabelListEntry: ItemListNodeEntry {
    enum Id: Hashable {
        case topic
        case input
        case label(EngineMessage.Id, String)
        case info
    }

    case input(text: String, isSearch: Bool)
    case topic(String)
    case label(AyuLocalSavedLabel, date: String)
    case info(String)

    var stableId: Id {
        switch self {
        case .input: return .input
        case .topic: return .topic
        case let .label(label, _): return .label(label.messageId, label.text)
        case .info: return .info
        }
    }

    var section: ItemListSectionId {
        switch self {
        case .input, .topic: return 0
        case .label, .info: return 1
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.input, .topic), (.topic, .label), (.topic, .info), (.input, .label), (.input, .info), (.label, .info):
            return true
        case let (.label(lhs, _), .label(rhs, _)):
            return AyuLocalSavedLabel.precedes(lhs, rhs)
        default:
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! AyuSavedLabelListActions
        switch self {
        case let .topic(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { actions.clearTopic?() })
        case let .input(text, isSearch):
            return ItemListSingleLineInputItem(
                presentationData: presentationData,
                systemStyle: .glass,
                title: NSAttributedString(),
                text: text,
                placeholder: isSearch ? "Поиск по меткам" : "Метка сообщения",
                type: .regular(capitalization: !isSearch, autocorrection: false),
                returnKeyType: isSearch ? .search : .done,
                clearType: .always,
                maxLength: AyuLocalSavedLabel.maximumLength,
                sectionId: self.section,
                textUpdated: actions.update,
                action: actions.submit
            )
        case let .label(label, date):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: label.text, label: date, sectionId: self.section, style: .blocks, action: { actions.open(label) })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

private func displayAyuSavedLabelMessage(context: AccountContext, controller: ViewController, text: String) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: nil, text: text, actions: [
        TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
    ]), in: .window(.root))
}

public func ayuLocalSavedLabelEditor(context: AccountContext, messageId: EngineMessage.Id, existingLabel: String) -> ViewController {
    weak var controller: ItemListController?
    var draft = existingLabel
    var saving = false
    let draftValue = ValuePromise(draft, ignoreRepeated: true)
    let save: () -> Void = {
        guard !saving, let value = AyuLocalSavedLabel.normalized(draft), value != existingLabel else {
            return
        }
        saving = true
        let _ = (context.engine.ayuUpdateLocalSavedLabel(messageId: messageId, replacing: existingLabel, text: value)
        |> deliverOnMainQueue).startStandalone(next: { result in
            saving = false
            guard let controller, controller.navigationController?.topViewController === controller else {
                return
            }
            switch result {
            case .saved:
                controller.dismiss()
            case .unavailable:
                displayAyuSavedLabelMessage(context: context, controller: controller, text: "Сообщение сейчас недоступно.")
            case .invalidLabel:
                displayAyuSavedLabelMessage(context: context, controller: controller, text: "Введите короткую метку в одну строку.")
            case .storageFull:
                displayAyuSavedLabelMessage(context: context, controller: controller, text: "Достигнут лимит в \(AyuLocalSavedLabel.labelLimit) меток. Очистите одну из существующих меток, чтобы добавить новую.")
            }
        })
    }
    let actions = AyuSavedLabelListActions(update: { value in
        draft = value
        draftValue.set(value)
    }, submit: save, open: { label in
        controller?.view.endEditing(true)
        controller?.push(ayuLocalSavedLabelEditor(context: context, messageId: messageId, existingLabel: label.text))
    })
    let otherLabels: Signal<[AyuLocalSavedLabel], NoError>
    if existingLabel.isEmpty {
        otherLabels = context.engine.ayuLocalSavedLabels()
        |> map { labels in labels.filter { $0.messageId == messageId } }
        |> distinctUntilChanged
    } else {
        otherLabels = .single([])
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, draftValue.get(), otherLabels)
    |> map { presentationData, value, labels -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let strings = presentationData.strings
        let canSave = AyuLocalSavedLabel.normalized(value).map { $0 != existingLabel } == true
        let done = ItemListNavigationButton(content: .text(strings.Common_Done), style: .bold, enabled: canSave, action: save)
        let state = ItemListControllerState(presentationData: presentation, title: .text("Метка сообщения"), leftNavigationButton: nil, rightNavigationButton: done, backNavigationButton: ItemListBackButton(title: strings.Common_Back))
        var entries: [AyuSavedLabelListEntry] = [.input(text: value, isSearch: false)]
        for label in labels {
            entries.append(.label(label, date: ""))
        }
        if !labels.isEmpty {
            entries.append(.info("Введите новую метку или выберите существующую для изменения."))
        } else {
            entries.append(.info(existingLabel.isEmpty ? "Метка хранится на этом устройстве." : "Чтобы удалить метку, очистите поле и нажмите «Готово»."))
        }
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (state, (list, actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

public func ayuLocalSavedLabelsController(context: AccountContext) -> ViewController {
    return ayuLocalSavedLabelsController(context: context, matching: nil)
}

private func ayuLocalSavedLabelsController(context: AccountContext, matching: String?) -> ViewController {
    weak var controller: ItemListController?
    let query = ValuePromise("", ignoreRepeated: true)
    let actions = AyuSavedLabelListActions(clearTopic: {
        let _ = context.engine.ayuSelectSavedTopicLabel(nil).startStandalone()
    }, update: { query.set($0) }, submit: {
        controller?.view.endEditing(true)
    }, open: { label in
        guard let controller else {
            return
        }
        controller.view.endEditing(true)
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        var choices: [TextAlertAction] = [
            TextAlertAction(type: .defaultAction, title: "Открыть сообщение", action: { [weak controller] in
                let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: label.messageId))
                |> deliverOnMainQueue).startStandalone(next: { [weak controller] message in
                    guard let controller, controller.navigationController?.topViewController === controller else {
                        return
                    }
                    guard let message, AyuLocalSavedLabel.isEligible(message: message._asMessage(), accountPeerId: context.account.peerId) else {
                        displayAyuSavedLabelMessage(context: context, controller: controller, text: "Это сообщение отсутствует в локальной истории.")
                        return
                    }
                    controller.push(context.sharedContext.makeChatController(
                        context: context,
                        chatLocation: .peer(id: context.account.peerId),
                        subject: .message(id: .id(message.id), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false),
                        botStart: nil,
                        mode: .standard(.default),
                        params: nil
                    ))
                })
            }),
        ]
        if matching == nil {
            choices.append(TextAlertAction(type: .genericAction, title: "Все сообщения с этой меткой", action: { [weak controller] in
                controller?.push(ayuLocalSavedLabelsController(context: context, matching: label.text))
            }))
        }
        choices.append(contentsOf: [
            TextAlertAction(type: .genericAction, title: "Показать только темы с этой меткой", action: {
                let _ = context.engine.ayuSelectSavedTopicLabel(label.text).startStandalone()
            }),
            TextAlertAction(type: .genericAction, title: "Изменить метку", action: { [weak controller] in
                controller?.push(ayuLocalSavedLabelEditor(context: context, messageId: label.messageId, existingLabel: label.text))
            }),
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {})
        ])
        controller.present(textAlertController(context: context, title: label.text, text: "Метка в «Избранном»", actions: choices, actionLayout: .vertical), in: .window(.root))
    })
    let labels = matching.map { context.engine.ayuLocalSavedMessages(matching: $0) } ?? context.engine.ayuLocalSavedLabels()
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, labels, query.get(), ayuSavedTopicSelection(account: context.account))
    |> map { presentationData, labels, query, topic -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries: [AyuSavedLabelListEntry] = []
        if matching == nil {
            entries.append(.input(text: query, isSearch: true))
        }
        if let topic {
            entries.append(.topic(topic.threadIds.isEmpty ? "«\(topic.label)» недоступна · Сбросить" : "Темы «\(topic.label)» · Показать все"))
        }
        let firstResult = entries.count
        for label in labels {
            if !search.isEmpty && label.text.range(of: search, options: .caseInsensitive) == nil {
                continue
            }
            let date = stringForFullDate(timestamp: label.messageDate, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
            entries.append(.label(label, date: date))
        }
        let count = entries.count - firstResult
        let title = matching.map { "\($0) · \(count)" } ?? "Метки в «Избранном»"
        let state = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        if count == 0 {
            let empty = matching == nil ? "Добавьте метку через меню сообщения в «Избранном»." : "Сообщений с этой меткой нет в локальной истории."
            entries.append(.info(labels.isEmpty ? empty : "Совпадений нет."))
        }
        let list = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (state, (list, actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}
