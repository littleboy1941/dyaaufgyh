import AccountContext
import Display
import Foundation
import ItemListUI
import PeerNameColorItem
import PresentationDataUtils
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData

private enum AyuLocalProfileColorTarget: Int32, CaseIterable {
    case name
    case cover

    var title: String {
        switch self {
        case .name: return "Цвет имени"
        case .cover: return "Цвет обложки"
        }
    }

    var mode: PeerNameColorItem.Mode {
        switch self {
        case .name: return .name
        case .cover: return .profile
        }
    }

    func availableColors(_ colors: PeerNameColors) -> [Int32: PeerNameColors.Colors] {
        switch self {
        case .name: return colors.colors
        case .cover: return colors.profileColors
        }
    }
}

private enum AyuProfileEmojiTarget: Int32, CaseIterable {
    case status
    case cover
    case reply

    var title: String {
        switch self {
        case .status: return "Эмодзи-статус"
        case .cover: return "Узор обложки"
        case .reply: return "Узор ответов"
        }
    }
}

private struct AyuProfileSelection: Equatable {
    let name: PeerNameColor?
    let cover: PeerNameColor?
    let status: Int64?
    let pattern: Int64?
    let reply: Int64?
}

private struct AyuProfileActions {
    let update: (AyuLocalProfileColorTarget, PeerNameColor?) -> Void
    let show: (AyuProfileEmojiTarget) -> Void
    let choose: (AyuProfileEmojiTarget, Int64?) -> Void
}

private enum AyuLocalProfileColorEntry: ItemListNodeEntry {
    case header(AyuLocalProfileColorTarget)
    case palette(AyuLocalProfileColorTarget, PeerNameColors, PeerNameColor?)
    case reset(AyuLocalProfileColorTarget)
    case info(String)
    case emojiTarget(AyuProfileEmojiTarget, String)
    case emojiChoice(Int32, AyuProfileEmojiTarget, Int64?, String)

    var section: ItemListSectionId {
        switch self {
        case let .header(target), let .palette(target, _, _), let .reset(target): return target.rawValue
        case .info: return 2
        case .emojiTarget: return 3
        case .emojiChoice: return 4
        }
    }

    var stableId: Int32 {
        switch self {
        case let .header(target): return target.rawValue * 3
        case let .palette(target, _, _): return target.rawValue * 3 + 1
        case let .reset(target): return target.rawValue * 3 + 2
        case .info: return 6
        case let .emojiTarget(target, _): return 7 + target.rawValue
        case let .emojiChoice(index, _, _, _): return 7 + Int32(AyuProfileEmojiTarget.allCases.count) + index
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! AyuProfileActions
        let update = actions.update
        switch self {
        case let .emojiTarget(target, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: target.title, label: label, sectionId: self.section, style: .blocks, action: { actions.show(target) })
        case let .emojiChoice(_, target, id, label):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: label, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { actions.choose(target, id) })
        case let .header(target):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: target.title, sectionId: self.section)
        case let .palette(target, colors, selection):
            return PeerNameColorItem(
                theme: presentationData.theme,
                systemStyle: .glass,
                colors: colors,
                mode: target.mode,
                currentColor: selection,
                updated: { color in
                    if let color, target.availableColors(colors)[color.rawValue] != nil {
                        update(target, color)
                    }
                },
                sectionId: self.section,
                strings: presentationData.strings
            )
        case let .reset(target):
            let title = target == .name ? "Вернуть имя к цвету Telegram" : "Вернуть обложку к цвету Telegram"
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { update(target, nil) })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func ayuLocalProfileColorController(context: AccountContext) -> ViewController {
    let update: (AyuLocalProfileColorTarget, PeerNameColor?) -> Void = { target, color in
        switch target {
        case .name:
            let _ = context.engine.ayuUpdateOwnProfileNameColor(color).startStandalone()
        case .cover:
            let _ = context.engine.ayuUpdateOwnProfileCoverColor(color).startStandalone()
        }
    }
    let colors = combineLatest(
        context.engine.accountData.observeAvailableColorOptions(scope: .replies),
        context.engine.accountData.observeAvailableColorOptions(scope: .profile)
    )
    |> map { replies, profiles -> PeerNameColors in
        return PeerNameColors.with(availableReplyColors: replies.ayuSelectableProfileColors, availableProfileColors: profiles.ayuSelectableProfileColors)
    }
    |> distinctUntilChanged
    let selected = context.engine.ayuOwnProfileSettings()
    |> map { settings, status, pattern -> AyuProfileSelection in
        let peerId = context.account.peerId
        return AyuProfileSelection(
            name: settings.ayuOwnProfileNameColor(for: peerId),
            cover: settings.ayuOwnProfileCoverColor(for: peerId),
            status: status,
            pattern: pattern,
            reply: settings.ayuOwnReplyPattern(for: peerId)
        )
    }
    |> distinctUntilChanged
    let expanded = ValuePromise<AyuProfileEmojiTarget?>(nil, ignoreRepeated: true)
    weak var controller: ItemListController?
    let applyEmoji: (AyuProfileEmojiTarget, Int64?, Int32?) -> Void = { target, id, duration in
        let expiry = duration.map { Int32(clamping: Int64(Date().timeIntervalSince1970) + Int64($0)) }
        let _ = context.engine.ayuUpdateSettings { previous in
            var settings = previous
            if target == .reply {
                settings.ayuSetReplyPattern(id)
            } else {
                settings.ayuSetProfileEmoji(status: target == .status, id: id, expiresAt: expiry)
            }
            return settings
        }.startStandalone()
        expanded.set(nil)
    }
    let actions = AyuProfileActions(update: update, show: { target in
        expanded.set(target)
    }, choose: { target, id in
        guard target == .status, let id else {
            applyEmoji(target, id, nil)
            return
        }
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        // Same preset intervals as EmojiStatusPreviewScreen.
        let intervals: [Int32] = [3600, 7200, 28800, 172800]
        var choices = [TextAlertAction(type: .defaultAction, title: "Бессрочно", action: { applyEmoji(.status, id, nil) })]
        for duration in intervals {
            choices.append(TextAlertAction(type: .genericAction, title: setTimeoutForIntervalString(strings: strings, value: duration), action: {
                applyEmoji(.status, id, duration)
            }))
        }
        choices.append(TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}))
        controller?.present(textAlertController(context: context, title: "Эмодзи-статус", text: "На какой срок установить статус на этом устройстве?", actions: choices, actionLayout: .vertical), in: .window(.root))
    })
    let icons = context.engine.stickers.loadedStickerPack(reference: .iconStatusEmoji, forceActualized: false)
    |> map { pack -> [(Int64, String)] in
        guard case let .result(_, items, _) = pack else { return [] }
        return items.enumerated().map { index, item in
            let file = item.file._parse()
            return (file.fileId.id, (item.file.customEmojiAlt ?? "✦") + "  ·  " + String(index + 1))
        }
    }
    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, colors, selected, expanded.get(), icons)
    |> map { presentationData, colors, selected, expanded, icons -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let presentation = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(presentationData: presentation, title: .text("Цвет своего профиля"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        var entries: [AyuLocalProfileColorEntry] = []
        for target in AyuLocalProfileColorTarget.allCases {
            let selection = target == .name ? selected.name : selected.cover
            let hasPalette = !target.availableColors(colors).isEmpty
            if hasPalette || selection != nil {
                entries.append(.header(target))
            }
            if hasPalette {
                entries.append(.palette(target, colors, selection))
            }
            if selection != nil {
                entries.append(.reset(target))
            }
        }
        let info = colors.profileDisplayOrder.isEmpty
            ? "Цвет имени виден на этом устройстве в разделе «Мой профиль». Палитра обложки пока недоступна."
            : "Выбранные цвета видны только на этом устройстве в разделе «Мой профиль»."
        entries.append(.info(info + " Для узора обложки выберите её цвет. В ответах на ваши сообщения видны цвет имени и узор ответов. Изменения видны только вам."))
        for target in AyuProfileEmojiTarget.allCases {
            let id: Int64?
            switch target {
            case .status: id = selected.status
            case .cover: id = selected.pattern
            case .reply: id = selected.reply
            }
            let label = icons.first(where: { $0.0 == id })?.1 ?? (id == nil ? "Telegram" : "Свой")
            entries.append(.emojiTarget(target, label))
        }
        if let expanded {
            entries.append(.emojiChoice(0, expanded, nil, "Вернуть значение Telegram"))
            for (index, item) in icons.enumerated() {
                entries.append(.emojiChoice(Int32(index + 1), expanded, item.0, item.1))
            }
        }
        let listState = ItemListNodeState(presentationData: presentation, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}
