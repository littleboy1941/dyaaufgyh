import Foundation
import Display
import SwiftSignalKit
import TelegramPresentationData
import ItemListUI
import AccountContext
import TelegramCore
import PresentationDataUtils

private struct AyuMessageFiltersArguments {
    let updateSharedInChats: (Bool) -> Void
    let editRule: (AyuMessageFilterRule?) -> Void
    let importAndroidRules: () -> Void
    let updateSharedRuleExclusion: (UUID, Bool) -> Void
}

private enum AyuMessageFiltersEntry: ItemListNodeEntry {
    case sharedInChats(Bool)
    case addRule(isChatSpecific: Bool)
    case importAndroidRules
    case rule(Int, AyuMessageFilterRule)
    case exclusionsHeader
    case sharedRuleExclusion(Int, AyuMessageFilterRule, Bool)
    case exclusionsInfo

    var section: ItemListSectionId {
        switch self {
        case .sharedInChats:
            return 0
        case .addRule, .importAndroidRules, .rule:
            return 1
        case .exclusionsHeader, .sharedRuleExclusion, .exclusionsInfo:
            return 2
        }
    }

    var stableId: AnyHashable {
        switch self {
        case .sharedInChats:
            return "sharedInChats"
        case .addRule:
            return "addRule"
        case .importAndroidRules:
            return "importAndroidRules"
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
        case .sharedInChats, .addRule, .exclusionsHeader:
            return 0
        case .importAndroidRules:
            return 1
        case let .rule(index, _):
            return index + 2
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
        case let .sharedInChats(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Общие фильтры в чатах", value: value, sectionId: self.section, style: .blocks, updated: arguments.updateSharedInChats)
        case let .addRule(isChatSpecific):
            let title = isChatSpecific ? "Добавить фильтр чата" : "Добавить общий фильтр"
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.editRule(nil)
            })
        case .importAndroidRules:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Импортировать фильтры AyuGram Android", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.importAndroidRules)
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
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: rule.text, label: labels.joined(separator: " · "), sectionId: self.section, style: .blocks, action: {
                arguments.editRule(rule)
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
    var importAndroidRules: () -> Void = {}
    let arguments = AyuMessageFiltersArguments(updateSharedInChats: { value in
        let _ = context.engine.ayuUpdateMessageFilters { filters in
            var filters = filters
            filters.enableSharedInChats = value
            return filters
        }.start()
    }, editRule: { rule in
        push(ayuMessageFilterEditorController(context: context, peerId: peerId, rule: rule))
    }, importAndroidRules: {
        importAndroidRules()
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
        context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
    )
    |> map { presentationData, filters -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let title = peerId == nil ? "Фильтры сообщений" : "Фильтры этого чата"
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        var entries: [AyuMessageFiltersEntry] = []
        if peerId == nil {
            entries.append(.sharedInChats(filters.enableSharedInChats))
        }
        entries.append(.addRule(isChatSpecific: peerId != nil))
        if peerId == nil {
            entries.append(.importAndroidRules)
        }
        let rules = filters.rules.filter { $0.peerId == peerId }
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
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] child in
        controller?.push(child)
    }
    var isImporting = false
    importAndroidRules = { [weak controller] in
        guard let controller, !isImporting else {
            return
        }
        isImporting = true
        presentAyuAndroidFilterImport(context: context, from: controller, finished: {
            isImporting = false
        })
    }
    return controller
}

private struct AyuMessageFilterEditorArguments {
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
    case regexError
    case regularExpression(Bool)
    case enabled(Bool)
    case caseInsensitive(Bool)
    case reversed(Bool)
    case remove

    var section: ItemListSectionId {
        switch self {
        case .text, .regexError:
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
        case .regexError:
            return 1
        case .regularExpression:
            return 2
        case .enabled:
            return 3
        case .caseInsensitive:
            return 4
        case .reversed:
            return 5
        case .remove:
            return 6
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
        case .regexError:
            return ItemListActivityTextItem(displayActivity: false, presentationData: presentationData, text: "Ошибка в регулярном выражении. Проверьте синтаксис и длину.", color: .destructive, sectionId: self.section)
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

public func ayuNewChatMessageFilterController(context: AccountContext, peerId: Int64, text: String) -> ViewController {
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

    let arguments = AyuMessageFilterEditorArguments(update: { update in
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
        if validationResult(for: draft) == false {
            entries.append(.regexError)
        }
        entries += [.regularExpression(draft.isRegex), .enabled(draft.enabled), .caseInsensitive(draft.caseInsensitive), .reversed(draft.reversed)]
        if rule != nil {
            entries.append(.remove)
        }
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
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
