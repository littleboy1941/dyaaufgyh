import Foundation
import ComponentFlow
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import CoreListComponentHost
import NewsFeedSupport
import NewsFeedComponents

struct NewsAddedChannelFilterStrings {
    private let isRussian: Bool

    init(_ strings: PresentationStrings) {
        self.isRussian = strings.baseLanguageCode == "ru"
    }

    var title: String { self.isRussian ? "Фильтр по каналу" : "Filter by Channel" }
    var allChannels: String { self.isRussian ? "Все каналы" : "All Channels" }
    var noChannels: String { self.isRussian ? "Каналы появятся после загрузки публикаций." : "Channels appear after their posts load." }
    var noPosts: String { self.isRussian ? "Среди загруженных публикаций нет записей этого канала." : "There are no posts from this channel in the loaded feed." }
    var noCategoryPosts: String { self.isRussian ? "В загруженной части ленты нет публикаций этой категории." : "There are no posts in this category in the loaded feed." }
    var newCategory: String { self.isRussian ? "Новая категория" : "New Category" }
    var categoryName: String { self.isRussian ? "Название категории" : "Category Name" }
    var createCategory: String { self.isRussian ? "Создать категорию" : "Create Category" }
    var editCategory: String { self.isRussian ? "Изменить выбранную категорию" : "Edit Selected Category" }
    var deleteCategory: String { self.isRussian ? "Удалить категорию" : "Delete Category" }
    var deletePrompt: String { self.isRussian ? "Подписки и публикации сохранятся." : "Channels and posts will be kept." }
    var categoryConflict: String { self.isRussian ? "Категория изменилась. Откройте редактор заново." : "The category changed. Please reopen the editor." }
    var unavailableChannel: String { self.isRussian ? "Недоступный канал" : "Unavailable Channel" }
    var categoryChannels: String { self.isRussian ? "Каналы категории и загруженной ленты" : "Channels in the Category and Loaded Feed" }
    var loading: String { self.isRussian ? "Загрузка…" : "Loading…" }
    var newerPosts: String { self.isRussian ? "Более новые публикации" : "Newer Posts" }
    var olderPosts: String { self.isRussian ? "Более ранние публикации" : "Older Posts" }
    var loadNewer: String { self.isRussian ? "Загрузить новые" : "Load Newer Posts" }
    var loadOlder: String { self.isRussian ? "Загрузить более ранние" : "Load Older Posts" }

    func selected(_ title: String) -> String {
        return self.isRussian ? "\(title) (выбрано)" : "\(title) (selected)"
    }
}

/// The Added feed's state and resolved messages, and the rows they make.
final class NewsAddedFeedBinding {
    struct Channel: Equatable {
        let id: EnginePeer.Id
        let title: String
        var categoryIds: Set<Int64>? = nil

        func contains(_ peerId: EnginePeer.Id) -> Bool {
            return self.categoryIds?.contains(peerId.toInt64()) ?? (peerId == self.id)
        }
    }

    struct Rows {
        var items: [CoreListComponentItem]
        /// Item index → the post's position, for read tracking and the pill.
        var positions: [Int: EngineFeedPosition]
        /// Item index of the oldest unread post.
        var firstUnreadItemIndex: Int?
        /// The first load is under way and there are no rows: the list's skeleton stands in.
        var isLoading: Bool = false
        /// A post or a "Post hidden" panel is among the rows (a panel has no read position).
        var hasPostRows: Bool = false
    }

    /// Going to the top while the newest posts are not loaded: the list shows a skeleton until the newest page
    /// replaces the window, or until the server refuses it and the posts the feed had come back.
    enum Jump: Equatable {
        case loading
        /// The newest page replaced the window (with its own messages).
        case newest
        /// The server refused the page; the window is unchanged.
        case localTop
    }

    let feed: AddedFeedContext
    /// Added's sponsored posts (`feed.getSponsoredMessages` without `for_you`), placed among the posts.
    private let ads: NewsFeedAdsModel
    /// The ads the last rows showed, by row identity (`NewsAdIdentity`).
    var shownAds: [NewsAdIdentity: NewsFeedAd] {
        return self.ads.placedAds
    }
    private(set) var state: AddedFeedContext.State?
    var channelFilter: Channel?
    private var messages: [EngineMessage.Id: EngineMessage] = [:]
    /// The loaded messages are the window's own (`newsWindowIsResolved`): a window first arrives with the previous one's.
    private var isWindowResolved = false
    /// The last rows handed out were the skeleton: a window whose messages are still loading keeps what the list shows.
    private var lastRowsWereLoading = false
    /// The read mark when the current window opened: the list opens there, and it stays put while reading.
    private var readMarkPosition: EngineFeedPosition?
    private var appliedGeneration = -1
    private var isReloading = false
    private var reloadGeneration = 0
    /// The jump in progress, until the list has shown its outcome (`endJump`).
    private(set) var jump: Jump?
    private let jumpGeneration = NewsGeneration()
    private var stateDisposable: Disposable?
    /// A pull to refresh in flight: the window's top when it began, and its request.
    private var pullRefresh: (top: EngineFeedPosition, request: NewsAddedPullRequest)?
    /// Posts a pull brought, kept out of the rows until the drop lands (spec §1.5).
    private var heldBack = Set<AnyHashable>()
    /// The last reveal: its posts and time, until `NewsFreshBlock.lifetime` later.
    private var freshReveal: (keys: Set<AnyHashable>, time: Double)?
    var onPullRefreshEnded: ((NewsRefreshOutcome) -> Void)?

    /// What the list starts with is known: the stored window is read and, when it has posts, so are their messages. Its
    /// posts, or the skeleton when nothing is stored.
    var hasDecidedFirstContent: Bool {
        guard let state = self.state, state.didLoadSnapshot else {
            return false
        }
        return state.entries.isEmpty || self.isWindowResolved
    }

    /// `windowReplaced` is true when the window was replaced wholesale and the list must be repositioned.
    var updated: ((_ windowReplaced: Bool) -> Void)?

    var canRestoreScrollPosition: Bool {
        guard let state = self.state, state.didLoadSnapshot else {
            return false
        }
        return !self.isReloading && !state.isLoadingInitial && self.isWindowResolved
    }

    var availableChannels: [Channel] {
        guard let state = self.state else {
            return []
        }
        var seen = Set<EnginePeer.Id>()
        return state.entries.compactMap { entry -> Channel? in
            guard !seen.contains(entry.peerId),
                  let peer = entry.messageIds.lazy.compactMap({ self.messages[$0]?.enginePeers[entry.peerId] }).first,
                  case let .channel(channel) = peer, case .broadcast = channel.info else {
                return nil
            }
            seen.insert(entry.peerId)
            return Channel(id: entry.peerId, title: channel.title)
        }.sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    init(context: AccountContext) {
        // Held until News is first shown (`releaseRequests()`): loading News sends nothing.
        self.feed = context.engine.feed.addedFeedContext(filterId: 0, requestsHeld: true)
        self.ads = NewsFeedAdsModel(engine: context.engine, feed: .added)
        let engine = context.engine
        let state = self.feed.state
        let ids = state
        |> map { state -> [EngineMessage.Id] in
            return state.entries.flatMap(\.messageIds)
        }
        self.stateDisposable = (combineLatest(state, newsFeedMessages(engine: engine, ids: ids))
        |> deliverOnMainQueue).start(next: { [weak self] state, loaded in
            guard let self else {
                return
            }
            self.state = state
            self.messages = loaded.messages
            self.isWindowResolved = newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids)
            if var pull = self.pullRefresh {
                let ended = pull.request.observe(isLoadingNewer: state.isLoadingNewer, isLoadingInitial: state.isLoadingInitial)
                self.pullRefresh = pull
                if ended && newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids) {
                    self.pullRefresh = nil
                    let fresh = newsAddedFreshPostKeys(entries: state.entries, above: pull.top)
                    self.heldBack = Set(fresh)
                    self.onPullRefreshEnded?(fresh.isEmpty ? .nothing : .posts(fresh.count))
                }
            }
            // A replaced window is applied (and the list repositioned) once its own messages have loaded.
            let windowReplaced = state.windowGeneration != self.appliedGeneration && newsWindowIsResolved(entries: state.entries, loadedIds: loaded.ids)
            if windowReplaced {
                self.appliedGeneration = state.windowGeneration
                self.readMarkPosition = state.windowReadMarkPosition
            }
            if self.jump == .loading, windowReplaced, state.windowAnchor == .top {
                self.jump = .newest
            }
            // A reload ends once its page has replaced the window (with its own messages) or has failed.
            if self.isReloading && !state.isLoadingInitial && (windowReplaced || state.hasError) {
                self.isReloading = false
            }
            self.updated?(windowReplaced)
        })
        // Added's passes keep the visible content (live posts), so an ad arriving in a slot on screen moves nothing
        // above it.
        self.ads.updated = { [weak self] in
            self?.updated?(false)
        }
    }

    deinit {
        self.stateDisposable?.dispose()
    }

    /// News is shown for the first time: the feed's held requests go out.
    func releaseRequests() {
        self.feed.releaseRequests()
        self.ads.releaseRequests()
    }

    /// A sponsored post reported (or hidden by the report's answer): it leaves the feed for the screen's lifetime.
    func removeAd(opaqueId: Data) {
        guard self.ads.remove(opaqueId: opaqueId) else {
            return
        }
        self.updated?(false)
    }

    /// A sponsored post was seen (half on screen while Added is shown and read): it keeps its post from now on.
    func markAdShown(opaqueId: Data) {
        self.ads.markShown(opaqueId: opaqueId)
    }

    /// Reload Feed: the skeleton stands in until the first page replaces the window; the list then opens where Added
    /// always opens, at the read mark (spec §11.1).
    func reloadFeed() {
        guard self.state != nil else {
            return
        }
        // The reload's skeleton takes over from a jump's.
        self.jump = nil
        let _ = self.jumpGeneration.begin()
        self.isReloading = true
        self.reloadGeneration += 1
        let generation = self.reloadGeneration
        self.feed.reload()
        // The reload shows the feed anew: its ads are asked for again, and none keeps a post.
        self.ads.clearShown()
        self.ads.refresh()
        self.updated?(false)
        // Offline the request waits for the connection instead of failing: give the rows back meanwhile.
        Queue.mainQueue().after(NewsReloadTracker.timeout, { [weak self] in
            guard let self, self.isReloading, self.reloadGeneration == generation else {
                return
            }
            self.isReloading = false
            self.updated?(false)
        })
    }

    /// Starts a jump to the newest posts when newer posts exist above the window; false when there are none, or while
    /// a jump or a reload runs. Offline the request waits for the connection; only the server's refusal ends it early.
    func beginJump() -> Bool {
        guard self.jump == nil, !self.isReloading, let state = self.state, state.hasNewer, !state.isLoadingInitial else {
            return false
        }
        self.jump = .loading
        // The jump replaces the rows: its ads are asked for again, and none keeps a post.
        self.ads.clearShown()
        self.ads.refresh()
        let generation = self.jumpGeneration.begin()
        self.feed.jumpToNewest(completion: { [weak self] success in
            guard let self, !success, self.jumpGeneration.isCurrent(generation), self.jump == .loading else {
                return
            }
            self.jump = .localTop
            self.updated?(false)
        })
        self.updated?(false)
        return true
    }

    /// The list has shown the jump's outcome.
    func endJump() {
        if self.jump != .loading {
            self.jump = nil
        }
    }

    func beginPullRefresh() {
        guard let state = self.state, let top = state.entries.first?.position else {
            self.onPullRefreshEnded?(.nothing)
            return
        }
        self.pullRefresh = (top, NewsAddedPullRequest(isLoadingNewer: state.isLoadingNewer, isLoadingInitial: state.isLoadingInitial))
        self.feed.loadNewer(force: true)
        self.ads.refresh()
    }

    /// The refresh's result may be shown: the held-back posts become rows, marked fresh. A later reveal replaces these
    /// marks.
    func revealPullRefresh(now: Double) {
        guard !self.heldBack.isEmpty else {
            return
        }
        self.freshReveal = (self.heldBack, now)
        self.heldBack = []
        Queue.mainQueue().after(NewsFreshBlock.lifetime, { [weak self] in
            guard let self, self.freshReveal?.time == now else {
                return
            }
            self.freshReveal = nil
            self.updated?(false)
        })
    }

    func rows(environment: NewsFeedItemEnvironment, clearChannelFilter: @escaping () -> Void) -> Rows {
        let rows = self.makeRows(environment: environment, clearChannelFilter: clearChannelFilter)
        self.lastRowsWereLoading = rows.isLoading
        return rows
    }

    private func makeRows(environment: NewsFeedItemEnvironment, clearChannelFilter: @escaping () -> Void) -> Rows {
        let presentationData = environment.presentationData
        let theme = presentationData.theme
        // Nothing at all, not even the skeleton, until the stored window is read: stored posts appear without an
        // animation (the skeleton's fade and the rows' cascade are for a load from the network).
        guard let state = self.state, state.didLoadSnapshot else {
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil)
        }
        if self.isReloading {
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
        }
        if self.jump == .loading {
            // The list the jump slides in shows its skeleton.
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
        }
        let entries = newsResolvedEntries(state.entries, availableMessageIds: Set(self.messages.keys)).filter { !self.heldBack.contains(newsPostIdentity($0)) }
        if entries.isEmpty, !state.entries.isEmpty, !self.isWindowResolved {
            // The window's messages are still loading: the list keeps what it shows. Blank before the stored window,
            // whose posts then appear still; the skeleton during a load from the network, which they then cascade out
            // of. Falling through would show the skeleton (the first load is still under way) over stored posts.
            return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: self.lastRowsWereLoading)
        }
        if let channel = self.channelFilter {
            if entries.isEmpty && state.isLoadingInitial {
                return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
            }
            return self.filteredRows(entries: entries, channel: channel, state: state, environment: environment, clear: clearChannelFilter)
        }
        if entries.isEmpty {
            if state.isLoadingInitial {
                return Rows(items: [], positions: [:], firstUnreadItemIndex: nil, isLoading: true)
            }
            if state.hasError {
                return Rows(items: [newsStatusItem(theme: theme, text: presentationData.strings.News_Error_Text, actionTitle: presentationData.strings.News_Error_Retry, action: { [weak self] in
                    self?.feed.reload()
                })], positions: [:], firstUnreadItemIndex: nil)
            }
            return Rows(items: [newsStatusItem(theme: theme, text: presentationData.strings.News_Empty_Added, actionTitle: nil, action: nil)], positions: [:], firstUnreadItemIndex: nil)
        }

        let firstUnreadEntryIndex = newsAddedFirstUnreadIndex(entries: entries, readMarkPosition: self.readMarkPosition)
        var items: [CoreListComponentItem] = []
        var positions: [Int: EngineFeedPosition] = [:]
        var firstUnreadItemIndex: Int?
        // CoreList rejects a repeated identity with a precondition failure; never hand it one.
        var usedIdentities = Set<AnyHashable>()
        let freshKeys = self.freshReveal?.keys ?? []
        let segments = newsFreshSegments(isFresh: entries.map { freshKeys.contains(newsPostIdentity($0)) }, revealTime: self.freshReveal?.time ?? 0.0)
        // The sponsored posts after their posts (`NewsFeedAdsModel`); they take no read position.
        let adsAfterPost = self.ads.ads(posts: entries.map { newsPostIdentity($0) }, debugFixture: {
            #if DEBUG
            if let source = entries.lazy.flatMap({ $0.messageIds }).compactMap({ self.messages[$0] }).first(where: { message in message.media.contains(where: { $0 is TelegramMediaImage }) }) {
                return newsDebugAd(source: source)
            }
            #endif
            return nil
        })
        for (entryIndex, entry) in entries.enumerated() {
            if let item = newsPostItem(entry: entry, messages: self.messages, environment: environment, fresh: segments[entryIndex]), usedIdentities.insert(item.identity).inserted {
                if entryIndex == firstUnreadEntryIndex {
                    firstUnreadItemIndex = items.count
                }
                positions[items.count] = entry.position
                items.append(item)
                if let ad = adsAfterPost[newsPostIdentity(entry)], let adItem = newsAdItem(ad: ad, environment: environment), usedIdentities.insert(adItem.identity).inserted {
                    items.append(adItem)
                }
            }
        }
        return Rows(items: items, positions: positions, firstUnreadItemIndex: firstUnreadItemIndex, hasPostRows: !items.isEmpty)
    }

    private func filteredRows(entries: [EngineFeedEntry], channel: Channel, state: AddedFeedContext.State, environment: NewsFeedItemEnvironment, clear: @escaping () -> Void) -> Rows {
        let presentation = environment.presentationData
        let theme = presentation.theme
        var identities = Set<AnyHashable>()
        let posts = entries.filter { channel.contains($0.peerId) }.compactMap { entry -> CoreListComponentItem? in
            guard let item = newsPostItem(entry: entry, messages: self.messages, environment: environment), identities.insert(item.identity).inserted else {
                return nil
            }
            return item
        }
        let text = NewsAddedChannelFilterStrings(presentation.strings)
        var items = [newsStatusItem(theme: theme, text: channel.title, actionTitle: text.allChannels, action: clear, identity: "ayu-added-channel")]
        if state.hasNewer {
            items.append(newsStatusItem(theme: theme, text: state.isLoadingNewer ? text.loading : text.newerPosts, actionTitle: state.isLoadingNewer ? nil : text.loadNewer, action: { [weak self] in
                self?.feed.loadNewer()
            }, identity: "ayu-added-channel-newer"))
        }
        if posts.isEmpty && state.hasError {
            items.append(newsStatusItem(theme: theme, text: presentation.strings.News_Error_Text, actionTitle: presentation.strings.News_Error_Retry, action: { [weak self] in
                self?.feed.reload()
            }, identity: "ayu-added-channel-error"))
        } else if posts.isEmpty {
            let empty = channel.categoryIds == nil ? text.noPosts : text.noCategoryPosts
            items.append(newsStatusItem(theme: theme, text: empty, actionTitle: nil, action: nil, identity: "ayu-added-channel-empty"))
        } else {
            items.append(contentsOf: posts)
        }
        if state.hasOlder && !state.entries.isEmpty {
            items.append(newsStatusItem(theme: theme, text: state.isLoadingOlder ? text.loading : text.olderPosts, actionTitle: state.isLoadingOlder ? nil : text.loadOlder, action: { [weak self] in
                self?.feed.loadOlder()
            }, identity: "ayu-added-channel-older"))
        }
        return Rows(items: items, positions: [:], firstUnreadItemIndex: nil, hasPostRows: !posts.isEmpty)
    }
}
