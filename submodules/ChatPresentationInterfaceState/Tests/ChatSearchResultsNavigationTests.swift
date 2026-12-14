import XCTest
import TelegramCore
import ChatPresentationInterfaceState

/// In-chat search keeps its results oldest first; "Show as List" and the "n of N" counter count from the newest.
/// Picking the nth row of the list makes that result the current one, so the counter reads "n of N" and the arrows go
/// on to its neighbours.
final class ChatSearchResultsNavigationTests: XCTestCase {
    private let peerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(1))

    private func index(_ id: Int32) -> EngineMessage.Index {
        return EngineMessage.Index(id: EngineMessage.Id(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: id), timestamp: 1000 + id)
    }

    // Results 10…50, oldest first, as the chat stores them.
    private lazy var messageIndices: [EngineMessage.Index] = [10, 20, 30, 40, 50].map { self.index($0) }

    func testTheNewestResultIsFirst() {
        XCTAssertEqual(chatSearchResultsPosition(messageIndices: self.messageIndices, currentId: self.index(50).id), 1)
        XCTAssertEqual(chatSearchResultsPosition(messageIndices: self.messageIndices, currentId: self.index(10).id), 5)
    }

    func testNoCurrentResultHasNoPosition() {
        XCTAssertNil(chatSearchResultsPosition(messageIndices: self.messageIndices, currentId: nil))
        XCTAssertNil(chatSearchResultsPosition(messageIndices: self.messageIndices, currentId: self.index(35).id))
    }

    // The list shows the results newest first: its third row is message 30, which the counter shows as "3 of 5".
    func testPickingTheNthListRowMakesItTheNthResult() {
        let listRows = self.messageIndices.reversed().map { $0.id }
        for (row, messageId) in listRows.enumerated() {
            let currentId = chatSearchResultsCurrentId(selecting: messageId, in: self.messageIndices)
            XCTAssertEqual(currentId, messageId)
            XCTAssertEqual(chatSearchResultsPosition(messageIndices: self.messageIndices, currentId: currentId), row + 1)
        }
    }

    // A message that is not one of the loaded results leaves the current result as it is.
    func testPickingAMessageOutsideTheResultsSelectsNothing() {
        XCTAssertNil(chatSearchResultsCurrentId(selecting: self.index(35).id, in: self.messageIndices))
    }

    func testArchiveCanArriveBeforeTheServerWithoutCreatingCursorOrArrowTarget() {
        let hit = AyuArchiveSearchHit(index: self.index(35), text: "local")
        let pending = ChatSearchResultsState.awaitingServer(archiveHits: [hit, hit])
        XCTAssertEqual(pending.archiveHits, [hit])
        XCTAssertTrue(pending.messageIndices.isEmpty)
        XCTAssertNil(pending.currentId)
        XCTAssertNil(pending.state)
        XCTAssertFalse(pending.completed)
        XCTAssertEqual(pending.totalCount, 0)
        XCTAssertNil(chatSearchResultsCurrentId(selecting: hit.index.id, in: pending.messageIndices))
        XCTAssertEqual(pending.withUpdatedArchiveHits([]), .awaitingServer())
    }

    func testLoadedMessagesWinOverLocalDuplicatesWithoutShiftingArrows() {
        let archived = AyuArchiveSearchHit(index: self.index(35), text: "local")
        let duplicate = AyuArchiveSearchHit(index: self.index(30), text: "duplicate")
        let results = ChatSearchResultsState(
            messageIndices: self.messageIndices, currentId: self.index(50).id, state: nil,
            totalCount: 5, completed: true, archiveHits: [archived, duplicate, archived]
        )
        XCTAssertEqual(results.archiveHits, [archived])
        let selected = results.withUpdatedCurrentId(self.index(30).id)
        XCTAssertEqual(selected.archiveHits, [archived])
        XCTAssertEqual(chatSearchResultsPosition(messageIndices: selected.messageIndices, currentId: selected.currentId), 3)
        XCTAssertEqual(selected.withUpdatedArchiveHits([]).messageIndices, self.messageIndices)
    }

    func testSwitchingMediaTypeDropsPreviousArchiveHits() {
        let archived = AyuArchiveSearchHit(index: self.index(35), text: "photo")
        let search = ChatSearchData(query: "photo", resultsState: .awaitingServer(archiveHits: [archived]), mediaFilter: .photoOrVideo)
        let changed = search.withUpdatedMediaFilter(.file)
        XCTAssertEqual(changed.query, search.query)
        XCTAssertEqual(changed.mediaFilter, .file)
        XCTAssertNil(changed.resultsState)
        XCTAssertEqual(search.withUpdatedMediaFilter(.photoOrVideo), search)
    }

    func testMediaOnlyQueriesKeepSingleTypeAndResetBothSourcesWhenItChanges() {
        let filters: [EngineMessage.Tags?] = [
            nil, .photoOrVideo, .photo, .video, .gif, .file, .webPage, .music,
            .voiceOrInstantVideo, .voice, .roundVideo
        ]
        let results = ChatSearchResultsState(
            messageIndices: self.messageIndices, currentId: self.index(30).id, state: nil,
            totalCount: 5, completed: true, archiveHits: [AyuArchiveSearchHit(index: self.index(35), text: "local")]
        )
        for source in filters {
            let search = ChatSearchData(resultsState: results, mediaFilter: source)
            for target in filters {
                let updated = search.withUpdatedMediaFilter(target)
                XCTAssertEqual(updated.resultsState, source == target ? results : nil)
                XCTAssertTrue(updated.query.isEmpty)
                XCTAssertEqual(updated.mediaFilter, target)
                XCTAssertEqual(updated.withUpdatedQuery("name").mediaFilter, target)
                XCTAssertEqual(updated.withUpdatedDomain(.members).mediaFilter, target)
            }
        }
    }

    func testSwitchingQueryOrDomainInvalidatesBothSources() {
        let archived = AyuArchiveSearchHit(index: self.index(35), text: "local")
        let results = ChatSearchResultsState(
            messageIndices: self.messageIndices, currentId: self.index(50).id, state: nil,
            totalCount: 5, completed: true, archiveHits: [archived]
        )
        let search = ChatSearchData(query: "local", resultsState: results, mediaFilter: .file)
        XCTAssertEqual(search.withUpdatedQuery("local"), search)
        XCTAssertEqual(search.withUpdatedDomain(.everything), search)
        XCTAssertEqual(search.withUpdatedDomainSuggestionContext(.members("a")).resultsState, results)
        XCTAssertNil(search.withUpdatedQuery("other").resultsState)
        XCTAssertNil(search.withUpdatedDomain(.members).resultsState)
        XCTAssertEqual(search.withUpdatedDomain(.members).mediaFilter, .file)
    }

    func testModalSelectionResolvesAgainstLatestServerPage() {
        let archived = AyuArchiveSearchHit(index: self.index(35), text: "local")
        let original = ChatSearchResultsState(
            messageIndices: Array(self.messageIndices.suffix(2)), currentId: self.index(50).id,
            state: nil, totalCount: 5, completed: false, archiveHits: [archived]
        )
        let expanded = ChatSearchResultsState(
            messageIndices: self.messageIndices, currentId: original.currentId, state: nil,
            totalCount: 5, completed: true, archiveHits: original.archiveHits
        )
        XCTAssertEqual(original.navigationIndex(for: self.index(40).id), 0)
        XCTAssertEqual(expanded.navigationIndex(for: self.index(40).id), 3)
        XCTAssertNil(expanded.navigationIndex(for: archived.index.id))
        XCTAssertNil(expanded.navigationIndex(for: self.index(60).id))
    }

    func testMergedSearchPreservesPeerAndNamespaceForEqualMessageNumbers() {
        let current = self.index(30)
        let previousPeer = EnginePeer.Id(namespace: Namespaces.Peer.CloudGroup, id: EnginePeer.Id.Id._internalFromInt64Value(1))
        let migrated = EngineMessage.Index(id: EngineMessage.Id(peerId: previousPeer, namespace: Namespaces.Message.Cloud, id: 30), timestamp: 1000)
        let otherNamespace = EngineMessage.Index(id: EngineMessage.Id(peerId: self.peerId, namespace: Namespaces.Message.Local, id: 30), timestamp: 1020)
        let archived = AyuArchiveSearchHit(index: self.index(35), text: "local")
        let results = ChatSearchResultsState(
            messageIndices: [migrated, otherNamespace, current, current], currentId: current.id,
            state: nil, totalCount: 4, completed: true,
            archiveHits: [AyuArchiveSearchHit(index: migrated, text: "duplicate"), archived, archived]
        )
        XCTAssertEqual(results.messageIndices, [migrated, otherNamespace, current])
        XCTAssertEqual(results.totalCount, 3)
        XCTAssertEqual(results.currentIndex, current)
        XCTAssertEqual(results.archiveHits, [archived])
        XCTAssertEqual(results.withUpdatedCurrentId(migrated.id).currentIndex, migrated)
        XCTAssertEqual(results.withUpdatedCurrentId(archived.index.id), results)
    }

    func testArrivingPageReplacesArchiveDuplicateWithoutLosingSelection() {
        let archived = AyuArchiveSearchHit(index: self.index(10), text: "snapshot")
        let first = ChatSearchResultsState(
            messageIndices: Array(self.messageIndices.suffix(2)), currentId: self.index(40).id, state: nil,
            totalCount: 5, completed: false, archiveHits: [archived]
        )
        let second = ChatSearchResultsState(
            messageIndices: self.messageIndices, currentId: first.currentId, state: nil,
            totalCount: 5, completed: true, archiveHits: first.archiveHits
        )
        XCTAssertEqual(first.archiveHits, [archived])
        XCTAssertTrue(second.archiveHits.isEmpty)
        XCTAssertEqual(second.currentIndex, first.currentIndex)
        XCTAssertEqual(chatSearchResultsPosition(messageIndices: second.messageIndices, currentId: second.currentId), 2)
    }
}
