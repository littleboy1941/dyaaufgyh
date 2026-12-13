import Foundation
import Postbox
import SwiftSignalKit

// Store only the finished local resource. A cloud reference alone cannot be
// opened after deletion and must never trigger a download during replay.
public struct AyuArchivedFile: Codable, Equatable {
    public enum Kind: String, Codable {
        case video, roundVideo, voice, music, animation, document

        var filterType: AyuFilterMessageType {
            switch self {
            case .video: return .video
            case .roundVideo: return .roundVideo
            case .voice: return .voice
            case .music: return .music
            case .animation: return .animation
            case .document: return .file
            }
        }
    }

    public let id: Int64
    public let kind: Kind
    public let mimeType: String
    public let bytes: Data
    public let displayName: String?

    // Postbox does not implement singleValueContainer(), which a raw-value
    // enum uses by default. Store its raw string as a keyed primitive instead.
    private enum CodingKeys: String, CodingKey {
        case id, kind, mimeType, bytes, displayName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int64.self, forKey: .id)
        let rawKind = try container.decode(String.self, forKey: .kind)
        guard let kind = Kind(rawValue: rawKind) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown archived file kind")
        }
        self.kind = kind
        self.mimeType = try container.decode(String.self, forKey: .mimeType)
        self.bytes = try container.decode(Data.self, forKey: .bytes)
        self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.kind.rawValue, forKey: .kind)
        try container.encode(self.mimeType, forKey: .mimeType)
        try container.encode(self.bytes, forKey: .bytes)
        try container.encodeIfPresent(self.displayName, forKey: .displayName)
    }

    public var fileExtension: String {
        switch self.mimeType.lowercased() {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        case "audio/mpeg": return "mp3"
        case "audio/ogg", "audio/opus": return "ogg"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/flac": return "flac"
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        case "application/zip": return "zip"
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/gif": return "gif"
        default: return "bin"
        }
    }

    static func isAllowedName(_ name: String) -> Bool {
        return !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.contains("/") && !name.contains("\\")
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && name.rangeOfCharacter(from: .controlCharacters) == nil
            && !name.unicodeScalars.contains(where: { (0x202a ... 0x202e).contains($0.value) || (0x2066 ... 0x2069).contains($0.value) })
    }

    // Enumerating old 4033 rows must not read each attachment into memory.
    // Check the completed local resource once for the row and again on open.
    fileprivate static func localSource(message: Message, mediaBox: MediaBox?, remaining: Int, videosOnly: Bool = false) -> (reader: MediaBoxFileReader, id: Int64, kind: Kind, mimeType: String, name: String?)? {
        guard let mediaBox, remaining > 0, message.id.namespace == Namespaces.Message.Cloud,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat, message.media.count == 1,
              ayuIsArchivableDeletedMessage(message),
              !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }),
              let file = message.media.first as? TelegramMediaFile,
              file.fileId.namespace == Namespaces.Media.CloudFile,
              !file.isSticker, !file.isAnimatedSticker, !file.isVideoSticker,
              let resource = file.resource as? CloudDocumentMediaResource,
              resource.fileId == file.fileId.id, file.mimeType.utf8.count <= 128 else {
            return nil
        }
        let kind: Kind
        if file.isInstantVideo { kind = .roundVideo }
        else if file.isVoice { kind = .voice }
        else if file.isMusic { kind = .music }
        else if file.isAnimated || file.mimeType == "image/gif" { kind = .animation }
        else if file.isVideo { kind = .video }
        else { kind = .document }
        guard !videosOnly || file.isVideo || file.isInstantVideo,
              let expected = file.size ?? resource.size, expected > 0,
              expected <= Int64(min(remaining, ayuDeletedPhotoDataLimit)),
              resource.size == nil || resource.size == expected,
              let path = mediaBox.completedResourceStoragePath(resource),
              case let .reader(reader) = mediaBox.contentReader(path: path),
              reader.contentSize == expected else {
            return nil
        }
        // Only for search and display. Preview/export always use a generated name.
        let name = (file.fileName ?? resource.fileName ?? "").replacingOccurrences(of: "\\", with: "/")
        let leaf = (name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String?
        if Self.isAllowedName(leaf) {
            displayName = leaf
        } else {
            displayName = nil
        }
        return (reader, resource.fileId, kind, file.mimeType, displayName)
    }

    init?(message: Message, mediaBox: MediaBox?, remaining: Int, videosOnly: Bool = false) {
        guard let source = Self.localSource(message: message, mediaBox: mediaBox, remaining: remaining, videosOnly: videosOnly),
              let bytes = source.reader.readAll(), bytes.count == Int(source.reader.contentSize) else { return nil }
        self.bytes = bytes
        self.id = source.id
        self.kind = source.kind
        self.mimeType = source.mimeType
        self.displayName = source.name
    }

    static func localId(_ bytes: Data) -> Int64 {
        // A local fingerprint for reopening this exact file, never a cloud id.
        let fingerprint = sha256Digest(bytes).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return fingerprint == 0 ? 1 : Int64(bitPattern: fingerprint)
    }

    static func isAndroidPhoto(_ bytes: Data) -> Bool {
        return bytes.starts(with: [0xff, 0xd8, 0xff]) || bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
            || (bytes.starts(with: "RIFF".utf8) && bytes.dropFirst(8).starts(with: "WEBP".utf8))
    }

    var matchesAndroidSelection: Bool {
        guard !self.bytes.isEmpty, let name = self.displayName, Self.isAllowedName(name) else { return false }
        return self == Self(androidName: name, bytes: self.bytes)
    }

    fileprivate init(androidName name: String, bytes: Data) {
        self.id = Self.localId(bytes)
        self.bytes = bytes
        self.displayName = name
        let ext = (name as NSString).pathExtension.lowercased()
        let header = Array(bytes.prefix(16))
        let mp4 = header.dropFirst(4).starts(with: "ftyp".utf8)
        if ext == "pdf" && header.starts(with: "%PDF-".utf8) {
            self.kind = .document
            self.mimeType = "application/pdf"
        } else if mp4 && (ext == "mp4" || ext == "mov") {
            self.kind = .video
            self.mimeType = ext == "mov" ? "video/quicktime" : "video/mp4"
        } else if mp4 && ext == "m4a" {
            self.kind = .music
            self.mimeType = "audio/mp4"
        } else if (ext == "ogg" || ext == "opus") && header.starts(with: "OggS".utf8) {
            // A Room file record does not say whether this is a voice note.
            self.kind = .document
            self.mimeType = "audio/ogg"
        } else if ext == "mp3" && (header.starts(with: "ID3".utf8) || (header.count >= 2 && header[0] == 0xff && header[1] & 0xe0 == 0xe0)) {
            self.kind = .music
            self.mimeType = "audio/mpeg"
        } else if ext == "gif" && (header.starts(with: "GIF89a".utf8) || header.starts(with: "GIF87a".utf8)) {
            self.kind = .animation
            self.mimeType = "image/gif"
        } else {
            self.kind = .document
            self.mimeType = "application/octet-stream"
        }
    }
}

// Carry the original type even when a size limit later evicts the bytes.
// Never persist button targets or file paths as part of the search index.
struct AyuArchivedSearchMetadata: Codable, Equatable {
    let groupingKey: Int64?
    let typeId: Int32?
    let hasLink: Bool
    let hasButtons: Bool
    // Local filtering only. Neither identifier is part of the exchange format.
    private(set) var forwardedAuthorId: Int64?
    private(set) var inlineBotId: Int64?
    private(set) var authorIsBot: Bool?

    var forExchange: Self {
        var metadata = self
        metadata.forwardedAuthorId = nil
        metadata.inlineBotId = nil
        metadata.authorIsBot = nil
        return metadata
    }

    init(groupingKey: Int64?, type: AyuFilterMessageType, hasLink: Bool) {
        self.groupingKey = groupingKey
        self.typeId = Int32(type.rawValue)
        self.hasLink = hasLink
        self.hasButtons = false
    }

    init(_ message: EngineMessage) {
        self.groupingKey = message.groupingKey
        self.typeId = ayuFilterMessageType(message).map { Int32($0.rawValue) }
        self.hasLink = message.tags.contains(.webPage)
        let bot = message.attributes.first(where: { $0 is InlineBotMessageAttribute }) as? InlineBotMessageAttribute
        self.forwardedAuthorId = message.forwardInfo?.author?.id.toInt64()
        self.inlineBotId = bot?.peerId?.toInt64()
        if case let .user(user)? = message.author {
            self.authorIsBot = user.botInfo != nil
        }
        self.hasButtons = message.attributes.contains { attribute in
            guard let markup = attribute as? ReplyMarkupMessageAttribute else { return false }
            return markup.rows.contains { !$0.buttons.isEmpty }
        }
    }
}

public struct AyuDeletedMessageArchiveEntry: Codable, Equatable {
    // Only the original 4033 history owns these files. Never copy their
    // contents or handles into the snapshot collection or JSON export.
    public enum LegacyAttachment: Equatable {
        case photo(id: Int64)
        case file(id: Int64, name: String?, size: Int64)
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, deletionDate, messageDate, reactions, photoPreview, photoData, threadId, authorId, file, metadata
    }

    public fileprivate(set) var legacyAttachment: LegacyAttachment? = nil
    public let id: EngineMessage.Id
    public let text: String
    public let deletionDate: Int32?
    public let messageDate: Int32
    public let reactions: [MessageReaction]?
    public let photoPreview: AyuArchivedPhotoPreview?
    public let photoData: Data?
    public let threadId: Int64?
    public let authorId: EnginePeer.Id?
    public let file: AyuArchivedFile?
    let metadata: AyuArchivedSearchMetadata?

    init(id: EngineMessage.Id, text: String, deletionDate: Int32?, messageDate: Int32, reactions: [MessageReaction]? = nil, photoPreview: AyuArchivedPhotoPreview? = nil, photoData: Data? = nil, threadId: Int64? = nil, authorId: EnginePeer.Id? = nil, file: AyuArchivedFile? = nil, metadata: AyuArchivedSearchMetadata? = nil) {
        self.id = id
        self.text = text
        self.deletionDate = deletionDate
        self.messageDate = messageDate
        self.reactions = reactions
        self.photoPreview = photoPreview
        self.photoData = photoData
        self.threadId = threadId
        self.authorId = authorId
        self.file = file
        self.metadata = metadata
    }

    public var hasAttachment: Bool {
        return self.file != nil || self.photoData != nil || self.photoPreview != nil || self.legacyAttachment != nil
    }

    var attachmentSize: Int {
        return (self.photoData?.count ?? 0) + (self.file?.bytes.count ?? 0)
    }

    public func matchesArchiveQuery(_ term: String) -> Bool {
        if case let .file(_, name, _)? = self.legacyAttachment, !term.isEmpty, name?.localizedCaseInsensitiveContains(term) == true {
            return true
        }
        return term.isEmpty || self.text.localizedCaseInsensitiveContains(term)
            || self.file?.displayName?.localizedCaseInsensitiveContains(term) == true
    }

    func retainingAttachments(remaining: inout Int) -> AyuDeletedMessageArchiveEntry? {
        let attachmentSize = (self.photoData?.count ?? 0) + (self.file?.bytes.count ?? 0)
        if attachmentSize <= remaining {
            remaining -= attachmentSize
            return self
        }
        // If this file does not fit, a smaller older file still may.
        guard self.photoPreview != nil || !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return AyuDeletedMessageArchiveEntry(
            id: self.id, text: self.text, deletionDate: self.deletionDate, messageDate: self.messageDate,
            reactions: self.reactions, photoPreview: self.photoPreview, threadId: self.threadId,
            authorId: self.authorId, metadata: self.metadata
        )
    }

    fileprivate var filterType: AyuFilterMessageType {
        if let raw = self.metadata?.typeId, let type = AyuFilterMessageType(rawValue: Int(raw)) {
            return type
        }
        return self.file?.kind.filterType ?? ((self.photoData != nil || self.photoPreview != nil) ? .photo : .text)
    }

    fileprivate var searchTags: EngineMessage.Tags {
        var result: EngineMessage.Tags = self.metadata?.hasLink == true ? .webPage : []
        switch self.filterType {
        case .photo: result.formUnion([.photo, .photoOrVideo])
        case .video: result.formUnion([.video, .photoOrVideo])
        case .voice: result.formUnion([.voice, .voiceOrInstantVideo])
        case .roundVideo: result.formUnion([.roundVideo, .voiceOrInstantVideo])
        case .music: result.insert(.music)
        case .file: result.insert(.file)
        case .animation: result.insert(.gif)
        default: break
        }
        return result
    }

    fileprivate var index: MessageIndex {
        return MessageIndex(id: self.id, timestamp: self.messageDate)
    }
}

public struct AyuDeletedMessageArchivePage: Equatable {
    public let entries: [AyuDeletedMessageArchiveEntry]
    public let searchableSnapshots: [AyuDeletedMessageArchiveEntry]
    public let nextAnchor: EngineMessage.Index?
    public let hasLocalSnapshots: Bool
    public let isReadable: Bool

    // Keep paged 4033 markers while replacing the 13.5 collection in place.
    // An evicted file, a cleared snapshot or an old caption must not survive
    // merely because its row was loaded on an earlier page.
    public func replacingSnapshots(in loaded: [AyuDeletedMessageArchiveEntry], previous: [AyuDeletedMessageArchiveEntry], through anchor: EngineMessage.Index?) -> [AyuDeletedMessageArchiveEntry] {
        guard self.isReadable else { return [] }
        let oldIds = Set(previous.map(\.id))
        var rows: [MessageId: AyuDeletedMessageArchiveEntry] = [:]
        for item in loaded where !oldIds.contains(item.id) {
            rows[item.id] = item
        }
        // A previously detached id can now be a real 4033 marker on this page.
        for item in self.entries where oldIds.contains(item.id) && (anchor.map { item.index >= $0 } ?? true) {
            rows[item.id] = item
        }
        for item in self.searchableSnapshots where anchor.map({ item.index >= $0 }) ?? true {
            rows[item.id] = item
        }
        return rows.values.sorted { $0.index > $1.index }
    }
}

struct AyuDeletedTextArchive: Codable {
    let entries: [AyuDeletedMessageArchiveEntry]
}

// Read the ids without decoding up to 32 MiB of attachments on the Postbox queue.
private struct AyuSnapshotIds: Decodable {
    struct Row: Decodable { let id: MessageId }
    let entries: [Row]

    func scoped(to peerId: PeerId) -> Set<MessageId> {
        return Set(self.entries.lazy.map(\.id).filter {
            $0.peerId == peerId && $0.namespace == Namespaces.Message.Cloud && $0.id > 0
        })
    }
}

private let ayuDeletedTextArchiveEntryLimit = 100
let ayuDeletedTextArchiveTextLimit = 16_384
let ayuDeletedPhotoDataLimit = 12 * 1024 * 1024
let ayuDeletedPhotoDataLimitPerChat = 32 * 1024 * 1024

public enum AyuDeletedMessageArchiveExchangeError: Error {
    case fileTooLarge
    case invalidFormat
    case unsupportedVersion
    case unsupportedAndroidVersion(Int64)
    case differentAndroidSchema(Int64)
    case wrongChatOrAccount
    case unavailableChat
    case previewChanged
    case incompleteReplacement
    case emptyArchive
    case tooManyAndroidEdits
    case writeFailed
}

// V1 remains text-only. V2 stores a self-contained snapshot with no local
// paths, cloud credentials, reaction identities or reference to legacy rows.
private struct AyuDeletedMessageArchiveDocument: Codable {
    struct Header: Decodable {
        let format: String
        let version: Int
        let accountId: String
        let chatId: String
    }

    struct Details: Codable {
        let authorId: String?
        let threadId: Int64?
        let metadata: AyuArchivedSearchMetadata?
        let reactions: [MessageReaction]?
        let photoPreview: AyuArchivedPhotoPreview?
        let photoData: Data?
        let file: AyuArchivedFile?
        let attachmentDigest: Data?
        let thumbnailDigest: Data?

        init(_ entry: AyuDeletedMessageArchiveEntry) {
            self.authorId = entry.authorId.map { String($0.toInt64()) }
            self.threadId = entry.threadId
            self.metadata = entry.metadata?.forExchange
            self.reactions = entry.reactions?.map { MessageReaction(value: $0.value, count: $0.count, chosenOrder: nil) }
            self.photoPreview = entry.photoPreview
            self.photoData = entry.photoData
            self.file = entry.file
            self.attachmentDigest = (entry.photoData ?? entry.file?.bytes).flatMap { $0.isEmpty ? nil : sha256Digest($0) }
            self.thumbnailDigest = entry.photoPreview.flatMap { $0.thumbnail.isEmpty ? nil : sha256Digest($0.thumbnail) }
        }

        func validatedAuthor(accountId: PeerId) throws -> PeerId? {
            guard let authorId else { return nil }
            // Postbox stores 56 ID bits and three namespace bits. Reject
            // oversized untrusted values before PeerId's range assertion.
            guard let raw = Int64(authorId), raw > 0, raw <= 0x07ff_ffff_ffff_ffff,
                  String(raw) == authorId, ((raw >> 32) & 7) <= 2 else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
            let author = PeerId(raw)
            guard author != accountId, author.id._internalGetInt64Value() > 0,
                  author.namespace == Namespaces.Peer.CloudUser || author.namespace == Namespaces.Peer.CloudChannel else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
            return author
        }

        func isValid(remaining: inout Int) -> Bool {
            if let threadId, threadId <= 0 { return false }
            if self.metadata?.forwardedAuthorId != nil || self.metadata?.inlineBotId != nil || self.metadata?.authorIsBot != nil { return false }
            if let type = self.metadata?.typeId, AyuFilterMessageType(rawValue: Int(type)) == nil { return false }
            if let reactions {
                var seen = Set<MessageReaction.Reaction>()
                guard reactions.count <= 32 else { return false }
                for reaction in reactions {
                    guard reaction.count > 0, reaction.chosenOrder == nil, seen.insert(reaction.value).inserted else { return false }
                    switch reaction.value {
                    case let .builtin(value):
                        guard (1 ... 64).contains(value.utf8.count), value.rangeOfCharacter(from: .controlCharacters) == nil,
                              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                    case let .custom(id):
                        guard id != 0 else { return false }
                    case .stars:
                        break
                    }
                }
            }
            if let file {
                let mime = file.mimeType.split(separator: "/", omittingEmptySubsequences: false)
                guard self.photoData == nil, self.photoPreview == nil, file.id != 0,
                      file.mimeType.utf8.count <= 128, mime.count == 2, !mime[0].isEmpty, !mime[1].isEmpty,
                      file.mimeType.utf8.allSatisfy({ (33 ... 126).contains($0) && $0 != 92 }),
                      file.displayName.map(AyuArchivedFile.isAllowedName) ?? true,
                      self.metadata?.typeId.map({ Int($0) == file.kind.filterType.rawValue }) ?? true else { return false }
            } else if self.photoData != nil || self.photoPreview != nil {
                guard self.metadata?.typeId.map({ Int($0) == AyuFilterMessageType.photo.rawValue }) ?? true else { return false }
            }
            if let preview = self.photoPreview {
                guard preview.id.namespace == Namespaces.Media.CloudImage, preview.id.id != 0,
                      (3 ... 2048).contains(preview.thumbnail.count), preview.thumbnail.first == 1,
                      self.thumbnailDigest == sha256Digest(preview.thumbnail) else { return false }
            } else if self.thumbnailDigest != nil {
                return false
            }
            if let bytes = self.photoData ?? self.file?.bytes {
                guard !bytes.isEmpty, bytes.count <= ayuDeletedPhotoDataLimit, bytes.count <= remaining,
                      self.attachmentDigest == sha256Digest(bytes) else { return false }
                remaining -= bytes.count
            } else if self.attachmentDigest != nil {
                return false
            }
            return true
        }
    }

    // V3 adds self-contained edit attachments. V2 readers must not silently
    // discard an old file when restoring a caption.
    struct Edit: Codable {
        let text: String
        let date: Int32
        let photo: AyuArchivedEditPhoto?
        let file: AyuArchivedFile?
        let attachmentDigest: Data?

        init(_ entry: AyuEditHistoryEntry) {
            self.text = entry.text
            self.date = entry.date
            self.photo = entry.photo
            self.file = entry.file
            self.attachmentDigest = (entry.photo?.bytes ?? entry.file?.bytes).flatMap { $0.isEmpty ? nil : sha256Digest($0) }
        }

        var entry: AyuEditHistoryEntry {
            return AyuEditHistoryEntry(text: self.text, date: self.date, photo: self.photo, file: self.file)
        }

        func validateAttachment(allowed: Bool, remaining: inout Int) -> Bool {
            guard let bytes = self.photo?.bytes ?? self.file?.bytes else {
                return self.attachmentDigest == nil && !self.text.isEmpty
            }
            guard allowed, !bytes.isEmpty, bytes.count <= min(remaining, ayuDeletedPhotoDataLimit),
                  self.attachmentDigest == sha256Digest(bytes) else { return false }
            if let photo {
                guard self.file == nil, AyuArchivedFile.isAndroidPhoto(bytes),
                      photo.id == AyuArchivedFile.localId(bytes) else { return false }
            } else if let file {
                guard file.matchesAndroidSelection else { return false }
            }
            remaining -= bytes.count
            return true
        }
    }

    struct Record: Codable {
        let messageId: Int32
        let messageDate: Int32
        let deletionDate: Int32
        let text: String
        let details: Details?
        let edits: [Edit]?

        func validEdits(remaining: inout Int, media: inout Int, allowMedia: Bool) -> Bool {
            guard let edits else { return true }
            guard self.details != nil, (1 ... ayuEditHistoryLimit).contains(edits.count) else { return false }
            var earliest = self.messageDate
            let initialMedia = media
            for edit in edits {
                let size = edit.text.utf8.count
                guard edit.date >= earliest, edit.date <= self.deletionDate,
                      size <= ayuDeletedTextArchiveTextLimit, size <= remaining,
                      edit.validateAttachment(allowed: allowMedia, remaining: &media),
                      initialMedia - media <= ayuEditMediaLimit else { return false }
                earliest = edit.date
                remaining -= size
            }
            return true
        }
    }

    static let formatName = "goldagram.deleted-text-archive"
    static let fullFormatName = "goldagram.deleted-archive"

    let format: String
    let version: Int
    let accountId: String
    let chatId: String
    let records: [Record]
}

public struct AyuDeletedMessageArchiveImport {
    // Base64 of 32 MiB plus 100 escaped texts, small previews and metadata.
    public static let maximumFileSize = 56 * 1024 * 1024
    fileprivate static let textFileSize = 10 * 1024 * 1024

    fileprivate let accountId: EnginePeer.Id
    fileprivate let chatId: EnginePeer.Id
    fileprivate var entries: [AyuDeletedMessageArchiveEntry]
    fileprivate let android: AyuAndroidMessageArchive?
    // Transient only. A renamed database or WAL must not be stored as a
    // document on a row in the very same archive, even for a WAL-only schema.
    private let androidDatabaseDigest: Data?
    private let androidJournalDigest: Data?
    fileprivate let snapshotEdits: [MessageId: [AyuEditHistoryEntry]]
    fileprivate var selectedFiles: [MessageId: String] = [:]
    fileprivate var selectedRevisions: [String: AyuAndroidMessageArchive.Revision] = [:]
    fileprivate var selectedWithoutText = 0
    public private(set) var selectedFileCount = 0
    public var androidAttachmentCount: Int {
        guard let android else { return 0 }
        return android.attachments.count + android.revisionAttachments.count
    }

    fileprivate var androidRevisions: [AyuAndroidMessageArchive.Revision] {
        guard let android else { return [] }
        var revisions = android.revisions
        for (name, enriched) in self.selectedRevisions.sorted(by: { $0.key < $1.key }) {
            guard let original = android.revisionAttachments[name]?.revision else { continue }
            if let index = revisions.firstIndex(of: original) {
                revisions[index] = enriched
            } else if original.entry.text.isEmpty {
                revisions.append(enriched)
            }
        }
        return revisions.sorted { $0.entry.date > $1.entry.date }
    }

    public static let maximumSelectedFiles = ayuDeletedTextArchiveEntryLimit
    public var isAndroid: Bool { self.android != nil }
    public var isCheckpointOnly: Bool { self.android?.source == .checkpointOnly }
    public var includesAndroidJournal: Bool { self.android?.source == .databaseAndJournal }

    public init(data: Data, accountPeerId: EnginePeer.Id, peerId: EnginePeer.Id, writeAheadLog: Data? = nil) throws {
        guard data.count <= Self.maximumFileSize, (writeAheadLog?.count ?? 0) <= Self.maximumFileSize - data.count else {
            throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
        }
        if data.starts(with: AyuAndroidMessageArchive.signature) {
            let archive = try AyuAndroidMessageArchive.parse(data, accountPeerId: accountPeerId, peerId: peerId, writeAheadLog: writeAheadLog)
            self.accountId = accountPeerId
            self.chatId = peerId
            self.entries = archive.entries
            self.android = archive
            self.androidDatabaseDigest = data.count <= ayuDeletedPhotoDataLimit ? sha256Digest(data) : nil
            self.androidJournalDigest = writeAheadLog.flatMap { $0.count <= ayuDeletedPhotoDataLimit ? sha256Digest($0) : nil }
            self.snapshotEdits = [:]
            return
        }
        guard writeAheadLog == nil else { throw AyuDeletedMessageArchiveExchangeError.invalidFormat }
        self.android = nil
        self.androidDatabaseDigest = nil
        self.androidJournalDigest = nil
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(AyuDeletedMessageArchiveDocument.Header.self, from: data),
              header.format == AyuDeletedMessageArchiveDocument.formatName || header.format == AyuDeletedMessageArchiveDocument.fullFormatName else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        let full = header.format == AyuDeletedMessageArchiveDocument.fullFormatName
        guard (full ? (2 ... 3).contains(header.version) : header.version == 1) else {
            throw AyuDeletedMessageArchiveExchangeError.unsupportedVersion
        }
        guard full || data.count <= Self.textFileSize else {
            throw AyuDeletedMessageArchiveExchangeError.fileTooLarge
        }
        guard accountPeerId != peerId, accountPeerId.namespace == Namespaces.Peer.CloudUser,
              peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup || peerId.namespace == Namespaces.Peer.CloudChannel,
              header.accountId == String(accountPeerId.toInt64()), header.chatId == String(peerId.toInt64()) else {
            throw AyuDeletedMessageArchiveExchangeError.wrongChatOrAccount
        }
        guard let document = try? decoder.decode(AyuDeletedMessageArchiveDocument.self, from: data),
              (1 ... ayuDeletedTextArchiveEntryLimit).contains(document.records.count) else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        self.accountId = accountPeerId
        self.chatId = peerId
        var remaining = ayuDeletedPhotoDataLimitPerChat
        var editBudget = AyuDetachedEdits.byteLimit
        var snapshotEdits: [MessageId: [AyuEditHistoryEntry]] = [:]
        var seen = Set<Int32>()
        self.entries = try document.records.map { record in
            let details = record.details
            guard record.messageId > 0, record.messageDate > 0, record.deletionDate > 0,
                  full == (details != nil), !full || seen.insert(record.messageId).inserted,
                  record.text.utf8.count <= ayuDeletedTextArchiveTextLimit,
                  record.validEdits(remaining: &editBudget, media: &remaining, allowMedia: header.version == 3),
                  details?.isValid(remaining: &remaining) ?? true,
                  !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || details?.photoData != nil || details?.photoPreview != nil || details?.file != nil else {
                throw AyuDeletedMessageArchiveExchangeError.invalidFormat
            }
            let id = EngineMessage.Id(peerId: peerId, namespace: Namespaces.Message.Cloud, id: record.messageId)
            if let edits = record.edits {
                snapshotEdits[id] = edits.map(\.entry)
            }
            return AyuDeletedMessageArchiveEntry(
                id: id,
                text: record.text, deletionDate: record.deletionDate, messageDate: record.messageDate,
                reactions: details?.reactions, photoPreview: details?.photoPreview, photoData: details?.photoData,
                threadId: details?.threadId, authorId: try details?.validatedAuthor(accountId: accountPeerId),
                file: details?.file, metadata: details?.metadata
            )
        }
        self.snapshotEdits = snapshotEdits
    }

    /// The caller supplies only explicitly picked files. Never resolve an
    /// Android path, inspect siblings, or open an unreferenced selection.
    public func selectingAndroidFiles(names: [String], read: (Int, Int, Bool) throws -> Data) throws -> Self {
        guard let android, !names.isEmpty, names.count <= Self.maximumSelectedFiles else {
            throw AyuDeletedMessageArchiveExchangeError.invalidFormat
        }
        var result = self
        result.selectedFileCount = names.count
        result.selectedFiles = [:]
        result.selectedRevisions = [:]
        result.selectedWithoutText = 0
        var entries = Dictionary(uniqueKeysWithValues: android.entries.map { ($0.id, $0) })
        let grouped = Dictionary(grouping: names.indices, by: { names[$0] })
        var remaining = ayuDeletedPhotoDataLimitPerChat
        func dataForSelection(_ name: String, photo: Bool) -> Data? {
            guard let indices = grouped[name], indices.count == 1, let index = indices.first,
                  AyuArchivedFile.isAllowedName(name), remaining > 0 else { return nil }
            let limit = min(remaining, ayuDeletedPhotoDataLimit)
            guard let bytes = try? read(index, limit, photo), !bytes.isEmpty, bytes.count <= limit,
                  !photo || AyuArchivedFile.isAndroidPhoto(bytes) else { return nil }
            if bytes.starts(with: AyuAndroidMessageArchive.signature) {
                if AyuAndroidMessageArchive.resemblesExport(bytes) || self.androidDatabaseDigest == sha256Digest(bytes) {
                    return nil
                }
            } else if let journalDigest = self.androidJournalDigest,
                      bytes.starts(with: [0x37, 0x7f, 0x06, 0x82]) || bytes.starts(with: [0x37, 0x7f, 0x06, 0x83]),
                      journalDigest == sha256Digest(bytes) {
                return nil
            }
            remaining -= bytes.count
            return bytes
        }
        let candidates = android.attachments.sorted { $0.value.index > $1.value.index }
        for (name, item) in candidates {
            guard item.filterType == .photo || item.filterType == .file,
                  let bytes = dataForSelection(name, photo: item.filterType == .photo) else { continue }
            let photo = item.filterType == .photo ? bytes : nil
            let file = item.filterType == .file ? AyuArchivedFile(androidName: name, bytes: bytes) : nil
            let metadata = AyuArchivedSearchMetadata(groupingKey: item.metadata?.groupingKey,
                type: file?.kind.filterType ?? .photo, hasLink: item.metadata?.hasLink == true)
            entries[item.id] = AyuDeletedMessageArchiveEntry(id: item.id, text: item.text, deletionDate: item.deletionDate,
                messageDate: item.messageDate, reactions: item.reactions, photoData: photo, threadId: item.threadId,
                authorId: item.authorId, file: file, metadata: metadata)
            result.selectedFiles[item.id] = name
            if item.text.isEmpty { result.selectedWithoutText += 1 }
        }
        let revisions = android.revisionAttachments.sorted { lhs, rhs in
            let a = lhs.value.revision.entry.date
            let b = rhs.value.revision.entry.date
            return a == b ? lhs.key < rhs.key : a > b
        }
        for (name, source) in revisions {
            guard let bytes = dataForSelection(name, photo: source.photo) else { continue }
            var revision = source.revision
            revision.entry = AyuEditHistoryEntry(text: revision.entry.text, date: revision.entry.date,
                photo: source.photo ? AyuArchivedEditPhoto(id: AyuArchivedFile.localId(bytes), bytes: bytes, selectedInFiles: true) : nil,
                file: source.photo ? nil : AyuArchivedFile(androidName: name, bytes: bytes))
            result.selectedRevisions[name] = revision
            if revision.entry.text.isEmpty { result.selectedWithoutText += 1 }
        }
        result.entries = entries.values.sorted { $0.index > $1.index }
        return result
    }
}

public struct AyuDeletedMessageArchiveImportSummary: Equatable {
    // Keep the exact rows approved in the preview. Comparing only
    // counts misses a live message replacing a different candidate.
    // A replacement is bound to the exact data used to create its backup.
    fileprivate let previousArchive: AyuArchiveExportSource?
    public let replacingCount: Int
    public let canOfferReplacement: Bool
    fileprivate let additions: [AyuDeletedMessageArchiveEntry]
    fileprivate let enriched: [AyuDeletedMessageArchiveEntry]
    fileprivate let edits: [EngineMessage.Id: [AyuEditHistoryEntry]]
    fileprivate let detachedEditIds: Set<EngineMessage.Id>
    public let androidFileMatches: [String]
    public var addedCount: Int { self.additions.count }
    public var enrichedCount: Int { self.enriched.count }
    public var editCount: Int { self.edits.values.reduce(0) { $0 + $1.count } }
    public var editAttachmentCount: Int {
        return self.edits.values.reduce(0) { $0 + $1.filter { $0.mediaSize > 0 }.count }
    }
    public var attachmentCount: Int { self.additions.filter(\.hasAttachment).count + self.enriched.count + self.editAttachmentCount }
    public var reactionMessageCount: Int { self.additions.filter { $0.reactions?.isEmpty == false }.count }
    public let skippedCount: Int
    public let overCapacityCount: Int
}

func ayuDeletedTextArchiveId(_ peerId: PeerId, observer: Bool = false) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: observer ? 9 : 8)
    key.setInt64(0, value: peerId.toInt64())
    if observer { key.setInt8(8, value: 0) }
    return ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.ayuDeletedTextArchive, key: key)
}

// CachedItemView loads its complete value even when archive search is off.
// Observe a reserved, empty key instead. Postbox notifies its observers on
// removal in the same transaction, without retaining a second 32 MiB value.
private func ayuReplaceDeletedTextArchive(transaction: Transaction, peerId: PeerId, entry: CodableEntry?) {
    let id = ayuDeletedTextArchiveId(peerId)
    if let entry {
        transaction.putItemCacheEntry(id: id, entry: entry)
    } else {
        transaction.removeItemCacheEntry(id: id)
        ayuClearDetachedEdits(transaction: transaction, peerId: peerId)
    }
    transaction.removeItemCacheEntry(id: ayuDeletedTextArchiveId(peerId, observer: true))
}

func ayuAccessibleArchivePeer(transaction: Transaction, peerId: PeerId) -> Peer? {
    guard let peer = transaction.getPeer(peerId) else {
        return nil
    }
    switch peer {
    case let user as TelegramUser where !user.isDeleted && user.restrictionInfo == nil:
        if let cached = transaction.getPeerCachedData(peerId: peerId) as? CachedUserData,
           cached.flags.contains(.copyProtectionEnabled) || cached.flags.contains(.myCopyProtectionEnabled) {
            return nil
        }
    case let group as TelegramGroup where group.membership == .Member && !group.flags.contains(.copyProtectionEnabled):
        break
    case let channel as TelegramChannel where channel.participationStatus == .member && !channel.flags.contains(.copyProtectionEnabled) && channel.restrictionInfo == nil:
        break
    default:
        return nil
    }
    return peer
}

enum AyuArchiveCoverage: Equatable {
    case none, all, botsOnly, exceptBots

    func includes(isBot: Bool) -> Bool {
        switch self {
        case .none: return false
        case .all: return true
        case .botsOnly: return isBot
        case .exceptBots: return !isBot
        }
    }

    // Older and imported snapshots have no bot flag. Resolve those from this
    // account's local peers. An unknown author cannot satisfy either category.
    func includes(authorId: PeerId?, recordedBot: Bool?, peer: Peer?) -> Bool {
        switch self {
        case .all: return true
        case .none: return false
        case .botsOnly, .exceptBots:
            guard let authorId else { return false }
            if authorId.namespace != Namespaces.Peer.CloudUser { return self == .exceptBots }
            if let recordedBot { return self.includes(isBot: recordedBot) }
            guard let user = peer as? TelegramUser, user.id == authorId else { return false }
            return self.includes(isBot: user.botInfo != nil)
        }
    }
}

// Keep the two lists independent when switching modes. The old deletion
// switches remain in force in "all chats" and never enable edit recording.
func ayuArchiveCoverage(_ peer: Peer, settings: AyuSettings, deletions: Bool) -> AyuArchiveCoverage {
    let type: AyuArchiveChatTypes
    let deletionEnabled: Bool
    switch peer {
    case let user as TelegramUser:
        guard !user.isDeleted, !user.id.isTelegramNotifications, !user.id.isRepliesOrVerificationCodes else {
            return .none
        }
        type = user.botInfo == nil ? .privateChats : .botChats
        deletionEnabled = user.botInfo == nil ? settings.saveDeletedInPrivateChats : settings.saveDeletedFromBots
    case is TelegramGroup:
        type = .privateGroups
        deletionEnabled = settings.saveDeletedInGroups
    case let channel as TelegramChannel:
        let isPublic = channel.addressName?.isEmpty == false
        if case .group = channel.info {
            type = isPublic ? .publicGroups : .privateGroups
            deletionEnabled = settings.saveDeletedInGroups
        } else {
            type = isPublic ? .publicChannels : .privateChannels
            deletionEnabled = settings.saveDeletedInChannels
        }
    default:
        return .none
    }
    let selection = settings.archiveSelection
    if deletions && !selection.onlySelected && !deletionEnabled { return .none }
    if selection.activePeers.contains(peer.id) || selection.activeTypes.contains(type) {
        return selection.onlySelected ? .all : .none
    }
    if (type == .privateGroups || type == .publicGroups) && selection.activeTypes.contains(.botsInGroups) {
        return selection.onlySelected ? .botsOnly : .exceptBots
    }
    return selection.onlySelected ? .none : .all
}

// Restrict only automatic copies. Keep captions, existing history and files
// explicitly selected by the user independent of cache availability.
func ayuArchiveIncludesMedia(_ peer: Peer, settings: AyuSettings) -> Bool {
    guard settings.saveDeletedMedia else { return false }
    switch peer {
    case is TelegramUser:
        return settings.archiveMediaInPrivateChats
    case is TelegramGroup:
        return settings.archiveMediaInPrivateGroups
    case let channel as TelegramChannel:
        let isPublic = channel.addressName?.isEmpty == false
        if case .group = channel.info {
            return isPublic ? settings.archiveMediaInPublicGroups : settings.archiveMediaInPrivateGroups
        }
        return isPublic ? settings.archiveMediaInPublicChannels : settings.archiveMediaInPrivateChannels
    default:
        return false
    }
}

private func ayuIsArchivableDeletedMessage(_ message: Message) -> Bool {
    return !message.isCopyProtected() && !message.isEphemeral && message.minAutoremoveOrClearTimeout == nil
        && !message.containsSecretMedia && !message.hasMediaViewTimer
        && !message.attributes.contains(where: { $0 is RestrictedContentMessageAttribute || $0 is EphemeralReplacementMessageAttribute || $0 is GuestChatMessageAttribute })
}

private func ayuHasArchivableDeletedText(_ message: Message) -> Bool {
    return message.media.allSatisfy({ $0 is TelegramMediaWebpage })
        && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

func ayuArchivedPhotoReader(message: Message, mediaBox: MediaBox?) -> MediaBoxFileReader? {
    guard let mediaBox,
          message.id.namespace == Namespaces.Message.Cloud, message.id.peerId.namespace != Namespaces.Peer.SecretChat,
          message.media.count == 1, ayuIsArchivableDeletedMessage(message),
          !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }),
          let photo = message.media.first as? TelegramMediaImage,
          photo.imageId.namespace == Namespaces.Media.CloudImage, !photo.flags.contains(.isLivePhoto),
          let representation = largestImageRepresentation(photo.representations),
          let resource = representation.resource as? CloudPhotoSizeMediaResource,
          resource.photoId == photo.imageId.id,
          let path = mediaBox.completedResourceStoragePath(resource),
          case let .reader(reader) = mediaBox.contentReader(path: path),
          resource.size == nil || resource.size == reader.contentSize,
          reader.contentSize > 0, reader.contentSize <= Int64(ayuDeletedPhotoDataLimit) else {
        return nil
    }
    return reader
}

private func ayuLegacyArchiveEntry(_ message: Message, mediaBox: MediaBox?) -> AyuDeletedMessageArchiveEntry? {
    guard let date = message.ayuDeletedDate, ayuIsArchivableDeletedMessage(message) else { return nil }
    var attachment: AyuDeletedMessageArchiveEntry.LegacyAttachment?
    if !ayuHasArchivableDeletedText(message) {
        guard message.media.count == 1, !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }) else { return nil }
        if let photo = message.media.first as? TelegramMediaImage, !photo.flags.contains(.isLivePhoto) {
            if ayuArchivedPhotoReader(message: message, mediaBox: mediaBox) != nil {
                attachment = .photo(id: photo.imageId.id)
            }
        } else if message.media.first is TelegramMediaFile {
            if let source = AyuArchivedFile.localSource(message: message, mediaBox: mediaBox, remaining: ayuDeletedPhotoDataLimit) {
                attachment = .file(id: source.id, name: source.name, size: source.reader.contentSize)
            }
        } else {
            return nil
        }
        guard attachment != nil || !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    }
    let original = EngineMessage(message)
    var entry = AyuDeletedMessageArchiveEntry(
        id: message.id, text: message.text, deletionDate: date > 0 ? date : nil, messageDate: message.timestamp,
        reactions: ayuArchivedReactionCounts(message), threadId: original.ayuFilterThreadId, authorId: message.author?.id,
        metadata: AyuArchivedSearchMetadata(original)
    )
    entry.legacyAttachment = attachment
    return entry
}

func ayuLegacyArchivedFile(transaction: Transaction, id: MessageId, fileId: Int64, mediaBox: MediaBox) -> AyuArchivedFile? {
    guard id.namespace == Namespaces.Message.Cloud,
          ayuAccessibleArchivePeer(transaction: transaction, peerId: id.peerId) != nil,
          let message = transaction.getMessage(id), message.ayuDeletedDate != nil,
          let file = message.media.first as? TelegramMediaFile, file.fileId.id == fileId else { return nil }
    return AyuArchivedFile(message: message, mediaBox: mediaBox, remaining: ayuDeletedPhotoDataLimit)
}

func ayuDeletedMessagePhotoData(transaction: Transaction, peerId: PeerId, id: MessageId, legacyPhotoId: Int64? = nil, mediaBox: MediaBox? = nil) -> Data? {
    guard id.peerId == peerId, id.namespace == Namespaces.Message.Cloud,
          ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else { return nil }
    if let legacyPhotoId {
        guard let message = transaction.getMessage(id), message.ayuDeletedDate != nil,
              let photo = message.media.first as? TelegramMediaImage, photo.imageId.id == legacyPhotoId,
              let reader = ayuArchivedPhotoReader(message: message, mediaBox: mediaBox),
              let bytes = reader.readAll(), bytes.count == Int(reader.contentSize) else { return nil }
        return bytes
    }
    guard !transaction.messageExists(id: id),
          let archive = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peerId))?.get(AyuDeletedTextArchive.self),
          let data = archive.entries.first(where: { $0.id == id })?.photoData,
          !data.isEmpty, data.count <= ayuDeletedPhotoDataLimit else {
        return nil
    }
    return data
}

// Runs inside shared replay, before its original message removal, so neither an aborted replay nor a retry can
// archive a deletion separately from the deletion itself.
func ayuRecordDeletedMessageText(transaction: Transaction, ids: [MessageId], accountPeerId: PeerId, mediaBox: MediaBox? = nil) {
    guard !ids.isEmpty,
          let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
          settings.saveDeletedTextArchive else {
        return
    }

    let timestamp = Int32(clamping: Int64(Date().timeIntervalSince1970))
    let cloudIds = Set(ids).filter { $0.namespace == Namespaces.Message.Cloud && $0.peerId != accountPeerId }
    for (peerId, messageIds) in Dictionary(grouping: cloudIds, by: \.peerId) {
        guard let peer = ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) else { continue }
        let coverage = ayuArchiveCoverage(peer, settings: settings, deletions: true)
        guard coverage != .none else { continue }
        let cacheId = ayuDeletedTextArchiveId(peerId)
        let cachedEntries: [AyuDeletedMessageArchiveEntry]
        if let entry = transaction.retrieveItemCacheEntry(id: cacheId) {
            // Never replace an unreadable or newer archive with a single new batch.
            guard let archive = entry.get(AyuDeletedTextArchive.self) else { continue }
            cachedEntries = archive.entries
        } else {
            cachedEntries = []
        }
        let existingIds = Set(cachedEntries.map(\.id))
        let candidates = messageIds.compactMap { id -> Message? in
            guard !existingIds.contains(id), let message = transaction.getMessage(id),
                  message.flags.contains(.Incoming), message.author?.id != accountPeerId,
                  coverage.includes(authorId: message.author?.id, recordedBot: nil, peer: message.author),
                  message.ayuDeletedDate == nil, message.text.utf8.count <= ayuDeletedTextArchiveTextLimit,
                  ayuIsArchivableDeletedMessage(message) else {
                return nil
            }
            return message
        }.sorted { $0.index > $1.index }

        // Charge the newest snapshots first, before reading any image bytes in a bulk deletion.
        let includeMedia = ayuArchiveIncludesMedia(peer, settings: settings)
        var photoBudget = settings.archiveMediaLimitBytes
        var retainedEntries: [AyuDeletedMessageArchiveEntry] = []
        for message in candidates {
            if retainedEntries.count == ayuDeletedTextArchiveEntryLimit {
                break
            }
            let photo = includeMedia && settings.saveDeletedPhotoPreviews ? AyuArchivedPhotoPreview(message: message) : nil
            var fullPhoto: Data?
            if includeMedia, settings.saveDeletedPhotos, let reader = ayuArchivedPhotoReader(message: message, mediaBox: mediaBox) {
                if reader.contentSize <= Int64(photoBudget), let bytes = reader.readAll(), bytes.count == Int(reader.contentSize) {
                    fullPhoto = bytes
                    photoBudget -= bytes.count
                }
            }
            let file = includeMedia && settings.saveDeletedFiles ? AyuArchivedFile(message: message, mediaBox: mediaBox, remaining: photoBudget) : nil
            photoBudget -= file?.bytes.count ?? 0
            // A missing or incomplete local resource must not erase the received
            // caption. A text-only snapshot is never a downloadable attachment.
            let image = message.media.first as? TelegramMediaImage
            let photoCaption = (settings.saveDeletedPhotos || settings.saveDeletedPhotoPreviews)
                && image?.imageId.namespace == Namespaces.Media.CloudImage && image?.flags.contains(.isLivePhoto) == false
            let fileCaption = settings.saveDeletedFiles && message.media.first is TelegramMediaFile
            let keepCaption = (photoCaption || fileCaption) && message.media.count == 1
                && !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute })
                && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard photo != nil || fullPhoto != nil || file != nil || keepCaption || ayuHasArchivableDeletedText(message) else {
                continue
            }
            let original = EngineMessage(message)
            retainedEntries.append(AyuDeletedMessageArchiveEntry(
                id: message.id, text: message.text, deletionDate: timestamp, messageDate: message.timestamp,
                reactions: ayuArchivedReactionCounts(message), photoPreview: photo, photoData: fullPhoto,
                threadId: original.ayuFilterThreadId, authorId: message.author?.id, file: file,
                metadata: AyuArchivedSearchMetadata(original)
            ))
        }
        guard !retainedEntries.isEmpty else {
            continue
        }
        for entry in cachedEntries.reversed() {
            if retainedEntries.count == ayuDeletedTextArchiveEntryLimit {
                break
            }
            if let retained = entry.retainingAttachments(remaining: &photoBudget) {
                retainedEntries.append(retained)
            }
        }
        retainedEntries.reverse()
        if let entry = CodableEntry(AyuDeletedTextArchive(entries: retainedEntries)) {
            ayuRetainDetachedEdits(transaction: transaction, peerId: peerId, retained: retainedEntries,
                                   previousIds: existingIds, settings: settings, includeMedia: includeMedia)
            ayuReplaceDeletedTextArchive(transaction: transaction, peerId: peerId, entry: entry)
        }
    }
}

func ayuDeletedMessageArchivePage(transaction: Transaction, peerId: PeerId, earlierThan anchor: MessageIndex?, mediaBox: MediaBox? = nil) -> AyuDeletedMessageArchivePage {
    let namespace = Namespaces.Message.Cloud
    guard anchor.map({ $0.id.peerId == peerId && $0.id.namespace == namespace }) ?? true else {
        return AyuDeletedMessageArchivePage(entries: [], searchableSnapshots: [], nextAnchor: nil, hasLocalSnapshots: false, isReadable: false)
    }
    let cacheId = ayuDeletedTextArchiveId(peerId)
    guard ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else {
        // Keep erasure available without decoding restricted photos or text.
        let canClear = transaction.retrieveItemCacheEntry(id: cacheId) != nil
        return AyuDeletedMessageArchivePage(entries: [], searchableSnapshots: [], nextAnchor: nil, hasLocalSnapshots: canClear, isReadable: false)
    }
    let cached = transaction.retrieveItemCacheEntry(id: cacheId)
    let archive = cached?.get(AyuDeletedTextArchive.self)
    guard cached == nil || archive != nil else {
        return AyuDeletedMessageArchivePage(entries: [], searchableSnapshots: [], nextAnchor: nil, hasLocalSnapshots: true, isReadable: false)
    }
    let stored = archive?.entries ?? []
    let snapshots = stored.filter { entry in
        entry.id.peerId == peerId && entry.id.namespace == namespace && entry.id.id > 0
            && !transaction.messageExists(id: entry.id)
    }

    // The legacy markers live inside history. The last inspected row is also the boundary for new snapshots,
    // so an older snapshot never precedes a legacy row on a later page.
    let pageSize = 200
    let upperBound = anchor ?? .upperBound(peerId: peerId, namespace: namespace)
    let messages = transaction.getMessages(
        peerId: peerId, namespace: namespace,
        from: upperBound, includeFrom: false,
        to: .lowerBound(peerId: peerId, namespace: namespace), limit: pageSize + 1
    )
    let page = messages.prefix(pageSize)
    let nextAnchor = messages.count > pageSize ? page.last?.index : nil
    var entries: [MessageId: AyuDeletedMessageArchiveEntry] = [:]
    for message in page {
        if let entry = ayuLegacyArchiveEntry(message, mediaBox: mediaBox) {
            entries[message.id] = entry
        }
    }

    for entry in snapshots where entry.index < upperBound && (nextAnchor.map { entry.index >= $0 } ?? true) {
        entries[entry.id] = entry
    }
    return AyuDeletedMessageArchivePage(entries: entries.values.sorted { $0.index > $1.index }, searchableSnapshots: snapshots, nextAnchor: nextAnchor, hasLocalSnapshots: !stored.isEmpty, isReadable: true)
}

func ayuClearDeletedMessageSnapshotsAndReadPage(transaction: Transaction, peerId: PeerId, mediaBox: MediaBox? = nil) -> AyuDeletedMessageArchivePage {
    ayuReplaceDeletedTextArchive(transaction: transaction, peerId: peerId, entry: nil)
    return ayuDeletedMessageArchivePage(transaction: transaction, peerId: peerId, earlierThan: nil, mediaBox: mediaBox)
}

private let ayuArchiveEncodingQueue = Queue(name: "Goldagram.ArchiveEncoding", qos: .userInitiated)

fileprivate struct AyuArchiveExportSource: Equatable {
    let snapshots: CodableEntry
    let edits: CodableEntry?
    let restored: Set<MessageId>
}

private func ayuArchiveExportSource(transaction: Transaction, accountPeerId: PeerId, peerId: PeerId, includeEdits: Bool) -> Result<AyuArchiveExportSource, AyuDeletedMessageArchiveExchangeError> {
    guard peerId != accountPeerId, !peerId.isTelegramNotifications, !peerId.isRepliesOrVerificationCodes,
          ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else {
        return .failure(.unavailableChat)
    }
    guard let cached = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peerId)) else {
        return .failure(.emptyArchive)
    }
    let edits = includeEdits ? transaction.retrieveItemCacheEntry(id: AyuDetachedEdits.key(peerId)) : nil
    guard let ids = cached.get(AyuSnapshotIds.self)?.scoped(to: peerId) else { return .failure(.invalidFormat) }
    let restored = ids.filter { transaction.messageExists(id: $0) }
    return .success(AyuArchiveExportSource(snapshots: cached, edits: edits, restored: restored))
}

private struct AyuPendingArchiveExport {
    let data: Data
    let ids: [MessageId]

    func validated(transaction: Transaction) -> Result<Data, AyuDeletedMessageArchiveExchangeError> {
        // Never export a snapshot masquerading as a current or 4033 row.
        guard !self.ids.contains(where: { transaction.messageExists(id: $0) }) else { return .failure(.unavailableChat) }
        return .success(self.data)
    }
}

private func ayuEncodeArchive(_ cached: AyuArchiveExportSource, accountPeerId: PeerId, peerId: PeerId, full: Bool, androidVersion: AyuAndroidRoomVersion? = nil) -> Result<AyuPendingArchiveExport, AyuDeletedMessageArchiveExchangeError> {
    guard let snapshots = cached.snapshots.get(AyuDeletedTextArchive.self)?.entries, snapshots.count <= ayuDeletedTextArchiveEntryLimit else {
        return .failure(.invalidFormat)
    }
    var versions: [MessageId: [AyuDeletedMessageArchiveDocument.Edit]] = [:]
    var editBudget = AyuDetachedEdits.byteLimit
    if let source = cached.edits {
        guard full, let history = source.get(AyuDetachedEdits.self) else { return .failure(.invalidFormat) }
        for message in history.messages {
            guard message.id.peerId == peerId, versions[message.id] == nil else { return .failure(.invalidFormat) }
            versions[message.id] = message.entries.sorted { $0.date < $1.date }.map {
                AyuDeletedMessageArchiveDocument.Edit($0)
            }
        }
    }
    var androidRows: [AyuAndroidRoomExport.Row] = []
    var records: [AyuDeletedMessageArchiveDocument.Record] = []
    var seen = Set<MessageId>()
    var remaining = ayuDeletedPhotoDataLimitPerChat
    for entry in snapshots where !cached.restored.contains(entry.id) {
        let hasText = !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasText || (androidVersion == nil && full && entry.hasAttachment) else { continue }
        guard entry.id.peerId == peerId, entry.id.namespace == Namespaces.Message.Cloud, entry.id.id > 0,
              entry.messageDate > 0, let deletionDate = entry.deletionDate, deletionDate > 0,
              entry.text.utf8.count <= ayuDeletedTextArchiveTextLimit, seen.insert(entry.id).inserted else {
            return .failure(.invalidFormat)
        }
        let details = full ? AyuDeletedMessageArchiveDocument.Details(entry) : nil
        if let details {
            guard details.isValid(remaining: &remaining) else { return .failure(.invalidFormat) }
            do {
                _ = try details.validatedAuthor(accountId: accountPeerId)
            } catch {
                return .failure(.invalidFormat)
            }
        }
        // Deletions use the phone clock, versions use server timestamps. An
        // exported deletion cannot predate the last version that it contains.
        let edits = versions[entry.id]
        let end = max(deletionDate, edits?.last?.date ?? deletionDate)
        let record = AyuDeletedMessageArchiveDocument.Record(messageId: entry.id.id, messageDate: entry.messageDate,
            deletionDate: end, text: entry.text, details: details, edits: edits)
        guard record.validEdits(remaining: &editBudget, media: &remaining, allowMedia: full) else { return .failure(.invalidFormat) }
        if androidVersion != nil {
            androidRows.append(.init(snapshot: entry, edits: edits?.map { $0.entry } ?? []))
        }
        records.append(record)
    }
    guard !records.isEmpty else {
        return .failure(.emptyArchive)
    }
    if let androidVersion {
        do {
            let bytes = try AyuAndroidRoomExport.encode(androidRows, accountId: accountPeerId, peerId: peerId, version: androidVersion)
            return .success(AyuPendingArchiveExport(data: bytes, ids: Array(seen)))
        } catch let error as AyuDeletedMessageArchiveExchangeError {
            return .failure(error)
        } catch {
            return .failure(.writeFailed)
        }
    }
    let hasEditMedia = records.contains(where: { $0.edits?.contains(where: { $0.attachmentDigest != nil }) == true })
    let document = AyuDeletedMessageArchiveDocument(
        format: full ? AyuDeletedMessageArchiveDocument.fullFormatName : AyuDeletedMessageArchiveDocument.formatName,
        version: full ? (hasEditMedia ? 3 : 2) : 1,
        accountId: String(accountPeerId.toInt64()), chatId: String(peerId.toInt64()), records: records
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let limit = full ? AyuDeletedMessageArchiveImport.maximumFileSize : AyuDeletedMessageArchiveImport.textFileSize
    guard let data = try? encoder.encode(document) else { return .failure(.writeFailed) }
    guard data.count <= limit else { return .failure(.fileTooLarge) }
    return .success(AyuPendingArchiveExport(data: data, ids: Array(seen)))
}

func ayuDeletedMessageArchiveExportData(transaction: Transaction, accountPeerId: PeerId, peerId: PeerId, full: Bool = false, includeEdits: Bool = false) -> Result<Data, AyuDeletedMessageArchiveExchangeError> {
    return ayuArchiveExportSource(transaction: transaction, accountPeerId: accountPeerId, peerId: peerId, includeEdits: full && includeEdits)
        .flatMap { ayuEncodeArchive($0, accountPeerId: accountPeerId, peerId: peerId, full: full) }
        .flatMap { $0.validated(transaction: transaction) }
}

func ayuArchiveImportAdditions(_ candidates: [AyuDeletedMessageArchiveEntry], snapshots: [AyuDeletedMessageArchiveEntry],
                               byteLimit: Int = ayuDeletedPhotoDataLimitPerChat,
                               snapshotEdits: [MessageId: [AyuEditHistoryEntry]] = [:], editBudget: Int = 0) -> [AyuDeletedMessageArchiveEntry] {
    let room = max(0, ayuDeletedTextArchiveEntryLimit - snapshots.count)
    var remaining = max(0, byteLimit - snapshots.reduce(0) { $0 + $1.attachmentSize })
    var remainingEdits = max(0, editBudget)
    var additions: [AyuDeletedMessageArchiveEntry] = []
    for item in candidates.sorted(by: { $0.index > $1.index }) {
        if additions.count == room { break }
        let bytes = item.attachmentSize + (snapshotEdits[item.id]?.reduce(0) { $0 + $1.mediaSize } ?? 0)
        // Reserve both budgets before accepting an ID. Otherwise the snapshot
        // would prevent a retry from ever restoring its missing revisions.
        let edits = snapshotEdits[item.id]?.reduce(0) { $0 + $1.text.utf8.count } ?? 0
        guard bytes <= remaining, edits <= remainingEdits else { continue }
        remaining -= bytes
        remainingEdits -= edits
        additions.append(item)
    }
    return additions.reversed()
}

func ayuApplyDeletedMessageArchiveImport(transaction: Transaction, accountPeerId: PeerId, peerId: PeerId, archive: AyuDeletedMessageArchiveImport, confirmed: AyuDeletedMessageArchiveImportSummary?, replacing: Bool = false) -> Result<AyuDeletedMessageArchiveImportSummary, AyuDeletedMessageArchiveExchangeError> {
    guard archive.accountId == accountPeerId, archive.chatId == peerId else {
        return .failure(.wrongChatOrAccount)
    }
    guard peerId != accountPeerId, !peerId.isTelegramNotifications, !peerId.isRepliesOrVerificationCodes,
          ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else {
        return .failure(.unavailableChat)
    }
    let cacheId = ayuDeletedTextArchiveId(peerId)
    let cached = transaction.retrieveItemCacheEntry(id: cacheId)
    let archiveData = cached?.get(AyuDeletedTextArchive.self)
    guard cached == nil || archiveData != nil else { return .failure(.invalidFormat) }
    let replace = confirmed?.previousArchive != nil || replacing
    let original = archiveData?.entries ?? []
    guard let currentHistory = AyuDetachedEdits.read(transaction, peerId: peerId) else { return .failure(.invalidFormat) }
    var previous: AyuArchiveExportSource?
    if replace {
        guard let cached, !original.isEmpty else { return .failure(.previewChanged) }
        let source = AyuArchiveExportSource(snapshots: cached,
            edits: transaction.retrieveItemCacheEntry(id: AyuDetachedEdits.key(peerId)), restored: [])
        if let confirmed, confirmed.previousArchive != source { return .failure(.previewChanged) }
        let ids = Set(original.map(\.id))
        guard ids.count == original.count, ids.allSatisfy({ $0.peerId == peerId && !transaction.messageExists(id: $0) }),
              currentHistory.messages.allSatisfy({ ids.contains($0.id) }) else { return .failure(.previewChanged) }
        previous = source
    }
    var snapshots = replace ? [] : original
    let history = replace ? AyuDetachedEdits() : currentHistory
    let preferences = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)
    let settings = preferences?.get(AyuSettings.self)
    guard preferences == nil || settings != nil else { return .failure(.invalidFormat) }
    let mediaLimit = max(0, (settings ?? .default).archiveMediaLimitBytes - history.mediaSize)
    var enriched: [AyuDeletedMessageArchiveEntry] = []
    var deferredFiles = 0
    // A second import may complete a previously imported caption. Require
    // the entire original snapshot, including its author, topic and dates.
    // Never replace an existing attachment. Stage edit changes separately.
    if let android = archive.android, !archive.selectedFiles.isEmpty {
        var available = mediaLimit - snapshots.reduce(0) { $0 + $1.attachmentSize }
        for entry in archive.entries where entry.hasAttachment {
            guard let name = archive.selectedFiles[entry.id], let original = android.attachments[name],
                  !original.text.isEmpty, let i = snapshots.firstIndex(where: { $0.id == entry.id }),
                  snapshots[i] == original, !transaction.messageExists(id: entry.id) else { continue }
            let cost = entry.attachmentSize
            guard cost <= available else {
                deferredFiles += 1
                continue
            }
            available -= cost
            snapshots[i] = entry
            enriched.append(entry)
        }
    }
    var unavailableIds = Set(snapshots.map(\.id))
    let candidates = archive.entries.filter { entry in
        // Do not restore a snapshot whose ID is still in live or legacy chat history.
        return unavailableIds.insert(entry.id).inserted && !transaction.messageExists(id: entry.id)
    }
    let additions = ayuArchiveImportAdditions(candidates, snapshots: snapshots, byteLimit: mediaLimit,
                                              snapshotEdits: archive.snapshotEdits, editBudget: history.remainingBytes)
    // Replacement affects only detached snapshots. Never write into a live chat.
    let allRevisions = archive.androidRevisions
    let addedIds = Set(additions.map(\.id))
    if replace && (additions.isEmpty || additions.count != archive.entries.count) {
        return .failure(.incompleteReplacement)
    }
    let revisions = replace ? allRevisions.filter { addedIds.contains($0.id) } : allRevisions
    let revisionIds = Set(revisions.map(\.id))
    let existingTargets = snapshots.filter { snapshot in
        // A newer database can contain missing text revisions even when no file
        // is selected. Require the exact same parent before merging any of them.
        guard revisionIds.contains(snapshot.id), !transaction.messageExists(id: snapshot.id),
              let android = archive.android else { return false }
        if archive.entries.contains(snapshot) { return true }
        // The parent file need not be picked again. If selected, its bytes
        // were compared above, so a mismatch must still suppress the merge.
        guard archive.selectedFiles[snapshot.id] == nil,
              let (name, original) = android.attachments.first(where: { $0.value.id == snapshot.id }) else { return false }
        switch original.filterType {
        case .photo:
            guard snapshot.photoData != nil, snapshot.file == nil else { return false }
        case .file:
            guard snapshot.file?.displayName == name, snapshot.photoData == nil else { return false }
        default:
            return false
        }
        return snapshot.messageDate == original.messageDate && snapshot.deletionDate == original.deletionDate
            && snapshot.threadId == original.threadId && snapshot.authorId == original.authorId
            && snapshot.text == original.text && snapshot.reactions == original.reactions
            && snapshot.metadata?.groupingKey == original.metadata?.groupingKey
    }
    let availableMedia = max(0, mediaLimit - (snapshots + additions).reduce(0) { $0 + $1.attachmentSize })
    let edits = AyuArchiveEditImportPlan(transaction: transaction, peerId: peerId, revisions: revisions,
                                         deleted: existingTargets + additions, snapshotEdits: archive.snapshotEdits, history: history,
                                         availableMedia: availableMedia,
                                         prepareWrites: confirmed != nil)
    for snapshot in additions where archive.snapshotEdits[snapshot.id] != nil {
        guard edits.additions[snapshot.id] == archive.snapshotEdits[snapshot.id] else { return .failure(.writeFailed) }
    }
    let totalEdits = allRevisions.count + archive.snapshotEdits.values.reduce(0) { $0 + $1.count }
    let skippedEdits = totalEdits - edits.additions.values.reduce(0) { $0 + $1.count }
    var matches = (additions + enriched).compactMap { entry -> String? in
        guard let name = archive.selectedFiles[entry.id] else { return nil }
        return "\(name) → №\(entry.id.id)"
    }
    for (name, revision) in archive.selectedRevisions.sorted(by: { $0.key < $1.key }) {
        guard edits.additions[revision.id]?.contains(where: {
            $0.date == revision.entry.date && $0.text == revision.entry.text &&
                $0.photo == revision.entry.photo && $0.file == revision.entry.file
        }) == true else { continue }
        let date = Date(timeIntervalSince1970: TimeInterval(revision.entry.date))
        let stamp = DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .medium)
        matches.append("\(name) → №\(revision.id.id) · правка \(stamp)")
    }
    let duplicates = archive.entries.count - candidates.count - enriched.count - deferredFiles
    let discarded = (archive.android?.skippedCount ?? 0) - archive.selectedWithoutText
    let summary = AyuDeletedMessageArchiveImportSummary(
        previousArchive: previous, replacingCount: replace ? original.count : 0,
        canOfferReplacement: !replace && !original.isEmpty && !archive.entries.isEmpty,
        additions: additions, enriched: enriched, edits: edits.additions, detachedEditIds: edits.detachedIds, androidFileMatches: matches,
        skippedCount: duplicates + discarded + skippedEdits,
        overCapacityCount: candidates.count - additions.count + deferredFiles
    )
    guard let confirmed else { return .success(summary) }
    guard confirmed == summary else { return .failure(.previewChanged) }
    if !additions.isEmpty || !enriched.isEmpty {
        guard let entry = CodableEntry(AyuDeletedTextArchive(entries: additions + snapshots)) else {
            return .failure(.writeFailed)
        }
        // All parsing, encoding and preview checks have succeeded. These writes
        // share one Postbox transaction, including removal of stale revisions.
        if replace { ayuClearDetachedEdits(transaction: transaction, peerId: peerId) }
        ayuReplaceDeletedTextArchive(transaction: transaction, peerId: peerId, entry: entry)
    }
    edits.apply(transaction: transaction)
    return .success(summary)
}

public struct AyuArchiveSearchHit: Equatable {
    public let index: EngineMessage.Index
    public let text: String

    public init(index: EngineMessage.Index, text: String) {
        self.index = index
        self.text = text
    }
}

private struct AyuArchivedAlbum: Hashable {
    let threadId: Int64?
    let key: Int64

    init?(_ item: AyuDeletedMessageArchiveEntry) {
        guard let key = item.metadata?.groupingKey else { return nil }
        self.threadId = item.threadId
        self.key = key
    }
}

func ayuArchiveSearchHits(entries: [AyuDeletedMessageArchiveEntry], peerId: EnginePeer.Id, threadId: Int64?, authorId: EnginePeer.Id?, term: String, types: EngineMessage.Tags?, filters: AyuMessageFilters, broadcast: Bool, includeAll: Bool = false, deferAlbumFiltering: ((EngineMessage.Id) -> Void)? = nil) -> [AyuArchiveSearchHit] {
    guard includeAll || !term.isEmpty || authorId != nil || types?.isEmpty == false else { return [] }
    var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters, peerId: peerId.toInt64()))
    var hiddenAlbums = Set<AyuArchivedAlbum>()
    var candidates: [AyuDeletedMessageArchiveEntry] = []
    for item in entries {
        guard item.id.peerId == peerId, item.id.namespace == Namespaces.Message.Cloud,
              threadId == nil || item.threadId == threadId else { continue }
        // A filtered sibling may have no matching caption or be of another
        // media type. Evaluate album visibility before narrowing the search.
        let metadata = AyuFilterMetadata(type: item.filterType, buttons: item.metadata?.hasButtons == true ? [""] : [])
        if evaluation.shouldHideSender(authorId: item.authorId?.toInt64(), chatId: peerId.toInt64(),
                                       forwardedAuthorId: item.metadata?.forwardedAuthorId, inlineBotId: item.metadata?.inlineBotId)
            || evaluation.shouldHide(text: item.text, metadata: metadata, isBroadcastChannel: broadcast) {
            if let album = AyuArchivedAlbum(item) {
                // In chat, a restored message supersedes its archived caption.
                // The caller observes these ids alongside visible siblings.
                if let deferAlbumFiltering {
                    deferAlbumFiltering(item.id)
                } else {
                    hiddenAlbums.insert(album)
                }
            }
            continue
        }
        guard authorId == nil || item.authorId == authorId, item.matchesArchiveQuery(term) else { continue }
        if let types, !types.isEmpty, item.searchTags.intersection(types).isEmpty { continue }
        candidates.append(item)
    }
    return candidates.compactMap { item -> AyuArchiveSearchHit? in
        if let album = AyuArchivedAlbum(item), hiddenAlbums.contains(album) { return nil }
        let title: String
        if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = item.text
        } else if case let .file(_, name, _)? = item.legacyAttachment {
            title = name ?? "Сохранённый файл"
        } else if let file = item.file {
            title = file.displayName ?? file.fileExtension.uppercased()
        } else {
            title = "Фото"
        }
        return AyuArchiveSearchHit(index: item.index, text: title)
    }
}

// Observe just the authors of matching group rows. A block change should not
// require another query, a second decode of media, or a request to Telegram.
func ayuVisibleArchiveSearchHits(postbox: Postbox, hits: [AyuArchiveSearchHit], entries: [AyuDeletedMessageArchiveEntry], hideBlockedGroupAuthors: Bool, coverage: AyuArchiveCoverage = .all) -> Signal<[AyuArchiveSearchHit], NoError> {
    guard !hits.isEmpty, coverage != .none else { return .single([]) }
    guard hideBlockedGroupAuthors || coverage != .all else { return .single(hits) }
    let hitIds = Set(hits.map { $0.index.id })
    var authorByMessage: [MessageId: PeerId] = [:]
    var botByMessage: [MessageId: Bool] = [:]
    var keys = Set<PostboxViewKey>()
    for entry in entries where hitIds.contains(entry.id) {
        guard let id = entry.authorId else { continue }
        authorByMessage[entry.id] = id
        guard id.namespace == Namespaces.Peer.CloudUser else { continue }
        if hideBlockedGroupAuthors { keys.insert(.cachedPeerData(peerId: id)) }
        if coverage != .all {
            if let flag = entry.metadata?.authorIsBot {
                botByMessage[entry.id] = flag
            } else {
                keys.insert(.basicPeer(id))
            }
        }
    }
    // Text-only imports may not identify the author. Match the chat's policy:
    // keep known channel senders, omit unknown senders while blocking is on.
    func visible(_ view: CombinedView?) -> [AyuArchiveSearchHit] {
        return hits.filter { hit in
            guard let author = authorByMessage[hit.index.id] else { return false }
            let peer = (view?.views[.basicPeer(author)] as? BasicPeerView)?.peer
            guard coverage.includes(authorId: author, recordedBot: botByMessage[hit.index.id], peer: peer) else { return false }
            guard hideBlockedGroupAuthors,
                  let data = view?.views[.cachedPeerData(peerId: author)] as? CachedPeerDataView,
                  let user = data.cachedPeerData as? CachedUserData else { return true }
            return !user.isBlocked
        }
    }
    guard !keys.isEmpty else { return .single(visible(nil)) }
    return postbox.combinedView(keys: Array(keys))
    |> map { visible($0) }
    |> distinctUntilChanged
}

private func ayuArchiveSearchPeer(transaction: Transaction, peerId: PeerId) -> (Peer, AyuSettings)? {
    guard let settings = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)?.get(AyuSettings.self),
          settings.archiveSearchInChats,
          let peer = ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId),
          ayuArchiveCoverage(peer, settings: settings, deletions: false) != .none else {
        return nil
    }
    return (peer, settings)
}

/// 4033 left ordinary history rows with an attribute, without an index.
/// Keep only their ids for this chat screen. The actual row and permissions
/// are checked again on every search, on changes, and before opening.
public final class AyuArchiveSearchIndex {
    private final class Scan {
        weak var owner: Postbox?
        let peerId: PeerId
        // Only the owner's serial Postbox transactions advance this cursor.
        var cursor: MessageIndex?
        var ids = Set<MessageId>()

        init(owner: Postbox, peerId: PeerId) {
            self.owner = owner
            self.peerId = peerId
            self.cursor = .upperBound(peerId: peerId, namespace: Namespaces.Message.Cloud)
        }
    }

    private let current = Atomic<Scan?>(value: nil)

    public init() {}

    enum Scope {
        case chatSearch
        case archive
    }

    func markerIds(postbox: Postbox, peerId: PeerId, scope: Scope) -> Signal<Set<MessageId>, NoError> {
        let scan = self.current.modify { current in
            if let current, current.owner === postbox, current.peerId == peerId { return current }
            return Scan(owner: postbox, peerId: peerId)
        }
        guard let scan else { return .single([]) }

        // One small transaction per page. Cancelling a query stops scheduling
        // new pages. The next query resumes at the last inspected row.
        let page = postbox.transaction { transaction -> (complete: Bool, ids: Set<MessageId>) in
            switch scope {
            case .chatSearch:
                guard ayuArchiveSearchPeer(transaction: transaction, peerId: peerId) != nil else { return (true, []) }
            case .archive:
                // Opening the archive explicitly does not require enabling
                // archived results in the ordinary chat search.
                guard ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else { return (true, []) }
            }
            guard let from = scan.cursor else { return (true, scan.ids) }
            let limit = 128
            let namespace = Namespaces.Message.Cloud
            let messages = transaction.getMessages(peerId: peerId, namespace: namespace, from: from, includeFrom: false,
                                                   to: .lowerBound(peerId: peerId, namespace: namespace), limit: limit)
            for message in messages where message.ayuDeletedDate != nil {
                scan.ids.insert(message.id)
            }
            if messages.count == limit, let last = messages.last?.index, last < from {
                scan.cursor = last
                return (false, [])
            }
            scan.cursor = nil
            return (true, scan.ids)
        }
        return page
        |> restart
        // Emit an empty id set while scanning to show 13.5 snapshots right
        // away. A completed cursor goes directly to the combined result.
        |> take(until: { result in
            // The archive already displays its first page during this scan.
            return SignalTakeAction(passthrough: scope == .chatSearch || result.complete, complete: result.complete)
        })
        |> map { $0.ids }
        |> distinctUntilChanged
    }
}

private let ayuArchiveSearchQueue = Queue(name: "Goldagram.ArchiveSearch", qos: .userInitiated)

// Keep only the fields used by ayuArchiveSearchHits. File bytes and photo
// thumbnails can occupy 32 MiB and must not live as long as an open search.
private extension AyuArchivedFile {
    init(searchMetadata: AyuArchiveSearchSnapshots.File) throws {
        guard let kind = Kind(rawValue: searchMetadata.kind) else { throw AyuDeletedMessageArchiveExchangeError.invalidFormat }
        self.id = searchMetadata.id
        self.kind = kind
        self.mimeType = searchMetadata.mimeType
        self.displayName = searchMetadata.displayName
        self.bytes = Data()
    }
}

private struct AyuArchiveSearchSnapshots: Decodable {
    struct File: Decodable {
        let id: Int64
        let kind: String
        let mimeType: String
        let displayName: String?
    }

    struct Row: Decodable {
        enum Keys: String, CodingKey {
            case id, text, messageDate, threadId, authorId, metadata, file, photoData, photoPreview
        }

        let entry: AyuDeletedMessageArchiveEntry

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            let file = try values.decodeIfPresent(File.self, forKey: .file)
            let hasPhoto = values.contains(.photoData) || values.contains(.photoPreview)
            self.entry = try AyuDeletedMessageArchiveEntry(
                id: values.decode(MessageId.self, forKey: .id), text: values.decode(String.self, forKey: .text),
                deletionDate: nil, messageDate: values.decode(Int32.self, forKey: .messageDate),
                photoData: hasPhoto ? Data() : nil, threadId: values.decodeIfPresent(Int64.self, forKey: .threadId),
                authorId: values.decodeIfPresent(PeerId.self, forKey: .authorId),
                file: file.map { try AyuArchivedFile(searchMetadata: $0) },
                metadata: values.decodeIfPresent(AyuArchivedSearchMetadata.self, forKey: .metadata)
            )
        }
    }

    let entries: [Row]
}

private struct AyuArchiveSearchSource {
    let snapshots: [AyuDeletedMessageArchiveEntry]
    let filters: AyuMessageFilters
    let broadcast: Bool
    let hideBlocked: Bool
    let coverage: AyuArchiveCoverage
}

private func ayuArchiveSearchSource(postbox: Postbox, peerId: PeerId, threadId: Int64?) -> Signal<AyuArchiveSearchSource?, NoError> {
    return postbox.transaction { transaction -> (CodableEntry?, AyuMessageFilters, Bool, Bool, AyuArchiveCoverage)? in
        guard let (peer, settings) = ayuArchiveSearchPeer(transaction: transaction, peerId: peerId) else { return nil }
        var broadcast = false
        if let channel = peer as? TelegramChannel, case .broadcast = channel.info { broadcast = true }
        let group = peer is TelegramGroup || (peer is TelegramChannel && !broadcast)
        let stored = transaction.getPreferencesEntry(key: PreferencesKeys.ayuMessageFilters)
        let filters = stored?.get(AyuMessageFilters.self)
        guard stored == nil || filters != nil else { return nil }
        return (transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peerId)), filters ?? AyuMessageFilters(),
                broadcast, group && settings.hideMessagesFromBlockedUsers, ayuArchiveCoverage(peer, settings: settings, deletions: false))
    }
    |> deliverOn(ayuArchiveSearchQueue)
    |> map { input -> AyuArchiveSearchSource? in
        guard let (raw, filters, broadcast, hideBlocked, coverage) = input else { return nil }
        var seen = Set<MessageId>()
        let rows = raw?.get(AyuArchiveSearchSnapshots.self)?.entries ?? []
        let snapshots = rows.compactMap { row -> AyuDeletedMessageArchiveEntry? in
            let item = row.entry
            guard item.id.peerId == peerId, item.id.namespace == Namespaces.Message.Cloud, item.id.id > 0,
                  threadId == nil || item.threadId == threadId, seen.insert(item.id).inserted else { return nil }
            return item
        }
        return AyuArchiveSearchSource(snapshots: snapshots, filters: filters, broadcast: broadcast, hideBlocked: hideBlocked, coverage: coverage)
    }
}

private func ayuArchiveMatches(postbox: Postbox, peerId: PeerId, threadId: Int64?, authorId: PeerId?, term: String, types: MessageTags?, ids: Set<MessageId>, source: AyuArchiveSearchSource) -> Signal<[AyuArchiveSearchHit], NoError> {
    // Include nonmatching snapshots: a different part of a matching album
    // can return to history with a corrected caption or disappear again.
    let watched = ids.union(source.snapshots.map(\.id))
    guard !watched.isEmpty else { return .single([]) }
    let key = PostboxViewKey.messages(watched)
    return postbox.combinedView(keys: [key])
    |> deliverOn(ayuArchiveSearchQueue)
    |> mapToSignal { view -> Signal<[AyuArchiveSearchHit], NoError> in
        guard let live = view.views[key] as? MessagesView else { return .single([]) }
        var entries = source.snapshots.filter { live.messages[$0.id] == nil }
        var restored: [EngineMessage] = []
        for message in live.messages.values where message.id.peerId == peerId {
            if let legacy = ayuLegacyArchiveEntry(message, mediaBox: postbox.mediaBox) {
                entries.append(legacy)
            } else if message.groupingKey != nil, message.ayuDeletedDate == nil {
                restored.append(EngineMessage(message))
            }
        }
        if !restored.isEmpty && source.filters.hasEnabledRules {
            var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: source.filters, peerId: peerId.toInt64()))
            var hidden: [Int64: Set<Int64?>] = [:]
            for message in restored {
                guard let group = message.groupingKey, threadId == nil || message.ayuFilterThreadId == threadId,
                      evaluation.shouldHideMessage(message, isBroadcastChannel: source.broadcast) else { continue }
                hidden[group, default: []].insert(message.ayuFilterThreadId)
            }
            entries.removeAll { item in
                guard let group = item.metadata?.groupingKey else { return false }
                return hidden[group]?.contains(item.threadId) == true
            }
        }
        let hits = ayuArchiveSearchHits(entries: entries, peerId: peerId, threadId: threadId, authorId: authorId,
                                        term: term, types: types, filters: source.filters, broadcast: source.broadcast).sorted { $0.index < $1.index }
        return ayuVisibleArchiveSearchHits(postbox: postbox, hits: hits, entries: entries,
                                           hideBlockedGroupAuthors: source.hideBlocked, coverage: source.coverage)
    }
}

func ayuArchiveSearchResults(postbox: Postbox, peerId: PeerId, threadId: Int64?, authorId: PeerId?, term: String, types: MessageTags?, legacyIndex: AyuArchiveSearchIndex) -> Signal<[AyuArchiveSearchHit], NoError> {
    let key = ayuDeletedTextArchiveId(peerId, observer: true)
    var keys: [PostboxViewKey] = [
        .cachedItem(key), .basicPeer(peerId),
        .preferences(keys: Set([PreferencesKeys.ayuSettings, PreferencesKeys.ayuMessageFilters]))
    ]
    if peerId.namespace == Namespaces.Peer.CloudUser { keys.append(.cachedPeerData(peerId: peerId)) }
    return postbox.combinedView(keys: keys)
    |> mapToSignal { _ -> Signal<[AyuArchiveSearchHit], NoError> in
        return ayuArchiveSearchSource(postbox: postbox, peerId: peerId, threadId: threadId)
        |> mapToSignal { source -> Signal<[AyuArchiveSearchHit], NoError> in
            guard let source else { return .single([]) }
            return legacyIndex.markerIds(postbox: postbox, peerId: peerId, scope: .chatSearch)
            |> mapToSignal { ids -> Signal<[AyuArchiveSearchHit], NoError> in
                return ayuArchiveMatches(postbox: postbox, peerId: peerId, threadId: threadId, authorId: authorId, term: term, types: types, ids: ids, source: source)
            }
        }
    }
    |> distinctUntilChanged
}

func ayuArchiveChanges(postbox: Postbox, peerId: PeerId) -> Signal<Bool, NoError> {
    return postbox.combinedView(keys: [.peer(peerId: peerId, components: [.cachedData])])
    |> mapToSignal { _ in
        return postbox.transaction { transaction in
            return ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil
        }
    }
    |> distinctUntilChanged
    |> mapToSignal { readable -> Signal<Bool, NoError> in
        let key = ayuDeletedTextArchiveId(peerId, observer: true)
        return postbox.combinedView(keys: [.cachedItem(key)])
        |> mapToSignal { _ -> Signal<Bool, NoError> in
            guard readable else { return .single(false) }
            return postbox.transaction { transaction -> Set<MessageId> in
                guard ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else { return [] }
                let archive = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(peerId))
                return archive?.get(AyuSnapshotIds.self)?.scoped(to: peerId) ?? []
            }
            |> mapToSignal { ids -> Signal<Bool, NoError> in
                guard !ids.isEmpty else { return .single(true) }
                // A sync can restore a message without changing the archive.
                // Reload only when an id enters or leaves the live history.
                let messages = PostboxViewKey.messages(ids)
                return postbox.combinedView(keys: [messages])
                |> map { view -> Set<MessageId> in
                    guard let live = view.views[messages] as? MessagesView else { return [] }
                    return Set(live.messages.keys)
                }
                |> distinctUntilChanged
                |> map { _ in true }
            }
        }
    }
}

// A 4033 row is a live history message. Clearing the history or replacing a
// marker does not update the separate snapshot collection watched above.
func ayuObservedLegacyArchiveRows(postbox: Postbox, peerId: PeerId, ids: Set<MessageId>) -> Signal<[MessageId: AyuDeletedMessageArchiveEntry], NoError> {
    let scopedIds = ids.filter { $0.peerId == peerId && $0.namespace == Namespaces.Message.Cloud }
    guard !scopedIds.isEmpty else { return .single([:]) }
    return postbox.combinedView(keys: [.messages(scopedIds), .peer(peerId: peerId, components: [.cachedData])])
    |> mapToSignal { _ in
        return postbox.transaction { transaction -> [MessageId: AyuDeletedMessageArchiveEntry] in
            guard ayuAccessibleArchivePeer(transaction: transaction, peerId: peerId) != nil else { return [:] }
            var result: [MessageId: AyuDeletedMessageArchiveEntry] = [:]
            for id in scopedIds {
                guard let message = transaction.getMessage(id) else { continue }
                result[id] = ayuLegacyArchiveEntry(message, mediaBox: postbox.mediaBox)
            }
            return result
        }
    }
    |> distinctUntilChanged
}

public extension TelegramEngine {
    func ayuArchiveMarkerIds(peerId: EnginePeer.Id, index: AyuArchiveSearchIndex) -> Signal<Set<EngineMessage.Id>, NoError> {
        return index.markerIds(postbox: self.account.postbox, peerId: peerId, scope: .archive)
    }

    func ayuLegacyArchiveRows(peerId: EnginePeer.Id, ids: Set<EngineMessage.Id>) -> Signal<[EngineMessage.Id: AyuDeletedMessageArchiveEntry], NoError> {
        return ayuObservedLegacyArchiveRows(postbox: self.account.postbox, peerId: peerId, ids: ids)
    }

    func ayuArchiveUpdates(peerId: EnginePeer.Id) -> Signal<Bool, NoError> {
        return ayuArchiveChanges(postbox: self.account.postbox, peerId: peerId)
    }

    func ayuArchivedAttachment(id: EngineMessage.Id, editDate: Int32? = nil, fileId: Int64, legacy: Bool = false) -> Signal<AyuArchivedFile?, NoError> {
        return self.account.postbox.transaction { transaction -> AyuArchivedFile? in
            if legacy {
                guard editDate == nil else { return nil }
                return ayuLegacyArchivedFile(transaction: transaction, id: id, fileId: fileId, mediaBox: self.account.postbox.mediaBox)
            }
            guard id.namespace == Namespaces.Message.Cloud,
                  ayuAccessibleArchivePeer(transaction: transaction, peerId: id.peerId) != nil else { return nil }
            let file: AyuArchivedFile?
            if let editDate {
                file = ayuArchivedEditFile(transaction: transaction, id: id, date: editDate, fileId: fileId)
            } else {
                guard !transaction.messageExists(id: id) else { return nil }
                let archive = transaction.retrieveItemCacheEntry(id: ayuDeletedTextArchiveId(id.peerId))?.get(AyuDeletedTextArchive.self)
                file = archive?.entries.first(where: { $0.id == id })?.file
            }
            guard let file, file.id == fileId, !file.bytes.isEmpty, file.bytes.count <= ayuDeletedPhotoDataLimit else { return nil }
            return file
        }
    }

    // Keep references to archived media and text out of server search state.
    func ayuArchiveSearch(peerId: EnginePeer.Id, threadId: Int64?, authorId: EnginePeer.Id?, query: String, types: EngineMessage.Tags? = nil, legacyIndex: AyuArchiveSearchIndex = AyuArchiveSearchIndex()) -> Signal<[AyuArchiveSearchHit], NoError> {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty || authorId != nil || types?.isEmpty == false,
              peerId != self.account.peerId, peerId.namespace != Namespaces.Peer.SecretChat else {
            return .single([])
        }
        return ayuArchiveSearchResults(postbox: self.account.postbox, peerId: peerId, threadId: threadId,
                                       authorId: authorId, term: term, types: types, legacyIndex: legacyIndex)
    }

    /// Reads one retained photo after rechecking the current chat's access in this account.
    func ayuDeletedMessagePhoto(peerId: EnginePeer.Id, id: EngineMessage.Id, legacyPhotoId: Int64? = nil) -> Signal<Data?, NoError> {
        return self.account.postbox.transaction { transaction in
            return ayuDeletedMessagePhotoData(transaction: transaction, peerId: peerId, id: id, legacyPhotoId: legacyPhotoId, mediaBox: self.account.postbox.mediaBox)
        }
    }

    func ayuDeletedMessageArchive(peerId: EnginePeer.Id, earlierThan anchor: EngineMessage.Index?) -> Signal<AyuDeletedMessageArchivePage, NoError> {
        return self.account.postbox.transaction { transaction in
            return ayuDeletedMessageArchivePage(transaction: transaction, peerId: peerId, earlierThan: anchor, mediaBox: self.account.postbox.mediaBox)
        }
    }

    func ayuClearDeletedMessageArchiveSnapshots(peerId: EnginePeer.Id) -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            ayuReplaceDeletedTextArchive(transaction: transaction, peerId: peerId, entry: nil)
        }
        |> ignoreValues
    }

    func ayuExportDeletedMessageArchive(peerId: EnginePeer.Id, full: Bool = false, includeEdits: Bool = false, androidVersion: AyuAndroidRoomVersion? = nil, backupFor: AyuDeletedMessageArchiveImportSummary? = nil) -> Signal<Result<Data, AyuDeletedMessageArchiveExchangeError>, NoError> {
        let postbox = self.account.postbox
        let accountId = self.account.peerId
        return postbox.transaction { transaction in
            return ayuArchiveExportSource(transaction: transaction, accountPeerId: accountId, peerId: peerId, includeEdits: full && includeEdits)
        }
        |> deliverOn(ayuArchiveEncodingQueue)
        |> mapToSignal { source -> Signal<Result<Data, AyuDeletedMessageArchiveExchangeError>, NoError> in
            let cached: AyuArchiveExportSource
            switch source {
            case let .failure(error): return .single(.failure(error))
            case let .success(value): cached = value
            }
            if let backupFor {
                guard full, includeEdits, androidVersion == nil, backupFor.previousArchive == cached else {
                    return .single(.failure(.previewChanged))
                }
            }
            let encoded = ayuEncodeArchive(cached, accountPeerId: accountId, peerId: peerId, full: full, androidVersion: androidVersion)
            if let backupFor, case let .success(pending) = encoded {
                // Refuse to replace if any row would be absent from the recovery file.
                guard pending.ids.count == backupFor.replacingCount,
                      let decoded = try? AyuDeletedMessageArchiveImport(data: pending.data, accountPeerId: accountId, peerId: peerId),
                      Set(decoded.entries.map(\.id)) == Set(pending.ids) else { return .single(.failure(.incompleteReplacement)) }
            }
            return postbox.transaction { transaction -> Result<Data, AyuDeletedMessageArchiveExchangeError> in
                return ayuArchiveExportSource(transaction: transaction, accountPeerId: accountId, peerId: peerId, includeEdits: full && includeEdits)
                    .flatMap { current in
                        guard current == cached else { return .failure(.previewChanged) }
                        return encoded.flatMap { $0.validated(transaction: transaction) }
                    }
            }
        }
    }

    func ayuPreviewDeletedMessageArchiveImport(peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, replacing: Bool = false) -> Signal<Result<AyuDeletedMessageArchiveImportSummary, AyuDeletedMessageArchiveExchangeError>, NoError> {
        return self.account.postbox.transaction { transaction in
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: self.account.peerId, peerId: peerId, archive: archive, confirmed: nil, replacing: replacing)
        }
    }

    func ayuImportDeletedMessageArchive(peerId: EnginePeer.Id, archive: AyuDeletedMessageArchiveImport, confirmed: AyuDeletedMessageArchiveImportSummary) -> Signal<Result<AyuDeletedMessageArchiveImportSummary, AyuDeletedMessageArchiveExchangeError>, NoError> {
        return self.account.postbox.transaction { transaction in
            return ayuApplyDeletedMessageArchiveImport(transaction: transaction, accountPeerId: self.account.peerId, peerId: peerId, archive: archive, confirmed: confirmed)
        }
    }
}
