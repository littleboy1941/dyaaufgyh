import Foundation
import UIKit
import AccountContext
import Display
import ItemListUI
import LegacyMediaPickerUI
import OverlayStatusController
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

private let ayuCatalogQueue = Queue(name: "Goldagram.PluginCatalog", qos: .userInitiated)
private let ayuLibraryChanged = ValuePromise<UUID>(UUID())

// The temporary choice lasts one session. Separately enabled menu items
// survive restart. Neither opening the list nor saving an edit enables one.
private final class AyuDraftPluginSelection {
    let id = UUID()
    let rule: AyuPluginTextRule

    init(rule: AyuPluginTextRule) {
        self.rule = rule
    }
}

private let ayuDraftPlugins = NSMapTable<Account, AyuDraftPluginSelection>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
private let ayuDraftPluginsUpdated = ValuePromise<UUID>(UUID())

private func ayuTemporaryRuleName(_ context: AccountContext) -> String? {
    guard Thread.isMainThread, let selection = ayuDraftPlugins.object(forKey: context.account) else { return nil }
    return String(selection.rule.name.prefix(32))
}

/// Only expose native, explicitly enabled transformations. Reading a missing
/// file produces an empty library, an unreadable one closes the entire menu.
public func ayuSelectedDraftPlugin(_ context: AccountContext) -> Signal<[(id: UUID, name: String, transform: (String) -> String?)], NoError> {
    return combineLatest(queue: .mainQueue(), ayuLibrarySignal(context), ayuDraftPluginsUpdated.get())
    |> map { library, _ -> [(id: UUID, name: String, transform: (String) -> String?)] in
        guard let library else { return [] }
        let temporary = ayuDraftPlugins.object(forKey: context.account).map { (id: $0.id, rule: $0.rule) }
        let choices = library.draftRules(temporary: temporary)
        return choices.enumerated().map { index, choice in
            let name = String(choice.rule.name.prefix(32))
            let label = choices.count == 1 ? name : "\(index + 1). \(name) · \(choice.rule.pluginId.prefix(16))"
            return (choice.id, label, choice.rule.draftReplacement)
        }
    }
}

private func ayuSelectDraftPlugin(_ context: AccountContext, controller: ViewController, rule: AyuPluginTextRule?, expectedRevision: UUID? = nil) {
    let _ = (combineLatest(queue: .mainQueue(), context.sharedContext.activeAccountsWithInfo, ayuLibrarySignal(context))
    |> take(1)
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] active, library in
        guard active.primary == context.account.id, let controller, controller.viewIfLoaded?.window != nil,
              controller.navigationController?.topViewController === controller else { return }
        if let rule {
            guard rule.canEditDraft, library?.safeMode == false else { return }
            if let expectedRevision, library?.entry(for: rule.pluginId)?.revision != expectedRevision { return }
            ayuDraftPlugins.setObject(AyuDraftPluginSelection(rule: rule), forKey: context.account)
        } else {
            ayuDraftPlugins.removeObject(forKey: context.account)
        }
        ayuDraftPluginsUpdated.set(UUID())
    })
}

private func ayuLibrarySignal(_ context: AccountContext) -> Signal<AyuPluginLibrary?, NoError> {
    let directory = URL(fileURLWithPath: context.account.basePath, isDirectory: true)
    return ayuLibraryChanged.get()
    |> mapToSignal { _ -> Signal<AyuPluginLibrary?, NoError> in
        return Signal { subscriber in
            ayuCatalogQueue.async {
                subscriber.putNext(try? AyuPluginLibrary.read(from: directory))
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
    }
}

private func ayuChangeLibrary(_ context: AccountContext, controller: ViewController, invalidate id: String? = nil, dismiss: Bool = false, committed: ((AyuPluginLibrary) -> Void)? = nil, change: @escaping (inout AyuPluginLibrary) throws -> Void) {
    let _ = (context.sharedContext.activeAccountsWithInfo |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak controller] active in
        guard active.primary == context.account.id, let controller,
              controller.viewIfLoaded?.window != nil, controller.navigationController?.topViewController === controller else { return }
        let directory = URL(fileURLWithPath: context.account.basePath, isDirectory: true)
        ayuCatalogQueue.async { [weak controller] in
            // Read-modify-write on the same queue. Never replace an unreadable library.
            let result = Result {
                var library = try AyuPluginLibrary.read(from: directory)
                try change(&library)
                try library.write(to: directory)
                return library
            }
            Queue.mainQueue().async { [weak controller] in
                if case let .success(library) = result { committed?(library) }
                if case let .success(library) = result,
                   let selection = ayuDraftPlugins.object(forKey: context.account),
                   library.safeMode || id == selection.rule.pluginId {
                    ayuDraftPlugins.removeObject(forKey: context.account)
                    ayuDraftPluginsUpdated.set(UUID())
                }
                ayuLibraryChanged.set(UUID())
                guard let controller, controller.navigationController?.topViewController === controller else { return }
                switch result {
                case .success:
                    if dismiss { controller.dismiss() }
                case let .failure(error):
                    let message: String
                    switch error {
                    case AyuPluginLibrary.Failure.changed:
                        message = "Список изменился. Откройте сохранённую запись заново."
                    case AyuPluginLibrary.Failure.full:
                        message = "Достигнут предел списка. Можно хранить до 64 правил и 24 адресов общим объёмом до 1 МиБ."
                    default:
                        message = "Изменения не сохранены. Проверьте доступ к памяти и ID правила."
                    }
                    ayuCatalogNotice(context, controller, message)
                }
            }
        }
    })
}

private func ayuLibraryConfirm(_ context: AccountContext, controller: ViewController, title: String, text: String, action: String, destructive: Bool, perform: @escaping (ViewController) -> Void) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: title, text: text, actions: [
        TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
        TextAlertAction(type: destructive ? .destructiveAction : .defaultAction, title: action, action: { [weak controller] in
            guard let controller, controller.navigationController?.topViewController === controller else { return }
            perform(controller)
        })
    ]), in: .window(.root))
}

private enum AyuCatalogScope: String, Equatable {
    case all = "Все"
    case saved = "Сохранённые"
    case differences = "Изменения"

    var next: Self {
        switch self {
        case .all: return .saved
        case .saved: return .differences
        case .differences: return .all
        }
    }
}

private enum AyuLibraryAction: Equatable {
    case rules(Int)
    case repositories(Int)
    case repository(String)
    case manage(String)
    case addRepository(String)
    case removeRepository(String)
    case refresh(String)
    case openRepository(String)
    case copyLink(String)
    case shareLink(String)
    case save(AyuPluginLibrary.Entry?)
    case delete(AyuPluginLibrary.Entry)
    case enabled(AyuPluginLibrary.Entry, Bool)
    case safeMode(Bool)
    case saved(AyuPluginLibrary.Entry, Bool)
    case scope(AyuCatalogScope)
    case compact(Bool)
    case recent(Bool)
    case documentation
    case retry

    func item(_ presentationData: ItemListPresentationData, section: ItemListSectionId, action: @escaping (AyuLibraryAction) -> Void) -> ListViewItem {
        func button(_ title: String, destructive: Bool = false) -> ListViewItem {
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: destructive ? .destructive : .generic, alignment: .natural, sectionId: section, style: .blocks, action: { action(self) })
        }
        func row(_ title: String, _ label: String, detail: String? = nil) -> ListViewItem {
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, additionalDetailLabel: detail, sectionId: section, style: .blocks, action: { action(self) })
        }
        switch self {
        case let .rules(count): return row("Сохранённые правила", String(count))
        case let .repositories(count): return row("Мои репозитории", String(count))
        case let .repository(link):
            let path = (URL(string: link)?.pathComponents ?? []).dropFirst().dropLast()
            return row(path.prefix(2).joined(separator: "/"), "", detail: path.dropFirst(2).joined(separator: "/"))
        case let .manage(link):
            return row("Репозиторий", (URL(string: link)?.pathComponents ?? []).dropFirst().prefix(2).joined(separator: "/"))
        case .addRepository: return button("Добавить репозиторий")
        case .removeRepository: return button("Удалить репозиторий", destructive: true)
        case .refresh: return button("Обновить каталог")
        case .openRepository: return button("Открыть репозиторий на GitHub")
        case .copyLink: return button("Скопировать ссылку")
        case .shareLink: return button("Поделиться ссылкой")
        case let .save(previous): return button(previous == nil ? "Сохранить правило" : "Обновить правило")
        case .delete: return button("Удалить правило", destructive: true)
        case let .enabled(entry, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "В меню черновика", value: value, sectionId: section, style: .blocks, updated: { action(.enabled(entry, $0)) })
        case let .safeMode(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Безопасный режим", value: value, sectionId: section, style: .blocks, updated: { action(.safeMode($0)) })
        case let .saved(entry, compact):
            let rule = entry.original
            return row(rule.name, entry.enabled ? "✓ " + rule.version : rule.version, detail: compact ? nil : (rule.author ?? rule.pluginId))
        case let .scope(scope): return row("Показать", scope.rawValue)
        case let .compact(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: "Компактный список", value: value, sectionId: section, style: .blocks, updated: { action(.compact($0)) })
        case let .recent(value): return row("Сортировка", value ? "Сначала обновлённые" : "По названию")
        case .documentation: return button("Документация exteraGram")
        case .retry: return button("Повторить чтение сохранённых правил")
        }
    }
}

private struct AyuCatalogActions {
    var update: (String) -> Void = { _ in }
    var updateTemplate: (String) -> Void = { _ in }
    var resetTemplate: () -> Void = {}
    var toggleCategories: () -> Void = {}
    var selectCategory: (AyuPluginCatalog.Category?) -> Void = { _ in }
    var submit: () -> Void = {}
    var chooseFile: () -> Void = {}
    var reviewSource: () -> Void = {}
    var forgetRule: () -> Void = {}
    var open: (AyuPluginCatalog.Item) -> Void = { _ in }
    var library: (AyuLibraryAction) -> Void = { _ in }
}

private enum AyuCatalogEntry: ItemListNodeEntry {
    case input(String, searching: Bool)
    case template(String, String)
    case sample(String, String)
    case resetTemplate
    case categories(AyuPluginCatalog.Category?)
    case categoryChoice(Int, AyuPluginCatalog.Category?)
    case github
    case file(String)
    case reviewSource
    case forgetRule(String)
    case info(String)
    case plugin(Int, AyuPluginCatalog.Item, String?, Bool)
    case library(Int, AyuLibraryAction)

    var section: ItemListSectionId {
        switch self {
        case .input, .template, .sample, .resetTemplate, .categories, .categoryChoice, .github, .file, .reviewSource, .forgetRule: return 0
        case .library(_, .saved), .library(_, .repository), .info, .plugin: return 1
        case .library: return 0
        }
    }

    var stableId: Int {
        switch self {
        case .input, .template: return 0
        case .sample: return 1
        case .resetTemplate: return 2
        case .github: return 3
        case .file: return 4
        case .reviewSource: return 5
        case .forgetRule: return 6
        case let .library(index, _): return self.section == 0 ? 7 + index : 40 + index
        case .categories: return 24
        case let .categoryChoice(index, _): return 25 + index
        case .info: return 39
        case let .plugin(index, _, _, _): return 40 + index
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! AyuCatalogActions
        switch self {
        case .resetTemplate:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Вернуть шаблон из файла", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: actions.resetTemplate)
        case let .categories(selected):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "Категория", label: selected?.title ?? "Все", sectionId: self.section, style: .blocks, action: actions.toggleCategories)
        case let .categoryChoice(_, category):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: category?.title ?? "Все категории", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { actions.selectCategory(category) })
        case let .template(value, hint):
            return ItemListSingleLineInputItem(
                presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: "Шаблон  "), text: value,
                placeholder: hint, type: .regular(capitalization: false, autocorrection: false),
                returnKeyType: .done, clearType: .always, maxLength: 512, sectionId: self.section,
                textUpdated: actions.updateTemplate, action: actions.submit
            )
        case let .sample(value, hint):
            return ItemListSingleLineInputItem(
                presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: value,
                placeholder: hint, type: .regular(capitalization: false, autocorrection: false),
                returnKeyType: .done, clearType: .always, maxLength: 512, sectionId: self.section,
                textUpdated: actions.update, action: actions.submit
            )
        case let .input(value, searching):
            return ItemListSingleLineInputItem(
                presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: value,
                placeholder: searching ? "Название, автор, категория, пакет" : "https://github.com/автор/проект",
                type: .regular(capitalization: false, autocorrection: false),
                returnKeyType: searching ? .search : .done, clearType: .always,
                maxLength: searching ? 128 : 2048, sectionId: self.section,
                textUpdated: actions.update, action: actions.submit
            )
        case .github:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Открыть каталог с GitHub", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: actions.submit)
        case let .file(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: actions.chooseFile)
        case .reviewSource:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Проверить .plugin или .py", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: actions.reviewSource)
        case let .forgetRule(name):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Снять временный выбор «\(name)»", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: actions.forgetRule)
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .plugin(_, plugin, status, compact):
            let label = status.map { plugin.version + " · " + $0 } ?? plugin.version
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: plugin.name, label: label, additionalDetailLabel: compact ? nil : (plugin.author ?? plugin.id), sectionId: self.section, style: .blocks, action: { actions.open(plugin) })
        case let .library(_, action):
            return action.item(presentationData, section: self.section, action: actions.library)
        }
    }
}

private func ayuCatalogNotice(_ context: AccountContext, _ controller: ViewController, _ text: String) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: "Каталог расширений", text: text, actions: [
        TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
    ]), in: .window(.root))
}

private enum AyuCatalogSelection {
    case index(AyuPluginCatalog)
    case review(AyuPluginCatalog.FileReview, matched: Bool, metadata: AyuPluginCatalog.SourceMetadata, mismatch: Bool, rule: AyuPluginTextRule?, issue: AyuPluginTextRule.Issue?)
}

private enum AyuCatalogFile {
    case index
    case listed(AyuPluginCatalog.Item)
    case source

    var errorText: String {
        switch self {
        case .index: return "Выберите extera-plugins.json со схемой 1 размером до 1 МиБ. Проверьте формат и уникальность ID."
        case .listed: return "Файл не прочитан или его размер и SHA-256 не совпадают с каталогом."
        case .source: return "Выберите файл .plugin или .py в UTF-8 размером до 2 МиБ. Проверьте кавычки и скобки в коде."
        }
    }

    func read(_ url: URL) throws -> AyuCatalogSelection {
        switch self {
        case .index:
            let data = try readAyuImportFile(url, limit: AyuPluginCatalog.byteLimit)
            return .index(try AyuPluginCatalog(data: data))
        case let .listed(plugin):
            guard plugin.readable else { throw AyuPluginCatalog.Failure.differentFile }
            let data = try readAyuImportFile(url, limit: plugin.size)
            var header = AyuPluginCatalog.SourceMetadata()
            let review = try plugin.review(data) { header = $0 }
            let mismatch = header.disagrees(with: plugin)
            var rule: AyuPluginTextRule?
            var issue: AyuPluginTextRule.Issue?
            if case .source = review, !mismatch, (plugin.requirements?.values ?? []).allSatisfy({ $0.isEmpty }) {
                rule = AyuPluginTextRule(source: data, header: header) { issue = $0 }
                rule?.catalogCategories = plugin.categories.map(\.rawValue).sorted()
            } else {
                if plugin.requirements?.values.contains(where: { !$0.isEmpty }) == true {
                    header.compatibility.noteCatalogRequirements()
                }
                rule = nil
            }
            return .review(review, matched: true, metadata: header, mismatch: mismatch, rule: rule, issue: issue)
        case .source:
            guard AyuPluginCatalog.canReviewStandalone(url) else { throw AyuPluginCatalog.Failure.differentFile }
            let data = try readAyuImportFile(url, limit: AyuPluginCatalog.sourceByteLimit)
            var header = AyuPluginCatalog.SourceMetadata()
            let result = AyuPluginCatalog.FileReview.inspect(data) { header = $0 }
            if result == .unsupportedEncoding {
                return .review(result, matched: false, metadata: header, mismatch: false, rule: nil, issue: nil)
            }
            guard case .source = result else { throw AyuPluginCatalog.Failure.differentFile }
            var issue: AyuPluginTextRule.Issue?
            let rule = AyuPluginTextRule(source: data, header: header) { issue = $0 }
            return .review(result, matched: false, metadata: header, mismatch: false, rule: rule, issue: issue)
        }
    }
}

private func ayuCatalogReview(context: AccountContext, lines: [String], rule: AyuPluginTextRule?, saved: AyuPluginLibrary.Entry? = nil) -> ViewController {
    let text = lines.joined(separator: "\n\n")
    let input = ValuePromise("")
    let template = ValuePromise(saved?.template ?? rule?.templateInput?.value ?? "")
    // Only advance after this screen commits its own edit. A second screen
    // replacing or deleting the same ID invalidates all stale actions.
    var savedRevision = saved?.revision
    func configured(_ value: String) -> AyuPluginTextRule? {
        guard let rule, rule.templateInput != nil else { return rule }
        return rule.withTemplate(value)
    }
    weak var controller: ItemListController?
    let actions = AyuCatalogActions(update: { input.set($0) }, updateTemplate: { template.set($0) }, resetTemplate: {
        if let field = rule?.templateInput {
            controller?.view.endEditing(true)
            template.set(field.value)
        }
    }, submit: { controller?.view.endEditing(true) }, chooseFile: {
        guard let controller else { return }
        controller.view.endEditing(true)
        // A button from the previous list update must not apply a stale template.
        let _ = (template.get() |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak controller] value in
            guard let controller, let selected = configured(value) else { return }
            ayuSelectDraftPlugin(context, controller: controller, rule: selected, expectedRevision: savedRevision)
        })
    }, library: { action in
        guard let controller, let rule else { return }
        controller.view.endEditing(true)
        switch action {
        case let .save(previous):
            let _ = (template.get() |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak controller] value in
                guard let controller, let selected = configured(value), selected.validForLibrary else { return }
                let custom: String? = rule.templateInput.flatMap { $0.value.utf8.elementsEqual(value.utf8) ? nil : value }
                let title = previous == nil ? "Сохранить правило?" : "Заменить правило?"
                var details = "\(rule.name) · \(rule.version)\nID · \(rule.pluginId)\nSHA-256 · \(rule.sourceSHA256)"
                if let previous {
                    details += "\n\nБудет заменено «\(previous.original.name)» версии \(previous.original.version) вместе с его настройками. Правило нужно будет выбрать заново."
                }
                details += "\n\nВ этом аккаунте сохранятся текстовые операции и настройки. Исходный файл и пробный текст не сохраняются. Чтобы добавить правило в чат, включите «В меню черновика» после сохранения."
                ayuLibraryConfirm(context, controller: controller, title: title, text: details, action: previous == nil ? "Сохранить" : "Заменить", destructive: previous != nil) { controller in
                    ayuChangeLibrary(context, controller: controller, invalidate: previous?.original.pluginId, committed: { library in
                        if saved != nil { savedRevision = library.entry(for: rule.pluginId)?.revision }
                    }) { library in
                        try library.save(rule, template: custom, replacing: previous?.revision)
                    }
                }
            })
        case let .enabled(entry, enabled):
            ayuChangeLibrary(context, controller: controller, invalidate: entry.original.pluginId, committed: { library in
                if saved != nil { savedRevision = library.entry(for: entry.original.pluginId)?.revision }
            }) { library in
                try library.setEnabled(enabled, for: entry)
            }
        case let .delete(entry):
            ayuLibraryConfirm(context, controller: controller, title: "Удалить правило?", text: "«\(entry.original.name)» и его настройки исчезнут из этого аккаунта. Для повторного добавления понадобится файл.", action: "Удалить", destructive: true) { controller in
                ayuChangeLibrary(context, controller: controller, invalidate: entry.original.pluginId, dismiss: saved != nil) { library in
                    try library.remove(entry)
                }
            }
        case .retry: ayuLibraryChanged.set(UUID())
        default: break
        }
    })
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, input.get(), template.get(), ayuDraftPluginsUpdated.get(), ayuLibrarySignal(context))
    |> map { data, value, templateValue, _, library -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(data)
        let state = ItemListControllerState(presentationData: presentation, title: .text(saved?.original.name ?? "Проверка расширения"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        var entries: [AyuCatalogEntry] = []
        if let original = rule {
            if let revision = savedRevision, library?.entry(for: original.pluginId)?.revision != revision {
                if library == nil {
                    entries.append(.library(0, .retry))
                    entries.append(.info("Список правил недоступен."))
                } else {
                    entries.append(.info("Сохранённое правило изменилось или удалено. Вернитесь к списку."))
                }
                return (state, (ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false), actions))
            }
            if let field = original.templateInput {
                entries.append(.template(templateValue, field.title))
            }
            entries.append(.sample(value, original.inputHint))
            if let field = original.templateInput, !templateValue.utf8.elementsEqual(field.value.utf8) {
                entries.append(.resetTemplate)
            }
            let instructions = "Введите шаблон до 512 байт. Для имени используйте {name}, для фигурных скобок — {{ и }}."
            guard let rule = configured(templateValue) else {
                entries.append(.info("Шаблон не подходит. " + instructions + "\n\n" + text))
                return (state, (ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false), actions))
            }
            let result: String
            if value.isEmpty {
                result = "Введите текст выше, чтобы проверить правило."
            } else {
                switch rule.preview(value) {
                case .unchanged: result = "Условие не подошло. Текст без изменений."
                case .cancelled: result = "Правило отменило бы отправку."
                case .tooLong: result = "Превышен предел пробы в 4096 байт."
                case let .modified(output): result = output.isEmpty ? "Получилась пустая строка." : "Результат\n" + output
                }
            }
            var help = "Проба текстового правила на устройстве. Сообщение не отправляется."
            if rule.templateInput != nil {
                help += "\n" + instructions + " После правки выберите правило заново, чтобы применять новый шаблон в чате."
            }
            if rule.canEditDraft {
                if library?.safeMode == false {
                    entries.append(.file("Выбрать для черновиков"))
                }
                if let library, rule.validForLibrary {
                    let previous = library.entry(for: rule.pluginId)
                    let sameFile = previous?.original.sourceSHA256 == rule.sourceSHA256
                    let prior = previous?.configured?.templateInput?.value ?? ""
                    let sameCategories = rule.catalogCategories.isEmpty || previous?.original.catalogCategories == rule.catalogCategories
                    let unchanged = sameFile && sameCategories && prior.utf8.elementsEqual(templateValue.utf8)
                    if unchanged {
                        help += " Правило сохранено в этом аккаунте."
                    } else {
                        entries.append(.library(0, .save(previous)))
                    }
                    if let previous, sameFile {
                        entries.append(.library(1, .delete(previous)))
                        if unchanged {
                            entries.append(.library(2, .enabled(previous, previous.enabled)))
                            help += " Переключатель «В меню черновика» сохраняется после перезапуска."
                        }
                    }
                } else if library == nil {
                    entries.append(.library(2, .retry))
                    help += " Список правил недоступен."
                } else {
                    help += " Это правило доступно только до перезапуска."
                }
                if library?.safeMode == true {
                    help += " Включён безопасный режим. Меню правил в чате скрыто."
                } else if library != nil {
                    help += " Кнопка «Выбрать для черновиков» действует до перезапуска. В чате выделите обычный текст и нажмите «Правило». Замена требует подтверждения."
                    if let current = ayuTemporaryRuleName(context) {
                        help += "\nВременно выбрано «\(current)». Снять выбор можно в каталоге."
                    }
                }
            }
            let steps = library?.review(rule) ?? rule.reviewSteps.joined(separator: "\n")
            entries.append(.info([help, result, steps, text].joined(separator: "\n\n")))
        } else {
            entries.append(.info(text))
        }
        return (state, (ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false), actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

private func ayuCatalogFile(context: AccountContext, controller: ViewController, file: AyuCatalogFile) {
    let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
    let types: [String]
    if case .index = file { types = ["public.json", "public.plain-text"] } else { types = ["public.data"] }
    let picker = legacyICloudFilePicker(theme: theme, documentTypes: types, completion: { [weak controller] urls in
        guard let url = urls.first else { return }
        ayuCatalogQueue.async { [weak controller] in
            let result = Result { try file.read(url) }
            Queue.mainQueue().async { [weak controller] in
                guard let controller, controller.navigationController?.topViewController === controller else { return }
                switch result {
                case let .success(.index(catalog)):
                    controller.push(ayuPluginCatalogList(context: context, page: .catalog(catalog, nil)))
                case let .success(.review(review, matched, header, mismatch, rule, issue)):
                    var lines = [matched ? "Размер и SHA-256 совпадают с каталогом." : "Файл проверен на устройстве без сверки с каталогом."]
                    switch review {
                    case .unsupportedEncoding:
                        lines.append("В начале файла указана другая кодировка. Для проверки полей и пробы правила сохраните файл в UTF-8 и обновите строку coding.")
                    case .checksumOnly:
                        if case let .listed(item) = file, item.isArchive {
                            lines.append("Для архивов .elyx и .eaf доступна только проверка размера и SHA-256. Содержимое архива не распаковывалось.")
                        } else {
                            lines.append("Текст не удалось разобрать. Проверьте кодировку UTF-8, кавычки и скобки.")
                        }
                    case let .source(references):
                        if mismatch {
                            lines.append("ID или версия в файле отличаются от записи каталога.")
                        }
                        if rule == nil {
                            lines.append("Проба недоступна. Goldagram распознаёт отдельные текстовые правила в on_send_message_hook и преобразование текста черновика в некоторых MethodHook.")
                            var reasons = header.unavailableReasons(ruleLimit: AyuPluginTextRule.sourceLimit)
                            if let issue { reasons.append(issue.message) }
                            lines.append(contentsOf: reasons)
                            let dependencies = header.compatibility.lines
                            if !dependencies.isEmpty {
                                lines.append("Возможные зависимости по импортам и вызовам\n\n" + dependencies.joined(separator: "\n\n"))
                            } else if reasons.isEmpty && !mismatch {
                                lines.append("Весь файл должен описывать одно поддерживаемое текстовое правило. Такого соответствия нет.")
                            }
                        } else if let rule {
                            if rule.usesDraftHook {
                                lines.append("Из MethodHook перенесено только преобразование текста первого аргумента. В черновике оно действует по нажатию «Правило». Автоматического перехвата нет.")
                            }
                            if rule.usesJavaString {
                                lines.append("Операции с java.lang.String выполняются средствами Goldagram. Виртуальная машина Java не запускается.")
                            } else if !rule.usesDraftHook {
                                lines.append("Goldagram распознал текстовое правило и может применить его локально.")
                            }
                        }
                        if !header.values.isEmpty {
                            let fields: [(AyuPluginCatalog.SourceMetadata.Field, String)] = [
                                (.name, "Название"), (.id, "ID"), (.version, "Версия"), (.author, "Автор"),
                                (.app, "exteraGram"), (.sdk, "SDK"), (.minimum, "Минимальная версия"),
                                (.description, "Описание")
                            ]
                            let values = fields.compactMap { field, title -> String? in
                                guard let value = header.values[field] else { return nil }
                                return "\(title) · \(value)"
                            }
                            lines.append("Указано в файле\n" + values.joined(separator: "\n"))
                        }
                        if references.isEmpty {
                            lines.append("В тексте не встретились знакомые названия функций и модулей.")
                        } else {
                            lines.append("Возможные действия по названиям в коде\n" + references.map { "• " + $0.rawValue }.joined(separator: "\n"))
                        }
                    }
                    if let rule { lines.append("SHA-256 исходного файла\n" + rule.sourceSHA256) }
                    lines.append("Пределы проверки\nАнализ имён в тексте может пропустить действия и не определяет безопасность файла. Для пробы доступны правила до 32 КиБ и до восьми операций. Python-код не запускается.")
                    controller.push(ayuCatalogReview(context: context, lines: lines, rule: rule))
                case .failure:
                    ayuCatalogNotice(context, controller, file.errorText)
                }
            }
        }
    })
    controller.present(picker, in: .window(.root))
}

private func ayuCatalogDownload(context: AccountContext, controller: ViewController, input: String, refresh: ((AyuPluginCatalog) -> Void)? = nil) {
    guard let url = AyuPluginCatalog.githubIndex(input) else {
        ayuCatalogNotice(context, controller, "Вставьте HTTPS-ссылку на репозиторий GitHub, его ветку или файл extera-plugins.json на GitHub. Подойдёт и ссылка exteraPluginRepo на такой репозиторий.")
        return
    }
    let presentation = context.sharedContext.currentPresentationData.with { $0 }
    controller.present(textAlertController(context: context, title: "Открыть каталог?", text: "GitHub увидит ваш IP-адрес. Загрузится только список расширений.\n\n\(url.absoluteString)", actions: [
        TextAlertAction(type: .genericAction, title: presentation.strings.Common_Cancel, action: {}),
        TextAlertAction(type: .defaultAction, title: "Открыть", action: { [weak controller] in
            guard let controller, controller.navigationController?.topViewController === controller else { return }
            let download = Task.detached(priority: .userInitiated) { () throws -> AyuPluginCatalog in
                let data = try await readAyuImportLink(url, limit: AyuPluginCatalog.byteLimit)
                try Task.checkCancellation()
                return try AyuPluginCatalog(data: data)
            }
            let progress = OverlayStatusController(theme: presentation.theme, type: .loading(cancelled: { download.cancel() }))
            controller.present(progress, in: .window(.root))
            Task { @MainActor [weak controller] in
                let result = await download.result
                progress.dismiss()
                guard !download.isCancelled, let controller, controller.navigationController?.topViewController === controller else { return }
                switch result {
                case let .success(catalog):
                    if let refresh {
                        refresh(catalog)
                    } else {
                        controller.push(ayuPluginCatalogList(context: context, page: .catalog(catalog, url.absoluteString)))
                    }
                case .failure:
                    ayuCatalogNotice(context, controller, "Не удалось открыть каталог. Проверьте ссылку, доступность файла без входа, схему 1 и размер до 1 МиБ.")
                }
            }
        })
    ]), in: .window(.root))
}

private func ayuOpenSavedPlugin(context: AccountContext, controller: ViewController, entry: AyuPluginLibrary.Entry) {
    let rule = entry.original
    var lines = ["Сохранённое текстовое правило", "\(rule.name) · \(rule.version)\nID · \(rule.pluginId)"]
    if let author = rule.author { lines.append("Автор · \(author)") }
    let categories = rule.catalogCategories.compactMap { AyuPluginCatalog.Category(rawValue: $0)?.title }
    if !categories.isEmpty { lines.append(categories.joined(separator: ", ")) }
    lines.append("SHA-256 исходного файла\n" + rule.sourceSHA256)
    lines.append("Сохранены только операции над текстом. Автоматического запуска при отправке нет.")
    controller.push(ayuCatalogReview(context: context, lines: lines, rule: rule, saved: entry))
}

private func ayuCatalogDetails(context: AccountContext, plugin: AyuPluginCatalog.Item) -> ViewController {
    weak var controller: ItemListController?
    let actions = AyuCatalogActions(chooseFile: {
        guard let controller, plugin.readable else { return }
        ayuCatalogFile(context: context, controller: controller, file: .listed(plugin))
    }, library: { action in
        guard let controller, case let .saved(entry, _) = action else { return }
        ayuOpenSavedPlugin(context: context, controller: controller, entry: entry)
    })
    var lines = ["\(plugin.name) · \(plugin.version)", plugin.id]
    if let author = plugin.author { lines.append("Автор · \(author.prefix(200))") }
    if let categories = plugin.category { lines.append("Категории · \(categories.values.joined(separator: ", ").prefix(200))") }
    if let description = plugin.description { lines.append("\n" + description.prefix(2000)) }
    if let version = plugin.app_version { lines.append("exteraGram · \(version.prefix(100))") }
    if let version = plugin.sdk_version { lines.append("SDK · \(version.prefix(100))") }
    if let requirements = plugin.requirements { lines.append("Зависимости · \(requirements.values.joined(separator: ", ").prefix(1000))") }
    lines.append("\nФайл · \(plugin.file.prefix(512))\nРазмер · \(plugin.size) байт\nSHA-256 · \(plugin.sha256)")
    lines.append("\nРасширение предназначено для Android. Goldagram на iOS не запускает его код.")
    if !plugin.readable { lines.append("Проверка файла такого типа или размера недоступна.") }
    let text = lines.joined(separator: "\n")
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, ayuLibrarySignal(context))
    |> map { data, library -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(data)
        let state = ItemListControllerState(presentationData: presentation, title: .text(plugin.name), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        var entries: [AyuCatalogEntry] = []
        if plugin.readable { entries.append(.file("Проверить файл без запуска")) }
        if let library, let entry = library.entry(for: plugin.id), let status = library.match(plugin).label {
            entries.append(.info(text + "\n\n\(status). В этом аккаунте сохранено правило версии \(entry.original.version)."))
            entries.append(.library(0, .saved(entry, library.compact)))
        } else {
            entries.append(.info(text))
        }
        return (state, (ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false), actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

func ayuPluginCatalogController(context: AccountContext) -> ViewController {
    return ayuPluginCatalogList(context: context, page: .home)
}

private enum AyuCatalogPage {
    case home
    case rules
    case repositories
    case repository(String)
    case catalog(AyuPluginCatalog, String?)

    var title: String {
        switch self {
        case .home: return "Каталог расширений"
        case .rules: return "Сохранённые правила"
        case .repositories: return "Мои репозитории"
        case .repository: return "Репозиторий"
        case let .catalog(catalog, _): return catalog.name
        }
    }
}

private func ayuPluginCatalogList(context: AccountContext, page: AyuCatalogPage) -> ViewController {
    let input = ValuePromise("", ignoreRepeated: true)
    let category = ValuePromise<AyuPluginCatalog.Category?>(nil)
    let choosing = ValuePromise(false, ignoreRepeated: true)
    let scope = ValuePromise(AyuCatalogScope.all, ignoreRepeated: true)
    let recent = ValuePromise(false, ignoreRepeated: true)
    let refreshed = ValuePromise<AyuPluginCatalog?>(nil)
    weak var controller: ItemListController?
    let actions = AyuCatalogActions(update: { input.set($0) }, toggleCategories: {
        controller?.view.endEditing(true)
        let _ = (choosing.get() |> take(1)).startStandalone(next: { choosing.set(!$0) })
    }, selectCategory: { selected in
        category.set(selected)
        choosing.set(false)
    }, submit: {
        guard let controller else { return }
        controller.view.endEditing(true)
        if case .home = page {
            let _ = (input.get() |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak controller] value in
                guard let controller else { return }
                ayuCatalogDownload(context: context, controller: controller, input: value)
            })
        } else if case let .repository(link) = page {
            ayuCatalogDownload(context: context, controller: controller, input: link)
        }
    }, chooseFile: {
        guard let controller else { return }
        controller.view.endEditing(true)
        ayuCatalogFile(context: context, controller: controller, file: .index)
    }, reviewSource: {
        guard let controller else { return }
        controller.view.endEditing(true)
        ayuCatalogFile(context: context, controller: controller, file: .source)
    }, forgetRule: {
        guard let controller else { return }
        ayuSelectDraftPlugin(context, controller: controller, rule: nil)
    }, open: { plugin in
        controller?.push(ayuCatalogDetails(context: context, plugin: plugin))
    }, library: { action in
        guard let controller else { return }
        controller.view.endEditing(true)
        switch action {
        case .rules:
            controller.push(ayuPluginCatalogList(context: context, page: .rules))
        case .repositories:
            controller.push(ayuPluginCatalogList(context: context, page: .repositories))
        case let .repository(link), let .manage(link):
            controller.push(ayuPluginCatalogList(context: context, page: .repository(link)))
        case let .addRepository(link):
            ayuLibraryConfirm(context, controller: controller, title: "Добавить репозиторий?", text: "Ссылка сохранится в этом аккаунте. Каталог загрузится только по запросу.\n\n" + link, action: "Добавить", destructive: false) { controller in
                ayuChangeLibrary(context, controller: controller) { library in
                    try library.addRepository(link)
                }
            }
        case let .removeRepository(link):
            ayuLibraryConfirm(context, controller: controller, title: "Удалить репозиторий?", text: "Сохранённые правила останутся на устройстве.\n\n" + link, action: "Удалить", destructive: true) { controller in
                ayuChangeLibrary(context, controller: controller, dismiss: true) { library in
                    try library.removeRepository(link)
                }
            }
        case let .refresh(link):
            if case .catalog = page {
                ayuCatalogDownload(context: context, controller: controller, input: link, refresh: { catalog in
                    category.set(nil)
                    choosing.set(false)
                    refreshed.set(catalog)
                })
            } else {
                ayuCatalogDownload(context: context, controller: controller, input: link)
            }
        case let .openRepository(link):
            guard let page = AyuPluginCatalog.repositoryPage(link) else { return }
            ayuLibraryConfirm(context, controller: controller, title: "Открыть GitHub?", text: page.absoluteString, action: "Открыть", destructive: false) { _ in
                context.sharedContext.applicationBindings.openUrl(page.absoluteString)
            }
        case let .copyLink(link):
            UIPasteboard.general.string = link
            ayuCatalogNotice(context, controller, "Ссылка скопирована.")
        case let .shareLink(link):
            let screen = context.sharedContext.makeShareScreen(context: context, params: ShareControllerParams(subject: .url(link)))
            controller.present(screen, in: .window(.root))
        case let .saved(entry, _):
            ayuOpenSavedPlugin(context: context, controller: controller, entry: entry)
        case let .compact(value):
            ayuChangeLibrary(context, controller: controller) { $0.compact = value }
        case let .safeMode(value):
            ayuChangeLibrary(context, controller: controller) { $0.setSafeMode(value) }
        case let .scope(current):
            scope.set(current.next)
        case let .recent(value):
            recent.set(!value)
        case .documentation:
            context.sharedContext.applicationBindings.openUrl("https://plugins.exteragram.app/docs/first-plugin")
        case .retry:
            ayuLibraryChanged.set(UUID())
        case .save, .delete, .enabled:
            break
        }
    })
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, input.get(), category.get(), choosing.get(), ayuDraftPluginsUpdated.get(), ayuLibrarySignal(context), scope.get(), recent.get(), refreshed.get())
    |> map { data, value, selected, expanded, _, library, scope, recent, refreshed -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(data)
        let title = refreshed?.name ?? page.title
        let state = ItemListControllerState(presentationData: presentation, title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        let entries = ayuCatalogEntries(page, library: library, value: value, selected: selected, expanded: expanded, scope: scope, recent: recent, refreshed: refreshed, active: ayuTemporaryRuleName(context))
        return (state, (ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: false), actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

private func ayuCatalogEntries(_ page: AyuCatalogPage, library: AyuPluginLibrary?, value: String, selected: AyuPluginCatalog.Category?, expanded: Bool, scope: AyuCatalogScope, recent: Bool, refreshed: AyuPluginCatalog?, active: String?) -> [AyuCatalogEntry] {
    var entries: [AyuCatalogEntry] = []
    let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
    func categories(_ options: [AyuPluginCatalog.Category]) {
        guard !options.isEmpty || selected != nil else { return }
        entries.append(.categories(selected))
        if expanded {
            entries.append(.categoryChoice(0, nil))
            for (index, option) in options.enumerated() {
                entries.append(.categoryChoice(index + 1, option))
            }
        }
    }
    func repositoryButton(_ link: String) {
        if let library {
            entries.append(.library(4, library.repositories.contains(link) ? .manage(link) : .addRepository(link)))
        }
    }
    let unavailable: [AyuCatalogEntry] = [.library(0, .retry), .info("Список недоступен. Сохранённые данные не изменены.")]
    switch page {
    case .home:
        entries = [.input(value, searching: false), .github, .file("Открыть каталог из «Файлов»"), .reviewSource]
        if let active { entries.append(.forgetRule(active)) }
        if let library {
            entries.append(.library(0, .rules(library.rules.count)))
            entries.append(.library(1, .repositories(library.repositories.count)))
            if let link = AyuPluginCatalog.githubIndex(value)?.absoluteString { repositoryButton(link) }
            entries.append(.library(5, .compact(library.compact)))
        } else {
            entries.append(.library(0, .retry))
        }
        entries.append(.library(6, .documentation))
        if let library { entries.append(.library(7, .safeMode(library.safeMode))) }
        entries.append(.info("Безопасный режим скрывает все правила в чатах и снимает временный выбор. Сохранённые правила и их переключатели остаются в этом аккаунте.\n\nУкажите публичный репозиторий GitHub, ссылку exteraPluginRepo на GitHub или выберите extera-plugins.json. Для простых текстовых правил доступна проба на устройстве. Установка Android-плагинов на iOS недоступна."))
    case .repositories:
        guard let library else { return unavailable }
        entries.append(.input(value, searching: false))
        if let link = AyuPluginCatalog.githubIndex(value)?.absoluteString { repositoryButton(link) }
        entries.append(.info("Вставьте ссылку на GitHub в поле выше. Открытие и обновление каталога требуют подтверждения."))
        for (index, link) in library.repositories.enumerated() {
            entries.append(.library(index, .repository(link)))
        }
    case let .repository(link):
        entries.append(.github)
        if AyuPluginCatalog.repositoryPage(link) != nil { entries.append(.library(0, .openRepository(link))) }
        if let share = AyuPluginCatalog.repositoryShareLink(link) {
            entries.append(.library(1, .copyLink(share)))
            entries.append(.library(2, .shareLink(share)))
        }
        if let library {
            entries.append(.library(3, library.repositories.contains(link) ? .removeRepository(link) : .addRepository(link)))
        }
        entries.append(.info(link))
    case .rules:
        guard let library else { return unavailable }
        entries.append(.input(value, searching: true))
        if let active { entries.append(.forgetRule(active)) }
        entries.append(.library(0, .recent(recent)))
        categories(AyuPluginCatalog.Category.allCases.filter { option in
            library.rules.contains { $0.original.catalogCategories.contains(option.rawValue) }
        })
        var matches = library.rules.filter { $0.contains(query, category: selected) }
        if !recent {
            matches.sort { $0.original.name.localizedCaseInsensitiveCompare($1.original.name) == .orderedAscending }
        }
        if matches.isEmpty {
            entries.append(.info(library.rules.isEmpty ? "Выберите «Проверить .plugin или .py» в каталоге и сохраните распознанное правило." : "Совпадений нет."))
        } else if library.safeMode {
            entries.append(.info("Безопасный режим скрывает все правила в чатах. После его отключения галочки снова определят состав меню."))
        } else {
            entries.append(.info("Галочкой отмечены правила в меню черновика. Откройте правило, чтобы изменить выбор."))
        }
        for (index, entry) in matches.enumerated() {
            entries.append(.library(index, .saved(entry, library.compact)))
        }
    case let .catalog(original, link):
        let catalog = refreshed ?? original
        entries.append(.input(value, searching: true))
        if let library, !library.rules.isEmpty { entries.append(.library(0, .scope(scope))) }
        if let link {
            entries.append(.library(1, .refresh(link)))
            entries.append(.library(2, .manage(link)))
        }
        categories(catalog.categories)
        let matches = catalog.matchingIndices(value, category: selected)
        let filter: AyuCatalogScope = library?.rules.isEmpty == false ? scope : .all
        if filter == .differences {
            entries.append(.info("Показаны совпадения по ID с другой версией, размером или SHA-256. Сравнение не определяет, какая версия новее. Для замены проверьте файл и подтвердите обновление."))
        }
        var shown = 0
        for index in matches {
            let plugin = catalog.plugins[index]
            let status = library?.match(plugin) ?? .missing
            if filter != .all && status == .missing { continue }
            if filter == .differences && status == .same { continue }
            entries.append(.plugin(index, plugin, status.label, library?.compact ?? false))
            shown += 1
        }
        if shown == 0 {
            if filter == .differences { entries.removeLast() }
            entries.append(.info(catalog.plugins.isEmpty ? "В каталоге нет расширений." : "Совпадений нет."))
        }
    }
    return entries
}
