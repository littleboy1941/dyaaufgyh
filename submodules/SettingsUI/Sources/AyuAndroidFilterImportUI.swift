import Foundation
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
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
                let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
                |> deliverOn(ayuFilterImportQueue)
                |> map { imported.preview(against: $0) }
                |> deliverOnMainQueue).start(next: { [weak controller] preview in
                    finished()
                    guard let controller, controller.viewIfLoaded?.window != nil else {
                        return
                    }
                    presentAyuAndroidFilterImportPreview(context: context, from: controller, preview: preview)
                })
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

private func presentAyuAndroidFilterImportPreview(context: AccountContext, from controller: ViewController, preview: AyuAndroidFilterImportPreview) {
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    let summary = """
    Общие фильтры к добавлению — \(preview.additions.count)

    Пропущено
    Точные повторы — \(preview.duplicateCount)
    Конфликты — \(preview.conflictCount)
    Неподдерживаемые правила — \(preview.invalidCount)
    Правила отдельных чатов — \(preview.chatRuleCount)
    Исключения для чатов — \(preview.exclusionCount)
    Команды удаления — \(preview.removalCount)
    """
    let actions: [TextAlertAction]
    if preview.additions.isEmpty {
        actions = [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]
    } else {
        actions = [
            TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
            TextAlertAction(type: .defaultAction, title: "Добавить общие", action: {
                let _ = context.engine.ayuUpdateMessageFilters {
                    AyuAndroidFilterImport.applying(preview, to: $0)
                }.start()
            })
        ]
    }
    controller.present(textAlertController(context: context, title: "Импорт фильтров", text: summary, actions: actions), in: .window(.root))
}
