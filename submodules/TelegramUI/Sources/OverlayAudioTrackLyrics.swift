import AVFoundation
import AccountContext
import Display
import Foundation
import ItemListUI
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

enum OverlayAudioTrackLyrics: Equatable {
    case text(String)
    case notDownloaded
    case unavailable
}

func overlayAudioCanShowLyrics(_ message: EngineRawMessage) -> Bool {
    return message.id.namespace == Namespaces.Message.Cloud
        && [Namespaces.Peer.CloudUser, Namespaces.Peer.CloudGroup, Namespaces.Peer.CloudChannel].contains(message.id.peerId.namespace)
        && !message.isCopyProtected()
        && !message.containsSecretMedia
        && !message.isEphemeral
        && !message.isSelfExpiring
        && !message.attributes.contains(where: { $0 is RestrictedContentMessageAttribute })
        && !message.media.contains(where: { $0 is TelegramMediaPaidContent })
}

func overlayAudioTrackLyrics(engine: TelegramEngine, file: TelegramMediaFile) -> Signal<OverlayAudioTrackLyrics, NoError> {
    return engine.resources.data(resource: EngineMediaResource(file.resource), attemptSynchronously: true)
    |> take(1)
    |> mapToSignal { data -> Signal<OverlayAudioTrackLyrics, NoError> in
        guard data.isComplete else {
            return .single(.notDownloaded)
        }
        return Signal { subscriber in
            let task = Task {
                let lyrics = await readOverlayAudioTrackLyrics(data: data, fileName: file.fileName ?? "track")
                if !Task.isCancelled {
                    subscriber.putNext(lyrics.map(OverlayAudioTrackLyrics.text) ?? .unavailable)
                    subscriber.putCompletion()
                }
            }
            return ActionDisposable { task.cancel() }
        }
    }
}

private func readOverlayAudioTrackLyrics(data: EngineMediaResource.ResourceData, fileName: String) async -> String? {
    guard !Task.isCancelled, let lease = data.lease(fileName: fileName) else {
        return nil
    }
    defer { withExtendedLifetime(lease) {} }

    let asset = AVURLAsset(url: URL(fileURLWithPath: lease.path))
    if let value = try? await asset.load(.lyrics), let lyrics = normalizedOverlayAudioLyrics(value) {
        return lyrics
    }
    guard !Task.isCancelled, let metadata = try? await asset.load(.metadata) else {
        return nil
    }
    for item in metadata where item.identifier == .id3MetadataUnsynchronizedLyric || item.identifier == .iTunesMetadataLyrics {
        if let value = try? await item.load(.stringValue), let lyrics = normalizedOverlayAudioLyrics(value) {
            return lyrics
        }
    }
    return nil
}

private func normalizedOverlayAudioLyrics(_ value: String) -> String? {
    let text = value.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
        return nil
    }
    let prefix = text.prefix(16_384)
    return prefix.endIndex == text.endIndex ? text : String(prefix) + "…"
}

private struct OverlayAudioLyricsEntry: ItemListNodeEntry {
    let text: String
    let section: ItemListSectionId = 0
    let stableId = 0

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        return ItemListMultilineTextItem(presentationData: presentationData, text: self.text, enabledEntityTypes: [], sectionId: self.section, style: .blocks)
    }
}

func overlayAudioTrackLyricsController(context: AccountContext, lyrics: String) -> ViewController {
    weak var controller: ItemListController?
    let signal = context.sharedContext.presentationData
    |> map { presentationData -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let close = ItemListNavigationButton(content: .text(presentationData.strings.Common_Close), style: .regular, enabled: true, action: {
            controller?.dismiss()
        })
        let state = ItemListControllerState(presentationData: presentation, title: .text("Текст песни"), leftNavigationButton: close, rightNavigationButton: nil, backNavigationButton: nil)
        let list = ItemListNodeState(presentationData: presentation, entries: [OverlayAudioLyricsEntry(text: lyrics)], style: .blocks, animateChanges: false)
        return (state, (list, Void()))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}
