import Foundation
import UIKit
import QuickLook
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import LegacyMediaPickerUI
import PresentationDataUtils
import AlertComponent

private let archiveFileQueue = Queue(name: "Goldagram.DeletedTextArchiveFiles", qos: .userInitiated)

private final class AyuArchiveTemporaryFile {
    let file: EngineTempBoxFile

    init(name: String = "Goldagram-archive.json") {
        self.file = EngineTempBox.shared.tempFile(fileName: name)
    }

    deinit {
        EngineTempBox.shared.dispose(self.file)
    }
}

private final class AyuAttachmentPreview: QLPreviewController, QLPreviewControllerDataSource {
    let temporary: AyuArchiveTemporaryFile

    init(_ temporary: AyuArchiveTemporaryFile) {
        self.temporary = temporary
        super.init(nibName: nil, bundle: nil)
        self.dataSource = self
    }

    required init?(coder: NSCoder) { return nil }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { return 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        return NSURL(fileURLWithPath: self.temporary.file.path)
    }
}

func openAyuAttachment(context: AccountContext, controller: ViewController, id: EngineMessage.Id, editDate: Int32?, fileId: Int64, legacy: Bool) -> Disposable {
    return (context.engine.ayuArchivedAttachment(id: id, editDate: editDate, fileId: fileId, legacy: legacy)
    |> deliverOn(archiveFileQueue)
    |> map { file -> AyuArchiveTemporaryFile? in
        guard let file else { return nil }
        let temporary = AyuArchiveTemporaryFile(name: "Goldagram-\(id.id)." + file.fileExtension)
        do {
            try file.bytes.write(to: URL(fileURLWithPath: temporary.file.path), options: [.atomic, .completeFileProtection])
            return temporary
        } catch {
            return nil
        }
    }
    |> deliverOnMainQueue).startStrict(next: { [weak controller] temporary in
        guard let controller, controller.navigationController?.topViewController === controller,
              let root = controller.viewIfLoaded?.window?.rootViewController, root.presentedViewController == nil else { return }
        guard let temporary else {
            presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Вложение", text: "Файл недоступен или больше не сохранён.")
            return
        }
        let url = NSURL(fileURLWithPath: temporary.file.path)
        if QLPreviewController.canPreview(url) {
            controller.present(AyuAttachmentPreview(temporary), animated: true, completion: nil)
        } else {
            let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
            let picker = legacyICloudFilePicker(theme: theme, mode: .export, url: url as URL, documentTypes: [], dismissed: {}, completion: { [temporary] _ in
                withExtendedLifetime(temporary) {}
            })
            controller.present(picker, in: .window(.root))
        }
    })
}

private func readAyuArchiveFile(_ url: URL, limit: Int = AyuDeletedMessageArchiveImport.maximumFileSize) throws -> Data {
    let hasAccess = url.startAccessingSecurityScopedResource()
    defer {
        if hasAccess {
            url.stopAccessingSecurityScopedResource()
        }
    }
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var result: Result<Data, Error> = .failure(AyuDeletedMessageArchiveExchangeError.invalidFormat)
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
        result = Result {
            let limits = try coordinatedURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard coordinatedURL.isFileURL, limits.isRegularFile == true, limits.isSymbolicLink != true else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
            if let size = limits.fileSize, size > limit {
                throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
            }
            let file = try FileHandle(forReadingFrom: coordinatedURL)
            defer { try? file.close() }
            var data = Data()
            while data.count <= limit {
                guard let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !chunk.isEmpty else {
                    return data
                }
                data.append(chunk)
            }
            throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
        }
    }
    if let coordinationError {
        throw coordinationError
    }
    return try result.get()
}

private enum AyuArchiveSelectionError: Error {
    case invalidPair
    case incompleteJournal
}

private func readAyuArchive(_ urls: [URL], account: EnginePeer.Id, peerId: EnginePeer.Id) throws -> AyuDeletedMessageArchiveImport {
    if urls.count == 1, let url = urls.first, !url.lastPathComponent.hasSuffix("-wal") {
        return try AyuDeletedMessageArchiveImport(data: readAyuArchiveFile(url), accountPeerId: account, peerId: peerId)
    }
    // Let the user select both files explicitly. Do not look up other files
    // in the provider's directory, even if a database has its WAL flag set.
    guard urls.count == 2, let database = urls.first(where: { $0.lastPathComponent == "ayu-data" }),
          let journal = urls.first(where: { $0.lastPathComponent == "ayu-data-wal" }),
          database.isFileURL, journal.isFileURL,
          database.deletingLastPathComponent().standardizedFileURL == journal.deletingLastPathComponent().standardizedFileURL else {
        throw AyuArchiveSelectionError.invalidPair
    }
    let data = try readAyuArchiveFile(database)
    let wal = try readAyuArchiveFile(journal, limit: AyuDeletedMessageArchiveImport.maximumFileSize - data.count)
    do {
        return try AyuDeletedMessageArchiveImport(data: data, accountPeerId: account, peerId: peerId, writeAheadLog: wal)
    } catch AyuDeletedMessageArchiveExchangeError.invalidFormat {
        throw AyuArchiveSelectionError.incompleteJournal
    }
}

private func ayuArchiveExchangeErrorText(_ error: Error) -> String {
    if let selection = error as? AyuArchiveSelectionError {
        switch selection {
        case .invalidPair:
            return "Выберите один экспорт AyuGram (.sqlite) или JSON Goldagram. Для внутренней копии Android выберите ayu-data и ayu-data-wal из одной папки."
        case .incompleteJournal:
            return "Не удалось прочитать базу вместе с журналом. Нужна полная копия ayu-data и ayu-data-wal за один момент времени или единая база после сохранения изменений."
        }
    }
    switch error as? AyuDeletedMessageArchiveExchangeError {
    case .fileTooLarge?: return "Лимит для текстового JSON — 10 МиБ, для полного JSON и базы Android вместе с журналом — 56 МиБ."
    case .invalidFormat?: return "Выберите экспорт AyuGram Android (ayugram-db-ГГГГММДД.sqlite или database-export.sqlite), резервную копию ayu-data или JSON Goldagram."
    case .unsupportedVersion?: return "Поддерживаются архивы Goldagram в формате JSON версий 1–3."
    case let .unsupportedAndroidVersion(number)?:
        return "Версия базы SQLite — \(number). Для экспорта AyuGram Android и копии ayu-data поддерживаются схемы Room 18–21, 32, 34, 35 и 39."
    case let .differentAndroidSchema(number)?:
        return "Версия базы — \(number), но структура отличается от известной схемы AyuGram Android. Импорт остановлен."
    case .wrongChatOrAccount?: return "В файле нет записей для этого чата и аккаунта. Если есть ayu-data-wal, выберите его вместе с ayu-data."
    case .unavailableChat?: return "Архив этого чата сейчас недоступен для обмена."
    case .incompleteReplacement?: return "Замена отменена. Для неё нужны полная копия прежнего архива и хотя бы одна новая запись. Все выбранные записи должны помещаться в архив и отсутствовать в самом чате. Можно использовать объединение."
    case .previewChanged?: return "Состав записей изменился. Повторите операцию, чтобы использовать текущие данные."
    case .emptyArchive?: return "В этом чате нет записей для выбранного экспорта."
    case .tooManyAndroidEdits?: return "Больше 512 прошлых версий текста. Для их сохранения выберите полный JSON с правками."
    case .writeFailed?: return "Не удалось записать архив."
    case nil: return "Не удалось открыть файл."
    }
}

private func presentAyuArchiveExchangeMessage(context: AccountContext, from controller: ViewController, title: String, text: String) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    controller.present(textAlertController(context: context, title: title, text: text, actions: [
        TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
    ]), in: .window(.root))
}

func presentAyuArchiveExport(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, full: Bool, isCurrent: @escaping () -> Bool, finished: @escaping () -> Void) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    let details = full
        ? "В файл без пароля попадут тексты, вложения, реакции и идентификаторы аккаунта, чата и отправителей. При выборе «С правками» добавятся прежние тексты и их вложения."
        : "В JSON без пароля попадут тексты, даты и идентификаторы аккаунта, чата и сообщений. Для SQLite с правками выберите базу Android."
    var chooseAndroid = false
    var includeEdits: Bool?
    var actions: [AlertScreen.Action] = [
        .init(title: strings.Common_Cancel, type: .generic, action: {}),
        .init(title: full ? "Без правок" : "Экспортировать JSON", type: .default, action: { includeEdits = false })
    ]
    if full {
        actions.append(.init(title: "С правками", type: .generic, action: { includeEdits = true }))
    }
    if !full {
        actions.append(.init(title: "База AyuGram Android…", type: .generic, action: { chooseAndroid = true }))
    }
    let alert = AlertScreen(context: context, title: "Экспорт архива", text: details + " Пометки старой версии чата в файл не входят.", actions: actions)
    alert.dismissed = { [weak controller] _ in
        if chooseAndroid, isCurrent(), let controller, controller.navigationController?.topViewController === controller {
            presentAyuRoomExport(context: context, from: controller, peerId: peerId, isCurrent: isCurrent, finished: finished)
            return
        }
        guard let includeEdits, isCurrent(), let controller, controller.navigationController?.topViewController === controller else {
            finished()
            return
        }
        writeAyuArchiveExport(context: context, from: controller, peerId: peerId, full: full, includeEdits: includeEdits, isCurrent: isCurrent, finished: finished)
    }
    controller.present(alert, in: .window(.root))
}

private func presentAyuRoomExport(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, isCurrent: @escaping () -> Bool, finished: @escaping () -> Void) {
    var selected: AyuAndroidRoomVersion?
    var actions: [AlertScreen.Action] = [
        .init(title: context.sharedContext.currentPresentationData.with { $0 }.strings.Common_Cancel, type: .generic, action: {})
    ]
    for version in AyuAndroidRoomVersion.allCases {
        let title: String
        switch version {
        case .current: title = "20261104 · Room 39"
        case .v12_1: title = "12.1 · Room 35"
        case .v11_12: title = "11.12 · Room 34"
        case .v11_5: title = "11.5 · Room 32"
        }
        actions.append(.init(title: title, type: .generic, action: { selected = version }))
    }
    let alert = AlertScreen(context: context, title: "База AyuGram Android", text: "SQLite без пароля. Только тексты удалённых сообщений этого чата, их прежние тексты, даты и идентификаторы. Без вложений и реакций. При импорте на Android выбирайте объединение. Замена базы затронет и другие чаты.", actions: actions)
    alert.dismissed = { [weak controller] _ in
        guard let selected, isCurrent(), let controller, controller.navigationController?.topViewController === controller else {
            finished()
            return
        }
        writeAyuArchiveExport(context: context, from: controller, peerId: peerId, full: true, includeEdits: true, androidVersion: selected, isCurrent: isCurrent, finished: finished)
    }
    controller.present(alert, in: .window(.root))
}

private func writeAyuArchiveExport(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, full: Bool, includeEdits: Bool, androidVersion: AyuAndroidRoomVersion? = nil, isCurrent: @escaping () -> Bool, backupFor: AyuDeletedMessageArchiveImportSummary? = nil, didSaveBackup: (() -> Void)? = nil, finished: @escaping () -> Void) {
    let _ = (context.engine.ayuExportDeletedMessageArchive(peerId: peerId, full: full, includeEdits: includeEdits, androidVersion: androidVersion, backupFor: backupFor)
    |> deliverOn(archiveFileQueue)
    |> map { result -> Result<AyuArchiveTemporaryFile, AyuDeletedMessageArchiveExchangeError> in
        return result.flatMap { data in
            let name = androidVersion.map { "Goldagram-room-\($0.rawValue).sqlite" } ?? (full ? "Goldagram-archive.json" : "Goldagram-text-v1.json")
            let temporary = AyuArchiveTemporaryFile(name: backupFor == nil ? name : "Goldagram-backup-\(UUID().uuidString).json")
            do {
                try data.write(to: URL(fileURLWithPath: temporary.file.path), options: [.atomic, .completeFileProtection])
                return .success(temporary)
            } catch {
                return .failure(.writeFailed)
            }
        }
    }
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] result in
        guard let controller, controller.navigationController?.topViewController === controller else {
            finished()
            return
        }
        switch result {
        case let .success(temporary):
            withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: finished) { controller in
                let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
                let picker = legacyICloudFilePicker(theme: theme, mode: .export, url: URL(fileURLWithPath: temporary.file.path), documentTypes: [], dismissed: finished, completion: { [temporary] urls in
                    // Cancellation or loss of the picker returns no destination.
                    withExtendedLifetime(temporary) {}
                    if let didSaveBackup, urls.count == 1, urls[0].isFileURL {
                        Queue.mainQueue().justDispatch { didSaveBackup() }
                    }
                })
                controller.present(picker, in: .window(.root))
            }
        case let .failure(error):
            finished()
            presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Экспорт архива", text: ayuArchiveExchangeErrorText(error))
        }
    })
}

// Both Files pickers can outlive the active account or the originating chat.
private func withActiveAyuArchiveImport(context: AccountContext, from controller: ViewController, isCurrent: @escaping () -> Bool, cancelled: @escaping () -> Void, perform: @escaping (ViewController) -> Void) {
    let _ = (context.sharedContext.activeAccountsWithInfo
    |> take(1)
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] active in
        guard active.primary == context.account.id, isCurrent(), let controller,
              controller.navigationController?.topViewController === controller, controller.viewIfLoaded?.window != nil else {
            cancelled()
            return
        }
        perform(controller)
    })
}

private func loadAyuArchivePreview(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, isCurrent: @escaping () -> Bool, finished: @escaping () -> Void, read: @escaping () throws -> AyuDeletedMessageArchiveImport) {
    withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: finished) { controller in
        archiveFileQueue.async { [weak controller] in
            let parsed = Result { try read() }
            Queue.mainQueue().justDispatch { [weak controller] in
                guard isCurrent(), let controller else {
                    finished()
                    return
                }
                withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: finished) { controller in
                    switch parsed {
                    case let .success(archive):
                        let _ = (context.engine.ayuPreviewDeletedMessageArchiveImport(peerId: peerId, archive: archive)
                        |> deliverOnMainQueue).startStandalone(next: { [weak controller] result in
                            finished()
                            guard let controller else { return }
                            withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
                                switch result {
                                case let .success(summary):
                                    presentAyuArchiveImportPreview(context: context, from: controller, peerId: peerId, archive: archive, summary: summary, isCurrent: isCurrent)
                                case let .failure(error):
                                    presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Импорт архива", text: ayuArchiveExchangeErrorText(error))
                                }
                            }
                        })
                    case let .failure(error):
                        finished()
                        presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Импорт архива", text: ayuArchiveExchangeErrorText(error))
                    }
                }
            }
        }
    }
}

func presentAyuArchiveImport(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, isCurrent: @escaping () -> Bool, finished: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    // Both .sqlite exports and the extensionless ayu-data backup are accepted.
    // The importer checks contents, so a renamed export works as well.
    let picker = legacyICloudFilePicker(theme: presentationData.theme, hasMultiselection: true, documentTypes: ["public.data"], dismissed: finished, completion: { [weak controller] urls in
        guard !urls.isEmpty, let controller, isCurrent() else {
            finished()
            return
        }
        loadAyuArchivePreview(context: context, from: controller, peerId: peerId, isCurrent: isCurrent, finished: finished) {
            try readAyuArchive(urls, account: context.account.peerId, peerId: peerId)
        }
    })
    controller.present(picker, in: .window(.root))
}

private func pickAyuAndroidAttachments(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, isCurrent: @escaping () -> Bool) {
    let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
    let picker = legacyICloudFilePicker(theme: theme, hasMultiselection: true, documentTypes: ["public.data"], completion: { [weak controller] urls in
        guard !urls.isEmpty, isCurrent(), let controller, controller.navigationController?.topViewController === controller else { return }
        guard urls.count <= AyuDeletedMessageArchiveImport.maximumSelectedFiles, urls.allSatisfy({ $0.isFileURL }) else {
            presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Вложения", text: "Выберите до 100 файлов из резервной копии этого чата.")
            return
        }
        loadAyuArchivePreview(context: context, from: controller, peerId: peerId, isCurrent: isCurrent, finished: {}) {
            try archive.selectingAndroidFiles(names: urls.map(\.lastPathComponent)) { index, limit, photo in
                try autoreleasepool {
                    let data = try readAyuArchiveFile(urls[index], limit: limit)
                    if photo && ayuSavedPhotoImage(data, maxPixelSize: 64, scale: 1.0) == nil {
                        throw AyuDeletedMessageArchiveExchangeError.invalidFormat
                    }
                    return data
                }
            }
        }
    })
    controller.present(picker, in: .window(.root))
}

private func presentAyuArchiveImportPreview(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, summary: AyuDeletedMessageArchiveImportSummary, isCurrent: @escaping () -> Bool) {
    var text = "Новых записей — \(summary.addedCount)."
    if summary.editCount > 0 {
        text += "\nНовых и дополненных правок — \(summary.editCount)."
    }
    if archive.isAndroid {
        if archive.androidAttachmentCount > 0 {
            if archive.selectedFileCount == 0 {
                text += "\nУникальных имён в сообщениях и правках — \(archive.androidAttachmentCount). Выберите файлы из Saved Attachments. До 12 МиБ на файл и 32 МиБ на выбор. В истории одного сообщения помещается до 24 МиБ."
            } else {
                text += "\nСовпало по имени и доступно для записи — \(summary.androidFileMatches.count) из \(archive.selectedFileCount)."
                if summary.androidFileMatches.count < archive.selectedFileCount {
                    text += " Пропущены повторы, неподходящие или недоступные файлы и файлы сверх лимита."
                }
                if summary.enrichedCount > 0 {
                    text += "\nДополнят сохранённые подписи — \(summary.enrichedCount)."
                }
                if !summary.androidFileMatches.isEmpty {
                    text += "\nСверьте имена с номерами сообщений. В базе Android нет контрольных сумм файлов."
                }
            }
        }
        if archive.includesAndroidJournal {
            text += "\nУчтены изменения из ayu-data-wal."
        } else if archive.isCheckpointOnly {
            text += "\nЭкспорт AyuGram (.sqlite) открывается отдельно. Если вы выбрали внутреннюю копию ayu-data и рядом есть ayu-data-wal, отмените импорт и выберите оба файла вместе, чтобы учесть последние изменения."
        }
    }
    if summary.attachmentCount > 0 {
        text += "\nС вложениями или эскизами — \(summary.attachmentCount)."
        if summary.editAttachmentCount > 0 {
            text += " Из них в правках — \(summary.editAttachmentCount)."
        }
    }
    if summary.reactionMessageCount > 0 {
        text += "\nС реакциями — \(summary.reactionMessageCount)."
    }
    if summary.skippedCount > 0 {
        text += "\nПропущено повторов, недоступных записей и правок сверх лимита — \(summary.skippedCount)."
    }
    if summary.overCapacityCount > 0 {
        text += "\nНе поместится записей — \(summary.overCapacityCount). Лимиты на чат — 100 записей, 32 МиБ вложений и 8 МиБ текста правок."
    }
    let canAdd = summary.addedCount > 0 || summary.editCount > 0 || summary.enrichedCount > 0
    guard canAdd || archive.androidAttachmentCount > 0 || summary.canOfferReplacement else {
        presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Импорт архива", text: text)
        return
    }
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    var confirmed = false
    var chooseFiles = false
    var reviewFiles = false
    var previewReplacement = false
    var actions: [AlertScreen.Action] = [.init(title: strings.Common_Cancel, type: .generic, action: {})]
    if archive.androidAttachmentCount > 0 {
        actions.append(.init(title: archive.selectedFileCount == 0 ? "Выбрать вложения" : "Выбрать заново", type: .generic, action: { chooseFiles = true }))
    }
    if canAdd {
        if !summary.androidFileMatches.isEmpty {
            actions.append(.init(title: "Сверить и добавить", type: .default, action: { reviewFiles = true }))
        } else {
            actions.append(.init(title: archive.androidAttachmentCount > 0 ? "Добавить без файлов" : "Добавить", type: .default, action: { confirmed = true }))
        }
    }
    if summary.canOfferReplacement {
        actions.append(.init(title: "Посмотреть вариант с заменой…", type: .generic, action: { previewReplacement = true }))
    }
    let alert = AlertScreen(context: context, title: "Импорт архива", text: text, actions: actions)
    alert.dismissed = { [weak controller] _ in
        guard let controller, confirmed || chooseFiles || reviewFiles || previewReplacement else { return }
        withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
            if chooseFiles {
                pickAyuAndroidAttachments(context: context, from: controller, peerId: peerId, archive: archive, isCurrent: isCurrent)
            } else if previewReplacement {
                previewAyuArchiveReplacement(context: context, from: controller, peerId: peerId, archive: archive, isCurrent: isCurrent)
            } else if reviewFiles {
                // UIKit scrolls the complete list even with long filenames.
                let review = UIAlertController(title: "Файлы и номера сообщений", message: summary.androidFileMatches.joined(separator: "\n"), preferredStyle: .alert)
                review.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel))
                review.addAction(UIAlertAction(title: "Добавить", style: .default, handler: { [weak controller] _ in
                    guard let controller else { return }
                    commitAyuArchiveImport(context: context, from: controller, peerId: peerId, archive: archive, summary: summary, isCurrent: isCurrent)
                }))
                controller.present(review, animated: true, completion: nil)
            } else if confirmed {
                commitAyuArchiveImport(context: context, from: controller, peerId: peerId, archive: archive, summary: summary, isCurrent: isCurrent)
            }
        }
    }
    controller.present(alert, in: .window(.root))
}

private func previewAyuArchiveReplacement(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, isCurrent: @escaping () -> Bool) {
    let _ = (context.engine.ayuPreviewDeletedMessageArchiveImport(peerId: peerId, archive: archive, replacing: true)
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] result in
        guard let controller else { return }
        withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
            let summary: AyuDeletedMessageArchiveImportSummary
            switch result {
            case let .failure(error):
                presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Замена архива", text: ayuArchiveExchangeErrorText(error))
                return
            case let .success(value):
                summary = value
            }
            guard summary.replacingCount > 0 && summary.addedCount > 0 else { return }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            let counts = "В архиве этого чата сейчас \(summary.replacingCount) записей. После замены останется \(summary.addedCount) записей из файла, правок — \(summary.editCount), вложений — \(summary.attachmentCount). Пропущено — \(summary.skippedCount)."
            var details = counts + "\n\nСначала сохраните в «Файлы» копию прежнего архива с правками и вложениями. JSON без пароля содержит идентификаторы, тексты и файлы. Выберите защищённую папку. После сохранения потребуется отдельное подтверждение."
            if archive.isAndroid {
                details += "\nВыбрано файлов — \(archive.selectedFileCount), совпало — \(summary.androidFileMatches.count). Для изменения выбора отмените импорт."
            }
            if !summary.androidFileMatches.isEmpty {
                details += "\n\n" + summary.androidFileMatches.joined(separator: "\n")
            }
            let preview = UIAlertController(title: "Замена архива одного чата", message: details, preferredStyle: .alert)
            preview.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel))
            preview.addAction(UIAlertAction(title: "Сохранить копию…", style: .default, handler: { [weak controller] _ in
                guard let controller else { return }
                withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
                    writeAyuArchiveExport(context: context, from: controller, peerId: peerId, full: true, includeEdits: true, isCurrent: isCurrent, backupFor: summary, didSaveBackup: { [weak controller] in
                        guard let controller else { return }
                        withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
                            let warning = counts + "\n\nПрежние снимки сообщений, их вложения и правки будут удалены из архива этого чата. Остальные чаты и история живых сообщений сохранятся."
                            let confirm = UIAlertController(title: "Заменить архив этого чата?", message: warning, preferredStyle: .alert)
                            confirm.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel))
                            confirm.addAction(UIAlertAction(title: "Заменить архив", style: .destructive, handler: { [weak controller] _ in
                                guard let controller else { return }
                                commitAyuArchiveImport(context: context, from: controller, peerId: peerId, archive: archive, summary: summary, isCurrent: isCurrent)
                            }))
                            controller.present(confirm, animated: true, completion: nil)
                        }
                    }, finished: {})
                }
            }))
            controller.present(preview, animated: true, completion: nil)
        }
    })
}

private func commitAyuArchiveImport(context: AccountContext, from controller: ViewController, peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, summary: AyuDeletedMessageArchiveImportSummary, isCurrent: @escaping () -> Bool) {
    withActiveAyuArchiveImport(context: context, from: controller, isCurrent: isCurrent, cancelled: {}) { controller in
        let _ = (context.engine.ayuImportDeletedMessageArchive(peerId: peerId, archive: archive, confirmed: summary)
        |> deliverOnMainQueue).startStandalone(next: { [weak controller] result in
            guard isCurrent(), let controller, controller.navigationController?.topViewController === controller else { return }
            switch result {
            case let .success(summary):
                let edits = summary.editCount == 0 ? "" : "\nДобавлено или дополнено правок — \(summary.editCount)."
                let files = summary.attachmentCount == 0 ? "" : "\nДобавлено вложений — \(summary.attachmentCount)."
                presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Импорт архива", text: "Добавлено записей — \(summary.addedCount)." + edits + files)
            case let .failure(error):
                presentAyuArchiveExchangeMessage(context: context, from: controller, title: "Импорт архива", text: ayuArchiveExchangeErrorText(error))
            }
        })
    }
}
