import Foundation
import ImageIO
import UIKit
import AsyncDisplayKit
import Display
import GalleryUI
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import AccountContext
import ItemListUI
import PresentationDataUtils

public func openAyuDeletedMessagesPicker(context: AccountContext, from controller: ViewController) {
    let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
        context: context,
        filter: [.excludeSecretChats, .excludeSavedMessages, .excludeRecent, .doNotSearchMessages],
        hasContactSelector: false,
        hasGlobalSearch: false,
        title: "Архив удалённых",
        selectForumThreads: false,
        excludedPeerIds: [context.account.peerId]
    ))
    picker.peerSelected = { [weak picker] peer, threadId in
        guard let picker, picker.navigationController?.topViewController === picker, threadId == nil else {
            return
        }
        picker.push(ayuDeletedMessagesController(context: context, peerId: peer.id))
    }
    controller.push(picker)
}

private struct AyuDeletedMessagesArguments {
    let updateQuery: (String) -> Void
    let showAll: () -> Void
    let endSearchEditing: () -> Void
    let loadOlder: () -> Void
    let importArchive: () -> Void
    let exportArchive: (Bool) -> Void
    let openPhoto: (EngineMessage.Id, Int64?) -> Void
    let openFile: (EngineMessage.Id, Int64, Bool) -> Void
    let openEdits: (EngineMessage.Id) -> Void
}

func ayuSavedPhotoImage(_ data: Data, maxPixelSize: Int, scale: CGFloat) -> UIImage? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
        return nil
    }
    return UIImage(cgImage: image, scale: scale, orientation: .up)
}

// A single in-flight preview per screen. Switching rows or losing access
// cancels delivery even if file preparation has already left Postbox.
final class AyuArchiveMediaLoader {
    private let disposable = MetaDisposable()
    // Keep signal completion behind decoding. A concurrent queue can deliver it first.
    private let queue = Queue(name: "Goldagram.ArchivePhoto", qos: .userInitiated)

    deinit {
        self.disposable.dispose()
    }

    func cancel() {
        self.disposable.set(nil)
    }

    func openFile(context: AccountContext, controller: ViewController, id: EngineMessage.Id, editDate: Int32? = nil, fileId: Int64, legacy: Bool = false) {
        self.disposable.set(openAyuAttachment(context: context, controller: controller, id: id, editDate: editDate, fileId: fileId, legacy: legacy))
    }

    func load(_ source: Signal<Data?, NoError>, completion: @escaping (UIImage?) -> Void) {
        self.disposable.set((source
        |> deliverOn(self.queue)
        |> map { data -> UIImage? in
            // Bound the decoded bitmap independently of the compressed file size.
            return data.flatMap { ayuSavedPhotoImage($0, maxPixelSize: 4096, scale: 1.0) }
        }
        |> deliverOnMainQueue).startStrict(next: completion))
    }
}

final class AyuSavedPhotoController: ViewController {
    private let photoNode = ZoomableContentGalleryItemNode()
    private let image: UIImage

    init(image: UIImage, strings: PresentationStrings) {
        self.image = image
        super.init(navigationBarPresentationData: NavigationBarPresentationData(theme: GalleryController.darkNavigationTheme, strings: NavigationBarStrings(presentationStrings: strings)))
        self.title = "Сохранённое фото"
        self.statusBar.statusBarStyle = .White
        self.photoNode.toggleControlsVisibility = { [weak self] in
            guard let self else { return }
            let show = !self.displayNavigationBar
            self.statusBar.statusBarStyle = show ? .White : .Hide
            self.setDisplayNavigationBar(show)
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadDisplayNode() {
        self.displayNode = self.photoNode
        self.photoNode.backgroundColor = .black
        let image = self.image
        let imageNode = ASDisplayNode(viewBlock: {
            let view = UIImageView(image: image)
            view.isAccessibilityElement = true
            view.accessibilityLabel = "Сохранённое фото"
            view.accessibilityTraits = .image
            return view
        }, didLoad: nil)
        self.photoNode.zoomableContent = (image.size, imageNode)
        self.displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.photoNode.containerLayoutUpdated(layout, navigationBarHeight: self.navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
    }
}

private struct AyuDeletedMessagesListEntry: ItemListNodeEntry {
    enum Content: Equatable {
        case search(String)
        case showAll
        case importArchive
        case exportArchive
        case exportFullArchive
        case header(EngineMessage.Id, String)
        case text(EngineMessage.Id, String)
        case photo(EngineMessage.Id, original: Data?, thumbnail: Data?, legacyPhotoId: Int64?)
        case file(EngineMessage.Id, Int64, String, legacy: Bool)
        case reactions(EngineMessage.Id, String)
        case edits(EngineMessage.Id)
        case notice(String)
        case older
    }

    enum Id: Hashable {
        case search
        case showAll
        case importArchive
        case exportArchive
        case exportFullArchive
        case header(EngineMessage.Id)
        case text(EngineMessage.Id)
        case photo(EngineMessage.Id)
        case file(EngineMessage.Id)
        case reactions(EngineMessage.Id)
        case edits(EngineMessage.Id)
        case notice
        case older
    }

    let section: ItemListSectionId
    let content: Content

    var stableId: Id {
        switch self.content {
        case .search: return .search
        case .showAll: return .showAll
        case .importArchive: return .importArchive
        case .exportArchive: return .exportArchive
        case .exportFullArchive: return .exportFullArchive
        case let .header(id, _): return .header(id)
        case let .text(id, _): return .text(id)
        case let .photo(id, _, _, _): return .photo(id)
        case let .file(id, _, _, _): return .file(id)
        case let .reactions(id, _): return .reactions(id)
        case let .edits(id): return .edits(id)
        case .notice: return .notice
        case .older: return .older
        }
    }

    static func < (lhs: AyuDeletedMessagesListEntry, rhs: AyuDeletedMessagesListEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        switch (lhs.content, rhs.content) {
        case (.header, .edits), (.text, .edits), (.photo, .edits), (.file, .edits), (.edits, .reactions): return true
        case (.importArchive, .exportFullArchive), (.exportArchive, .exportFullArchive): return true
        case (.header, .file), (.text, .file), (.photo, .file), (.file, .reactions): return true
        case (.importArchive, .exportArchive), (.header, .text), (.header, .photo), (.header, .reactions), (.text, .photo), (.text, .reactions), (.photo, .reactions): return true
        default: return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuDeletedMessagesArguments
        switch self.content {
        case let .search(query):
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: query, placeholder: "Поиск по архиву", type: .regular(capitalization: false, autocorrection: false), returnKeyType: .search, clearType: .always, sectionId: self.section, textUpdated: arguments.updateQuery, action: arguments.endSearchEditing)
        case .showAll:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Весь архив чата", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.showAll)
        case .importArchive:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Импорт из AyuGram Android или JSON", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.importArchive)
        case .exportArchive:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Экспорт текстов в файл", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { arguments.exportArchive(false) })
        case .exportFullArchive:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Экспорт с вложениями и реакциями", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { arguments.exportArchive(true) })
        case let .header(_, title):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: title, sectionId: self.section)
        case let .text(_, text):
            return ItemListMultilineTextItem(presentationData: presentationData, text: text, enabledEntityTypes: [], sectionId: self.section, style: .blocks)
        case let .photo(id, original, thumbnail, legacyPhotoId):
            if original != nil || legacyPhotoId != nil {
                let icon = original.flatMap { ayuSavedPhotoImage($0, maxPixelSize: Int(32 * UIScreenScale), scale: UIScreenScale) }
                return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: icon, title: "Сохранённое фото", label: "", sectionId: self.section, style: .blocks, action: {
                    arguments.openPhoto(id, legacyPhotoId)
                })
            } else {
                return ayuArchivePhotoPreviewItem(presentationData: presentationData, thumbnail: thumbnail, title: "Эскиз удалённого фото", section: self.section)
            }
        case let .file(id, fileId, label, legacy):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: label, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openFile(id, fileId, legacy)
            })
        case let .reactions(_, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .edits(id):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: "История правок", label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openEdits(id)
            })
        case let .notice(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case .older:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: "Смотреть более ранние", kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: arguments.loadOlder)
        }
    }
}

private final class AyuDeletedMessagesLoader {
    struct State: Equatable {
        var entries: [AyuDeletedMessageArchiveEntry] = []
        var searchableSnapshots: [AyuDeletedMessageArchiveEntry] = []
        var nextAnchor: EngineMessage.Index?
        var loading = false
        var hasLocalSnapshots = false
        var isReadable = false
    }

    private var current = State()
    private var hasLoaded = false
    let state = ValuePromise(State(), ignoreRepeated: true)
    private let disposable = MetaDisposable()
    let mediaLoader = AyuArchiveMediaLoader()
    private let accessDisposable = MetaDisposable()

    deinit {
        self.disposable.dispose()
        self.accessDisposable.dispose()
    }

    func observeChanges(context: AccountContext, peerId: EnginePeer.Id) {
        self.accessDisposable.set((context.engine.ayuArchiveUpdates(peerId: peerId)
        |> deliverOnMainQueue).startStrict(next: { [weak self] readable in
            guard let self else { return }
            if readable && self.current.isReadable && !self.current.loading {
                self.mediaLoader.cancel()
                self.loadPage(context.engine.ayuDeletedMessageArchive(peerId: peerId, earlierThan: nil), refreshSnapshots: true)
            } else {
                // Discard previously loaded rows as soon as protection changes.
                self.reload(context: context, peerId: peerId)
            }
        }))
    }

    func loadPhoto(context: AccountContext, peerId: EnginePeer.Id, id: EngineMessage.Id, legacyPhotoId: Int64?, completion: @escaping (UIImage?) -> Void) {
        // Recheck chat access and retention before opening a row from an older page or search.
        self.mediaLoader.load(context.engine.ayuDeletedMessagePhoto(peerId: peerId, id: id, legacyPhotoId: legacyPhotoId), completion: completion)
    }

    func load(context: AccountContext, peerId: EnginePeer.Id) {
        guard !self.current.loading, !self.hasLoaded || self.current.nextAnchor != nil else {
            return
        }
        self.loadPage(context.engine.ayuDeletedMessageArchive(peerId: peerId, earlierThan: self.current.nextAnchor))
    }

    func clear(context: AccountContext, peerId: EnginePeer.Id) {
        guard !self.current.loading, self.current.hasLocalSnapshots else {
            return
        }
        self.mediaLoader.cancel()
        self.current = State()
        self.current.loading = true
        self.state.set(self.current)
        // The same cache event refreshes this list and any other open list.
        let _ = context.engine.ayuClearDeletedMessageArchiveSnapshots(peerId: peerId).startStandalone()
    }

    func reload(context: AccountContext, peerId: EnginePeer.Id) {
        self.mediaLoader.cancel()
        self.disposable.set(nil)
        self.current = State()
        self.loadPage(context.engine.ayuDeletedMessageArchive(peerId: peerId, earlierThan: nil))
    }

    private func loadPage(_ signal: Signal<AyuDeletedMessageArchivePage, NoError>, refreshSnapshots: Bool = false) {
        self.current.loading = true
        self.state.set(self.current)

        self.disposable.set((signal
        |> deliverOnMainQueue).startStrict(next: { [weak self] page in
            guard let self else { return }
            self.hasLoaded = true
            if !page.isReadable {
                self.mediaLoader.cancel()
            }
            if !refreshSnapshots || !page.isReadable {
                self.current.nextAnchor = page.nextAnchor
                self.current.entries.append(contentsOf: page.entries)
            }
            self.current.entries = page.replacingSnapshots(in: self.current.entries, previous: self.current.searchableSnapshots, through: self.current.nextAnchor)
            self.current.searchableSnapshots = page.searchableSnapshots
            self.current.hasLocalSnapshots = page.hasLocalSnapshots
            self.current.isReadable = page.isReadable
            self.current.loading = false
            self.state.set(self.current)
        }))
    }
}

private struct AyuArchiveSelection: Equatable {
    var query: String
    var focusId: EngineMessage.Id?
    var attachmentsOnly = false

    var needsAllPages: Bool {
        return self.focusId == nil && (self.attachmentsOnly || !self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

private struct AyuArchiveObservation: Equatable {
    let loaded: Set<EngineMessage.Id>
    let snapshots: Set<EngineMessage.Id>
    let scan: Bool
}

private struct AyuArchiveRows {
    let legacy: [EngineMessage.Id: AyuDeletedMessageArchiveEntry]
    let editIds: Set<EngineMessage.Id>
    let scanning: Bool
}

private func ayuObserveArchiveRows(context: AccountContext, peerId: EnginePeer.Id, loader: AyuDeletedMessagesLoader, selection: Signal<AyuArchiveSelection, NoError>) -> Signal<AyuArchiveRows, NoError> {
    let index = AyuArchiveSearchIndex()
    return combineLatest(loader.state.get(), selection)
    |> map { state, selection -> AyuArchiveObservation in
        guard state.isReadable else { return AyuArchiveObservation(loaded: [], snapshots: [], scan: false) }
        var ids = Set(state.entries.map(\.id))
        if let focusId = selection.focusId { ids.insert(focusId) }
        let snapshots = Set(state.searchableSnapshots.map(\.id))
        ids.subtract(snapshots)
        return AyuArchiveObservation(loaded: ids, snapshots: snapshots, scan: selection.needsAllPages && state.nextAnchor != nil)
    }
    // Typing another letter only filters the rows already observed.
    |> distinctUntilChanged
    |> mapToSignal { request -> Signal<AyuArchiveRows, NoError> in
        let markers: Signal<Set<EngineMessage.Id>?, NoError>
        if request.scan {
            markers = Signal<Set<EngineMessage.Id>?, NoError>.single(nil)
            |> then(context.engine.ayuArchiveMarkerIds(peerId: peerId, index: index) |> map { Optional($0) })
        } else {
            markers = .single([])
        }
        return markers
        |> mapToSignal { extra -> Signal<AyuArchiveRows, NoError> in
            let ids = request.loaded.union(extra ?? []).subtracting(request.snapshots)
            return combineLatest(
                context.engine.ayuLegacyArchiveRows(peerId: peerId, ids: ids),
                context.engine.ayuArchivedEditIds(peerId: peerId, legacyIds: ids)
            )
            |> map { rows, edits in AyuArchiveRows(legacy: rows, editIds: edits, scanning: extra == nil) }
        }
    }
}

public func ayuDeletedMessagesController(context: AccountContext, peerId: EnginePeer.Id, initialQuery: String = "", focusId: EngineMessage.Id? = nil) -> ViewController {
    let loader = AyuDeletedMessagesLoader()
    var selection = AyuArchiveSelection(query: initialQuery, focusId: focusId)
    let selectionPromise = ValuePromise(selection, ignoreRepeated: true)
    weak var controller: ItemListController?
    var isOpeningFile = false
    var fileOperationId = 0
    let requestClear: () -> Void = {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        controller?.present(textAlertController(
            context: context,
            title: "Очистить архив этого чата?",
            text: "Goldagram удалит локальные записи архива этого чата и их сохранённые правки. Пометки старой версии в истории чата останутся.",
            actions: [
                TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}),
                TextAlertAction(type: .destructiveAction, title: "Очистить", action: {
                    loader.clear(context: context, peerId: peerId)
                })
            ]
        ), in: .window(.root))
    }
    let arguments = AyuDeletedMessagesArguments(updateQuery: { value in
        guard selection.query != value else { return }
        selection.query = value
        selection.focusId = nil
        selectionPromise.set(selection)
    }, showAll: {
        selection = AyuArchiveSelection(query: "", focusId: nil)
        selectionPromise.set(selection)
    }, endSearchEditing: {
        controller?.view.endEditing(true)
    }, loadOlder: {
        loader.load(context: context, peerId: peerId)
    }, importArchive: {
        guard let controller, !isOpeningFile else { return }
        loader.mediaLoader.cancel()
        controller.view.endEditing(true)
        isOpeningFile = true
        fileOperationId += 1
        let operationId = fileOperationId
        presentAyuArchiveImport(context: context, from: controller, peerId: peerId, isCurrent: {
            fileOperationId == operationId
        }, finished: {
            if fileOperationId == operationId {
                isOpeningFile = false
            }
        })
    }, exportArchive: { full in
        guard let controller, !isOpeningFile else { return }
        loader.mediaLoader.cancel()
        controller.view.endEditing(true)
        isOpeningFile = true
        fileOperationId += 1
        let operationId = fileOperationId
        presentAyuArchiveExport(context: context, from: controller, peerId: peerId, full: full, isCurrent: {
            fileOperationId == operationId
        }, finished: {
            if fileOperationId == operationId {
                isOpeningFile = false
            }
        })
    }, openPhoto: { [loader] id, legacyPhotoId in
        guard !isOpeningFile else { return }
        controller?.view.endEditing(true)
        loader.loadPhoto(context: context, peerId: peerId, id: id, legacyPhotoId: legacyPhotoId) { [weak loader] image in
            guard let controller, controller.navigationController?.topViewController === controller, !isOpeningFile else {
                return
            }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            guard let image, image.size.width > 0, image.size.height > 0 else {
                loader?.reload(context: context, peerId: peerId)
                controller.present(textAlertController(context: context, title: "Фото недоступно", text: "Не удалось открыть сохранённое фото.", actions: [
                    TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})
                ]), in: .window(.root))
                return
            }
            controller.push(AyuSavedPhotoController(image: image, strings: strings))
        }
    }, openFile: { id, fileId, legacy in
        guard let controller, !isOpeningFile else { return }
        controller.view.endEditing(true)
        loader.mediaLoader.openFile(context: context, controller: controller, id: id, fileId: fileId, legacy: legacy)
    }, openEdits: { id in
        guard let controller, !isOpeningFile, id.peerId == peerId,
              controller.navigationController?.topViewController === controller else { return }
        loader.mediaLoader.cancel()
        controller.view.endEditing(true)
        controller.push(ayuEditHistoryController(context: context, messageId: id))
    })
    loader.observeChanges(context: context, peerId: peerId)

    let rows = ayuObserveArchiveRows(context: context, peerId: peerId, loader: loader, selection: selectionPromise.get())
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, loader.state.get(), selectionPromise.get(), rows)
    |> map { presentationData, state, selection, rows -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let legacyRows = state.isReadable ? rows.legacy : [:]
        let editIds = rows.editIds
        let searchText = selection.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries = [AyuDeletedMessagesListEntry(section: 0, content: .search(selection.query))]
        if selection.focusId != nil {
            entries.append(AyuDeletedMessagesListEntry(section: 1, content: .showAll))
        } else if state.isReadable && !selection.attachmentsOnly {
            entries.append(AyuDeletedMessagesListEntry(section: 1, content: .importArchive))
            if state.searchableSnapshots.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                entries.append(AyuDeletedMessagesListEntry(section: 1, content: .exportArchive))
            }
            if !state.searchableSnapshots.isEmpty {
                entries.append(AyuDeletedMessagesListEntry(section: 1, content: .exportFullArchive))
            }
        }
        let controlsCount = entries.count
        // The page supplies ordering and snapshot content. Only a current
        // 4033 marker can supply the corresponding text and attachment.
        let snapshotIds = Set(state.searchableSnapshots.map(\.id))
        var matches = state.entries.compactMap { row -> AyuDeletedMessageArchiveEntry? in
            return snapshotIds.contains(row.id) ? row : legacyRows[row.id]
        }
        if let focusId = selection.focusId {
            // A type-only or author-only hit has no query. Its row may also
            // be far beyond the current legacy history page.
            matches = state.searchableSnapshots.filter { $0.id == focusId && $0.matchesArchiveQuery(searchText) }
            if matches.isEmpty, state.isReadable, let legacyFocus = legacyRows[focusId],
               legacyFocus.matchesArchiveQuery(searchText) {
                matches = [legacyFocus]
            }
        } else if selection.needsAllPages {
            matches = state.searchableSnapshots
            matches.append(contentsOf: legacyRows.values.filter { !snapshotIds.contains($0.id) })
            matches = matches.filter {
                return (!selection.attachmentsOnly || $0.hasAttachment) && $0.matchesArchiveQuery(searchText)
            }
            matches.sort { lhs, rhs in
                return lhs.messageDate == rhs.messageDate ? lhs.id > rhs.id : lhs.messageDate > rhs.messageDate
            }
        }
        for (offset, message) in matches.enumerated() {
            let section = Int32(offset) + 2
            let date = stringForFullDate(timestamp: message.deletionDate ?? message.messageDate, strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat)
            let title = message.deletionDate == nil ? date : "Удалено \(date)"
            entries.append(AyuDeletedMessagesListEntry(section: section, content: .header(message.id, title)))
            if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .text(message.id, message.text)))
            }
            if case let .photo(photoId)? = message.legacyAttachment {
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .photo(message.id, original: nil, thumbnail: nil, legacyPhotoId: photoId)))
            } else if message.photoData != nil || message.photoPreview != nil {
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .photo(message.id, original: message.photoData, thumbnail: message.photoPreview?.thumbnail, legacyPhotoId: nil)))
            }
            if case let .file(fileId, name, byteCount)? = message.legacyAttachment {
                let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
                let title = name ?? "Сохранённый файл"
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .file(message.id, fileId, "\(title) · \(size)", legacy: true)))
            } else if let file = message.file {
                let kind: String
                switch file.kind {
                case .video: kind = "Видео"
                case .roundVideo: kind = "Видеосообщение"
                case .voice: kind = "Голосовое сообщение"
                case .music: kind = "Музыка"
                case .animation: kind = "Анимация"
                case .document: kind = "Документ"
                }
                let size = ByteCountFormatter.string(fromByteCount: Int64(file.bytes.count), countStyle: .file)
                let title = file.displayName ?? "\(kind) · \(file.fileExtension.uppercased())"
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .file(message.id, file.id, "\(title) · \(size)", legacy: false)))
            }
            if state.isReadable && editIds.contains(message.id) {
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .edits(message.id)))
            }
            if let summary = ayuArchiveReactionSummary(message.reactions) {
                entries.append(AyuDeletedMessagesListEntry(section: section, content: .reactions(message.id, summary)))
            }
        }
        let noticeSection = Int32.max - 1
        if state.loading {
            entries.append(AyuDeletedMessagesListEntry(section: noticeSection, content: .notice("Загрузка с устройства…")))
        } else if state.isReadable && selection.needsAllPages && rows.scanning {
            entries.append(AyuDeletedMessagesListEntry(section: noticeSection, content: .notice("Поиск в ранних записях на устройстве…")))
        } else if entries.count == controlsCount {
            let notice: String
            if !state.isReadable {
                notice = "Сохранённые записи этого чата сейчас недоступны."
            } else if selection.focusId != nil {
                notice = "Запись больше не доступна в архиве."
            } else if selection.attachmentsOnly {
                notice = searchText.isEmpty ? "В архиве нет сохранённых вложений." : "Среди сохранённых вложений совпадений нет."
            } else if !searchText.isEmpty {
                notice = "Совпадений нет."
            } else {
                notice = state.nextAnchor == nil ? "На устройстве нет сохранённых записей этого чата." : "В просмотренной части истории сохранённых записей нет."
            }
            entries.append(AyuDeletedMessagesListEntry(section: noticeSection, content: .notice(notice)))
        }
        if !state.loading && state.nextAnchor != nil && selection.focusId == nil && !selection.needsAllPages {
            entries.append(AyuDeletedMessagesListEntry(section: Int32.max, content: .older))
        }

        let listPresentation = ItemListPresentationData(presentationData)
        let clearButton = state.hasLocalSnapshots ? ItemListNavigationButton(content: .text("Очистить"), style: .regular, enabled: !state.loading, action: requestClear) : nil
        let title = ItemListControllerTitle.textWithTabs("Архив удалённых", ["Все", "Вложения"], selection.attachmentsOnly ? 1 : 0)
        let controllerState = ItemListControllerState(presentationData: listPresentation, title: title, leftNavigationButton: nil, rightNavigationButton: clearButton, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: listPresentation, entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }
    let itemListController = ItemListController(context: context, state: signal)
    itemListController.titleControlValueChanged = { index in
        selection.attachmentsOnly = index == 1
        selection.focusId = nil
        selectionPromise.set(selection)
    }
    controller = itemListController
    return itemListController
}
