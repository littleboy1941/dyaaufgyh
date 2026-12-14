import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ChatControllerInteraction
import ChatPresentationInterfaceState
import ChatMessageItem
import ChatMessageItemCommon
import ChatMessageItemImpl
import LocalizedPeerData
import SettingsUI
import TextFormat

extension ChatPresentationInterfaceState {
    // The preview and the open chat share a history node. A preview is also
    // rotated, and its message presentation data is not marked as a preview.
    func ayuAllowsArchiveRows(accountPeerId: EnginePeer.Id, location: ChatLocation) -> Bool {
        guard self.accountPeerId == accountPeerId, let peerId = location.ayuFilterPeerId,
              peerId != accountPeerId, self.chatLocation.ayuFilterPeerId == peerId,
              self.chatLocation.threadId == location.threadId, self.historyFilter == nil,
              case .standard(.default) = self.mode, !self.isNotAccessible,
              !self.copyProtectionEnabled, !self.myCopyProtectionEnabled else { return false }
        switch self.subject {
        case nil, .message?: return true
        default: return false
        }
    }
}

// Intentionally not ChatMessageItem. The history must not send read receipts,
// translations, reactions, link previews or replies for a local archive row.
final class AyuChatArchiveItem: ListViewItem, ChatHistoryItemWithHeaders {
    let row: AyuChatArchiveRow
    let presentationData: ChatPresentationData
    let header: ChatMessageDateHeader
    let showSeconds: Bool
    let appearance: AyuDeletedAppearance
    private let context: AccountContext
    private let controllerInteraction: ChatControllerInteraction
    private let threadId: Int64?
    private let openDisposable = MetaDisposable()

    var headers: [ListViewItemHeader] { [self.header] }

    // Same date-boundary behavior as the conversation's other separators.
    var neighborDescriptor: AnyEquatable {
        return AnyEquatable(ChatHistoryItemNeighbor.replyCount(dateHeaderId: self.header.id))
    }

    init(row: AyuChatArchiveRow, threadId: Int64?, presentationData: ChatPresentationData, context: AccountContext, controllerInteraction: ChatControllerInteraction, showSeconds: Bool, appearance: AyuDeletedAppearance) {
        self.row = row
        self.threadId = threadId
        self.showSeconds = showSeconds
        self.appearance = appearance
        self.presentationData = presentationData
        self.context = context
        self.controllerInteraction = controllerInteraction
        self.header = ChatMessageDateHeader(timestamp: row.index.timestamp, separableThreadId: nil, scheduled: false, displayHeader: nil, presentationData: presentationData, controllerInteraction: controllerInteraction, context: context)
    }

    deinit {
        self.openDisposable.dispose()
    }

    private func currentController(for history: ChatHistoryListNodeImpl) -> ChatControllerImpl? {
        guard self.controllerInteraction.selectionState == nil,
              let node = self.controllerInteraction.chatControllerNode() as? ChatControllerNode,
              node.historyNode === history, history.chatLocation.threadId == self.threadId,
              let controller = node.interfaceInteraction?.chatController() as? ChatControllerImpl,
              controller.isOnScreen, controller.context === self.context,
              controller.presentationInterfaceState.ayuAllowsArchiveRows(accountPeerId: self.context.account.peerId, location: history.chatLocation),
              history.containsAyuArchiveRow(self.row) else { return nil }
        return controller
    }

    func openLocalCopy() {
        guard let history = (self.controllerInteraction.chatControllerNode() as? ChatControllerNode)?.historyNode,
              self.currentController(for: history) != nil else { return }
        // The list can lag a settings change, message restoration or archive
        // clear. Recheck the exact row against Postbox before opening it.
        let id = self.row.index.id
        let available = self.context.engine.ayuChatArchiveRows(peerId: id.peerId, threadId: self.threadId)
        self.openDisposable.set((combineLatest(self.context.sharedContext.activeAccountContexts, available)
        |> deliverOnMainQueue
        |> take(1)).startStrict(next: { [weak self, weak history] accounts, rows in
            guard let self, let history, accounts.primary === self.context, rows.contains(self.row),
                  let controller = self.currentController(for: history) else { return }
            controller.push(ayuDeletedMessagesController(context: self.context, peerId: id.peerId, focusId: id))
        }))
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = AyuChatArchiveItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, neighbors)
            node.contentSize = layout.contentSize
            node.insets = layout.insets
            Queue.mainQueue().async {
                completion(node, { (nil, { _ in apply() }) })
            }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let node = node() as? AyuChatArchiveItemNode else {
                assertionFailure()
                return
            }
            let layout = node.asyncLayout()
            async {
                let (size, apply) = layout(self, params, neighbors)
                Queue.mainQueue().async {
                    completion(size, { _ in apply() })
                }
            }
        }
    }
}

private final class AyuChatArchiveItemNode: ListViewItemNode {
    private let background = ASDisplayNode()
    private let label = TextNode()
    private let button = HighlightTrackingButtonNode()
    private var item: AyuChatArchiveItem?

    init() {
        super.init(layerBacked: false, rotated: true)
        self.transform = CATransform3DMakeRotation(CGFloat.pi, 0.0, 0.0, 1.0)
        self.canBeUsedAsScrollToItemAnchor = false
        self.background.cornerRadius = 13.0
        self.background.isUserInteractionEnabled = false
        self.label.isUserInteractionEnabled = false
        self.addSubnode(self.background)
        self.addSubnode(self.label)
        self.addSubnode(self.button)
        self.button.isAccessibilityElement = true
        self.button.addTarget(self, action: #selector(self.openArchive), forControlEvents: .touchUpInside)
        self.button.highligthedChanged = { [weak self] highlighted in
            self?.label.alpha = highlighted ? 0.5 : 1.0
        }
    }

    @objc private func openArchive() {
        self.item?.openLocalCopy()
    }

    override func headers() -> [ListViewItemHeader]? {
        return self.item?.headers
    }

    override func layoutForParams(_ params: ListViewItemLayoutParams, item: ListViewItem, neighbors: ListViewItemNeighbors) {
        guard let item = item as? AyuChatArchiveItem else { return }
        let (layout, apply) = self.asyncLayout()(item, params, neighbors)
        self.contentSize = layout.contentSize
        self.insets = layout.insets
        apply()
    }

    func asyncLayout() -> (AyuChatArchiveItem, ListViewItemLayoutParams, ListViewItemNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        let makeLabel = TextNode.asyncLayout(self.label)
        return { [weak self] item, params, neighbors in
            let data = item.presentationData
            let colors = data.theme.theme.chat.message.incoming
            let row = item.row
            let time = stringForMessageTimestamp(timestamp: row.index.timestamp, dateTimeFormat: data.dateTimeFormat, withSeconds: item.showSeconds)
            var title = item.appearance.archiveTitle(time: time)
            let markColor: UIColor
            switch item.appearance.tint {
            case .theme: markColor = colors.accentTextColor
            case .red: markColor = .systemRed
            case .orange: markColor = .systemOrange
            case .green: markColor = .systemGreen
            case .blue: markColor = .systemBlue
            case .purple: markColor = .systemPurple
            }
            if let author = row.author, author.id != row.index.id.peerId, !author.compactDisplayTitle.isEmpty {
                title += " · " + author.compactDisplayTitle
            }
            if row.hasAttachment { title += " · 📎" }
            let attributed = NSMutableAttributedString(string: title + "\n", font: Font.semibold(13.0), textColor: colors.accentTextColor)
            let prefix = item.appearance.mark == .legacy ? "Удалено" : item.appearance.mark.symbol
            if !prefix.isEmpty {
                attributed.addAttribute(.foregroundColor, value: markColor, range: NSRange(location: 0, length: prefix.utf16.count))
            }
            attributed.append(NSAttributedString(string: row.text, font: data.messageFont, textColor: colors.primaryTextColor))
            let width = max(1.0, min(470.0, params.width - params.leftInset - params.rightInset - 65.0))
            let (textLayout, applyText) = makeLabel(TextNodeLayoutArguments(attributedString: attributed, backgroundColor: nil, maximumNumberOfLines: 12, truncationType: .end, constrainedSize: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude), alignment: .natural, cutout: nil, insets: .zero))
            let frame = CGRect(x: params.leftInset + 9.0, y: 0.0, width: textLayout.size.width + 22.0, height: max(44.0, textLayout.size.height + 14.0))
            let sameDate = chatItemsHaveCommonDateHeader(item.header.id, ChatHistoryItemNeighbors(neighbors).next)
            let dateHeight = sameDate ? 0.0 : ChatMessageItemLayoutConstants.default.timestampHeaderHeight
            let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: frame.height), insets: UIEdgeInsets(top: 3.0 + dateHeight, left: 0.0, bottom: 3.0, right: 0.0))
            return (layout, { [weak self] in
                guard let self else { return }
                self.item = item
                self.background.backgroundColor = colors.bubble.withoutWallpaper.fill.first ?? data.theme.theme.list.itemBlocksBackgroundColor
                self.background.frame = frame
                let _ = applyText()
                self.label.frame = CGRect(origin: CGPoint(x: frame.minX + 11.0, y: floor((frame.height - textLayout.size.height) / 2.0)), size: textLayout.size)
                self.button.frame = frame
                self.background.alpha = item.appearance.translucent ? 0.62 : 1.0
                self.label.alpha = item.appearance.translucent ? 0.78 : 1.0
                self.button.accessibilityLabel = item.appearance.mark == .legacy ? attributed.string : "Удалено, " + attributed.string
                self.button.accessibilityHint = "Открыть запись в локальном архиве"
            })
        }
    }
}
