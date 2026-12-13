import Foundation
import TelegramPresentationData
import AccountContext
import ChatPresentationInterfaceState
import SwiftSignalKit
import TelegramCore

extension ChatSearchDomain {
    var isAyuReactionSearch: Bool {
        if case .tag = self { return true }
        return false
    }
}

extension ChatControllerImpl {
    // The local reaction index is separate from the server tag index. Use
    // the regular result list and arrows without opening a server history hole.
    func ayuFilterSavedReaction(_ reaction: MessageReaction.Reaction, toggle: Bool = false) {
        guard self.ayuSavedReactions != nil, self.chatLocation.peerId == self.context.account.peerId, reaction != .stars else { return }
        self.updateChatPresentationInterfaceState(animated: true, interactive: true, { state in
            let clear = toggle && state.search?.domain == .tag(reaction)
            let search = ChatSearchData(query: state.search?.query ?? "", domain: clear ? .everything : .tag(reaction))
            return state.updatedHistoryFilter(nil).updatedSearch(search).updatedDisplayHistoryFilterAsList(!clear || self.alwaysShowSearchResultsAsList)
        })
    }

    // Keep the local subscription independent of the server cursor. Paging in
    // the list or with the arrows must not reload the archive for every page.
    private func updateAyuArchiveSearch(_ search: ChatSearchState?, interfaceState: ChatPresentationInterfaceState) -> Bool {
        let scope: ChatSearchState? = {
            switch interfaceState.subject {
            case nil, .message?: break
            default: return nil
            }
            guard let search, case .standard(.default) = interfaceState.mode,
                  case let .peer(peerId, fromId, types, nil, threadId, nil, nil) = search.location,
                  peerId != self.context.account.peerId, peerId == interfaceState.chatLocation.ayuFilterPeerId,
                  threadId == interfaceState.chatLocation.threadId,
                  !search.query.isEmpty || fromId != nil || types != nil,
                  interfaceState.historyFilter == nil, !interfaceState.isNotAccessible,
                  !interfaceState.copyProtectionEnabled, !interfaceState.myCopyProtectionEnabled else { return nil }
            return ChatSearchState(query: search.query, location: search.location, loadMoreState: nil)
        }()
        guard self.ayuArchiveSearchScope != scope else { return false }
        self.searchResultsController = nil
        self.ayuArchiveSearchScope = scope
        self.ayuArchiveSearchHits = []
        self.ayuArchiveSearchDisposable.set(nil)
        if let scope, case let .peer(peerId, fromId, types, _, threadId, _, _) = scope.location {
            let engine = self.context.engine
            let legacyIndex = self.ayuArchiveSearchIndex
            let request: Signal<ChatSearchState, NoError> = .single(scope)
            self.ayuArchiveSearchDisposable.set((request
            |> delay(0.2, queue: Queue.mainQueue())
            |> mapToSignal { scope in
                engine.ayuArchiveSearch(peerId: peerId, threadId: threadId, authorId: fromId, query: scope.query, types: types, legacyIndex: legacyIndex)
            }
            |> deliverOnMainQueue).startStrict(next: { [weak self] hits in
                guard let self, self.ayuArchiveSearchScope == scope, self.ayuArchiveSearchHits != hits else { return }
                self.ayuArchiveSearchHits = hits
                self.updateChatPresentationInterfaceState(animated: false, interactive: false, { state in
                    guard let data = state.search, data.query == scope.query else { return state }
                    // A local result must stay usable even if the network is offline.
                    let results = data.resultsState?.withUpdatedArchiveHits(hits) ?? .awaitingServer(archiveHits: hits)
                    return state.updatedSearch(data.withUpdatedResultsState(results))
                })
            }))
        }
        return true
    }

    func updateSearch(_ interfaceState: ChatPresentationInterfaceState) -> ChatPresentationInterfaceState? {
        guard let peerId = self.chatLocation.peerId else {
            return nil
        }
        
        let limit: Int32 = 100
        
        var derivedSearchState: ChatSearchState?
        if let search = interfaceState.search {
            func loadMoreStateFromResultsState(_ resultsState: ChatSearchResultsState?) -> SearchMessagesState? {
                // In list mode the last visible server row drives paging.
                // The chat arrows must not issue a second request for it.
                guard !interfaceState.displayHistoryFilterAsList,
                      let resultsState, !resultsState.completed, let currentId = resultsState.currentId else {
                    return nil
                }
                if let index = resultsState.navigationIndex(for: currentId) {
                    if index <= limit / 2 {
                        return resultsState.state
                    }
                }
                return nil
            }
            var threadId: Int64?
            switch self.chatLocation {
            case .peer:
                break
            case let .replyThread(replyThreadMessage):
                threadId = replyThreadMessage.threadId
            case .customChatContents:
                break
            }
            
            var reactions: [MessageReaction.Reaction]?
            if !search.query.isEmpty, let historyFilter = interfaceState.historyFilter {
                reactions = ReactionsMessageAttribute.reactionFromMessageTag(tag: historyFilter.customTag).flatMap {
                    [$0]
                }
            }
            
            switch search.domain {
            case .everything:
                derivedSearchState = ChatSearchState(query: search.query, location: .peer(peerId: peerId, fromId: nil, tags: search.mediaFilter, reactions: reactions, threadId: threadId, minDate: nil, maxDate: nil), loadMoreState: loadMoreStateFromResultsState(search.resultsState))
            case let .tag(reaction):
                derivedSearchState = ChatSearchState(query: search.query, location: .peer(peerId: peerId, fromId: nil, tags: nil, reactions: reactions ?? [reaction], threadId: threadId, minDate: nil, maxDate: nil), loadMoreState: loadMoreStateFromResultsState(search.resultsState))
            case .members:
                derivedSearchState = nil
            case let .member(peer):
                derivedSearchState = ChatSearchState(query: search.query, location: .peer(peerId: peerId, fromId: peer.id, tags: search.mediaFilter, reactions: reactions, threadId: threadId, minDate: nil, maxDate: nil), loadMoreState: loadMoreStateFromResultsState(search.resultsState))
            }
        }
        
        let requestChanged = self.searchState?.location != derivedSearchState?.location || self.searchState?.query != derivedSearchState?.query
        if requestChanged, let request = derivedSearchState {
            // The previous query may still be showing a paginated page. It
            // cannot provide a cursor for a different phrase, topic or author.
            derivedSearchState = ChatSearchState(query: request.query, location: request.location, loadMoreState: nil)
        }
        let archiveScopeChanged = self.updateAyuArchiveSearch(derivedSearchState, interfaceState: interfaceState)
        if derivedSearchState != self.searchState {
            let previousSearchState = self.searchState
            self.searchState = derivedSearchState
            if requestChanged {
                self.searchResultsController = nil
                self.searchResult.set(.single(nil))
                self.searchResultsCount.set(0)
                // A tap on a Saved Messages reaction already fetched a page
                // centred on the selected message. Fetching the newest page
                // as well would replace that selection as soon as it arrives.
                if let search = interfaceState.search, case .tag = search.domain,
                   search.query.isEmpty, search.resultsState?.state != nil,
                   self.presentationInterfaceState.historyFilter?.isActive == true,
                   interfaceState.historyFilter?.isActive == false,
                   self.presentationInterfaceState.chatLocation.peerId == interfaceState.chatLocation.peerId,
                   self.presentationInterfaceState.chatLocation.threadId == interfaceState.chatLocation.threadId {
                    self.searchDisposable?.set(nil)
                    self.searching.set(false)
                    return nil
                }
            }
            if let searchState = derivedSearchState {
                if requestChanged {
                    var queryIsEmpty = false
                    if searchState.query.isEmpty {
                        if case let .peer(_, fromId, tags, reactions, _, _, _) = searchState.location {
                            queryIsEmpty = fromId == nil && tags == nil && (reactions?.isEmpty ?? true)
                        } else {
                            queryIsEmpty = true
                        }
                    }
                    
                    if queryIsEmpty {
                        self.searching.set(false)
                        self.searchDisposable?.set(nil)
                        if let data = interfaceState.search {
                            return interfaceState.updatedSearch(data.withUpdatedResultsState(nil))
                        }
                    } else {
                        self.searching.set(true)
                        let searchDisposable: MetaDisposable
                        if let current = self.searchDisposable {
                            searchDisposable = current
                        } else {
                            searchDisposable = MetaDisposable()
                            self.searchDisposable = searchDisposable
                        }

                        let search: Signal<(SearchMessagesResult, SearchMessagesState), NoError>
                        if let local = self.ayuSavedReactions, peerId == self.context.account.peerId,
                           case let .tag(reaction)? = interfaceState.search?.domain {
                            // An empty local tag can emit synchronously. Finish
                            // installing this query before applying its page.
                            search = self.context.engine.ayuObserveSavedReaction(local, reaction: reaction, threadId: self.chatLocation.threadId, query: searchState.query)
                            |> delay(0.0, queue: Queue.mainQueue())
                        } else {
                            search = self.context.engine.messages.searchMessages(location: searchState.location, query: searchState.query, state: nil, limit: limit)
                            |> delay(0.2, queue: Queue.mainQueue())
                        }
                        var initialPage = true
                        searchDisposable.set((search
                        |> deliverOnMainQueue).startStrict(next: { [weak self] results, updatedState in
                            guard let strongSelf = self, strongSelf.searchState?.query == searchState.query,
                                  strongSelf.searchState?.location == searchState.location else {
                                return
                            }
                            strongSelf.searching.set(false)
                            let shouldNavigate = initialPage
                            if !initialPage {
                                strongSelf.searchResultsController = nil
                            }
                            initialPage = false
                            var navigateIndex: EngineMessage.Index?
                            strongSelf.updateChatPresentationInterfaceState(animated: true, interactive: true, { current in
                                if let data = current.search {
                                    let page = ChatSearchResultsState(result: results, state: updatedState, selectedId: data.resultsState?.currentId, archiveHits: strongSelf.ayuArchiveSearchHits)
                                    navigateIndex = page.currentIndex
                                    return current.updatedSearch(data.withUpdatedResultsState(page))
                                } else {
                                    return current
                                }
                            })
                            // Promise.set can run the list's load-more callback
                            // synchronously. Commit its cursor before its rows.
                            strongSelf.searchResultsCount.set(results.totalCount)
                            strongSelf.searchResult.set(.single((results, updatedState, searchState.location)))
                            if shouldNavigate, let navigateIndex = navigateIndex {
                                switch strongSelf.chatLocation {
                                case .peer, .replyThread, .customChatContents:
                                    strongSelf.navigateToMessage(from: nil, to: .index(navigateIndex), forceInCurrentChat: true)
                                }
                            }
                            strongSelf.updateItemNodesSearchTextHighlightStates()
                        }, completed: { [weak self] in
                            if let strongSelf = self, strongSelf.searchState == searchState {
                                strongSelf.searching.set(false)
                            }
                        }))
                    }
                } else if previousSearchState?.loadMoreState != searchState.loadMoreState {
                    if let loadMoreState = searchState.loadMoreState {
                        self.searching.set(true)
                        let searchDisposable: MetaDisposable
                        if let current = self.searchDisposable {
                            searchDisposable = current
                        } else {
                            searchDisposable = MetaDisposable()
                            self.searchDisposable = searchDisposable
                        }
                        searchDisposable.set((self.context.engine.messages.searchMessages(location: searchState.location, query: searchState.query, state: loadMoreState, limit: limit)
                        |> delay(0.2, queue: Queue.mainQueue())
                        |> deliverOnMainQueue).startStrict(next: { [weak self] results, updatedState in
                            guard let strongSelf = self, strongSelf.searchState?.query == searchState.query,
                                  strongSelf.searchState?.location == searchState.location,
                                  strongSelf.presentationInterfaceState.search?.resultsState?.state == loadMoreState else {
                                return
                            }
                            strongSelf.updateChatPresentationInterfaceState(animated: true, interactive: true, { current in
                                if let data = current.search, let previousResultsState = data.resultsState {
                                    let page = ChatSearchResultsState(result: results, state: updatedState, selectedId: previousResultsState.currentId, archiveHits: strongSelf.ayuArchiveSearchHits)
                                    return current.updatedSearch(data.withUpdatedResultsState(page))
                                } else {
                                    return current
                                }
                            })
                            strongSelf.searchResultsCount.set(results.totalCount)
                            strongSelf.searchResult.set(.single((results, updatedState, searchState.location)))
                            strongSelf.searchResultsController = nil
                            strongSelf.updateItemNodesSearchTextHighlightStates()
                        }, completed: { [weak self] in
                            if let strongSelf = self, strongSelf.searchState == searchState {
                                strongSelf.searching.set(false)
                            }
                        }))
                    } else {
                        self.searching.set(false)
                        self.searchDisposable?.set(nil)
                    }
                }
            } else {
                self.searching.set(false)
                self.searchResultsCount.set(0)
                self.searchDisposable?.set(nil)
                
                if let data = interfaceState.search {
                    return interfaceState.updatedSearch(data.withUpdatedResultsState(nil))
                }
            }
        }
        self.updateItemNodesSearchTextHighlightStates()
        if requestChanged, let search = interfaceState.search,
           search.resultsState != nil || interfaceState.displayHistoryFilterAsList {
            // Keep the list open while replacing its contents. A previous
            // cursor is stale even if the new topic disallows archive access.
            let pending: ChatSearchResultsState? = interfaceState.displayHistoryFilterAsList ? .awaitingServer() : nil
            return interfaceState.updatedSearch(search.withUpdatedResultsState(pending))
        }
        if archiveScopeChanged, let search = interfaceState.search, let results = search.resultsState, !results.archiveHits.isEmpty {
            return interfaceState.updatedSearch(search.withUpdatedResultsState(results.withUpdatedArchiveHits([])))
        }
        return nil
    }
}
