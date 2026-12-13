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
import OverlayStatusController
import AlertComponent

private let ayuFilterImportQueue = Queue(name: "Goldagram.AndroidFilterImport", qos: .userInitiated)

enum AyuFilterExchange: Int, CaseIterable {
    case importFile
    case paste
    case importLink
    case export
}

// Route both forms through the Android host and path checks before starting a request.
func ayuFilterClipboardLink(_ input: String) -> URL? {
    guard input.utf8.count <= 4096 else { return nil }
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let https = "https://"
    let route = text.prefix(https.count).lowercased() == https ? "tg://ayu/filters/import/" + String(text.dropFirst(https.count)) : text
    guard let link = URL(string: route), AyuAndroidFilterImport.downloadURL(for: link) != nil else { return nil }
    return link
}

func withActiveAyuFilterExchange(context: AccountContext, from controller: ViewController, cancelled: @escaping () -> Void, perform: @escaping (ViewController) -> Void) {
    let _ = (context.sharedContext.activeAccountsWithInfo
    |> take(1)
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] active in
        guard active.primary == context.account.id, let controller,
              controller.navigationController?.topViewController === controller, controller.viewIfLoaded?.window != nil else {
            cancelled()
            return
        }
        perform(controller)
    })
}

func presentAyuFilterNotice(context: AccountContext, from controller: ViewController, text: String) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: "Фильтры сообщений", text: text, actions: [
        TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
    ]), in: .window(.root))
}

func presentAyuFilterExchange(_ action: AyuFilterExchange, context: AccountContext, from controller: ViewController, finished: @escaping () -> Void) {
    withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
        switch action {
        case .importFile:
            presentAyuAndroidFilterImport(context: context, from: controller, finished: finished)
        case .paste:
            // Read only in response to an explicit Paste tap, never when
            // opening the screen. Parse the same snapshot the user approved.
            guard let text = UIPasteboard.general.string, !text.isEmpty else {
                finished()
                presentAyuFilterNotice(context: context, from: controller, text: "Не удалось получить текст из буфера обмена.")
                return
            }
            prepareAyuAndroidFilterImport(context: context, from: controller, read: {
                guard text.utf8.count <= AyuAndroidFilterImport.maximumFileSize else {
                    throw AyuAndroidFilterImport.Error.fileTooLarge
                }
                return Data(text.utf8)
            }, finished: finished)
        case .importLink:
            guard let text = UIPasteboard.general.string, let link = ayuFilterClipboardLink(text) else {
                finished()
                presentAyuFilterNotice(context: context, from: controller, text: "Скопируйте ссылку AyuGram или прямую ссылку HTTPS на файл с dpaste.com, gist.githubusercontent.com, pastebin.com или nekobin.com.")
                return
            }
            presentAyuAndroidFilterImportLink(context: context, from: controller, url: link, finished: finished)
        case .export:
            prepareAyuFilterExport(context: context, from: controller, finished: finished)
        }
    }
}

private func prepareAyuFilterExport(context: AccountContext, from controller: ViewController, finished: @escaping () -> Void) {
    let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
    |> deliverOn(ayuFilterImportQueue)
    |> map { filters in
        return (filters, Result { try AyuAndroidFilterExport(sharedFrom: filters) })
    }
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] filters, result in
        guard let controller else {
            finished()
            return
        }
        withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
            switch result {
            case let .failure(error):
                finished()
                let message: String
                switch error as? AyuAndroidFilterImport.Error {
                case .tooManyRules?: message = "В экспорт входит больше 1000 правил. Данные не скопированы."
                case .fileTooLarge?: message = "Экспорт больше 1 МБ. Данные не скопированы."
                default: message = "Не удалось подготовить экспорт."
                }
                presentAyuFilterNotice(context: context, from: controller, text: message)
            case let .success(export):
                presentAyuFilterExportPreview(context: context, from: controller, filters: filters, export: export, finished: finished)
            }
        }
    })
}

private enum AyuFilterExportTarget {
    case clipboard
    case file
    case publish
}

private func presentAyuFilterExportPreview(context: AccountContext, from controller: ViewController, filters: AyuMessageFilters, export: AyuAndroidFilterExport, finished: @escaping () -> Void) {
    var lines = ["Общих правил — \(export.ruleCount)."]
    if export.convertedCount > 0 {
        lines.append("Из них обычных фраз — \(export.convertedCount). Они станут регулярными выражениями. Сопоставление может отличаться.")
    }
    if export.skippedCount > 0 {
        lines.append("Пропущено шаблонов типов, кнопок, повторов или несовместимых правил — \(export.skippedCount).")
    }
    lines.append("Не входят правила чатов (\(export.chatRuleCount)), исключения (\(export.exclusionCount)), скрытые отправители и общие переключатели.")
    guard export.ruleCount != 0 else {
        finished()
        presentAyuFilterNotice(context: context, from: controller, text: lines.joined(separator: "\n"))
        return
    }
    if !filters.enabled {
        lines.append("Сейчас фильтры выключены. После импорта правила могут начать действовать.")
    }
    lines.append("JSON содержит тексты и идентификаторы правил. Буфер доступен на этом устройстве 5 минут.")
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    var target: AyuFilterExportTarget?
    let alert = AlertScreen(context: context, title: "Экспорт в AyuGram Android", text: lines.joined(separator: "\n"), actions: [
        .init(title: strings.Common_Cancel, type: .generic, action: {}),
        .init(title: "Скопировать", type: .generic, action: { target = .clipboard }),
        .init(title: "В «Файлы»", type: .default, action: { target = .file }),
        .init(title: "Опубликовать на dpaste.com…", type: .destructive, action: { target = .publish })
    ])
    alert.dismissed = { [weak controller] _ in
        guard let controller, let target else {
            finished()
            return
        }
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
        |> deliverOnMainQueue).startStandalone(next: { [weak controller] current in
            guard let controller else {
                finished()
                return
            }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
                guard filters == current else {
                    finished()
                    presentAyuFilterNotice(context: context, from: controller, text: "Правила изменились. Откройте экспорт заново.")
                    return
                }
                switch target {
                case .clipboard:
                    UIPasteboard.general.setItems([["public.utf8-plain-text": String(decoding: export.data, as: UTF8.self)]], options: [
                        .localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 300)
                    ])
                    finished()
                case .file:
                    writeAyuFilterExport(context: context, from: controller, data: export.data, finished: finished)
                case .publish:
                    confirmAyuFilterPublication(context: context, from: controller, filters: filters, export: export, finished: finished)
                }
            }
        })
    }
    controller.present(alert, in: .window(.root))
}

private final class AyuFilterExportFile {
    let file = EngineTempBox.shared.tempFile(fileName: "AyuGram-filters-v2.json")

    deinit {
        EngineTempBox.shared.dispose(self.file)
    }
}

private func writeAyuFilterExport(context: AccountContext, from controller: ViewController, data: Data, finished: @escaping () -> Void) {
    ayuFilterImportQueue.async { [weak controller] in
        let temporary = AyuFilterExportFile()
        let url = URL(fileURLWithPath: temporary.file.path)
        let result = Result { try data.write(to: url, options: [.atomic, .completeFileProtection]) }
        Queue.mainQueue().async { [weak controller] in
            guard let controller else {
                finished()
                return
            }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
                guard case .success = result else {
                    finished()
                    presentAyuFilterNotice(context: context, from: controller, text: "Не удалось записать файл фильтров.")
                    return
                }
                let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
                // The picker reports both the result and viewDidDisappear
                // through dismissed. A late second callback must not unlock a
                // new exchange that the user started in the meantime.
                var didFinish = false
                let picker = legacyICloudFilePicker(theme: theme, mode: .export, url: url, documentTypes: [], dismissed: {
                    guard !didFinish else { return }
                    didFinish = true
                    finished()
                }, completion: { [temporary] _ in
                    withExtendedLifetime(temporary) {}
                })
                controller.present(picker, in: .window(.root))
            }
        }
    }
}

private enum AyuFilterImportFileError: Error {
    case unreadable
    case downloadFailed
}

private final class AyuFilterImportSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private func ayuFilterExchangeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    return URLSession(configuration: configuration)
}

// Match the Android form. Accept only the reviewed shared-rule export, never a
// caller-provided payload or an address obtained from a filter document.
func ayuFilterPublicationRequest(_ export: AyuAndroidFilterExport) -> URLRequest? {
    guard export.ruleCount > 0, let url = URL(string: "https://dpaste.com/api/v2/") else { return nil }
    let boundary = "Goldagram-\(UUID().uuidString)"
    var body = Data()
    func add(_ name: String, _ value: Data) {
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
        body.append(value)
        body.append(contentsOf: "\r\n".utf8)
    }
    add("content", export.data)
    add("syntax", Data("json".utf8))
    add("title", Data("AyuGram Filters".utf8))
    body.append(contentsOf: "--\(boundary)--\r\n".utf8)
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    return request
}

func ayuPublishedFilterLink(_ location: String) -> String? {
    let prefix = "https://dpaste.com/"
    let code = location.dropFirst(prefix.count)
    guard location.hasPrefix(prefix), !code.isEmpty, code.utf8.count <= 128,
          code.utf8.allSatisfy({ (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) }) else {
        return nil
    }
    return location + ".txt"
}

private func publishAyuFilters(_ export: AyuAndroidFilterExport) async throws -> String {
    guard let request = ayuFilterPublicationRequest(export) else { throw AyuFilterImportFileError.downloadFailed }
    let session = ayuFilterExchangeSession()
    defer { session.invalidateAndCancel() }
    let (_, response) = try await session.bytes(for: request, delegate: AyuFilterImportSessionDelegate())
    guard let response = response as? HTTPURLResponse, (200 ... 299).contains(response.statusCode), response.url == request.url,
          let location = response.value(forHTTPHeaderField: "Location"), let link = ayuPublishedFilterLink(location) else {
        throw AyuFilterImportFileError.downloadFailed
    }
    return link
}

private func confirmAyuFilterPublication(context: AccountContext, from controller: ViewController, filters: AyuMessageFilters, export: AyuAndroidFilterExport, finished: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let text = "На сторонний сайт dpaste.com попадут тексты и идентификаторы общих правил, включая выключенные. Всего правил — \(export.ruleCount). Любой, кто получит ссылку, сможет их прочитать. Отозвать ссылку из приложения нельзя."
    var confirmed = false
    let alert = AlertScreen(context: context, title: "Опубликовать фильтры?", text: text, actions: [
        .init(title: presentationData.strings.Common_Cancel),
        .init(title: "Опубликовать на dpaste.com", type: .destructive, action: { confirmed = true })
    ])
    alert.dismissed = { [weak controller] _ in
        guard confirmed, let controller else {
            finished()
            return
        }
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
        |> deliverOnMainQueue).startStandalone(next: { [weak controller] current in
            guard let controller else {
                finished()
                return
            }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
                guard filters == current else {
                    finished()
                    presentAyuFilterNotice(context: context, from: controller, text: "Правила изменились. Откройте экспорт заново.")
                    return
                }
                let progress = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: nil))
                controller.present(progress, in: .window(.root))
                Task { @MainActor [weak controller] in
                    let link = try? await publishAyuFilters(export)
                    progress.dismiss()
                    guard let controller else {
                        finished()
                        return
                    }
                    withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
                        finished()
                        guard let link else {
                            presentAyuFilterNotice(context: context, from: controller, text: "Ссылка не получена. Сайт мог уже принять данные. Автоматического повтора не будет.")
                            return
                        }
                        controller.present(textAlertController(context: context, title: "Фильтры опубликованы", text: link, actions: [
                            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Close, action: {}),
                            TextAlertAction(type: .defaultAction, title: "Скопировать ссылку", action: {
                                UIPasteboard.general.setItems([["public.utf8-plain-text": link]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 300)])
                            })
                        ]), in: .window(.root))
                    }
                }
            }
        })
    }
    controller.present(alert, in: .window(.root))
}

func readAyuImportLink(_ url: URL, limit: Int) async throws -> Data {
    let session = ayuFilterExchangeSession()
    defer {
        session.invalidateAndCancel()
    }
    let (bytes, response) = try await session.bytes(from: url, delegate: AyuFilterImportSessionDelegate())
    guard let response = response as? HTTPURLResponse, response.statusCode == 200, response.url == url else {
        throw AyuFilterImportFileError.downloadFailed
    }
    guard response.expectedContentLength <= Int64(limit) else {
        throw AyuAndroidFilterImport.Error.fileTooLarge
    }
    // Content-Length may be unknown or refer to compressed bytes.
    var data = Data()
    for try await byte in bytes {
        if data.count % 4096 == 0 {
            try Task.checkCancellation()
        }
        guard data.count < limit else {
            throw AyuAndroidFilterImport.Error.fileTooLarge
        }
        data.append(byte)
    }
    return data
}

func readAyuImportFile(_ url: URL, limit: Int) throws -> Data {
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
    if let fileError = error as? AyuFilterImportFileError, fileError == .downloadFailed {
        return "Не удалось загрузить фильтры. Проверьте подключение и прямую ссылку на файл без перенаправлений."
    }
    guard let importError = error as? AyuAndroidFilterImport.Error else {
        return "Не удалось прочитать файл. Попробуйте выбрать его ещё раз."
    }
    switch importError {
    case .fileTooLarge:
        return "Объём данных больше 1 МБ."
    case .unsupportedVersion:
        return "Поддерживается формат экспорта фильтров AyuGram Android версии 2."
    case .tooManyRules:
        return "Слишком много записей. Выберите меньший список."
    case .invalidFormat:
        return "Не удалось прочитать список фильтров AyuGram Android."
    }
}

private func presentAyuAndroidFilterImport(context: AccountContext, from controller: ViewController, finished: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let picker = legacyICloudFilePicker(theme: presentationData.theme, documentTypes: ["public.json", "public.plain-text"], completion: { [weak controller] urls in
        guard let url = urls.first, let controller else {
            finished()
            return
        }
        prepareAyuAndroidFilterImport(context: context, from: controller, read: {
            try readAyuImportFile(url, limit: AyuAndroidFilterImport.maximumFileSize)
        }, finished: finished)
    })
    controller.present(picker, in: .window(.root))
}

public func presentAyuAndroidFilterImportLink(context: AccountContext, from controller: ViewController, url: URL) {
    presentAyuAndroidFilterImportLink(context: context, from: controller, url: url, finished: {})
}

private func presentAyuAndroidFilterImportLink(context: AccountContext, from controller: ViewController, url: URL, finished: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    guard let target = AyuAndroidFilterImport.downloadURL(for: url), let host = target.host else {
        finished()
        controller.present(textAlertController(context: context, title: "Импорт фильтров", text: "Нужна прямая ссылка AyuGram на файл с dpaste.com, gist.githubusercontent.com, pastebin.com или nekobin.com.", actions: [
            TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})
        ]), in: .window(.root))
        return
    }
    let message = "Загрузить фильтры с \(host)? Сайт увидит ваш IP-адрес. Перед добавлением покажем число правил и спросим подтверждение."
    var confirmed = false
    let alert = AlertScreen(context: context, title: "Импорт фильтров", text: message, actions: [
        .init(title: presentationData.strings.Common_Cancel),
        .init(title: "Загрузить", type: .default, action: { confirmed = true })
    ])
    alert.dismissed = { [weak controller] _ in
        guard confirmed, let controller else {
            finished()
            return
        }
        withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
            let download = Task {
                try await readAyuImportLink(target, limit: AyuAndroidFilterImport.maximumFileSize)
            }
            let progress = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: {
                download.cancel()
            }))
            controller.present(progress, in: .window(.root))
            Task { @MainActor [weak controller] in
                let result = await download.result
                progress.dismiss()
                guard !download.isCancelled, let controller, controller.viewIfLoaded?.window != nil, controller.navigationController?.topViewController === controller else {
                    finished()
                    return
                }
                prepareAyuAndroidFilterImport(context: context, from: controller, read: {
                    do {
                        return try result.get()
                    } catch let error as AyuAndroidFilterImport.Error {
                        throw error
                    } catch {
                        throw AyuFilterImportFileError.downloadFailed
                    }
                }, finished: finished)
            }
        }
    }
    controller.present(alert, in: .window(.root))
}

private func prepareAyuAndroidFilterImport(context: AccountContext, from controller: ViewController, read: @escaping () throws -> Data, finished: @escaping () -> Void) {
    ayuFilterImportQueue.async { [weak controller] in
        let result = Result {
            try AyuAndroidFilterImport(data: read())
        }
        Queue.mainQueue().async { [weak controller] in
            guard let controller, controller.navigationController?.topViewController === controller else {
                finished()
                return
            }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
                switch result {
                case let .success(imported):
                    if imported.chatGroups.isEmpty {
                        let _ = (ayuAndroidFilterImportPreview(context: context, imported: imported, selectedPeers: [:])
                        |> deliverOnMainQueue).startStandalone(next: { [weak controller] preview, _ in
                            finished()
                            guard let controller else { return }
                            withActiveAyuFilterExchange(context: context, from: controller, cancelled: {}) { controller in
                                presentAyuAndroidFilterImportPreview(context: context, from: controller, preview: preview, applied: {})
                            }
                        })
                    } else {
                        finished()
                        controller.push(ayuAndroidFilterMappingController(context: context, imported: imported))
                    }
                case let .failure(error):
                    finished()
                    presentAyuFilterNotice(context: context, from: controller, text: ayuFilterImportErrorText(error))
                }
            }
        }
    }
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
    Повторы — \(preview.duplicateCount)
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
            TextAlertAction(type: .defaultAction, title: "Добавить", action: { [weak controller] in
                guard let controller, controller.viewIfLoaded?.window != nil, controller.navigationController?.topViewController === controller else {
                    return
                }
                withActiveAyuFilterExchange(context: context, from: controller, cancelled: {}) { _ in
                    let _ = (context.engine.ayuUpdateMessageFilters {
                        AyuAndroidFilterImport.applying(preview, to: $0)
                    } |> deliverOnMainQueue).startStandalone(completed: applied)
                }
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
            var excludedPeers = Set(state.selectedPeers.compactMap { id, peer in id == dialogId ? nil : peer.id })
            // Use the same scope as the filter editor. A rule imported for
            // Saved Messages could not be opened there afterwards.
            excludedPeers.insert(context.account.peerId)
            let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
                context: context,
                filter: [.excludeSecretChats, .excludeSavedMessages, .excludeRecent, .doNotSearchMessages],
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
                if peer.id == context.account.peerId {
                    presentAyuAndroidFilterMappingError(context: context, from: picker, text: "Выберите чат с другим пользователем, группу или канал.")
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
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: {}) { controller in
                presentAyuAndroidFilterImportPreview(context: context, from: controller, preview: preview, applied: { [weak controller] in
                    controller?.dismiss()
                })
            }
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
