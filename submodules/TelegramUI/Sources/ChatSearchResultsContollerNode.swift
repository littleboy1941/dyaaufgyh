import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramStringFormatting
import MergeLists
import ChatListUI
import AccountContext
import ContextUI
import ChatListSearchItemHeader
import AnimationCache
import ItemListUI
import PresentationDataUtils
import MultiAnimationRenderer

private let ayuChatSearchFilterQueue = Queue(name: "Goldagram.ChatSearchFilter", qos: .userInitiated)

struct AyuChatSearchMatcher {
    let rules: AyuMessageFilterMatcher?
    let hideBlocked: Bool
}

func ayuChatSearchMatcher(context: AccountContext, location: SearchMessagesLocation, chatLocation: ChatLocation) -> Signal<AyuChatSearchMatcher?, NoError> {
    guard case let .peer(peerId, _, _, _, threadId, _, _) = location,
          peerId == chatLocation.ayuFilterPeerId, threadId == chatLocation.threadId else {
        return .single(nil)
    }
    let rules = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.AyuFilters())
    |> distinctUntilChanged
    |> deliverOn(ayuChatSearchFilterQueue)
    |> map { filters -> AyuMessageFilterMatcher? in
        return filters.hasEnabledRules ? AyuMessageFilterMatcher(filters: filters) : nil
    }
    let hideBlocked: Signal<Bool, NoError>
    if peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel {
        hideBlocked = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.Ayu())
        |> map { $0.hideMessagesFromBlockedUsers }
        |> distinctUntilChanged
    } else {
        hideBlocked = .single(false)
    }
    return combineLatest(rules, hideBlocked)
    |> map { rules, hideBlocked -> AyuChatSearchMatcher? in
        guard rules != nil || hideBlocked else { return nil }
        return AyuChatSearchMatcher(rules: rules, hideBlocked: hideBlocked)
    }
}

func ayuChatSearchHiddenIds(context: AccountContext, result: SearchMessagesResult, matcher: AyuChatSearchMatcher?) -> Signal<Set<EngineMessage.Id>, NoError> {
    guard let matcher else { return .single([]) }
    return ayuSearchHiddenMessageIds(context: context, messages: result.messages.map(EngineMessage.init), matcher: matcher.rules, hideBlocked: matcher.hideBlocked)
}

private struct DisplayedChatSearchResult: Equatable {
    let result: SearchMessagesResult
    let cursor: SearchMessagesState
    let showReadStates: Bool
}

private struct ChatSearchPageAnchor {
    let lastServerRow: Int?
    let cursor: SearchMessagesState
}

private enum ChatListSearchEntryStableId: Hashable {
    case messageId(EngineMessage.Id)
    case archived(EngineMessage.Id)
}

private enum ChatListSearchEntry: Comparable, Identifiable {
    case archived(AyuArchiveSearchHit, ChatListPresentationData, () -> Void)
    case message(EngineMessage, EngineRenderedPeer, EnginePeerReadCounters?, ChatListPresentationData, ayuFilterHidden: Bool)
    
    public var stableId: ChatListSearchEntryStableId {
        switch self {
            case let .archived(hit, _, _):
                return .archived(hit.index.id)
            case let .message(message, _, _, _, _):
                return .messageId(message.id)
        }
    }
    
    public static func ==(lhs: ChatListSearchEntry, rhs: ChatListSearchEntry) -> Bool {
        switch lhs {
            case let .archived(hit, presentation, _):
                guard case let .archived(other, otherPresentation, _) = rhs else { return false }
                return hit == other && presentation === otherPresentation
            case let .message(lhsMessage, lhsPeer, lhsCombinedPeerReadState, lhsPresentationData, lhsAyuFilterHidden):
                if case let .message(rhsMessage, rhsPeer, rhsCombinedPeerReadState, rhsPresentationData, rhsAyuFilterHidden) = rhs {
                    if lhsMessage.id != rhsMessage.id {
                        return false
                    }
                    if lhsMessage.stableVersion != rhsMessage.stableVersion {
                        return false
                    }
                    if lhsPeer != rhsPeer {
                        return false
                    }
                    if lhsPresentationData !== rhsPresentationData {
                        return false
                    }
                    if lhsCombinedPeerReadState != rhsCombinedPeerReadState {
                        return false
                    }
                    return lhsAyuFilterHidden == rhsAyuFilterHidden
                } else {
                    return false
                }
        }
    }
    
    var index: EngineMessage.Index {
        switch self {
        case let .message(message, _, _, _, _): return message.index
        case let .archived(hit, _, _): return hit.index
        }
    }

    public static func <(lhs: ChatListSearchEntry, rhs: ChatListSearchEntry) -> Bool {
        return lhs.index > rhs.index
    }
    
    public func item(context: AccountContext, interaction: ChatListNodeInteraction, location: ChatListControllerLocation) -> ListViewItem {
        switch self {
            case let .archived(hit, _, open):
                let presentation = ItemListPresentationData(context.sharedContext.currentPresentationData.with { $0 })
                let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: TimeInterval(hit.index.timestamp)), dateStyle: .short, timeStyle: .short)
                return ItemListDisclosureItem(presentationData: presentation, systemStyle: .glass, title: String(hit.text.prefix(160)), label: "Архив · " + date, labelStyle: .detailText, sectionId: 0, style: .plain, action: open)
            case let .message(message, peer, readState, presentationData, ayuFilterHidden):
                var displayAsMessage = true
                if case .savedMessagesChats = location {
                    displayAsMessage = false
                }
            
                return ChatListItem(
                    presentationData: presentationData,
                    context: context,
                    chatListLocation: location,
                    filterData: nil,
                    index: .chatList(EngineChatList.Item.Index.ChatList(pinningIndex: nil, messageIndex: message.index)),
                    content: .peer(ChatListItemContent.PeerData(
                        messages: [message],
                        peer: peer,
                        threadInfo: nil,
                        combinedReadState: readState,
                        isRemovedFromTotalUnreadCount: false,
                        presence: nil,
                        hasUnseenMentions: false,
                        hasUnseenReactions: false,
                        hasUnseenPollVotes: false,
                        draftState: nil,
                        mediaDraftContentType: nil,
                        inputActivities: nil,
                        promoInfo: nil,
                        ignoreUnreadBadge: true,
                        displayAsMessage: displayAsMessage,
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
                    enabledContextActions: nil,
                    hiddenOffset: false,
                    interaction: interaction,
                    ayuMessageFilterPlaceholder: ayuFilterHidden ? "Сообщение скрыто фильтром" : nil
                )
        }
    }
}

public struct ChatListSearchContainerTransition {
    public let deletions: [ListViewDeleteItem]
    public let insertions: [ListViewInsertItem]
    public let updates: [ListViewUpdateItem]
    
    public init(deletions: [ListViewDeleteItem], insertions: [ListViewInsertItem], updates: [ListViewUpdateItem]) {
        self.deletions = deletions
        self.insertions = insertions
        self.updates = updates
    }
}

private func chatListSearchContainerPreparedTransition(from fromEntries: [ChatListSearchEntry], to toEntries: [ChatListSearchEntry], context: AccountContext, interaction: ChatListNodeInteraction, location: ChatListControllerLocation) -> ChatListSearchContainerTransition {
    let (deleteIndices, indicesAndItems, updateIndices) = mergeListsStableWithUpdates(leftList: fromEntries, rightList: toEntries)
    
    let deletions = deleteIndices.map { ListViewDeleteItem(index: $0, directionHint: nil) }
    let insertions = indicesAndItems.map { ListViewInsertItem(index: $0.0, previousIndex: $0.2, item: $0.1.item(context: context, interaction: interaction, location: location), directionHint: nil) }
    let updates = updateIndices.map { ListViewUpdateItem(index: $0.0, previousIndex: $0.2, item: $0.1.item(context: context, interaction: interaction, location: location), directionHint: nil) }
    
    return ChatListSearchContainerTransition(deletions: deletions, insertions: insertions, updates: updates)
}

class ChatSearchResultsControllerNode: ViewControllerTracingNode, ASScrollViewDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData
    private let animationCache: AnimationCache
    private let animationRenderer: MultiAnimationRenderer
    private let location: SearchMessagesLocation
    private let searchQuery: String
    private var searchResult: SearchMessagesResult
    private var searchState: SearchMessagesState
    private let mappedLocation: ChatListControllerLocation
    
    private let listNode: ListView
    
    private var enqueuedTransitions: [(ChatListSearchContainerTransition, ChatSearchPageAnchor)] = []
    private var validLayout: (ContainerViewLayout, CGFloat)?
    
    var resultsUpdated: ((SearchMessagesState, SearchMessagesResult, SearchMessagesState) -> Void)?
    var resultSelected: ((EngineMessage.Id) -> Void)?
    var archiveSelected: ((EngineMessage.Id) -> Void)?
    
    private let presentationDataPromise: Promise<ChatListPresentationData>
    private let displayedSearchResult: ValuePromise<DisplayedChatSearchResult>
    private let disposable = MetaDisposable()
    
    private var isLoadingMore = false
    private var lastRequestedState: SearchMessagesState?
    private let loadMoreDisposable = MetaDisposable()
    
    private let previousEntries = Atomic<[ChatListSearchEntry]?>(value: nil)
    
    init(context: AccountContext, location: SearchMessagesLocation, chatLocation: ChatLocation, archiveIndex: AyuArchiveSearchIndex?, searchQuery: String, searchResult: SearchMessagesResult, searchState: SearchMessagesState, presentInGlobalOverlay: @escaping (ViewController) -> Void) {
        self.context = context
        self.location = location
        self.searchQuery = searchQuery
        self.searchResult = searchResult
        self.searchState = searchState
        self.displayedSearchResult = ValuePromise(DisplayedChatSearchResult(result: searchResult, cursor: searchState, showReadStates: true))
        
        if case let .peer(peerId, _, _, _, _, _, _) = location, peerId == context.account.peerId {
            self.mappedLocation = .savedMessagesChats(peerId: peerId)
        } else {
            self.mappedLocation = .chatList(groupId: .root)
        }
         
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationData = presentationData
        self.presentationDataPromise = Promise(ChatListPresentationData(theme: self.presentationData.theme, fontSize: self.presentationData.listsFontSize, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameSortOrder: self.presentationData.nameSortOrder, nameDisplayOrder: self.presentationData.nameDisplayOrder, disableAnimations: true))
        
        self.animationCache = context.animationCache
        self.animationRenderer = context.animationRenderer
        
        self.listNode = ListViewImpl()
        self.listNode.verticalScrollIndicatorColor = self.presentationData.theme.list.scrollIndicatorColor
        self.listNode.accessibilityPageScrolledString = { row, count in
            return presentationData.strings.VoiceOver_ScrollStatus(row, count).string
        }
        
        super.init()
        
        self.backgroundColor = self.presentationData.theme.chatList.backgroundColor
        self.isOpaque = false
        self.addSubnode(self.listNode)
        
        let ayuMatcher = ayuChatSearchMatcher(context: context, location: location, chatLocation: chatLocation)
        let filteredResults = combineLatest(self.displayedSearchResult.get(), ayuMatcher)
        |> mapToSignal { displayedSearch, matcher -> Signal<(DisplayedChatSearchResult, Set<EngineMessage.Id>), NoError> in
            return ayuChatSearchHiddenIds(context: context, result: displayedSearch.result, matcher: matcher)
            |> map { (displayedSearch, $0) }
        }
        let archive: Signal<[AyuArchiveSearchHit], NoError>
        if let archiveIndex, case let .peer(peerId, fromId, types, nil, threadId, nil, nil) = location,
           peerId == chatLocation.ayuFilterPeerId, threadId == chatLocation.threadId {
            archive = context.engine.ayuArchiveSearch(peerId: peerId, threadId: threadId, authorId: fromId, query: searchQuery, types: types, legacyIndex: archiveIndex)
        } else {
            archive = .single([])
        }
        let signal = combineLatest(self.presentationDataPromise.get(), filteredResults, archive)
        |> map { [weak self] presentationData, filtered, archive -> ([ChatListSearchEntry], SearchMessagesState) in
            let (displayedSearch, hiddenIds) = filtered
            var entries: [ChatListSearchEntry] = []
            let searchResult = displayedSearch.result
            var ids = Set<EngineMessage.Id>()
            for message in searchResult.messages where ids.insert(message.id).inserted {
                let engineMessage = EngineMessage(message)
                var peer = EngineRenderedPeer(message: engineMessage)
                if let group = message.peers[message.id.peerId] as? TelegramGroup, let migrationReference = group.migrationReference {
                    if let channelPeer = message.peers[migrationReference.peerId] {
                        peer = EngineRenderedPeer(peer: EnginePeer(channelPeer))
                    }
                }
                let readState = displayedSearch.showReadStates ? searchResult.readStates[peer.peerId].map { EnginePeerReadCounters(state: $0, isMuted: false) } : nil
                let hidden = hiddenIds.contains(engineMessage.id)
                entries.append(.message(engineMessage, peer, readState, presentationData, ayuFilterHidden: hidden))
            }
            if !archive.isEmpty {
                for hit in archive where ids.insert(hit.index.id).inserted {
                    entries.append(.archived(hit, presentationData, { [weak self] in
                        // The server page can supersede this row while its
                        // filtered list transition is still being prepared.
                        guard let self, !self.searchResult.messages.contains(where: { $0.id == hit.index.id }),
                              self.previousEntries.with({ entries in
                            entries?.contains(where: { entry in
                                guard case let .archived(current, _, _) = entry else { return false }
                                return current == hit
                            }) == true
                        }) else { return }
                        self.archiveSelected?(hit.index.id)
                    }))
                }
                entries.sort()
            }
            
            return (entries, displayedSearch.cursor)
        }
        
        let interaction = ChatListNodeInteraction(context: context, animationCache: self.animationCache, animationRenderer: self.animationRenderer, activateSearch: {
        }, peerSelected: { _, _, _, _, _ in
        }, disabledPeerSelected: { _, _, _ in
        }, togglePeerSelected: { _, _ in
        }, togglePeersSelection: { _, _ in
        }, additionalCategorySelected: { _ in
        }, messageSelected: { [weak self] peer, _, message, _ in
            if let strongSelf = self {
                if strongSelf.isCurrentResult(message, preview: false) {
                    strongSelf.resultSelected?(message.id)
                }
                strongSelf.listNode.clearHighlightAnimated(true)
            }
        }, groupSelected: { _ in
        }, addContact: { _ in
        }, setPeerIdWithRevealedOptions: { _, _ in
        }, setItemPinned: { _, _ in
        }, setPeerMuted: { _, _ in
        }, setPeerThreadMuted: { _, _, _ in
        }, deletePeer: { _, _ in
        }, deletePeerThread: { _, _ in
        }, setPeerThreadStopped: { _, _, _ in
        }, setPeerThreadPinned: { _, _, _ in
        }, setPeerThreadHidden: { _, _, _ in
        }, updatePeerGrouping: { _, _ in
        }, togglePeerMarkedUnread: { _, _ in
        }, toggleArchivedFolderHiddenByDefault: {
        }, toggleThreadsSelection: { _, _ in
        }, hidePsa: { _ in
        }, activateChatPreview: { [weak self] item, _, node, gesture, _ in
            guard let strongSelf = self, item.ayuMessageFilterPlaceholder == nil else {
                gesture?.cancel()
                return
            }
            switch item.content {
            case let .peer(peerData):
                if let message = peerData.messages.first, strongSelf.isCurrentResult(message, preview: true) {
                    let chatController = strongSelf.context.sharedContext.makeChatController(context: strongSelf.context, chatLocation: .peer(id: peerData.peer.peerId), subject: .message(id: .id(message.id), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false), botStart: nil, mode: .standard(.previewing), params: nil)
                    chatController.canReadHistory.set(false)
                    let contextController = makeContextController(presentationData: strongSelf.presentationData, source: .controller(ContextControllerContentSourceImpl(controller: chatController, sourceNode: node)), items: .single(ContextController.Items(content: .list([]))), gesture: gesture)
                    presentInGlobalOverlay(contextController)
                } else {
                    gesture?.cancel()
                }
            default:
                gesture?.cancel()
            }
        }, present: { _ in
        }, openForumThread: { _, _ in
        }, openStorageManagement: {
        }, openPasswordSetup: {
        }, openPremiumIntro: {
        }, openPremiumGift: { _, _ in
        }, openPremiumManagement: {
        }, openActiveSessions: {
        }, openBirthdaySetup: {
        }, performActiveSessionAction: { _, _ in
        }, performBotConnectionReviewAction: { _, _ in
        }, openChatFolderUpdates: {
        }, hideChatFolderUpdates: {
        }, openStories: { _, _ in
        }, openStarsTopup: { _ in
        }, editPeer: { _ in
        }, openWebApp: { _ in
        }, openPhotoSetup: {
        }, openAdInfo: { _, _ in
        }, openAccountFreezeInfo: {
        }, openUrl: { _ in
        })
        interaction.searchTextHighightState = searchQuery
        
        self.disposable.set((signal
        |> deliverOnMainQueue).startStrict(next: { [weak self] entries, cursor in
            if let strongSelf = self, strongSelf.searchState == cursor {
                let previousEntries = strongSelf.previousEntries.swap(entries)
                
                let lastServerRow = entries.lastIndex(where: { entry in
                    if case .message = entry { return true }
                    return false
                })
                let transition = chatListSearchContainerPreparedTransition(from: previousEntries ?? [], to: entries, context: context, interaction: interaction, location: strongSelf.mappedLocation)
                strongSelf.enqueueTransition(transition, anchor: ChatSearchPageAnchor(lastServerRow: lastServerRow, cursor: cursor))
            }
        }))
        
        self.listNode.displayedItemRangeChanged = { [weak self] displayed, opaque in
            // Older local hits can extend far beyond the last downloaded
            // message. They must not postpone fetching the next server page.
            guard let self, let anchor = opaque as? ChatSearchPageAnchor, let lastServerRow = anchor.lastServerRow,
                  let range = displayed.visibleRange, range.lastIndex >= lastServerRow - 4,
                  !self.searchResult.completed, !self.isLoadingMore,
                  self.searchState == anchor.cursor, self.lastRequestedState != anchor.cursor else { return }
            self.loadMore()
        }
    }
    
    deinit {
        self.disposable.dispose()
        self.loadMoreDisposable.dispose()
    }

    private func isCurrentResult(_ message: EngineMessage, preview: Bool) -> Bool {
        guard self.searchResult.messages.contains(where: { $0.index == message.index && $0.stableVersion == message.stableVersion }) else { return false }
        return self.previousEntries.with { entries in
            entries?.contains(where: { entry in
                guard case let .message(current, _, _, _, hidden) = entry else { return false }
                return current.index == message.index && current.stableVersion == message.stableVersion && (!preview || !hidden)
            }) == true
        }
    }
    
    private func loadMore() {
        let cursor = self.searchState
        self.isLoadingMore = true
        self.lastRequestedState = cursor
        
        self.loadMoreDisposable.set((self.context.engine.messages.searchMessages(location: self.location, query: self.searchQuery, state: cursor)
        |> deliverOnMainQueue).startStrict(next: { [weak self] (updatedResult, updatedState) in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isLoadingMore = false
            strongSelf.searchResult = updatedResult
            strongSelf.searchState = updatedState
            strongSelf.resultsUpdated?(cursor, updatedResult, updatedState)
            strongSelf.displayedSearchResult.set(DisplayedChatSearchResult(result: updatedResult, cursor: updatedState, showReadStates: false))
        }))
    }
    
    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
        self.presentationDataPromise.set(.single(ChatListPresentationData(theme: self.presentationData.theme, fontSize: self.presentationData.listsFontSize, strings: self.presentationData.strings, dateTimeFormat: self.presentationData.dateTimeFormat, nameSortOrder: self.presentationData.nameSortOrder, nameDisplayOrder: self.presentationData.nameDisplayOrder, disableAnimations: true)))

        self.listNode.forEachItemHeaderNode({ itemHeaderNode in
            if let itemHeaderNode = itemHeaderNode as? ChatListSearchItemHeaderNode {
                itemHeaderNode.updateTheme(theme: presentationData.theme)
            }
        })
    }
    
    private func enqueueTransition(_ transition: ChatListSearchContainerTransition, anchor: ChatSearchPageAnchor) {
        self.enqueuedTransitions.append((transition, anchor))
        
        if self.validLayout != nil {
            while !self.enqueuedTransitions.isEmpty {
                self.dequeueTransition()
            }
        }
    }
    
    private func dequeueTransition() {
        if let (transition, anchor) = self.enqueuedTransitions.first {
            self.enqueuedTransitions.remove(at: 0)
            
            var options = ListViewDeleteAndInsertOptions()
            options.insert(.PreferSynchronousDrawing)
            options.insert(.PreferSynchronousResourceLoading)
            
            self.listNode.transaction(deleteIndices: transition.deletions, insertIndicesAndItems: transition.insertions, updateIndicesAndItems: transition.updates, options: options, updateSizeAndInsets: nil, updateOpaqueState: anchor, completion: { [weak self] displayed in
                // A server page can replace local rows at the same indices.
                // Recheck the page boundary even if the visible range is unchanged.
                self?.listNode.displayedItemRangeChanged(displayed, anchor)
            })
        }
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationBarHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        let hadValidLayout = self.validLayout != nil
        self.validLayout = (layout, navigationBarHeight)
        
        let (duration, curve) = listViewAnimationDurationAndCurve(transition: transition)
        
        self.listNode.frame = CGRect(origin: CGPoint(), size: layout.size)
        self.listNode.transaction(deleteIndices: [], insertIndicesAndItems: [], updateIndicesAndItems: [], options: [.Synchronous], scrollToItem: nil, updateSizeAndInsets: ListViewUpdateSizeAndInsets(size: layout.size, insets: UIEdgeInsets(top: navigationBarHeight, left: layout.safeInsets.left, bottom: layout.insets(options: [.input]).bottom, right: layout.safeInsets.right), duration: duration, curve: curve), stationaryItemRange: nil, updateOpaqueState: nil, completion: { _ in })
        
        if !hadValidLayout {
            while !self.enqueuedTransitions.isEmpty {
                self.dequeueTransition()
            }
        }
    }
}

private final class ContextControllerContentSourceImpl: ContextControllerContentSource {
    let controller: ViewController
    weak var sourceNode: ASDisplayNode?
    
    let navigationController: NavigationController? = nil
    
    let passthroughTouches: Bool = true
    
    init(controller: ViewController, sourceNode: ASDisplayNode?) {
        self.controller = controller
        self.sourceNode = sourceNode
    }
    
    func transitionInfo() -> ContextControllerTakeControllerInfo? {
        let sourceNode = self.sourceNode
        return ContextControllerTakeControllerInfo(contentAreaInScreenSpace: CGRect(origin: CGPoint(), size: CGSize(width: 10.0, height: 10.0)), sourceNode: { [weak sourceNode] in
            if let sourceNode = sourceNode {
                return (sourceNode.view, sourceNode.bounds)
            } else {
                return nil
            }
        })
    }
    
    func animatedIn() {
    }
}

