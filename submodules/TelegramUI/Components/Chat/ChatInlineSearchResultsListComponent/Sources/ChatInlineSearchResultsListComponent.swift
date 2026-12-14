import UIKit
import ComponentFlow
import Display
import AsyncDisplayKit
import TelegramCore
import AccountContext
import ChatListUI
import MergeLists
import ComponentDisplayAdapters
import TelegramPresentationData
import SwiftSignalKit
import TelegramUIPreferences
import UIKitRuntimeUtils
import ChatPresentationInterfaceState
import ContactsPeerItem
import ItemListUI
import ChatListSearchItemHeader
import LottieComponent
import MultilineTextComponent

public final class ChatInlineSearchResultsListComponent: Component {
    public struct Presentation: Equatable {
        public var theme: PresentationTheme
        public var strings: PresentationStrings
        public var chatListFontSize: PresentationFontSize
        public var dateTimeFormat: PresentationDateTimeFormat
        public var nameSortOrder: PresentationPersonNameOrder
        public var nameDisplayOrder: PresentationPersonNameOrder
        
        public init(
            theme: PresentationTheme,
            strings: PresentationStrings,
            chatListFontSize: PresentationFontSize,
            dateTimeFormat: PresentationDateTimeFormat,
            nameSortOrder: PresentationPersonNameOrder,
            nameDisplayOrder: PresentationPersonNameOrder
        ) {
            self.theme = theme
            self.strings = strings
            self.chatListFontSize = chatListFontSize
            self.dateTimeFormat = dateTimeFormat
            self.nameSortOrder = nameSortOrder
            self.nameDisplayOrder = nameDisplayOrder
        }
        
        public static func ==(lhs: Presentation, rhs: Presentation) -> Bool {
            if lhs.theme !== rhs.theme {
                return false
            }
            if lhs.strings != rhs.strings {
                return false
            }
            if lhs.chatListFontSize != rhs.chatListFontSize {
                return false
            }
            if lhs.dateTimeFormat != rhs.dateTimeFormat {
                return false
            }
            if lhs.nameSortOrder != rhs.nameSortOrder {
                return false
            }
            if lhs.nameDisplayOrder != rhs.nameDisplayOrder {
                return false
            }
            return true
        }
    }
    
    public enum Contents: Equatable {
        case empty
        case tag(EngineMemoryBuffer)
        case search(query: String, includeSavedPeers: Bool)
        case monoforumChats(query: String)
    }

    public struct SearchPage {
        let result: SearchMessagesResult
        let hiddenIds: Set<EngineMessage.Id>

        public init(result: SearchMessagesResult, hiddenIds: Set<EngineMessage.Id>) {
            self.result = result
            self.hiddenIds = hiddenIds
        }
    }
    
    public final class ScrollingState {
        fileprivate let messageId: EngineMessage.Id
        fileprivate let entryOffset: CGFloat
        fileprivate weak var context: AccountContext?
        fileprivate let searchLocation: SearchMessagesLocation?
        
        fileprivate init(messageId: EngineMessage.Id, entryOffset: CGFloat, context: AccountContext, searchLocation: SearchMessagesLocation?) {
            self.messageId = messageId
            self.entryOffset = entryOffset
            self.context = context
            self.searchLocation = searchLocation
        }
    }
    
    public let context: AccountContext
    public let presentation: Presentation
    public let peerId: EnginePeer.Id?
    public let contents: Contents
    public let insets: UIEdgeInsets
    public let inputHeight: CGFloat
    public let showEmptyResults: Bool
    public let initialScrollingState: ScrollingState?
    public let archiveHits: [AyuArchiveSearchHit]
    public let searchLocation: SearchMessagesLocation?
    public let archiveSelected: (EngineMessage.Id) -> Void
    public let messageSelected: (EngineMessage) -> Void
    public let peerSelected: (EnginePeer) -> Void
    public let loadTagMessages: (EngineMemoryBuffer, EngineMessage.Index?) -> Signal<EngineRawMessageHistoryView, NoError>?
    public let getSearchResult: () -> Signal<SearchPage?, NoError>?
    public let getSavedPeers: (String) -> Signal<[(EnginePeer, EngineMessage.Index?)], NoError>?
    public let getChats: (String) -> Signal<EngineChatList?, NoError>?
    public let loadMoreSearchResults: () -> Void
    
    public init(
        context: AccountContext,
        presentation: Presentation,
        peerId: EnginePeer.Id?,
        contents: Contents,
        insets: UIEdgeInsets,
        inputHeight: CGFloat,
        showEmptyResults: Bool,
        initialScrollingState: ScrollingState?,
        archiveHits: [AyuArchiveSearchHit],
        searchLocation: SearchMessagesLocation?,
        archiveSelected: @escaping (EngineMessage.Id) -> Void,
        messageSelected: @escaping (EngineMessage) -> Void,
        peerSelected: @escaping (EnginePeer) -> Void,
        loadTagMessages: @escaping (EngineMemoryBuffer, EngineMessage.Index?) -> Signal<EngineRawMessageHistoryView, NoError>?,
        getSearchResult: @escaping () -> Signal<SearchPage?, NoError>?,
        getSavedPeers: @escaping (String) -> Signal<[(EnginePeer, EngineMessage.Index?)], NoError>?,
        getChats: @escaping (String) -> Signal<EngineChatList?, NoError>?,
        loadMoreSearchResults: @escaping () -> Void
    ) {
        self.context = context
        self.presentation = presentation
        self.peerId = peerId
        self.contents = contents
        self.insets = insets
        self.inputHeight = inputHeight
        self.showEmptyResults = showEmptyResults
        self.initialScrollingState = initialScrollingState
        self.archiveHits = archiveHits
        self.searchLocation = searchLocation
        self.archiveSelected = archiveSelected
        self.messageSelected = messageSelected
        self.peerSelected = peerSelected
        self.loadTagMessages = loadTagMessages
        self.getSearchResult = getSearchResult
        self.getSavedPeers = getSavedPeers
        self.getChats = getChats
        self.loadMoreSearchResults = loadMoreSearchResults
    }
    
    public static func ==(lhs: ChatInlineSearchResultsListComponent, rhs: ChatInlineSearchResultsListComponent) -> Bool {
        if lhs.context !== rhs.context {
            return false
        }
        if lhs.presentation != rhs.presentation {
            return false
        }
        if lhs.peerId != rhs.peerId {
            return false
        }
        if lhs.contents != rhs.contents || lhs.searchLocation != rhs.searchLocation || lhs.archiveHits != rhs.archiveHits {
            return false
        }
        if lhs.insets != rhs.insets {
            return false
        }
        if lhs.inputHeight != rhs.inputHeight {
            return false
        }
        if lhs.showEmptyResults != rhs.showEmptyResults {
            return false
        }
        return true
    }
    
    fileprivate enum Entry: Equatable, Comparable {
        enum Id: Hashable {
            case peer(EnginePeer.Id)
            case message(EngineMessage.Id)
            case archived(EngineMessage.Id)
            case chat(EngineChatList.Item.Id)
        }
        
        case peer(EnginePeer)
        case message(EngineMessage, hidden: Bool = false)
        case archived(AyuArchiveSearchHit)
        case chat(EngineChatList.Item)

        // A server page can replace a snapshot while the list is closed.
        // The two row classes have different diff ids but share a scroll anchor.
        var messageId: EngineMessage.Id? {
            switch self {
            case let .message(message, _): return message.id
            case let .archived(hit): return hit.index.id
            case .peer, .chat: return nil
            }
        }
        
        var id: Id {
            switch self {
            case let .peer(peer):
                return .peer(peer.id)
            case let .message(message, _):
                return .message(message.id)
            case let .archived(hit):
                return .archived(hit.index.id)
            case let .chat(chat):
                return .chat(chat.id)
            }
        }
        
        static func ==(lhs: Entry, rhs: Entry) -> Bool {
            switch lhs {
            case let .peer(peer):
                if case .peer(peer) = rhs {
                    return true
                } else {
                    return false
                }
            case let .message(message, hidden):
                guard case let .message(other, otherHidden) = rhs else { return false }
                return message == other && message.stableVersion == other.stableVersion && hidden == otherHidden
            case let .archived(hit):
                guard case let .archived(other) = rhs else { return false }
                return hit == other
            case let .chat(chat):
                if case .chat(chat) = rhs {
                    return true
                } else {
                    return false
                }
            }
        }
        
        static func <(lhs: Entry, rhs: Entry) -> Bool {
            switch lhs {
            case let .peer(lhsPeer):
                switch rhs {
                case let .peer(rhsPeer):
                    if lhsPeer.debugDisplayTitle != rhsPeer.debugDisplayTitle {
                        return lhsPeer.debugDisplayTitle < rhsPeer.debugDisplayTitle
                    }
                    return lhsPeer.id < rhsPeer.id
                case .message, .archived:
                    return true
                case .chat:
                    return true
                }
            case let .message(lhsMessage, _):
                switch rhs {
                case .peer:
                    return false
                case .chat:
                    return false
                case let .message(rhsMessage, _):
                    return lhsMessage.index > rhsMessage.index
                case let .archived(hit):
                    return lhsMessage.index > hit.index
                }
            case let .archived(hit):
                switch rhs {
                case .peer, .chat:
                    return false
                case let .message(message, _):
                    return hit.index > message.index
                case let .archived(other):
                    return hit.index > other.index
                }
            case let .chat(lhsChat):
                switch rhs {
                case let .chat(rhsChat):
                    return lhsChat.index > rhsChat.index
                case .peer:
                    return false
                case .message, .archived:
                    return true
                }
            }
        }
    }
    
    private struct ContentsState: Equatable {
        enum ContentId: Equatable {
            case empty
            case tag(EngineMemoryBuffer)
            case search(String, SearchMessagesLocation? = nil)
        }
        
        var id: Int
        var contentId: ContentId
        var entries: [Entry]
        var messages: [EngineMessage]
        var hasEarlier: Bool
        var hasLater: Bool
        let lastMessageRow: Int?
        
        init(id: Int, contentId: ContentId, entries: [Entry], messages: [EngineMessage], hasEarlier: Bool, hasLater: Bool) {
            self.id = id
            self.contentId = contentId
            self.entries = entries
            self.messages = messages
            self.hasEarlier = hasEarlier
            self.hasLater = hasLater
            self.lastMessageRow = entries.lastIndex(where: { entry in
                if case .message = entry { return true }
                return false
            })
        }
    }
    
    public final class View: UIView {
        private var component: ChatInlineSearchResultsListComponent?
        private weak var state: EmptyComponentState?
        private var isUpdating: Bool = false
        
        private let listNode: ListView
        private let emptyResultsTitle = ComponentView<Empty>()
        private let emptyResultsText = ComponentView<Empty>()
        private let emptyResultsAnimation = ComponentView<Empty>()
        
        private var tagContents: (index: EngineMessage.Index?, disposable: Disposable?)?
        private var searchContents: (index: EngineMessage.Index?, disposable: Disposable?)?
        
        private var nextContentsId: Int = 0
        private var selectionScopeId: Int = 0
        private var contentsState: ContentsState?
        private var appliedContentsState: ContentsState?
        private var pendingScroll: ScrollingState?
        
        private var currentChatListPresentationData: (Presentation, ChatListPresentationData)?
        private var chatListNodeInteraction: ChatListNodeInteraction?
        
        private let isReadyPromise = Promise<Bool>()
        private var didSetReady: Bool = false
        public var isReady: Signal<Bool, NoError> {
            return self.isReadyPromise.get()
        }
        
        private var hintDeletedChats = Set<EnginePeer.Id>()
        private var hintAnimateListTransition: Bool = false
        
        override public init(frame: CGRect) {
            self.listNode = ListViewImpl()
            
            super.init(frame: frame)
            
            self.addSubnode(self.listNode)
            
            self.listNode.beganInteractiveDragging = { [weak self] _ in
                guard let self else {
                    return
                }
                self.pendingScroll = nil
                self.window?.endEditing(true)
            }
        }
        
        required public init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        deinit {
            self.tagContents?.disposable?.dispose()
            self.searchContents?.disposable?.dispose()
        }
        
        public func scrollToTop() {
            self.listNode.transaction(deleteIndices: [], insertIndicesAndItems: [], updateIndicesAndItems: [], options: [.Synchronous, .LowLatency], scrollToItem: ListViewScrollToItem(index: 0, position: .top(0.0), animated: true, curve: .Default(duration: nil), directionHint: .Up), updateSizeAndInsets: nil, stationaryItemRange: nil, updateOpaqueState: nil, completion: { _ in })
        }
        
        public func animateIn() {
            self.listNode.layer.animateSublayerScale(from: 0.95, to: 1.0, duration: 0.4, timingFunction: kCAMediaTimingFunctionSpring)
            
            if let blurFilter = makeBlurFilter() {
                blurFilter.setValue(0.0 as NSNumber, forKey: "inputRadius")
                self.listNode.layer.filters = [blurFilter]
                self.listNode.layer.animate(from: 30.0 as NSNumber, to: 0.0 as NSNumber, keyPath: "filters.gaussianBlur.inputRadius", timingFunction: CAMediaTimingFunctionName.easeOut.rawValue, duration: 0.2, removeOnCompletion: false, completion: { [weak self] completed in
                    guard let self, completed else {
                        return
                    }
                    self.listNode.layer.filters = []
                })
            }
        }
        
        public func animateOut() {
            self.listNode.layer.animateSublayerScale(from: 1.0, to: 0.95, duration: 0.3, removeOnCompletion: false)
            
            if let blurFilter = makeBlurFilter() {
                blurFilter.setValue(30.0 as NSNumber, forKey: "inputRadius")
                self.listNode.layer.filters = [blurFilter]
                self.listNode.layer.animate(from: 0.0 as NSNumber, to: 30.0 as NSNumber, keyPath: "filters.gaussianBlur.inputRadius", timingFunction: CAMediaTimingFunctionName.easeOut.rawValue, duration: 0.3, removeOnCompletion: false)
            }
        }
        
        private func performDeleteAction(peerId: EnginePeer.Id, threadId: Int64?) {
            guard let component = self.component else {
                return
            }
            guard let mainPeerId = component.peerId else {
                return
            }
            if case .monoforumChats = component.contents {
                let threadId = threadId ?? peerId.toInt64()
                
                self.hintDeletedChats.insert(peerId)
                let _ = component.context.engine.peers.removeForumChannelThread(id: mainPeerId, threadId: threadId).startStandalone()
            }
        }
        
        private func performToggleUnreadAction(peerId: EnginePeer.Id, threadId: Int64?) {
            guard let component = self.component else {
                return
            }
            guard let mainPeerId = component.peerId, case .monoforumChats = component.contents else {
                return
            }
            
            let threadId = threadId ?? peerId.toInt64()
            
            let _ = component.context.engine.messages.togglePeerUnreadMarkInteractively(peerId: mainPeerId, threadId: threadId, setToValue: nil).startStandalone()
        }
        
        override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let result = super.hitTest(point, with: event) else {
                return nil
            }
            if result === self.listNode.view {
                if self.backgroundColor == nil {
                    return nil
                }
            }
            return result
        }
        
        public func scrollingState() -> ScrollingState? {
            guard let component = self.component, let entries = self.appliedContentsState?.entries else { return nil }
            var scrollingState: ScrollingState?
            self.listNode.forEachVisibleItemNode { itemNode in
                guard scrollingState == nil, let index = (itemNode as? ListViewItemNode)?.index,
                      entries.indices.contains(index), let messageId = entries[index].messageId else { return }
                scrollingState = ScrollingState(messageId: messageId, entryOffset: itemNode.frame.minY - self.listNode.insets.top, context: component.context, searchLocation: component.searchLocation)
            }
            return scrollingState
        }

        private func setSearchRows(query: String, serverEntries: [Entry], messages: [EngineMessage], hasEarlier: Bool) {
            guard let component = self.component else { return }
            var ids = Set<EngineMessage.Id>()
            var entries = serverEntries.filter { entry in
                switch entry {
                case let .message(message, _): return ids.insert(message.id).inserted
                case .archived: return false
                case .peer, .chat: return true
                }
            }
            for hit in component.archiveHits where ids.insert(hit.index.id).inserted {
                entries.append(.archived(hit))
            }
            entries.sort()
            self.contentsState = ContentsState(
                id: self.nextContentsId, contentId: .search(query, component.searchLocation),
                entries: entries, messages: messages, hasEarlier: hasEarlier, hasLater: false
            )
            self.nextContentsId += 1
            if !self.isUpdating {
                self.state?.updated(transition: .immediate)
            }
        }
        
        func update(component: ChatInlineSearchResultsListComponent, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
            self.isUpdating = true
            defer {
                self.isUpdating = false
            }
            
            let previousComponent = self.component
            let accountChanged = previousComponent?.context !== component.context
            let scopeChanged = accountChanged || previousComponent?.peerId != component.peerId
                || previousComponent?.contents != component.contents || previousComponent?.searchLocation != component.searchLocation
            if accountChanged {
                self.hintDeletedChats.removeAll()
                self.hintAnimateListTransition = false
            }
            if previousComponent == nil, let initial = component.initialScrollingState,
               initial.context === component.context, initial.searchLocation == component.searchLocation {
                self.pendingScroll = initial
            } else if scopeChanged {
                self.pendingScroll = nil
            }
            if scopeChanged {
                // A previous row may finish its tap after this list switched
                // account, topic or query, even when both contain the same id.
                self.selectionScopeId += 1
                self.chatListNodeInteraction = nil
                self.tagContents?.disposable?.dispose()
                self.tagContents = nil
                self.searchContents?.disposable?.dispose()
                self.searchContents = nil
                // A topic or account switch can keep the same Saved Messages
                // tag. Remove the old rows before awaiting the new history.
                self.contentsState = ContentsState(id: self.nextContentsId, contentId: .empty, entries: [], messages: [], hasEarlier: false, hasLater: false)
                self.nextContentsId += 1
            }
            
            self.component = component
            self.state = state
            
            switch component.contents {
            case .empty:
                self.backgroundColor = nil
            default:
                break
            }
            
            self.listNode.frame = CGRect(origin: CGPoint(), size: availableSize)
            let (listDuration, listCurve) = listViewAnimationDurationAndCurve(transition: transition.containedViewLayoutTransition)
            self.listNode.transaction(
                deleteIndices: [],
                insertIndicesAndItems: [],
                updateIndicesAndItems: [],
                options: [.Synchronous, .LowLatency, .PreferSynchronousDrawing, .PreferSynchronousResourceLoading],
                updateSizeAndInsets: ListViewUpdateSizeAndInsets(
                    size: availableSize,
                    insets: component.insets,
                    duration: listDuration,
                    curve: listCurve
                ),
                updateOpaqueState: nil
            )
            
            self.listNode.displayedItemRangeChanged = { [weak self] displayedRange, opaqueTransactionState in
                guard let self else {
                    return
                }
                guard let stateId = opaqueTransactionState as? Int else {
                    return
                }
                guard let contentsState = self.contentsState, contentsState.id == stateId else {
                    return
                }
                guard let visibleRange = displayedRange.visibleRange else {
                    return
                }
                var loadAroundIndex: EngineMessage.Index?
                if contentsState.hasLater && visibleRange.firstIndex <= 5 {
                    loadAroundIndex = contentsState.messages.first?.index
                } else if contentsState.hasEarlier, let lastMessageRow = contentsState.lastMessageRow, visibleRange.lastIndex >= lastMessageRow - 4 {
                    // Archive rows can precede or follow the last server hit.
                    // Request the next server page as that hit scrolls into view.
                    loadAroundIndex = contentsState.messages.last?.index
                }
                
                if let (currentIndex, disposable) = self.tagContents {
                    if let loadAroundIndex, loadAroundIndex != currentIndex {
                        switch component.contents {
                        case .empty:
                            break
                        case let .tag(tag):
                            disposable?.dispose()
                            let updatedDisposable = MetaDisposable()
                            self.tagContents = (loadAroundIndex, updatedDisposable)
                            
                            if let historySignal = component.loadTagMessages(tag, self.tagContents?.index) {
                                updatedDisposable.set((historySignal
                                |> deliverOnMainQueue).startStrict(next: { [weak self, weak updatedDisposable] view in
                                    guard let self, let updatedDisposable, self.tagContents?.disposable === updatedDisposable else {
                                        return
                                    }
                                    
                                    let messages = view.entries.reversed().map { entry in
                                        return EngineMessage(entry.message)
                                    }
                                    
                                    let contentsId = self.nextContentsId
                                    self.nextContentsId += 1
                                    self.contentsState = ContentsState(
                                        id: contentsId,
                                        contentId: .tag(tag),
                                        entries: messages.map { message in
                                            return .message(message)
                                        },
                                        messages: messages,
                                        hasEarlier: view.earlierId != nil,
                                        hasLater: view.laterId != nil
                                    )
                                    if !self.isUpdating {
                                        self.state?.updated(transition: .immediate)
                                    }
                                    
                                    if !self.didSetReady {
                                        self.didSetReady = true
                                        self.isReadyPromise.set(.single(true))
                                    }
                                }))
                            }
                        case .search:
                            break
                        case .monoforumChats:
                            break
                        }
                    }
                } else if let (currentIndex, disposable) = self.searchContents {
                    if let loadAroundIndex, loadAroundIndex != currentIndex {
                        switch component.contents {
                        case .empty:
                            break
                        case .tag:
                            break
                        case .search:
                            self.searchContents = (loadAroundIndex, disposable)
                            
                            component.loadMoreSearchResults()
                        case .monoforumChats:
                            break
                        }
                    }
                }
            }
            
            switch component.contents {
            case .empty:
                if !self.didSetReady {
                    self.didSetReady = true
                    self.isReadyPromise.set(.single(true))
                }
            case let .tag(tag):
                if scopeChanged {
                    let disposable = MetaDisposable()
                    self.tagContents = (nil, disposable)
                    
                    if let historySignal = component.loadTagMessages(tag, self.tagContents?.index) {
                        disposable.set((historySignal
                        |> deliverOnMainQueue).startStrict(next: { [weak self, weak disposable] view in
                            guard let self, let disposable, self.tagContents?.disposable === disposable else {
                                return
                            }
                            
                            let messages = view.entries.reversed().map { entry in
                                return EngineMessage(entry.message)
                            }
                            
                            let contentsId = self.nextContentsId
                            self.nextContentsId += 1
                            self.contentsState = ContentsState(
                                id: contentsId,
                                contentId: .tag(tag),
                                entries: messages.map { message in
                                    return .message(message)
                                },
                                messages: messages,
                                hasEarlier: view.earlierId != nil,
                                hasLater: view.laterId != nil
                            )
                            if !self.isUpdating {
                                self.state?.updated(transition: .immediate)
                            }
                            
                            if !self.didSetReady {
                                self.didSetReady = true
                                self.isReadyPromise.set(.single(true))
                            }
                        }))
                    }
                }
            case let .search(query, includeSavedPeers):
                if scopeChanged {
                    let disposable = MetaDisposable()
                    self.searchContents = (nil, disposable)
                    // Clear the previous query, including archived text, before
                    // waiting for an asynchronous server filter evaluation.
                    self.setSearchRows(query: query, serverEntries: [], messages: [], hasEarlier: false)
                    
                    let savedPeers: Signal<[(EnginePeer, EngineMessage.Index?)], NoError>
                    if includeSavedPeers, !query.isEmpty, let savedPeersSignal = component.getSavedPeers(query) {
                        savedPeers = savedPeersSignal
                    } else {
                        savedPeers = .single([])
                    }
                    
                    if let historySignal = component.getSearchResult() {
                        disposable.set((savedPeers
                        |> mapToSignal { savedPeers -> Signal<([(EnginePeer, EngineMessage.Index?)], SearchPage?), NoError> in
                            if savedPeers.isEmpty {
                                return historySignal
                                |> map { result in
                                    return ([], result)
                                }
                            } else {
                                return (.single(nil) |> then(historySignal))
                                |> map { result in
                                    return (savedPeers, result)
                                }
                            }
                        }
                        |> deliverOnMainQueue).startStrict(next: { [weak self, weak disposable] savedPeers, page in
                            guard let self, let disposable, self.searchContents?.disposable === disposable else {
                                return
                            }
                            
                            let result = page?.result
                            let messages: [EngineMessage] = result?.messages.map { entry in
                                return EngineMessage(entry)
                            } ?? []
                            
                            var entries: [Entry] = []
                            for (peer, _) in savedPeers {
                                entries.append(.peer(peer))
                            }
                            for message in messages {
                                entries.append(.message(message, hidden: page?.hiddenIds.contains(message.id) == true))
                            }
                            self.setSearchRows(query: query, serverEntries: entries, messages: messages, hasEarlier: !(result?.completed ?? true))
                            
                            if !self.didSetReady {
                                self.didSetReady = true
                                self.isReadyPromise.set(.single(true))
                            }
                        }))
                    }
                } else if previousComponent?.archiveHits != component.archiveHits, let current = self.contentsState {
                    // Local updates do not restart the server subscriber or
                    // lose the pagination anchor, including when access ends.
                    self.setSearchRows(query: query, serverEntries: current.entries, messages: current.messages, hasEarlier: current.hasEarlier)
                }
            case let .monoforumChats(query):
                let _ = query
                
                if scopeChanged {
                    let disposable = MetaDisposable()
                    self.searchContents = (nil, disposable)
                    
                    let savedPeers: Signal<EngineChatList?, NoError>
                    if let savedPeersSignal = component.getChats(query) {
                        savedPeers = savedPeersSignal
                    } else {
                        savedPeers = .single(nil)
                    }
                    
                    disposable.set((savedPeers
                    |> deliverOnMainQueue).startStrict(next: { [weak self, weak disposable] chatList in
                        guard let self, let disposable, self.searchContents?.disposable === disposable else {
                            return
                        }
                        
                        let messages: [EngineMessage] = [] /*result?.messages.map { entry in
                            return EngineMessage(entry)
                        } ?? []*/
                        
                        var entries: [Entry] = []
                        if let chatList {
                            for item in chatList.items {
                                entries.append(.chat(item))
                            }
                        }
                        for message in messages {
                            entries.append(.message(message))
                        }
                        entries.sort()
                        
                        let contentsId = self.nextContentsId
                        self.nextContentsId += 1
                        
                        let contentId: ContentsState.ContentId = .search(query)
                        
                        if let previousContentsState = self.contentsState, previousContentsState.contentId == contentId {
                            for deletedPeerId in self.hintDeletedChats {
                                if previousContentsState.entries.contains(where: { entry in
                                    if case let .chat(id) = entry.id, case .chatList(deletedPeerId) = id {
                                        return true
                                    }
                                    return false
                                }) && !entries.contains(where: { entry in
                                    if case let .chat(id) = entry.id, case .chatList(deletedPeerId) = id {
                                        return true
                                    }
                                    return false
                                }) {
                                    self.hintAnimateListTransition = true
                                    break
                                }
                            }
                        }
                        
                        self.hintDeletedChats.removeAll()
                        
                        self.contentsState = ContentsState(
                            id: contentsId,
                            contentId: contentId,
                            entries: entries,
                            messages: messages,
                            hasEarlier: false, //!(result?.completed ?? true),
                            hasLater: false
                        )
                        if !self.isUpdating {
                            self.state?.updated(transition: .immediate)
                        }
                        
                        if !self.didSetReady {
                            self.didSetReady = true
                            self.isReadyPromise.set(.single(true))
                        }
                    }))
                    
                    /*if !query.isEmpty, let savedPeersSignal = component.getSavedPeers(query) {
                        savedPeers = savedPeersSignal
                    } else {
                        savedPeers = .single([])
                    }*/
                    
                    /*if let historySignal = component.getSearchResult() {
                        disposable.set((savedPeers
                        |> mapToSignal { savedPeers -> Signal<([(EnginePeer, EngineMessage.Index?)], SearchMessagesResult?), NoError> in
                            if savedPeers.isEmpty {
                                return historySignal
                                |> map { result in
                                    return ([], result)
                                }
                            } else {
                                return (.single(nil) |> then(historySignal))
                                |> map { result in
                                    return (savedPeers, result)
                                }
                            }
                        }
                        |> deliverOnMainQueue).startStrict(next: { [weak self] savedPeers, result in
                            guard let self else {
                                return
                            }
                            
                            let messages: [EngineMessage] = result?.messages.map { entry in
                                return EngineMessage(entry)
                            } ?? []
                            
                            var entries: [Entry] = []
                            for (peer, _) in savedPeers {
                                entries.append(.peer(peer))
                            }
                            for message in messages {
                                entries.append(.message(message))
                            }
                            entries.sort()
                            
                            let contentsId = self.nextContentsId
                            self.nextContentsId += 1
                            self.contentsState = ContentsState(
                                id: contentsId,
                                contentId: .search(query),
                                entries: entries,
                                messages: messages,
                                hasEarlier: !(result?.completed ?? true),
                                hasLater: false
                            )
                            if !self.isUpdating {
                                self.state?.updated(transition: .immediate)
                            }
                            
                            if !self.didSetReady {
                                self.didSetReady = true
                                self.isReadyPromise.set(.single(true))
                            }
                        }))
                    }*/
                }
            }
            
            if let contentsState = self.contentsState, self.contentsState != self.appliedContentsState {
                let previousContentsState = self.appliedContentsState
                self.appliedContentsState = self.contentsState
                let selectionScopeId = self.selectionScopeId
                
                let chatListNodeInteraction: ChatListNodeInteraction
                if let current = self.chatListNodeInteraction {
                    chatListNodeInteraction = current
                } else {
                    chatListNodeInteraction = ChatListNodeInteraction(
                        context: component.context,
                        animationCache: component.context.animationCache,
                        animationRenderer: component.context.animationRenderer,
                        activateSearch: {
                        },
                        peerSelected: { _, _, _, _, _ in
                        },
                        disabledPeerSelected: { _, _, _ in
                        },
                        togglePeerSelected: { _, _ in
                        },
                        togglePeersSelection: { _, _ in
                        },
                        additionalCategorySelected: { _ in
                        },
                        messageSelected: { [weak self] peer, _, message, _ in
                            guard let self, let component = self.component, self.selectionScopeId == selectionScopeId else {
                                return
                            }
                            self.listNode.clearHighlightAnimated(true)
                            
                            if case .monoforumChats = component.contents {
                                guard self.contentsState?.entries.contains(where: { entry in
                                    guard case let .chat(item) = entry else { return false }
                                    return item.renderedPeer.peerId == peer.id
                                }) == true else { return }
                                component.peerSelected(peer)
                            } else {
                                guard let current = self.contentsState?.messages.first(where: { $0.index == message.index && $0.stableVersion == message.stableVersion }) else { return }
                                component.messageSelected(current)
                            }
                        },
                        groupSelected: { _ in
                        },
                        addContact: { _ in
                        },
                        setPeerIdWithRevealedOptions: { _, _ in
                        },
                        setItemPinned: { _, _ in
                        },
                        setPeerMuted: { _, _ in
                        },
                        setPeerThreadMuted: { _, _, _ in
                        },
                        deletePeer: { [weak self] peerId, _ in
                            guard let self else {
                                return
                            }
                            self.performDeleteAction(peerId: peerId, threadId: nil)
                        },
                        deletePeerThread: { [weak self] peerId, threadId in
                            guard let self else {
                                return
                            }
                            self.performDeleteAction(peerId: peerId, threadId: nil)
                        },
                        setPeerThreadStopped: { _, _, _ in
                        },
                        setPeerThreadPinned: { _, _, _ in
                        },
                        setPeerThreadHidden: { _, _, _ in
                        },
                        updatePeerGrouping: { _, _ in
                        },
                        togglePeerMarkedUnread: { [weak self] peerId, _ in
                            guard let self else {
                                return
                            }
                            self.performToggleUnreadAction(peerId: peerId, threadId: nil)
                        },
                        toggleArchivedFolderHiddenByDefault: {
                        },
                        toggleThreadsSelection: { _, _ in
                        },
                        hidePsa: { _ in
                        },
                        activateChatPreview: { item, _, node, gesture, _ in
                            gesture?.cancel()
                        },
                        present: { _ in
                        },
                        openForumThread: { _, _ in
                        },
                        openStorageManagement: {
                        },
                        openPasswordSetup: {
                        },
                        openPremiumIntro: {
                        },
                        openPremiumGift: { _, _ in
                        },
                        openPremiumManagement: {
                        }, 
                        openActiveSessions: {
                        },
                        openBirthdaySetup: {
                        },
                        performActiveSessionAction: { _, _ in
                        },
                        performBotConnectionReviewAction: { _, _ in
                        },
                        openChatFolderUpdates: {
                        },
                        hideChatFolderUpdates: {
                        },
                        openStories: { _, _ in
                        },
                        openStarsTopup: { _ in
                        },
                        editPeer: { _ in
                        },
                        openWebApp: { _ in
                        },
                        openPhotoSetup: {
                        },
                        openAdInfo: { _, _ in
                        },
                        openAccountFreezeInfo: {
                        }, openUrl: { _ in
                        }
                    )
                    self.chatListNodeInteraction = chatListNodeInteraction
                }
                
                var searchTextHighightState: String?
                if case let .search(query, _) = component.contents, !query.isEmpty {
                    searchTextHighightState = query.lowercased()
                }
                
                var allUpdated = scopeChanged
                if chatListNodeInteraction.searchTextHighightState != searchTextHighightState {
                    chatListNodeInteraction.searchTextHighightState = searchTextHighightState
                    allUpdated = true
                }
                
                let (deleteIndices, indicesAndItems, updateIndices) = mergeListsStableWithUpdates(
                    leftList: previousContentsState?.entries ?? [],
                    rightList: contentsState.entries,
                    isLess: { lhs, rhs in
                        return lhs < rhs
                    },
                    isEqual: { lhs, rhs in
                        return lhs == rhs
                    },
                    getId: { entry in
                        return entry.id
                    },
                    allUpdated: allUpdated
                )
                
                let displayMessagesHeader = contentsState.entries.contains(where: { entry in
                    if case .peer = entry { return true }
                    return false
                })
                
                let chatListPresentationData: ChatListPresentationData
                if let current = self.currentChatListPresentationData, current.0 == component.presentation {
                    chatListPresentationData = current.1
                } else {
                    chatListPresentationData = ChatListPresentationData(
                        theme: component.presentation.theme,
                        fontSize: component.presentation.chatListFontSize,
                        strings: component.presentation.strings,
                        dateTimeFormat: component.presentation.dateTimeFormat,
                        nameSortOrder: component.presentation.nameSortOrder,
                        nameDisplayOrder: component.presentation.nameDisplayOrder,
                        disableAnimations: false
                    )
                    self.currentChatListPresentationData = (component.presentation, chatListPresentationData)
                }
                
                let listPresentationData = ItemListPresentationData(component.context.sharedContext.currentPresentationData.with({ $0 }))
                let entryToItem: (Entry) -> ListViewItem = { [weak self] entry -> ListViewItem in
                    switch entry {
                    case let .peer(peer):
                        return ContactsPeerItem(
                            presentationData: listPresentationData,
                            sortOrder: component.presentation.nameSortOrder,
                            displayOrder: component.presentation.nameDisplayOrder,
                            context: component.context,
                            peerMode: .generalSearch(isSavedMessages: true),
                            peer: .peer(peer: peer, chatPeer: peer),
                            status: .none,
                            badge: nil,
                            requiresPremiumForMessaging: false,
                            enabled: true,
                            selection: .none,
                            editing: ContactsPeerItemEditing(editable: false, editing: false, revealed: false),
                            index: nil,
                            header: displayMessagesHeader ? ChatListSearchItemHeader(type: .chats, theme: listPresentationData.theme, strings: listPresentationData.strings) : nil,
                            action: { [weak self] peer in
                                guard let self, self.selectionScopeId == selectionScopeId,
                                      case let .peer(peer?, _) = peer,
                                      self.contentsState?.entries.contains(.peer(peer)) == true else { return }
                                self.listNode.clearHighlightAnimated(true)
                                self.component?.peerSelected(peer)
                            },
                            animationCache: component.context.animationCache,
                            animationRenderer: component.context.animationRenderer
                        )
                    case let .archived(hit):
                        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(hit.index.timestamp)), dateStyle: .short, timeStyle: .short)
                        return ItemListDisclosureItem(
                            presentationData: listPresentationData, systemStyle: .glass,
                            title: String(hit.text.prefix(160)), label: "Архив · " + date, labelStyle: .detailText,
                            sectionId: 0, style: .plain, action: { [weak self] in
                                guard let self, let component = self.component, self.selectionScopeId == selectionScopeId,
                                      component.archiveHits.contains(hit),
                                      self.contentsState?.entries.contains(.archived(hit)) == true else { return }
                                self.listNode.clearHighlightAnimated(true)
                                component.archiveSelected(hit.index.id)
                            }
                        )
                    case let .message(message, hidden):
                        var effectiveAuthor: EnginePeer?
                        
                        if let forwardInfo = message.forwardInfo {
                            effectiveAuthor = forwardInfo.author.flatMap(EnginePeer.init)
                            if effectiveAuthor == nil, let authorSignature = forwardInfo.authorSignature  {
                                effectiveAuthor = EnginePeer(TelegramUser(id: EnginePeer.Id(namespace: Namespaces.Peer.Empty, id: EnginePeer.Id.Id._internalFromInt64Value(Int64(authorSignature.persistentHashValue % 32))), accessHash: nil, firstName: authorSignature, lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil))
                            }
                        }
                        if let sourceAuthorInfo = message._asMessage().sourceAuthorInfo {
                            if let originalAuthor = sourceAuthorInfo.originalAuthor, let peer = message.peers[originalAuthor] {
                                effectiveAuthor = EnginePeer(peer)
                            } else if let authorSignature = sourceAuthorInfo.originalAuthorName {
                                effectiveAuthor = EnginePeer(TelegramUser(id: EnginePeer.Id(namespace: Namespaces.Peer.Empty, id: EnginePeer.Id.Id._internalFromInt64Value(Int64(authorSignature.persistentHashValue % 32))), accessHash: nil, firstName: authorSignature, lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil))
                            }
                        }
                        if effectiveAuthor == nil {
                            effectiveAuthor = message.author
                        }
                        
                        let renderedPeer: EngineRenderedPeer
                        if let effectiveAuthor, !component.showEmptyResults {
                            renderedPeer = EngineRenderedPeer(peer: effectiveAuthor)
                        } else {
                            var peers: [EnginePeer.Id: EnginePeer] = [:]
                            if let peer = message.peers[message.id.peerId] {
                                peers[message.id.peerId] = EnginePeer(peer)
                            }
                            renderedPeer = EngineRenderedPeer(peerId: message.id.peerId, peers: peers, associatedMedia: [:])
                        }
                        
                        return ChatListItem(
                            presentationData: chatListPresentationData,
                            context: component.context,
                            chatListLocation: .savedMessagesChats(peerId: component.peerId ?? component.context.account.peerId),
                            filterData: nil,
                            index: .forum(
                                pinnedIndex: .none,
                                timestamp: message.timestamp,
                                threadId: message.threadId ?? component.context.account.peerId.toInt64(),
                                namespace: message.id.namespace,
                                id: message.id.id
                            ),
                            content: .peer(ChatListItemContent.PeerData(
                                messages: [message],
                                peer: renderedPeer,
                                threadInfo: nil,
                                combinedReadState: nil,
                                isRemovedFromTotalUnreadCount: false,
                                presence: nil,
                                hasUnseenMentions: false,
                                hasUnseenReactions: false,
                                hasUnseenPollVotes: false,
                                draftState: nil,
                                mediaDraftContentType: nil,
                                inputActivities: nil,
                                promoInfo: nil,
                                ignoreUnreadBadge: false,
                                displayAsMessage: component.peerId != component.context.account.peerId && !component.showEmptyResults,
                                hasFailedMessages: false,
                                forumTopicData: nil,
                                topForumTopicItems: [],
                                autoremoveTimeout: nil,
                                storyState: nil,
                                requiresPremiumForMessaging: false,
                                displayAsTopicList: false,
                                tags: []
                            )),
                            editing: false,
                            hasActiveRevealControls: false,
                            selected: false,
                            header: displayMessagesHeader ? ChatListSearchItemHeader(type: .messages(location: nil), theme: listPresentationData.theme, strings: listPresentationData.strings) : nil,
                            enabledContextActions: nil,
                            hiddenOffset: false,
                            interaction: chatListNodeInteraction,
                            ayuMessageFilterPlaceholder: hidden ? "Сообщение скрыто фильтром" : nil
                        )
                    case let .chat(item):
                        return ChatListItem(
                            presentationData: chatListPresentationData,
                            context: component.context,
                            chatListLocation: component.peerId.flatMap { peerId in .savedMessagesChats(peerId: peerId) } ?? .chatList(groupId: .root),
                            filterData: nil,
                            index: item.index,
                            content: .peer(ChatListItemContent.PeerData(
                                messages: item.messages,
                                peer: item.renderedPeer,
                                threadInfo: nil,
                                combinedReadState: item.readCounters,
                                isRemovedFromTotalUnreadCount: false,
                                presence: nil,
                                hasUnseenMentions: false,
                                hasUnseenReactions: false,
                                hasUnseenPollVotes: false,
                                draftState: item.draft.flatMap(ChatListItemContent.DraftState.init(draft:)),
                                mediaDraftContentType: nil,
                                inputActivities: nil,
                                promoInfo: nil,
                                ignoreUnreadBadge: false,
                                displayAsMessage: component.peerId != component.context.account.peerId && !component.showEmptyResults,
                                hasFailedMessages: false,
                                forumTopicData: nil,
                                topForumTopicItems: [],
                                autoremoveTimeout: nil,
                                storyState: nil,
                                requiresPremiumForMessaging: false,
                                displayAsTopicList: false,
                                tags: []
                            )),
                            editing: false,
                            hasActiveRevealControls: false,
                            selected: false,
                            header: nil,
                            enabledContextActions: .custom([.toggleUnread, .delete]),
                            hiddenOffset: false,
                            interaction: chatListNodeInteraction
                        )
                    }
                }
                
                var scrollToItem: ListViewScrollToItem?
                var listTransactionOptions: ListViewDeleteAndInsertOptions = [.Synchronous, .LowLatency, .PreferSynchronousDrawing, .PreferSynchronousResourceLoading]
                if previousContentsState?.contentId != contentsState.contentId && !contentsState.entries.isEmpty {
                    scrollToItem = ListViewScrollToItem(
                        index: 0,
                        position: .top(0.0),
                        animated: false,
                        curve: .Default(duration: nil),
                        directionHint: .Up
                    )
                }
                
                if previousContentsState?.contentId == contentsState.contentId && self.hintAnimateListTransition {
                    listTransactionOptions.insert(.AnimateInsertion)
                }
                self.hintAnimateListTransition = false
                
                if let initialScrollingState = self.pendingScroll {
                    var index = 0
                    for entry in contentsState.entries {
                        if entry.messageId == initialScrollingState.messageId {
                            self.pendingScroll = nil
                            scrollToItem = ListViewScrollToItem(
                                index: index,
                                position: .top(initialScrollingState.entryOffset),
                                animated: false,
                                curve: .Default(duration: nil),
                                directionHint: .Up
                            )
                            break
                        }
                        index += 1
                    }
                }
                
                self.listNode.transaction(
                    deleteIndices: deleteIndices.map { index in
                        return ListViewDeleteItem(index: index, directionHint: nil)
                    },
                    insertIndicesAndItems: indicesAndItems.map { index, item, previousIndex in
                        return ListViewInsertItem(
                            index: index,
                            previousIndex: previousIndex,
                            item: entryToItem(item),
                            directionHint: nil,
                            forceAnimateInsertion: false
                        )
                    },
                    updateIndicesAndItems: updateIndices.map { index, item, previousIndex in
                        return ListViewUpdateItem(
                            index: index,
                            previousIndex: previousIndex,
                            item: entryToItem(item),
                            directionHint: nil
                        )
                    },
                    options: listTransactionOptions,
                    scrollToItem: scrollToItem,
                    updateSizeAndInsets: nil,
                    updateOpaqueState: contentsState.id,
                    completion: { [weak self, id = contentsState.id] displayed in
                        // Replacing snapshots with real messages can leave the
                        // visible range unchanged. ListView skips its callback
                        // in that case. The pagination anchor suppresses repeats.
                        guard let self, let contents = self.contentsState, contents.id == id,
                              case .search = contents.contentId, contents.hasEarlier else { return }
                        self.listNode.displayedItemRangeChanged(displayed, id)
                    }
                )
                
                switch component.contents {
                case .empty:
                    self.backgroundColor = nil
                default:
                    self.backgroundColor = component.presentation.theme.list.plainBackgroundColor
                }
            }
            
            let fadeTransition = ComponentTransition.easeInOut(duration: 0.25)
            if component.showEmptyResults, let appliedContentsState = self.appliedContentsState, appliedContentsState.entries.isEmpty, case let .search(query, _) = component.contents, !query.isEmpty {
                let sideInset: CGFloat = 44.0
                let emptyAnimationHeight = 148.0
                let topInset: CGFloat = component.insets.top
                let bottomInset: CGFloat = max(component.insets.bottom, component.inputHeight)
                let visibleHeight = availableSize.height
                let emptyAnimationSpacing: CGFloat = 8.0
                let emptyTextSpacing: CGFloat = 8.0
                
                let emptyResultsTitleSize = self.emptyResultsTitle.update(
                    transition: .immediate,
                    component: AnyComponent(
                        MultilineTextComponent(
                            text: .plain(NSAttributedString(string: component.presentation.strings.HashtagSearch_NoResults, font: Font.semibold(17.0), textColor: component.presentation.theme.list.itemSecondaryTextColor)),
                            horizontalAlignment: .center
                        )
                    ),
                    environment: {},
                    containerSize: availableSize
                )
                
                let placeholderText: String
                if query.hasPrefix("$") {
                    placeholderText = component.presentation.strings.HashtagSearch_NoResultsQueryCashtagDescription(query).string
                } else {
                    placeholderText = component.presentation.strings.HashtagSearch_NoResultsQueryDescription(query).string
                }
                
                let emptyResultsTextSize = self.emptyResultsText.update(
                    transition: .immediate,
                    component: AnyComponent(
                        MultilineTextComponent(
                            text: .plain(NSAttributedString(string: placeholderText, font: Font.regular(15.0), textColor: component.presentation.theme.list.itemSecondaryTextColor)),
                            horizontalAlignment: .center,
                            maximumNumberOfLines: 0
                        )
                    ),
                    environment: {},
                    containerSize: CGSize(width: availableSize.width - sideInset * 2.0, height: availableSize.height)
                )
                let emptyResultsAnimationSize = self.emptyResultsAnimation.update(
                    transition: .immediate,
                    component: AnyComponent(LottieComponent(
                        content: LottieComponent.AppBundleContent(name: "ChatListNoResults")
                    )),
                    environment: {},
                    containerSize: CGSize(width: emptyAnimationHeight, height: emptyAnimationHeight)
                )
      
                let emptyTotalHeight = emptyAnimationHeight + emptyAnimationSpacing + emptyResultsTitleSize.height + emptyResultsTextSize.height + emptyTextSpacing
                let emptyAnimationY = topInset + floorToScreenPixels((visibleHeight - topInset - bottomInset - emptyTotalHeight) / 2.0)
                
                let emptyResultsAnimationFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((availableSize.width - emptyResultsAnimationSize.width) / 2.0), y: emptyAnimationY), size: emptyResultsAnimationSize)
                
                let emptyResultsTitleFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((availableSize.width - emptyResultsTitleSize.width) / 2.0), y: emptyResultsAnimationFrame.maxY + emptyAnimationSpacing), size: emptyResultsTitleSize)
                
                let emptyResultsTextFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((availableSize.width - emptyResultsTextSize.width) / 2.0), y: emptyResultsTitleFrame.maxY + emptyTextSpacing), size: emptyResultsTextSize)
                
                if let view = self.emptyResultsAnimation.view as? LottieComponent.View {
                    if view.superview == nil {
                        view.alpha = 0.0
                        fadeTransition.setAlpha(view: view, alpha: 1.0)
                        self.addSubview(view)
                        view.playOnce()
                    }
                    view.bounds = CGRect(origin: .zero, size: emptyResultsAnimationFrame.size)
                    transition.setPosition(view: view, position: emptyResultsAnimationFrame.center)
                }
                if let view = self.emptyResultsTitle.view {
                    if view.superview == nil {
                        view.alpha = 0.0
                        fadeTransition.setAlpha(view: view, alpha: 1.0)
                        self.addSubview(view)
                    }
                    view.bounds = CGRect(origin: .zero, size: emptyResultsTitleFrame.size)
                    transition.setPosition(view: view, position: emptyResultsTitleFrame.center)
                }
                if let view = self.emptyResultsText.view {
                    if view.superview == nil {
                        view.alpha = 0.0
                        fadeTransition.setAlpha(view: view, alpha: 1.0)
                        self.addSubview(view)
                    }
                    view.bounds = CGRect(origin: .zero, size: emptyResultsTextFrame.size)
                    transition.setPosition(view: view, position: emptyResultsTextFrame.center)
                }
            } else {
                if let view = self.emptyResultsAnimation.view {
                    fadeTransition.setAlpha(view: view, alpha: 0.0, completion: { _ in
                        view.removeFromSuperview()
                    })
                }
                if let view = self.emptyResultsTitle.view {
                    fadeTransition.setAlpha(view: view, alpha: 0.0, completion: { _ in
                        view.removeFromSuperview()
                    })
                }
                if let view = self.emptyResultsText.view {
                    fadeTransition.setAlpha(view: view, alpha: 0.0, completion: { _ in
                        view.removeFromSuperview()
                    })
                }
            }
            
            return availableSize
        }
    }
    
    public func makeView() -> View {
        return View(frame: CGRect())
    }
    
    public func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize, state: state, environment: environment, transition: transition)
    }
}
