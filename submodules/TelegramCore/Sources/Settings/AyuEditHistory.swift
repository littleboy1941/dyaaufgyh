import Foundation
import Postbox
import SwiftSignalKit

// Preserve revisions in the Goldagram 4033 per-account item cache.

public struct AyuArchivedPhotoPreview: Codable, Equatable {
    public let id: EngineMedia.Id
    public let thumbnail: Data

    init?(message: Message) {
        guard message.media.count == 1, !message.containsSecretMedia,
              let photo = message.media.first as? TelegramMediaImage,
              photo.imageId.namespace == Namespaces.Media.CloudImage, !photo.flags.contains(.isLivePhoto),
              !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }),
              let thumbnail = photo.immediateThumbnailData, (3 ... 2048).contains(thumbnail.count), thumbnail.first == 1 else {
            return nil
        }
        self.id = photo.imageId
        self.thumbnail = thumbnail
    }
}

public struct AyuArchivedEditPhoto: Codable, Equatable {
    public let id: Int64
    let bytes: Data
    // Absent on cloud resources and old cache entries.
    let selectedInFiles: Bool?

    init(id: Int64, bytes: Data, selectedInFiles: Bool? = nil) {
        self.id = id
        self.bytes = bytes
        self.selectedInFiles = selectedInFiles
    }
}

public struct AyuEditHistoryEntry: Codable, Equatable {
    public let text: String
    // When this version appeared: the message date or the date of the edit that produced it
    public let date: Int32
    public let reactions: [MessageReaction]?
    public let photoPreview: AyuArchivedPhotoPreview?
    public let video: AyuArchivedFile?
    public let photo: AyuArchivedEditPhoto?
    /// A document explicitly selected with an Android archive. Retain the
    /// original video key so existing on-device revisions still decode.
    public let file: AyuArchivedFile?

    public init(text: String, date: Int32, reactions: [MessageReaction]? = nil, photoPreview: AyuArchivedPhotoPreview? = nil, video: AyuArchivedFile? = nil, photo: AyuArchivedEditPhoto? = nil, file: AyuArchivedFile? = nil) {
        self.text = text
        self.date = date
        self.reactions = reactions
        self.photoPreview = photoPreview
        self.video = video
        self.photo = photo
        self.file = file
    }

    var mediaSize: Int {
        return (self.video?.bytes.count ?? 0) + (self.file?.bytes.count ?? 0) + (self.photo?.bytes.count ?? 0)
    }
}

let ayuEditHistoryLimit = 50
let ayuEditMediaLimit = 24 * 1024 * 1024

// Keep the newest copies first. An oversized older item must not prevent a
// smaller one from fitting. An evicted version keeps its text and thumbnail.
func ayuRetainingEditMedia(_ entries: [AyuEditHistoryEntry], budget: Int) -> [AyuEditHistoryEntry] {
    var remaining = budget
    var retained: [AyuEditHistoryEntry] = []
    for entry in entries.suffix(ayuEditHistoryLimit).reversed() {
        let size = entry.mediaSize
        if size <= remaining {
            remaining -= size
            retained.append(entry)
        } else if !entry.text.isEmpty || entry.photoPreview != nil || entry.reactions?.isEmpty == false {
            retained.append(AyuEditHistoryEntry(text: entry.text, date: entry.date, reactions: entry.reactions, photoPreview: entry.photoPreview))
        }
    }
    return retained.reversed()
}

func ayuArchivedReactionCounts(_ message: Message) -> [MessageReaction]? {
    guard let stored = message.reactionsAttribute?.reactions else {
        return nil
    }
    // Keep delivered aggregates without identities or pending local reactions.
    let positive = stored.lazy.filter { $0.count > 0 }.prefix(32)
    return positive.isEmpty ? nil : Array(positive)
}

private struct AyuEditHistory: Codable {
    let entries: [AyuEditHistoryEntry]
}

// Read only the stored text and dates without materialising prior media.
private struct AyuEditTextHistory: Decodable {
    struct Version: Decodable {
        let text: String
        let date: Int32
    }
    let entries: [Version]
}

// Detached snapshots never grant access to the 4033 live cache by message
// ID alone. Keep only text readable immediately before deletion or revisions
// and explicit attachments from a confirmed archive import. An eight-byte chat key
// shares the edit-history collection so its range clear removes both kinds.
struct AyuDetachedEdits: Codable {
    static let byteLimit = 8 * 1024 * 1024
    struct Versions: Codable {
        let id: MessageId
        let entries: [AyuEditHistoryEntry]
    }
    var messages: [Versions] = []

    static func key(_ peerId: PeerId, observer: Bool = false) -> ItemCacheEntryId {
        let key = ValueBoxKey(length: observer ? 9 : 8)
        key.setInt64(0, value: peerId.toInt64())
        if observer { key.setInt8(8, value: 0) }
        return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuEditHistory, key: key)
    }

    static func read(_ transaction: Transaction, peerId: PeerId) -> AyuDetachedEdits? {
        guard let stored = transaction.retrieveItemCacheEntry(id: key(peerId)) else { return AyuDetachedEdits() }
        return stored.get(AyuDetachedEdits.self)
    }

    var remainingBytes: Int {
        return Self.byteLimit - self.messages.reduce(0) { size, message in
            size + message.entries.reduce(0) { $0 + $1.text.utf8.count }
        }
    }

    var mediaSize: Int {
        return self.messages.reduce(0) { size, message in
            size + message.entries.reduce(0) { $0 + $1.mediaSize }
        }
    }

    func store(_ transaction: Transaction, peerId: PeerId) {
        if self.messages.isEmpty {
            ayuClearDetachedEdits(transaction: transaction, peerId: peerId)
        } else if let encoded = CodableEntry(self) {
            transaction.putItemCacheEntry(id: Self.key(peerId), entry: encoded)
            transaction.removeItemCacheEntry(id: Self.key(peerId, observer: true))
        }
    }
}

func ayuClearDetachedEdits(transaction: Transaction, peerId: PeerId) {
    transaction.removeItemCacheEntry(id: AyuDetachedEdits.key(peerId))
    transaction.removeItemCacheEntry(id: AyuDetachedEdits.key(peerId, observer: true))
}

func ayuRetainDetachedEdits(transaction: Transaction, peerId: PeerId, retained: [AyuDeletedMessageArchiveEntry],
                            previousIds: Set<MessageId>, settings: AyuSettings, includeMedia: Bool) {
    guard var history = AyuDetachedEdits.read(transaction, peerId: peerId) else { return }
    let kept = Set(retained.map(\.id)).intersection(previousIds)
    history.messages.removeAll { !kept.contains($0.id) }
    // A new local deletion has priority over old imported media. Trim only
    // when the combined chat archive exceeds the same cap used on import.
    let mediaLimit = max(0, settings.archiveMediaLimitBytes - retained.reduce(0) { $0 + $1.attachmentSize })
    var mediaBudget = mediaLimit
    if history.mediaSize > mediaBudget {
        var keptMessages: [AyuDetachedEdits.Versions] = []
        for snapshot in retained.reversed() {
            guard let stored = history.messages.first(where: { $0.id == snapshot.id }) else { continue }
            let entries = ayuRetainingEditMedia(stored.entries, budget: mediaBudget)
            if entries.isEmpty { continue }
            mediaBudget -= entries.reduce(0) { $0 + $1.mediaSize }
            keptMessages.append(.init(id: snapshot.id, entries: entries))
        }
        history.messages = Array(keptMessages.reversed())
    }
    guard settings.saveEditHistory else {
        history.store(transaction, peerId: peerId)
        return
    }
    mediaBudget = max(0, mediaLimit - history.mediaSize)
    var remaining = history.remainingBytes
    var readBudget = 32 * 1024 * 1024
    for snapshot in retained.reversed() where !previousIds.contains(snapshot.id) {
        if (remaining <= 0 && mediaBudget <= 0) || readBudget <= 0 { break }
        guard let current = transaction.getMessage(snapshot.id),
              EngineMessage(current).ayuCanReadEditHistory,
              let cached = transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(snapshot.id)) else { continue }
        readBudget -= cached.data.count
        guard readBudget >= 0 else { continue }
        let canCopy = includeMedia && mediaBudget > 0 && (settings.saveDeletedPhotos || settings.saveDeletedFiles)
            && EngineMessage(current).ayuCanShowEditMedia
        let source: [AyuEditHistoryEntry]
        if canCopy, let full = cached.get(AyuEditHistory.self) {
            source = full.entries
        } else if let text = cached.get(AyuEditTextHistory.self) {
            source = text.entries.map { AyuEditHistoryEntry(text: $0.text, date: $0.date) }
        } else {
            continue
        }
        var versions: [AyuEditHistoryEntry] = []
        var perMessage = min(mediaBudget, ayuEditMediaLimit)
        for version in source.suffix(ayuEditHistoryLimit).reversed() {
            guard version.date >= snapshot.messageDate,
                  version.text.utf8.count <= min(remaining, ayuDeletedTextArchiveTextLimit) else { continue }
            // Only transfer an explicitly selected and still readable file.
            // Cloud photo IDs, thumbnails, video cache and reactions stay out.
            var photo: AyuArchivedEditPhoto?
            var file: AyuArchivedFile?
            if canCopy, version.mediaSize > 0, version.mediaSize <= min(perMessage, ayuDeletedPhotoDataLimit) {
                if settings.saveDeletedPhotos, let item = version.photo, item.selectedInFiles == true,
                   AyuArchivedFile.isAndroidPhoto(item.bytes), item.id == AyuArchivedFile.localId(item.bytes) {
                    photo = item
                } else if settings.saveDeletedFiles, let item = version.file, item.matchesAndroidSelection {
                    file = item
                }
            }
            guard !version.text.isEmpty || photo != nil || file != nil else { continue }
            let copy = AyuEditHistoryEntry(text: version.text, date: version.date, photo: photo, file: file)
            versions.append(copy)
            perMessage -= copy.mediaSize
            mediaBudget -= copy.mediaSize
            remaining -= version.text.utf8.count
        }
        if !versions.isEmpty {
            history.messages.append(.init(id: snapshot.id, entries: Array(versions.reversed())))
        }
    }
    history.store(transaction, peerId: peerId)
}

// Stage bounded writes separately from the preview so a change of access or
// a changed set of revisions cannot leave a partially imported conversation.
struct AyuArchiveEditImportPlan {
    private(set) var additions: [MessageId: [AyuEditHistoryEntry]] = [:]
    private(set) var detachedIds = Set<MessageId>()
    private var writes: [MessageId: CodableEntry] = [:]
    private var detachedWrite: (PeerId, CodableEntry)?

    // Match a previously imported caption by both timestamp and contents.
    // A second selection may fill a missing attachment, never replace one.
    private static func merge(_ candidates: [AyuAndroidMessageArchive.Revision], into existing: [AyuEditHistoryEntry],
                              currentText: String, allowMedia: Bool, textBudget: inout Int, mediaBudget: inout Int)
        -> (entries: [AyuEditHistoryEntry], changes: [AyuEditHistoryEntry]) {
        var entries = existing
        var changes: [AyuEditHistoryEntry] = []
        var remaining = ayuEditMediaLimit - existing.reduce(0) { $0 + $1.mediaSize }
        for candidate in candidates {
            var entry = candidate.entry
            if entry.mediaSize > 0 && (!allowMedia || entry.mediaSize > min(remaining, mediaBudget)) {
                entry = AyuEditHistoryEntry(text: entry.text, date: entry.date)
            }
            guard entry.mediaSize > 0 || (!entry.text.isEmpty && entry.text != currentText) else { continue }
            let matches = entries.indices.filter { entries[$0].date == entry.date && entries[$0].text == entry.text }
            if let index = matches.first {
                guard matches.count == 1, entry.mediaSize > 0, entries[index].mediaSize == 0,
                      entries[index].photoPreview == nil else { continue }
                entry = AyuEditHistoryEntry(text: entry.text, date: entry.date, reactions: entries[index].reactions,
                                            photo: entry.photo, file: entry.file)
                entries[index] = entry
            } else {
                guard entries.count < ayuEditHistoryLimit, entry.text.utf8.count <= textBudget else { continue }
                textBudget -= entry.text.utf8.count
                entries.append(entry)
            }
            remaining -= entry.mediaSize
            mediaBudget -= entry.mediaSize
            changes.append(entry)
        }
        return (entries.sorted { $0.date < $1.date }, changes)
    }

    init(transaction: Transaction, peerId: PeerId, revisions: [AyuAndroidMessageArchive.Revision],
         deleted: [AyuDeletedMessageArchiveEntry], snapshotEdits: [MessageId: [AyuEditHistoryEntry]],
         history: AyuDetachedEdits?, availableMedia: Int, prepareWrites: Bool) {
        guard !revisions.isEmpty || !snapshotEdits.isEmpty else { return }
        var remaining = 32 * 1024 * 1024
        var readBudget = remaining
        let grouped = Dictionary(grouping: revisions, by: \.id)
        if !deleted.isEmpty, var detached = history {
            var accepted: [MessageId: [AyuEditHistoryEntry]] = [:]
            var budget = detached.remainingBytes
            var mediaBudget = availableMedia
            for snapshot in deleted.reversed() {
                guard snapshot.id.peerId == peerId, let end = snapshot.deletionDate,
                      !transaction.messageExists(id: snapshot.id) else { continue }
                let versionsToWrite: [AyuEditHistoryEntry]
                // JSON revisions belong exclusively to a newly accepted snapshot.
                // Never use them to populate the history of a live message with the same ID.
                if let versions = snapshotEdits[snapshot.id] {
                    let size = versions.reduce(0) { $0 + $1.text.utf8.count }
                    let media = versions.reduce(0) { $0 + $1.mediaSize }
                    guard size <= budget, media <= min(mediaBudget, ayuEditMediaLimit) else { continue }
                    budget -= size
                    mediaBudget -= media
                    accepted[snapshot.id] = versions
                    versionsToWrite = versions
                } else {
                    guard let candidates = grouped[snapshot.id] else { continue }
                    let scoped = candidates.filter {
                        $0.messageDate == snapshot.messageDate && $0.authorId == snapshot.authorId &&
                            $0.threadId == snapshot.threadId && $0.entry.date <= end
                    }
                    let existing = detached.messages.first(where: { $0.id == snapshot.id })?.entries ?? []
                    let merged = Self.merge(scoped, into: existing, currentText: snapshot.text, allowMedia: true,
                                            textBudget: &budget, mediaBudget: &mediaBudget)
                    guard !merged.changes.isEmpty else { continue }
                    accepted[snapshot.id] = merged.changes
                    versionsToWrite = merged.entries
                }
                detached.messages.removeAll { $0.id == snapshot.id }
                detached.messages.append(.init(id: snapshot.id, entries: versionsToWrite))
            }
            if !accepted.isEmpty, let encoded = CodableEntry(detached) {
                self.additions = accepted
                self.detachedIds = Set(accepted.keys)
                if prepareWrites { self.detachedWrite = (peerId, encoded) }
            }
        }
        // Make the result deterministic even if the write budget runs out.
        for id in grouped.keys.sorted(by: { $0.id > $1.id }) {
            if readBudget <= 0 || remaining <= 0 { break }
            guard id.peerId == peerId, let current = transaction.getMessage(id), EngineMessage(current).ayuCanReadEditHistory,
                  current.ayuDeletedDate == nil,
                  let currentEdit = current.attributes.compactMap({ ($0 as? EditedMessageAttribute)?.date }).first,
                  let candidates = grouped[id] else { continue }
            let cached = transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(id))
            let bytes = cached?.data.count ?? 0
            readBudget -= bytes
            guard readBudget >= 0, bytes <= remaining else { continue }
            let history = cached?.get(AyuEditHistory.self)
            guard cached == nil || history != nil else { continue }
            let existing = history?.entries ?? []
            let message = EngineMessage(current)
            let scoped = candidates.filter { revision in
                return current.timestamp == revision.messageDate && revision.threadId == message.ayuFilterThreadId
                    && (revision.authorId == current.author?.id || (revision.authorId == nil && revision.entry.mediaSize == 0))
                    && revision.entry.date <= currentEdit
            }
            var textBudget = remaining
            var mediaBudget = remaining
            let merged = Self.merge(scoped, into: existing, currentText: current.text, allowMedia: message.ayuCanShowEditMedia,
                                    textBudget: &textBudget, mediaBudget: &mediaBudget)
            guard !merged.changes.isEmpty, let encoded = CodableEntry(AyuEditHistory(entries: merged.entries)),
                  encoded.data.count <= remaining else { continue }
            remaining -= encoded.data.count
            self.additions[id] = merged.changes
            if prepareWrites { self.writes[id] = encoded }
        }
    }

    func apply(transaction: Transaction) {
        if let (peerId, data) = self.detachedWrite {
            transaction.putItemCacheEntry(id: AyuDetachedEdits.key(peerId), entry: data)
            transaction.removeItemCacheEntry(id: AyuDetachedEdits.key(peerId, observer: true))
        }
        for (id, value) in self.writes {
            transaction.putItemCacheEntry(id: ayuEditHistoryEntryId(id), entry: value)
            transaction.removeItemCacheEntry(id: ayuEditHistoryEntryId(id, observer: true))
        }
    }
}

private func ayuEditHistoryEntryId(_ id: MessageId, observer: Bool = false) -> ItemCacheEntryId {
    // Keep 4033's 16-byte key intact. Watching the full value would retain
    // up to 24 MiB of media even after a range clear or loss of access.
    let key = ValueBoxKey(length: observer ? 17 : 16)
    key.setInt64(0, value: id.peerId.toInt64())
    key.setInt32(8, value: id.namespace)
    key.setInt32(12, value: id.id)
    if observer { key.setInt8(16, value: 0) }
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuEditHistory, key: key)
}

private func ayuEditHistoryResetId() -> ItemCacheEntryId {
    // Chat and message keys are longer. This one-byte key carries a reset notification without storing data.
    let key = ValueBoxKey(length: 1)
    key.setInt8(0, value: 0)
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuEditHistory, key: key)
}

private func ayuCanArchiveEdit(_ attributes: [MessageAttribute], media: [Media], readingHistory: Bool = false) -> Bool {
    guard !media.contains(where: { $0 is TelegramMediaPaidContent || $0 is TelegramMediaAction || $0 is TelegramMediaExpiredContent }) else { return false }
    return !attributes.contains { attribute in
        return attribute is AutoremoveTimeoutMessageAttribute
            || attribute is AutoclearTimeoutMessageAttribute
            || attribute is EphemeralMessageAttribute
            || attribute is EphemeralReplacementMessageAttribute
            || attribute is EphemeralOutgoingMessageAttribute
            || attribute is RestrictedContentMessageAttribute
            || attribute is GuestChatMessageAttribute
            || (!readingHistory && attribute is AyuDeletedMessageAttribute)
    }
}

public extension EngineMessage {
    /// The 4033 marker retained the original row. Its old text revisions are
    /// still readable, but the row may not produce any new revisions.
    var ayuCanReadEditHistory: Bool {
        let current = self._asMessage()
        return current.id.namespace == Namespaces.Message.Cloud && current.id.peerId.namespace != Namespaces.Peer.SecretChat
            && current.flags.contains(.Incoming) && !current.isCopyProtected() && !current.isEphemeral
            && !current.isSelfExpiring && !current.containsSecretMedia && !current.hasMediaViewTimer
            && ayuCanArchiveEdit(current.attributes, media: current.media, readingHistory: true)
    }

    var ayuCanShowEditMedia: Bool {
        return self.ayuCanReadEditHistory && !self.attributes.contains(where: {
            $0 is MediaSpoilerMessageAttribute || $0 is AyuDeletedMessageAttribute
        })
    }
}

// Called before an authoritative edit replaces an already stored message.
func ayuRecordEdit(transaction: Transaction, previousMessage: Message, updatedMessage: StoreMessage, mediaBox: MediaBox? = nil) {
    let id = previousMessage.id
    let peerNamespace = id.peerId.namespace
    guard case let .Id(updatedId) = updatedMessage.id, id == updatedId, id.namespace == Namespaces.Message.Cloud,
          peerNamespace == Namespaces.Peer.CloudUser || peerNamespace == Namespaces.Peer.CloudGroup || peerNamespace == Namespaces.Peer.CloudChannel,
          previousMessage.flags.contains(.Incoming), updatedMessage.flags.contains(.Incoming),
          !previousMessage.isCopyProtected(),
          !updatedMessage.flags.contains(.CopyProtected),
          ayuCanArchiveEdit(previousMessage.attributes, media: previousMessage.media),
          ayuCanArchiveEdit(updatedMessage.attributes, media: updatedMessage.media),
          let peer = ayuAccessibleArchivePeer(transaction: transaction, peerId: id.peerId) else {
        return
    }

    let canSaveMedia = !updatedMessage.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute })
        && !previousMessage.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute })
    let oldPhoto = previousMessage.media.first as? TelegramMediaImage
    let replacementPhoto = (updatedMessage.media.first as? TelegramMediaImage)?.imageId
    let oldFile = previousMessage.media.first as? TelegramMediaFile
    let newFile = updatedMessage.media.first as? TelegramMediaFile
    let changedVideo = canSaveMedia && oldFile?.isVideo == true && oldFile?.fileId != newFile?.fileId
    let textChanged = previousMessage.text != updatedMessage.text
    let photoChanged = canSaveMedia && oldPhoto != nil && oldPhoto?.imageId != replacementPhoto
    guard textChanged || photoChanged || changedVideo else {
        return
    }

    let previousEdit = previousMessage.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute
    let updatedEdit = updatedMessage.attributes.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute
    if let previousEdit, let updatedEdit, updatedEdit.date < previousEdit.date {
        return
    }

    let settings: AyuSettings
    if let storedSettings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings) {
        guard let decoded = storedSettings.get(AyuSettings.self) else { return }
        settings = decoded
    } else {
        settings = .default
    }
    guard settings.saveEditHistory,
          ayuArchiveCoverage(peer, settings: settings, deletions: false).includes(
              authorId: previousMessage.author?.id, recordedBot: nil, peer: previousMessage.author
          ) else { return }

    let includeMedia = canSaveMedia && ayuArchiveIncludesMedia(peer, settings: settings)
    let photoPreview = includeMedia ? AyuArchivedPhotoPreview(message: previousMessage) : nil
    var photo: AyuArchivedEditPhoto?
    if includeMedia, photoChanged, settings.saveEditPhotos, let oldPhoto,
       let reader = ayuArchivedPhotoReader(message: previousMessage, mediaBox: mediaBox),
       let bytes = reader.readAll(), bytes.count == Int(reader.contentSize) {
        photo = AyuArchivedEditPhoto(id: oldPhoto.imageId.id, bytes: bytes)
    }
    let video = includeMedia && changedVideo && settings.saveEditVideos
        ? AyuArchivedFile(message: previousMessage, mediaBox: mediaBox, remaining: ayuDeletedPhotoDataLimit, videosOnly: true)
        : nil
    guard textChanged || (photoChanged && photoPreview != nil) || photo != nil || video != nil else { return }

    let cacheId = ayuEditHistoryEntryId(id)
    var entries: [AyuEditHistoryEntry] = []
    if let entry = transaction.retrieveItemCacheEntry(id: cacheId) {
        guard let storedHistory = entry.get(AyuEditHistory.self) else {
            return
        }
        entries = storedHistory.entries
    }
    let date = previousEdit?.date ?? previousMessage.timestamp
    if let last = entries.last, last.date == date, last.text == previousMessage.text,
       last.photoPreview?.id == photoPreview?.id, last.video?.id == video?.id, last.photo?.id == photo?.id {
        return
    }
    let reactions = ayuArchivedReactionCounts(previousMessage)
    entries.append(AyuEditHistoryEntry(text: previousMessage.text, date: date, reactions: reactions, photoPreview: photoPreview, video: video, photo: photo))
    entries = ayuRetainingEditMedia(entries, budget: ayuEditMediaLimit)
    if let entry = CodableEntry(AyuEditHistory(entries: entries)) {
        transaction.putItemCacheEntry(id: cacheId, entry: entry)
        transaction.removeItemCacheEntry(id: ayuEditHistoryEntryId(id, observer: true))
    }
}

func ayuReadableEditHistory(transaction: Transaction, id: MessageId) -> [AyuEditHistoryEntry] {
    guard id.namespace == Namespaces.Message.Cloud,
          ayuAccessibleArchivePeer(transaction: transaction, peerId: id.peerId) != nil else { return [] }
    guard let current = transaction.getMessage(id) else {
        struct SnapshotIds: Decodable {
            struct Row: Decodable { let id: MessageId }
            let entries: [Row]
        }
        guard let history = AyuDetachedEdits.read(transaction, peerId: id.peerId),
              let versions = history.messages.first(where: { $0.id == id }),
              let archive = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(id.peerId))?.get(SnapshotIds.self),
              archive.entries.contains(where: { $0.id == id }) else { return [] }
        return versions.entries
    }
    guard EngineMessage(current).ayuCanReadEditHistory else { return [] }
    let cached = transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(id))
    if current.ayuDeletedDate != nil {
        // 4033 stored only the text and date in collection 100.
        let versions = cached?.get(AyuEditTextHistory.self)?.entries ?? []
        return versions.map { AyuEditHistoryEntry(text: $0.text, date: $0.date) }
    }
    let entries = cached?.get(AyuEditHistory.self)?.entries ?? []
    if current.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }) {
        return entries.map { AyuEditHistoryEntry(text: $0.text, date: $0.date, reactions: $0.reactions) }
    }
    return entries
}

func ayuArchivedEditVideo(transaction: Transaction, id: MessageId, date: Int32, fileId: Int64) -> AyuArchivedFile? {
    return ayuReadableEditHistory(transaction: transaction, id: id).first(where: { $0.date == date && $0.video?.id == fileId })?.video
}

func ayuArchivedEditFile(transaction: Transaction, id: MessageId, date: Int32, fileId: Int64) -> AyuArchivedFile? {
    for version in ayuReadableEditHistory(transaction: transaction, id: id) where version.date == date {
        if let file = version.file ?? version.video, file.id == fileId,
           !file.bytes.isEmpty, file.bytes.count <= ayuDeletedPhotoDataLimit { return file }
    }
    return nil
}

func ayuArchivedEditPhotoData(transaction: Transaction, id: MessageId, date: Int32, photoId: Int64) -> Data? {
    guard let photo = ayuReadableEditHistory(transaction: transaction, id: id).first(where: { $0.date == date && $0.photo?.id == photoId })?.photo,
          !photo.bytes.isEmpty, photo.bytes.count <= ayuDeletedPhotoDataLimit else { return nil }
    return photo.bytes
}

func ayuObserveEditHistory(postbox: Postbox, id: MessageId) -> Signal<[AyuEditHistoryEntry], NoError> {
    let key = PostboxViewKey.cachedItem(ayuEditHistoryEntryId(id, observer: true))
    let resetKey = PostboxViewKey.cachedItem(ayuEditHistoryResetId())
    let archiveKey = PostboxViewKey.cachedItem(ayuDeletedTextArchiveId(id.peerId, observer: true))
    let revisionsKey = PostboxViewKey.cachedItem(AyuDetachedEdits.key(id.peerId, observer: true))
    return postbox.combinedView(keys: [resetKey, key, archiveKey, revisionsKey, .messages(Set([id])), .peer(peerId: id.peerId, components: [.cachedData])])
    |> mapToSignal { _ in
        return postbox.transaction { transaction in
            return ayuReadableEditHistory(transaction: transaction, id: id)
        }
    }
    |> distinctUntilChanged
}

func ayuRemoveEditHistory(transaction: Transaction, id: MessageId) {
    if var detached = AyuDetachedEdits.read(transaction, peerId: id.peerId),
       detached.messages.contains(where: { $0.id == id }) {
        detached.messages.removeAll { $0.id == id }
        detached.store(transaction, peerId: id.peerId)
    }
    transaction.removeItemCacheEntry(id: ayuEditHistoryEntryId(id))
    transaction.removeItemCacheEntry(id: ayuEditHistoryEntryId(id, observer: true))
}

func ayuRemoveAllEditHistory(transaction: Transaction) {
    let resetId = ayuEditHistoryResetId()
    transaction.clearItemCacheCollection(collectionId: resetId.collectionId)
    // Range deletion alone does not wake active item views.
    transaction.removeItemCacheEntry(id: resetId)
}

public extension TelegramEngine {
    // Observe the text histories of the loaded 4033 markers, including a
    // result opened directly from search beyond the current page.
    func ayuArchivedEditIds(peerId: EnginePeer.Id, legacyIds: Set<EngineMessage.Id>) -> Signal<Set<EngineMessage.Id>, NoError> {
        return Self.ayuObserveArchivedEditIds(postbox: self.account.postbox, peerId: peerId, legacyIds: legacyIds)
    }

    internal static func ayuObserveArchivedEditIds(postbox: Postbox, peerId: PeerId, legacyIds: Set<MessageId>) -> Signal<Set<MessageId>, NoError> {
        let scopedIds = legacyIds.filter { $0.peerId == peerId && $0.namespace == Namespaces.Message.Cloud }
        var keys: [PostboxViewKey] = [
            .cachedItem(ayuEditHistoryResetId()), .cachedItem(ayuDeletedTextArchiveId(peerId, observer: true)),
            .cachedItem(AyuDetachedEdits.key(peerId, observer: true)), .peer(peerId: peerId, components: [.cachedData])
        ]
        if !scopedIds.isEmpty {
            keys.append(.messages(scopedIds))
            for id in scopedIds {
                keys.append(.cachedItem(ayuEditHistoryEntryId(id, observer: true)))
            }
        }
        return postbox.combinedView(keys: keys)
        |> mapToSignal { _ -> Signal<Set<MessageId>, NoError> in
            return postbox.transaction { transaction -> Set<MessageId> in
                guard ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else { return [] }
                var ids = Set<MessageId>()
                if let detached = AyuDetachedEdits.read(transaction, peerId: peerId) {
                    for message in detached.messages where message.id.peerId == peerId && !message.entries.isEmpty {
                        if !transaction.messageExists(id: message.id) { ids.insert(message.id) }
                    }
                }
                for id in scopedIds {
                    if let marker = transaction.getMessage(id), marker.ayuDeletedDate != nil,
                       EngineMessage(marker).ayuCanReadEditHistory,
                       let history = transaction.retrieveItemCacheEntry(id: ayuEditHistoryEntryId(id))?.get(AyuEditTextHistory.self),
                       !history.entries.isEmpty {
                        ids.insert(id)
                    }
                }
                return ids
            }
        }
        |> distinctUntilChanged
    }

    func ayuEditPhoto(messageId: EngineMessage.Id, date: Int32, photoId: Int64) -> Signal<Data?, NoError> {
        return self.account.postbox.transaction { transaction in
            return ayuArchivedEditPhotoData(transaction: transaction, id: messageId, date: date, photoId: photoId)
        }
    }

    // Observe previous versions of a message, oldest first.
    func ayuEditHistory(messageId: EngineMessage.Id) -> Signal<[AyuEditHistoryEntry], NoError> {
        return ayuObserveEditHistory(postbox: self.account.postbox, id: messageId)
    }

    func ayuClearEditHistory(messageId: EngineMessage.Id) -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            ayuRemoveEditHistory(transaction: transaction, id: messageId)
        }
        |> ignoreValues
    }

    func ayuClearAllEditHistory() -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            ayuRemoveAllEditHistory(transaction: transaction)
        }
        |> ignoreValues
    }
}
