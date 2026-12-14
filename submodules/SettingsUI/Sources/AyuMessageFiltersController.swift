import Foundation
import Display
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import AccountContext
import TelegramCore
import PresentationDataUtils
import AlertComponent

private struct AyuMessageFiltersArguments {
    let updateEnabled: (Bool) -> Void
    let updateSharedInChats: (Bool) -> Void
    let chooseChat: () -> Void
    let hiddenSenders: () -> Void
    let editRule: (AyuMessageFilterRule?) -> Void
    let ruleMenu: (AyuMessageFilterRule) -> Void
    let exchange: (AyuFilterExchange) -> Void
    let select: (UUID) -> Void
    let perform: (AyuFilterBatchButton) -> Void
    let updateSharedRuleExclusion: (UUID, Bool) -> Void
}

private enum AyuFilterBatchButton: Int {
    case selectAll, deselectAll, enable, disable, delete, clear

    var title: String {
        switch self {
        case .selectAll: return "Выбрать все"
        case .deselectAll: return "Снять выделение"
        case .enable: return "Включить выбранные"
        case .disable: return "Выключить выбранные"
        case .delete: return "Удалить выбранные"
        case .clear: return "Очистить фильтры"
        }
    }
}

private enum AyuMessageFiltersEntry: ItemListNodeEntry {
    case enabled(Bool)
    case paused
    case sharedInChats(Bool)
    case chooseChat
    case hiddenSenders
    case addRule(isChatSpecific: Bool)
    case exchange(AyuFilterExchange)
    case rule(Int, AyuMessageFilterRule)
    case batch(AyuFilterBatchButton)
    case selectableRule(Int, AyuMessageFilterRule, Bool)
    case exclusionsHeader
    case sharedRuleExclusion(Int, AyuMessageFilterRule, Bool)
    case exclusionsInfo

    var section: ItemListSectionId {
        switch self {
        case .enabled, .paused, .sharedInChats, .chooseChat, .hiddenSenders, .batch:
            return 0
        case .addRule, .exchange, .rule, .selectableRule:
            return 1
        case .exclusionsHeader, .sharedRuleExclusion, .exclusionsInfo:
            return 2
        }
    }

    var stableId: AnyHashable {
        switch self {
        case .enabled:
            return "enabled"
        case .paused:
            return "paused"
        case .sharedInChats:
            return "sharedInChats"
        case .chooseChat:
            return "chooseChat"
        case .hiddenSenders:
            return "hiddenSenders"
        case let .batch(action):
            return action
        case let .selectableRule(_, rule, _):
            return "select-\(rule.id)"
        case .addRule:
            return "addRule"
        case let .exchange(action):
            return action
        case let .rule(_, rule):
            return rule.id
        case .exclusionsHeader:
            return "exclusionsHeader"
        case let .sharedRuleExclusion(_, rule, _):
            return "sharedRuleExclusion-\(rule.id)"
        case .exclusionsInfo:
            return "exclusionsInfo"
        }
    }

    private var order: Int {
        switch self {
        case .enabled, .paused, .addRule, .exclusionsHeader:
            return 0
        case .sharedInChats:
            return 1
        case .chooseChat:
            return 2
        case .hiddenSenders:
            return 3
        case let .batch(action):
            return 4 + action.rawValue
        case let .selectableRule(index, _, _):
            return index
        case let .exchange(action):
            return action.rawValue + 1
        case let .rule(index, _):
            return index + 1 + AyuFilterExchange.allCases.count
        case let .sharedRuleExclusion(index, _, _):
            return index + 1
        case .exclusionsInfo:
            return Int.max
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.order < rhs.order
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuMessageFiltersArguments
        switch self {
        case let .enabled(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Включить фильтры", text: "Общие правила и правила отдельных чатов", value: value, sectionId: self.section, style: .blocks, updated: arguments.updateEnabled)
        case .paused:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Фильтры выключены для всех чатов. Изменения сохранятся и начнут действовать после включения фильтров."), sectionId: self.section)
        case let .sharedInChats(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Общие фильтры в чатах", value: value, sectionId: self.section, style: .blocks, updated: arguments.updateSharedInChats)
        case .chooseChat:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Фильтры отдельного чата", label: "", sectionId: self.section, style: .blocks, action: arguments.chooseChat)
        case .hiddenSenders:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Скрытые отправители", label: "", sectionId: self.section, style: .blocks, action: arguments.hiddenSenders)
        case let .batch(action):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: action.title, kind: action == .delete || action == .clear ? .destructive : .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.perform(action)
            })
        case let .selectableRule(_, rule, selected):
            let title = rule.enabled ? rule.text : "Выключен · \(rule.text)"
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: title, style: .left, checked: selected, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.select(rule.id)
            })
        case let .addRule(isChatSpecific):
            let title = isChatSpecific ? "Добавить фильтр чата" : "Добавить общий фильтр"
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.editRule(nil)
            })
        case let .exchange(action):
            let title: String
            switch action {
            case .importFile: title = "Импортировать фильтры AyuGram Android"
            case .paste: title = "Вставить фильтры из буфера"
            case .importLink: title = "Импорт по ссылке из буфера"
            case .export: title = "Экспорт общих фильтров"
            }
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.exchange(action)
            })
        case let .rule(_, rule):
            var labels: [String] = []
            if rule.isRegex {
                labels.append("Regex")
            }
            if !rule.enabled {
                labels.append("Выключен")
            } else if rule.reversed {
                labels.append("Только совпадения")
            }
            let title = labels.isEmpty ? rule.text : (labels + [rule.text]).joined(separator: " · ")
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .neutral, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.editRule(rule)
            }, longTapAction: {
                arguments.ruleMenu(rule)
            })
        case .exclusionsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: "Исключения для общих фильтров", sectionId: self.section)
        case let .sharedRuleExclusion(_, rule, isExcluded):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: rule.text, text: rule.enabled ? nil : "Фильтр выключен", value: isExcluded, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateSharedRuleExclusion(rule.id, value)
            })
        case .exclusionsInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain("Отмеченные общие фильтры пропускаются в этом чате."), sectionId: self.section)
        }
    }
}

public func ayuMessageFiltersController(context: AccountContext, peerId: Int64? = nil) -> ViewController {
    var push: (ViewController) -> Void = { _ in }
    var exchange: (AyuFilterExchange) -> Void = { _ in }
    var ruleMenu: (AyuMessageFilterRule) -> Void = { _ in }
    var perform: (AyuFilterBatchButton) -> Void = { _ in }
    var snapshot: AyuMessageFilters?
    var selection: Set<UUID>?
    let selected = ValuePromise<Set<UUID>?>(nil, ignoreRepeated: true)
    func setSelection(_ ids: Set<UUID>?) {
        selection = ids
        selected.set(ids)
    }
    let arguments = AyuMessageFiltersArguments(updateEnabled: { value in
        let _ = context.engine.ayuUpdateMessageFilters { filters in
            var filters = filters
            filters.enabled = value
            return filters
        }.start()
    }, updateSharedInChats: { value in
        let _ = context.engine.ayuUpdateMessageFilters { filters in
            var filters = filters
            filters.enableSharedInChats = value
            return filters
        }.start()
    }, chooseChat: {
        let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: context,
            filter: [.excludeSecretChats, .excludeSavedMessages, .excludeRecent, .doNotSearchMessages],
            hasContactSelector: false,
            hasGlobalSearch: false,
            title: "Фильтры отдельного чата",
            selectForumThreads: false,
            excludedPeerIds: [context.account.peerId]
        ))
        picker.peerSelected = { [weak picker] peer, threadId in
            guard let picker, !picker.inProgress, threadId == nil, peer.id != context.account.peerId,
                  let navigation = picker.navigationController as? NavigationController,
                  navigation.topViewController === picker else {
                return
            }
            switch peer {
            case .user, .legacyGroup, .channel:
                picker.inProgress = true
                navigation.replaceTopController(ayuMessageFiltersController(context: context, peerId: peer.id.toInt64()), animated: true)
            case .secretChat, .community:
                break
            }
        }
        push(picker)
    }, hiddenSenders: {
        push(ayuHiddenSendersController(context: context))
    }, editRule: { rule in
        push(ayuMessageFilterEditorController(context: context, peerId: peerId, rule: rule))
    }, ruleMenu: { rule in
        ruleMenu(rule)
    }, exchange: { action in
        exchange(action)
    }, select: { id in
        guard var ids = selection else { return }
        if !ids.insert(id).inserted {
            ids.remove(id)
        }
        setSelection(ids)
    }, perform: { action in
        perform(action)
    }, updateSharedRuleExclusion: { ruleId, isExcluded in
        guard let peerId else {
            return
        }
        let exclusion = AyuMessageFilterExclusion(filterId: ruleId, peerId: peerId)
        let _ = context.engine.ayuUpdateMessageFilters { filters in
            guard filters.rules.contains(where: { $0.id == ruleId && $0.peerId == nil }) else {
                return filters
            }
            var filters = filters
            if isExcluded {
                if !filters.exclusions.contains(exclusion) {
                    filters.exclusions.append(exclusion)
                }
            } else {
                filters.exclusions.removeAll { $0 == exclusion }
            }
            return filters
        }.start()
    })

    let signal = combineLatest(
        queue: .mainQueue(),
        context.sharedContext.presentationData,
        context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.AyuFilters()),
        selected.get()
    )
    |> map { presentationData, filters, selectedIds -> (ItemListControllerState, (ItemListNodeState, Any)) in
        snapshot = filters
        let presentation = ItemListPresentationData(presentationData)
        let rules = filters.rules.filter { $0.peerId == peerId }
        let title: String
        let button: ItemListNavigationButton?
        var entries: [AyuMessageFiltersEntry] = []
        if let selectedIds {
            let chosen = rules.filter { selectedIds.contains($0.id) }
            title = "Выбрано \(chosen.count) из \(rules.count)"
            button = ItemListNavigationButton(content: .text(presentationData.strings.Common_Done), style: .bold, enabled: true, staysInRow: true, action: {
                setSelection(nil)
            })
            if !rules.isEmpty {
                entries.append(.batch(chosen.count == rules.count ? .deselectAll : .selectAll))
            }
            if chosen.contains(where: { !$0.enabled }) { entries.append(.batch(.enable)) }
            if chosen.contains(where: \.enabled) { entries.append(.batch(.disable)) }
            if !chosen.isEmpty { entries.append(.batch(.delete)) }
            entries += rules.enumerated().map { .selectableRule($0.offset, $0.element, selectedIds.contains($0.element.id)) }
        } else {
            title = peerId == nil ? "Фильтры сообщений" : "Фильтры этого чата"
            button = rules.isEmpty ? nil : ItemListNavigationButton(content: .text("Выбрать"), style: .regular, enabled: true, action: {
                setSelection([])
            })
            if peerId == nil {
                entries.append(.enabled(filters.enabled))
                entries.append(.sharedInChats(filters.enableSharedInChats))
                entries.append(.chooseChat)
                entries.append(.hiddenSenders)
                if !filters.rules.isEmpty || !filters.exclusions.isEmpty {
                    entries.append(.batch(.clear))
                }
            } else if !filters.enabled {
                entries.append(.paused)
            }
            entries.append(.addRule(isChatSpecific: peerId != nil))
            if peerId == nil {
                entries += AyuFilterExchange.allCases.map { .exchange($0) }
            }
            entries += rules.enumerated().map { .rule($0.offset, $0.element) }
            if let peerId {
                let sharedRules = filters.rules.filter { $0.peerId == nil }
                if !sharedRules.isEmpty {
                    let excludedRuleIds = Set(filters.exclusions.lazy.filter { $0.peerId == peerId }.map { $0.filterId })
                    entries.append(.exclusionsHeader)
                    entries += sharedRules.enumerated().map { .sharedRuleExclusion($0.offset, $0.element, excludedRuleIds.contains($0.element.id)) }
                    entries.append(.exclusionsInfo)
                }
            }
        }
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: button, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] child in
        controller?.push(child)
    }
    var isExchanging = false
    ruleMenu = { [weak controller] rule in
        guard let controller, !isExchanging, selection == nil, rule.peerId == peerId,
              let filters = snapshot, filters.rules.contains(rule) else { return }
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        var action: AyuFilterBatchButton?
        var edit = false
        let alert = AlertScreen(context: context, title: "Действия с фильтром", text: "", actions: [
            .init(title: strings.Common_Cancel),
            .init(title: strings.Common_Edit, action: { edit = true }),
            .init(title: rule.enabled ? "Выключить фильтр" : "Включить фильтр", action: { action = rule.enabled ? .disable : .enable }),
            .init(title: strings.Common_Delete, type: .destructive, action: { action = .delete })
        ])
        alert.dismissed = { [weak controller] _ in
            guard let controller, action != nil || edit else { return }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: {}) { controller in
                guard snapshot == filters, selection == nil, !isExchanging else { return }
                if edit {
                    push(ayuMessageFilterEditorController(context: context, peerId: peerId, rule: rule))
                } else if let action {
                    let updated = AyuFilterBatch.edit(filters, peerId: peerId, ids: [rule.id], enabled: action == .delete ? nil : action == .enable)
                    isExchanging = true
                    applyAyuFilterBatch(context: context, from: controller, filters: filters, updated: updated, finished: { _ in isExchanging = false })
                }
            }
        }
        controller.present(alert, in: .window(.root))
    }
    perform = { [weak controller] action in
        guard let controller, let snapshot, !isExchanging else { return }
        if action == .clear {
            guard peerId == nil, selection == nil else { return }
            isExchanging = true
            presentAyuFilterCleanup(context: context, from: controller, filters: snapshot, finished: { isExchanging = false })
            return
        }
        guard let selection else { return }
        switch action {
        case .selectAll:
            setSelection(Set(snapshot.rules.filter { $0.peerId == peerId }.map(\.id)))
        case .deselectAll:
            setSelection([])
        case .enable, .disable, .delete:
            let updated = AyuFilterBatch.edit(snapshot, peerId: peerId, ids: selection, enabled: action == .delete ? nil : action == .enable)
            guard updated != snapshot else { return }
            isExchanging = true
            applyAyuFilterBatch(context: context, from: controller, filters: snapshot, updated: updated, finished: { saved in
                isExchanging = false
                if saved { setSelection(nil) }
            })
        case .clear:
            break
        }
    }
    exchange = { [weak controller] action in
        guard let controller, !isExchanging, peerId == nil else {
            return
        }
        isExchanging = true
        presentAyuFilterExchange(action, context: context, from: controller, finished: {
            isExchanging = false
        })
    }
    return controller
}

private struct AyuFilterTemplateEntry: ItemListNodeEntry {
    let type: AyuFilterMessageType?
    var section: ItemListSectionId { return 0 }
    var stableId: Int { return self.type?.rawValue ?? -1 }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    private var title: String {
        switch self.type {
        case nil: return "С кнопками"
        case .text?: return "Текст"
        case .photo?: return "Фото"
        case .voice?: return "Голосовое сообщение"
        case .video?: return "Видео"
        case .location?: return "Геопозиция"
        case .roundVideo?: return "Кружок"
        case .animation?: return "GIF"
        case .file?: return "Файл"
        case .contact?: return "Контакт"
        case .sticker?: return "Обычный стикер"
        case .music?: return "Музыка"
        case .animatedSticker?: return "Анимированный или видеостикер"
        case .poll?: return "Опрос"
        case .emoji?: return "Только эмодзи"
        case .story?: return "История"
        case .storyMention?: return "Упоминание в истории"
        case .giveaway?: return "Розыгрыш"
        case .giveawayResults?: return "Итоги розыгрыша"
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let select = arguments as! (String) -> Void
        let tag = self.type?.filterTag ?? "<button>"
        return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: self.title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
            select(tag)
        })
    }
}

private func ayuFilterTemplateController(context: AccountContext, selected: @escaping (String) -> Void) -> ViewController {
    weak var picker: ItemListController?
    let select: (String) -> Void = { tag in
        selected(tag)
        picker?.dismiss()
    }
    let entries = [AyuFilterTemplateEntry(type: nil)] + AyuFilterMessageType.allCases.map { AyuFilterTemplateEntry(type: $0) }
    let signal = context.sharedContext.presentationData
    |> map { data -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(data)
        let state = ItemListControllerState(presentationData: presentation, title: .text("Тип сообщения"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        let list = ItemListNodeState(presentationData: presentation, entries: entries.sorted(), style: .blocks, animateChanges: false)
        return (state, (list, select))
    }
    let controller = ItemListController(context: context, state: signal)
    picker = controller
    return controller
}

private struct AyuMessageFilterEditorArguments {
    let chooseTemplate: () -> Void
    let showHelp: () -> Void
    let update: ((inout AyuMessageFilterRule) -> Void) -> Void
    let save: () -> Void
    let requestRemoval: () -> Void
}

private struct AyuMessageFilterPattern: Equatable {
    let text: String
    let caseInsensitive: Bool

    init?(_ rule: AyuMessageFilterRule) {
        guard rule.isRegex, !rule.text.isEmpty else {
            return nil
        }
        self.text = rule.text
        self.caseInsensitive = rule.caseInsensitive
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        return lhs.caseInsensitive == rhs.caseInsensitive && lhs.text.utf16.elementsEqual(rhs.text.utf16)
    }
}

private struct AyuMessageFilterValidation {
    let pattern: AyuMessageFilterPattern
    let isValid: Bool
}

private enum AyuMessageFilterEditorEntry: ItemListNodeEntry {
    case text(String, isRegex: Bool)
    case chooseTemplate
    case regexError
    case help
    case regularExpression(Bool)
    case enabled(Bool)
    case caseInsensitive(Bool)
    case reversed(Bool)
    case remove

    var section: ItemListSectionId {
        switch self {
        case .text, .regexError, .chooseTemplate, .help:
            return 0
        case .regularExpression, .enabled, .caseInsensitive, .reversed:
            return 1
        case .remove:
            return 2
        }
    }

    var stableId: Int32 {
        switch self {
        case .text:
            return 0
        case .chooseTemplate:
            return 1
        case .regexError:
            return 2
        case .help:
            return 3
        case .regularExpression:
            return 4
        case .enabled:
            return 5
        case .caseInsensitive:
            return 6
        case .reversed:
            return 7
        case .remove:
            return 8
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuMessageFilterEditorArguments
        switch self {
        case let .text(value, isRegex):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: value, placeholder: isRegex ? "Шаблон" : "Слово или фраза", type: .regular(capitalization: false, autocorrection: false), returnKeyType: .done, sectionId: self.section, textUpdated: { value in
                arguments.update { $0.text = value }
            }, action: arguments.save)
        case .chooseTemplate:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Выбрать тип сообщения или кнопки", label: "", sectionId: self.section, style: .blocks, action: arguments.chooseTemplate)
        case .regexError:
            return ItemListActivityTextItem(displayActivity: false, presentationData: presentationData, text: "Ошибка в регулярном выражении. Проверьте синтаксис и длину.", color: .destructive, sectionId: self.section)
        case .help:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Как настроить фильтр", label: "", sectionId: self.section, style: .blocks, action: arguments.showHelp)
        case let .regularExpression(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Регулярное выражение", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { $0.isRegex = value }
            })
        case let .enabled(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Фильтр включён", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { $0.enabled = value }
            })
        case let .caseInsensitive(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Не учитывать регистр", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { $0.caseInsensitive = value }
            })
        case let .reversed(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Показывать только совпадения", value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { $0.reversed = value }
            })
        case .remove:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Удалить фильтр", kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.requestRemoval)
        }
    }
}

public func ayuNewMessageFilterController(context: AccountContext, peerId: Int64?, text: String) -> ViewController {
    return ayuMessageFilterEditorController(context: context, peerId: peerId, rule: nil, initialText: text)
}

private func ayuMessageFilterEditorController(context: AccountContext, peerId: Int64?, rule: AyuMessageFilterRule?, initialText: String = "") -> ViewController {
    var draft = rule ?? AyuMessageFilterRule(peerId: peerId, text: initialText, isRegex: false)
    let draftPromise = ValuePromise(draft)
    var close: () -> Void = {}
    var requestRemoval: () -> Void = {}
    var committing = false
    var lastValidation: AyuMessageFilterValidation?

    let validationQueue = Queue(name: "Goldagram.MessageFilterValidation", qos: .userInitiated)
    let validation = draftPromise.get()
    |> map { AyuMessageFilterPattern($0) }
    |> distinctUntilChanged
    |> mapToSignal { pattern -> Signal<AyuMessageFilterValidation?, NoError> in
        guard let pattern else {
            return .single(nil)
        }
        let checkedPattern = Signal<AyuMessageFilterPattern, NoError>.single(pattern)
        |> delay(0.3, queue: validationQueue)
        |> map { pattern -> AyuMessageFilterValidation? in
            let isValid = AyuMessageFilterRule.isValidRegularExpression(pattern.text, caseInsensitive: pattern.caseInsensitive)
            return AyuMessageFilterValidation(pattern: pattern, isValid: isValid)
        }
        return .single(nil) |> then(checkedPattern)
    }

    func validationResult(for draft: AyuMessageFilterRule) -> Bool? {
        guard let lastValidation, lastValidation.pattern == AyuMessageFilterPattern(draft) else {
            return nil
        }
        return lastValidation.isValid
    }

    func canSave(_ draft: AyuMessageFilterRule) -> Bool {
        if draft.isRegex {
            return validationResult(for: draft) == true
        }
        return !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func commit(_ update: @escaping (AyuMessageFilters) -> AyuMessageFilters) {
        guard !committing else {
            return
        }
        committing = true
        let _ = (context.engine.ayuUpdateMessageFilters(update) |> deliverOnMainQueue).start(completed: {
            close()
        })
    }

    weak var editor: ItemListController?
    let arguments = AyuMessageFilterEditorArguments(chooseTemplate: {
        guard let editor, draft.text.isEmpty else {
            return
        }
        editor.push(ayuFilterTemplateController(context: context, selected: { tag in
            draft.text = tag
            draft.isRegex = false
            draftPromise.set(draft)
        }))
    }, showHelp: {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let text = "Обычная фраза скрывает сообщения, в которых она встречается. Чтобы оставить только совпадения, включите соответствующую настройку.\n\nДля проверки регулярных выражений можно открыть пример на regex101.com. Текст фильтра на сайт не передаётся. Синтаксис на сайте и в приложении может различаться."
        editor?.present(textAlertController(context: context, title: "Фильтры сообщений", text: text, actions: [
            TextAlertAction(type: .genericAction, title: strings.Common_Close, action: {}),
            TextAlertAction(type: .defaultAction, title: "Открыть regex101", action: {
                context.sharedContext.applicationBindings.openUrl("https://regex101.com/r/3XHb17")
            })
        ], actionLayout: .vertical), in: .window(.root))
    }, update: { update in
        update(&draft)
        draftPromise.set(draft)
    }, save: {
        guard canSave(draft) else {
            return
        }
        var result = draft
        if !result.isRegex {
            result.text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let updatedRule = result
        commit { filters in
            var filters = filters
            if let index = filters.rules.firstIndex(where: { $0.id == updatedRule.id && $0.peerId == peerId }) {
                filters.rules[index] = updatedRule
            } else if rule == nil {
                filters.rules.append(updatedRule)
            }
            return filters
        }
    }, requestRemoval: {
        requestRemoval()
    })

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, draftPromise.get(), validation)
    |> map { presentationData, draft, validation -> (ItemListControllerState, (ItemListNodeState, Any)) in
        lastValidation = validation
        let presentation = ItemListPresentationData(presentationData)
        let save = ItemListNavigationButton(content: .text(presentationData.strings.Common_Done), style: .bold, enabled: canSave(draft), action: arguments.save)
        let title: String
        if peerId == nil {
            title = rule == nil ? "Новый фильтр" : "Фильтр"
        } else {
            title = rule == nil ? "Новый фильтр чата" : "Фильтр чата"
        }
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: save, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        var entries: [AyuMessageFilterEditorEntry] = [.text(draft.text, isRegex: draft.isRegex)]
        if draft.text.isEmpty {
            entries.append(.chooseTemplate)
        }
        if validationResult(for: draft) == false {
            entries.append(.regexError)
        }
        entries += [.help, .regularExpression(draft.isRegex), .enabled(draft.enabled), .caseInsensitive(draft.caseInsensitive), .reversed(draft.reversed)]
        if rule != nil {
            entries.append(.remove)
        }
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    editor = controller
    close = { [weak controller] in
        controller?.dismiss()
    }
    requestRemoval = { [weak controller] in
        guard let rule else {
            return
        }
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        controller?.present(textAlertController(context: context, title: nil, text: "Удалить этот фильтр?", actions: [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: strings.Common_Delete, action: {
                commit { filters in
                    var filters = filters
                    filters.rules.removeAll { $0.id == rule.id && $0.peerId == peerId }
                    filters.exclusions.removeAll { $0.filterId == rule.id }
                    return filters
                }
            })
        ]), in: .window(.root))
    }
    return controller
}
