import Postbox
import SwiftSignalKit

public extension TelegramEngine {
    func ayuUpdateMessageFilters(_ update: @escaping (AyuMessageFilters) -> AyuMessageFilters) -> Signal<Never, NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            transaction.updatePreferencesEntry(key: PreferencesKeys.ayuMessageFilters) { entry in
                let previous: AyuMessageFilters
                if let entry {
                    guard let decoded = entry.get(AyuMessageFilters.self) else {
                        return entry
                    }
                    previous = decoded
                } else {
                    previous = AyuMessageFilters()
                }
                let updated = update(previous)
                return updated == previous ? entry : PreferencesEntry(updated)
            }
        }
        |> ignoreValues
    }
}

public extension TelegramEngine.EngineData.Item.Configuration {
    struct AyuFilters: TelegramEngineDataItem, PostboxViewDataItem {
        public typealias Result = AyuMessageFilters

        public init() {}

        var key: PostboxViewKey {
            return .preferences(keys: Set([PreferencesKeys.ayuMessageFilters]))
        }

        func extract(view: PostboxView) -> Result {
            guard let view = view as? PreferencesView else {
                preconditionFailure()
            }
            return view.values[PreferencesKeys.ayuMessageFilters]?.get(AyuMessageFilters.self) ?? AyuMessageFilters()
        }
    }
}
