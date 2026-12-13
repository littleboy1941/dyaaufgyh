import Foundation
import Postbox
import SwiftSignalKit

// Warm the ordinary cache while an incoming message still exists. Replay must
// remain synchronous and may only retain complete, independently checked files.
struct AyuArchiveDownloadPolicy: Equatable {
    let settings: AyuSettings
    let network: NetworkType
    let byteLimit: Int64

    init?(settings: AyuSettings, network: NetworkType, foreground: Bool) {
        guard foreground, settings.saveDeletedMedia,
              (settings.saveDeletedTextArchive && (settings.saveDeletedPhotos || settings.saveDeletedFiles))
                || (settings.saveEditHistory && (settings.saveEditPhotos || settings.saveEditVideos)) else { return nil }
        let limit: Int32
        switch network {
        case .wifi: limit = settings.archiveDownloadWiFiMB
        #if os(iOS)
        case .cellular: limit = settings.archiveDownloadCellularMB
        #endif
        case .none: return nil
        }
        guard limit > 0, AyuSettings.archiveDownloadLimitsMB.contains(limit) else { return nil }
        self.settings = settings
        self.network = network
        self.byteLimit = min(Int64(limit) * 1024 * 1024, Int64(ayuDeletedPhotoDataLimit))
    }

    struct Request: Equatable {
        let reference: MediaResourceReference
        let type: MediaResourceUserContentType
        let bytes: Int64
    }

    func request(transaction: Transaction, mediaBox: MediaBox, accountPeerId: PeerId, id: MessageId,
                 activated: TimeInterval, now: TimeInterval) -> Request? {
        guard id.namespace == Namespaces.Message.Cloud, id.id > 0, id.peerId != accountPeerId,
              id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup
                || id.peerId.namespace == Namespaces.Peer.CloudChannel,
              let current = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
              current == self.settings,
              let message = transaction.getMessage(id), message.media.count == 1, let media = message.media.first,
              TimeInterval(message.timestamp) >= max(activated.rounded(.down), now - 30),
              TimeInterval(message.timestamp) <= now + 5,
              let author = message.author, author.id != accountPeerId, message.ayuDeletedDate == nil,
              message.minAutoremoveOrClearTimeout == nil, EngineMessage(message).ayuCanShowEditMedia,
              let peer = ayuAccessibleArchivePeer(transaction: transaction, peerId: id.peerId),
              ayuArchiveIncludesMedia(peer, settings: current) else { return nil }
        func included(_ deletions: Bool) -> Bool {
            return ayuArchiveCoverage(peer, settings: current, deletions: deletions)
                .includes(authorId: author.id, recordedBot: nil, peer: author)
        }
        let deletion = current.saveDeletedTextArchive && included(true)
            && message.text.utf8.count <= ayuDeletedTextArchiveTextLimit
        let edit = current.saveEditHistory && included(false)
        let resource: MediaResource
        let type: MediaResourceUserContentType
        let forDeletion: Bool
        let forEdit: Bool
        if let image = media as? TelegramMediaImage {
            guard image.imageId.namespace == Namespaces.Media.CloudImage, !image.flags.contains(.isLivePhoto),
                  let photo = largestImageRepresentation(image.representations)?.resource as? CloudPhotoSizeMediaResource,
                  photo.photoId == image.imageId.id else { return nil }
            resource = photo
            type = .image
            forDeletion = deletion && current.saveDeletedPhotos
            forEdit = edit && current.saveEditPhotos
        } else if let file = media as? TelegramMediaFile {
            guard file.fileId.namespace == Namespaces.Media.CloudFile, file.mimeType.utf8.count <= 128,
                  !file.isSticker, !file.isAnimatedSticker, !file.isVideoSticker, !file.isCustomEmoji,
                  let document = file.resource as? CloudDocumentMediaResource, document.fileId == file.fileId.id,
                  file.size == nil || file.size == document.size else { return nil }
            resource = document
            type = MediaResourceUserContentType(file: file)
            forDeletion = deletion && current.saveDeletedFiles
            forEdit = edit && current.saveEditVideos && file.isVideo
        } else {
            return nil
        }
        guard let size = resource.size, size > 0, size <= self.byteLimit,
              forEdit || (forDeletion && size <= Int64(current.archiveMediaLimitBytes)),
              mediaBox.completedResourceStoragePath(resource) == nil else { return nil }
        let reference = AnyMediaReference.message(message: MessageReference(message), media: media)
        return Request(reference: .media(media: reference, resource: resource), type: type, bytes: size)
    }
}

// Count declared sizes at request time, including failed and cancelled jobs.
// The same account keeps its rolling budget across network and setting changes.
final class AyuArchiveDownloadBudget {
    private var starts: [(time: TimeInterval, id: MediaResourceId, bytes: Int64)] = []

    func reserve(id: MediaResourceId, bytes: Int64, now: TimeInterval) -> Bool {
        self.starts.removeAll { $0.time <= now - 60 }
        guard bytes > 0, bytes <= Int64(ayuDeletedPhotoDataLimit), self.starts.count < 8,
              !self.starts.contains(where: { $0.id == id }),
              self.starts.reduce(bytes, { $0 + $1.bytes }) <= 24 * 1024 * 1024 else { return false }
        self.starts.append((now, id, bytes))
        return true
    }
}

private final class AyuArchiveDownloadSession {
    let queue: Queue
    let postbox: Postbox
    let accountPeerId: PeerId
    let policy: AyuArchiveDownloadPolicy
    let budget: AyuArchiveDownloadBudget
    let currentNetwork: () -> NetworkType
    let currentTime: () -> TimeInterval
    let activated: TimeInterval
    private var pending: [MessageId] = []
    private var active: MessageId?
    private let request = MetaDisposable()
    private let cancelled = Atomic<Bool>(value: false)

    init(queue: Queue, postbox: Postbox, accountPeerId: PeerId, policy: AyuArchiveDownloadPolicy, budget: AyuArchiveDownloadBudget,
         currentNetwork: @escaping () -> NetworkType, currentTime: @escaping () -> TimeInterval) {
        self.queue = queue
        self.postbox = postbox
        self.accountPeerId = accountPeerId
        self.policy = policy
        self.budget = budget
        self.currentNetwork = currentNetwork
        self.currentTime = currentTime
        self.activated = currentTime()
    }

    func stop() {
        let _ = self.cancelled.swap(true)
        self.request.dispose()
    }

    func enqueue(_ ids: [MessageId]) {
        for id in ids.suffix(8) where id.namespace == Namespaces.Message.Cloud && id.peerId != self.accountPeerId {
            guard id != self.active, !self.pending.contains(id) else { continue }
            if self.pending.count == 8 { self.pending.removeFirst() }
            self.pending.append(id)
        }
        self.advance()
    }

    private func advance() {
        guard self.active == nil, !self.pending.isEmpty, !self.cancelled.with({ $0 }) else { return }
        let id = self.pending.removeFirst()
        self.active = id
        let postbox = self.postbox
        let policy = self.policy
        let accountPeerId = self.accountPeerId
        let currentTime = self.currentTime
        let activated = self.activated
        // Changes to the row or peer can revoke eligibility while downloading.
        // Scope the observer to the single active request and release it on exit.
        var keys: [PostboxViewKey] = [.messages([id]), .basicPeer(id.peerId)]
        if id.peerId.namespace == Namespaces.Peer.CloudUser { keys.append(.cachedPeerData(peerId: id.peerId)) }
        let candidate = postbox.combinedView(keys: keys)
        |> mapToSignal { _ in
            return postbox.transaction { transaction in
                return policy.request(transaction: transaction, mediaBox: postbox.mediaBox, accountPeerId: accountPeerId,
                                      id: id, activated: activated, now: currentTime())
            }
        }
        |> distinctUntilChanged
        |> deliverOn(self.queue)
        let load = candidate
        |> mapToSignal { [weak self] item -> Signal<Bool, NoError> in
            guard let self, let item, !self.cancelled.with({ $0 }), self.currentNetwork() == policy.network,
                  self.budget.reserve(id: item.reference.resource.id, bytes: item.bytes, now: ProcessInfo.processInfo.systemUptime)
            else { return .single(false) }
            return fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .peer(id.peerId), userContentType: item.type,
                                        reference: item.reference, range: (0 ..< item.bytes, .default), continueInBackground: false)
            |> map { _ in true }
            |> `catch` { _ -> Signal<Bool, NoError> in .single(false) }
        }
        |> take(1)
        |> timeout(20, queue: self.queue, alternate: .single(false))
        self.request.set(load.start(completed: { [weak self] in
            self?.queue.justDispatch { [weak self] in
                self?.active = nil
                self?.advance()
            }
        }))
    }
}

func managedAyuArchiveDownloads(postbox: Postbox, accountPeerId: PeerId, incoming: Signal<[MessageId], NoError>,
                                networkType: Signal<NetworkType, NoError>, foreground: Signal<Bool, NoError>,
                                currentNetwork: @escaping () -> NetworkType, currentTime: @escaping () -> TimeInterval) -> Signal<Never, NoError> {
    let queue = Queue(name: "Goldagram.ArchiveDownloads", qos: .utility)
    let budget = AyuArchiveDownloadBudget()
    let preferences = postbox.preferencesView(keys: [PreferencesKeys.ayuSettings])
    return combineLatest(preferences, networkType, foreground)
    |> map { view, network, active -> AyuArchiveDownloadPolicy? in
        guard let settings = view.values[PreferencesKeys.ayuSettings]?.get(AyuSettings.self) else { return nil }
        return AyuArchiveDownloadPolicy(settings: settings, network: network, foreground: active)
    }
    |> distinctUntilChanged
    |> deliverOn(queue)
    |> mapToSignal { policy -> Signal<Never, NoError> in
        guard let policy else { return .never() }
        return Signal { _ in
            let session = AyuArchiveDownloadSession(queue: queue, postbox: postbox, accountPeerId: accountPeerId,
                                                    policy: policy, budget: budget, currentNetwork: currentNetwork, currentTime: currentTime)
            let events = (incoming |> deliverOn(queue)).start(next: { session.enqueue($0) })
            return ActionDisposable {
                events.dispose()
                session.stop()
            }
        }
    }
}
