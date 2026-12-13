import Foundation
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import AlertComponent

enum AyuFilterBatch {
    // nil means deletion. Always intersect the selection with the visible scope.
    static func edit(_ filters: AyuMessageFilters, peerId: Int64?, ids: Set<UUID>, enabled: Bool?) -> AyuMessageFilters {
        var result = filters
        if let enabled {
            for index in filters.rules.indices {
                let rule = filters.rules[index]
                if rule.peerId == peerId && ids.contains(rule.id) {
                    result.rules[index].enabled = enabled
                }
            }
        } else {
            let removed = Set(filters.rules.filter { $0.peerId == peerId && ids.contains($0.id) }.map(\.id))
            result.rules.removeAll { $0.peerId == peerId && removed.contains($0.id) }
            if peerId == nil {
                result.exclusions.removeAll { removed.contains($0.filterId) }
            }
        }
        return result
    }

    static func clear(_ filters: AyuMessageFilters, unknownPeers: Set<Int64>? = nil) -> AyuMessageFilters {
        var result = filters
        if let unknownPeers {
            result.rules.removeAll { $0.peerId.map(unknownPeers.contains) == true }
            let remaining = Set(result.rules.map(\.id))
            result.exclusions.removeAll { unknownPeers.contains($0.peerId) || !remaining.contains($0.filterId) }
        } else {
            result.rules.removeAll()
            result.exclusions.removeAll()
        }
        return result
    }
}

private func ayuFilterCleanupPreview(context: AccountContext, filters: AyuMessageFilters) -> Signal<AyuMessageFilters, NoError> {
    let raw = Set(filters.rules.compactMap(\.peerId)).union(filters.exclusions.map(\.peerId))
    // Validate encoded cloud peer ids before invoking PeerId's checked decoder.
    let ids = raw.filter { $0 > 0 && $0 <= 0x07ff_ffff_ffff_ffff && (($0 >> 32) & 7) <= 2 }
    guard !ids.isEmpty else { return .single(AyuFilterBatch.clear(filters, unknownPeers: raw)) }
    let peers = EngineDataMap(ids.map { TelegramEngine.EngineData.Item.Peer.Peer(id: EnginePeer.Id($0)) })
    return context.engine.data.get(peers)
    |> map { peers in
        let missing = ids.filter { (peers[EnginePeer.Id($0)] ?? nil) == nil }
        return AyuFilterBatch.clear(filters, unknownPeers: raw.subtracting(ids).union(missing))
    }
}

func presentAyuFilterCleanup(context: AccountContext, from controller: ViewController, filters: AyuMessageFilters, finished: @escaping () -> Void) {
    let _ = (ayuFilterCleanupPreview(context: context, filters: filters)
    |> deliverOnMainQueue).startStandalone(next: { [weak controller] cleaned in
        guard let controller else {
            finished()
            return
        }
        withActiveAyuFilterExchange(context: context, from: controller, cancelled: finished) { controller in
            let remove: (Bool) -> Void = { [weak controller] unknownOnly in
                guard let controller else {
                    finished()
                    return
                }
                let updated = unknownOnly ? cleaned : AyuFilterBatch.clear(filters)
                applyAyuFilterBatch(context: context, from: controller, filters: filters, updated: updated, unknownOnly: unknownOnly, finished: { _ in finished() })
            }
            guard cleaned != filters else {
                remove(false)
                return
            }
            let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
            var unknownOnly: Bool?
            let alert = AlertScreen(context: context, title: "Очистить фильтры", text: "Можно убрать только правила чатов, которых нет на устройстве, и исключения без чата или фильтра.", actions: [
                .init(title: strings.Common_Cancel),
                .init(title: "Только неизвестные", action: { unknownOnly = true }),
                .init(title: "Все фильтры", type: .destructive, action: { unknownOnly = false })
            ])
            alert.dismissed = { _ in
                if let unknownOnly {
                    Queue.mainQueue().async { remove(unknownOnly) }
                } else {
                    finished()
                }
            }
            controller.present(alert, in: .window(.root))
        }
    })
}

func applyAyuFilterBatch(context: AccountContext, from controller: ViewController, filters: AyuMessageFilters, updated: AyuMessageFilters, unknownOnly: Bool = false, finished: @escaping (Bool) -> Void) {
    let cancelled = { finished(false) }
    let commit = { [weak controller] in
        guard let controller else {
            cancelled()
            return
        }
        // A missing peer may have appeared while the confirmation was visible.
        let target = unknownOnly ? ayuFilterCleanupPreview(context: context, filters: filters) : Signal<AyuMessageFilters, NoError>.single(updated)
        let _ = (target |> deliverOnMainQueue).startStandalone(next: { [weak controller] current in
            guard let controller else {
                cancelled()
                return
            }
            withActiveAyuFilterExchange(context: context, from: controller, cancelled: cancelled) { controller in
                let committed = Atomic(value: false)
                let _ = (context.engine.ayuUpdateMessageFilters { stored in
                    guard stored == filters, current == updated else { return stored }
                    _ = committed.swap(true)
                    return updated
                } |> deliverOnMainQueue).startStandalone(completed: { [weak controller] in
                    let saved = committed.with { $0 }
                    finished(saved)
                    if !saved, let controller {
                        withActiveAyuFilterExchange(context: context, from: controller, cancelled: {}) { controller in
                            presentAyuFilterNotice(context: context, from: controller, text: "Чаты или фильтры изменились. Повторите выбор.")
                        }
                    }
                })
            }
        })
    }
    let removed = filters.rules.count - updated.rules.count
    let exclusions = filters.exclusions.count - updated.exclusions.count
    guard removed > 0 || exclusions > 0 else {
        commit()
        return
    }
    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
    var confirmed = false
    let title: String
    if unknownOnly {
        title = "Удалить неизвестные записи?"
    } else if updated.rules.isEmpty && updated.exclusions.isEmpty {
        title = "Удалить все фильтры этого аккаунта?"
    } else {
        title = "Удалить выбранные фильтры?"
    }
    let alert = AlertScreen(context: context, title: title, text: "Будет удалено правил — \(removed), исключений — \(exclusions). Отменить удаление нельзя.", actions: [
        .init(title: strings.Common_Cancel),
        .init(title: strings.Common_Delete, type: .destructive, action: { confirmed = true })
    ])
    alert.dismissed = { _ in
        if confirmed {
            commit()
        } else {
            cancelled()
        }
    }
    controller.present(alert, in: .window(.root))
}
