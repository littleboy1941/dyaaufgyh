import Foundation
import Postbox
import SwiftSignalKit

// Postbox uses keyed objects in arrays. It cannot enumerate dictionary keys.
struct AyuGhostSwitch: Equatable, Codable {
    let name: String
    let value: Bool
}

// Separate from the experimental 4033 profile (key 500, incompatible format).
struct AyuSharedGhostProfile: Equatable, Codable {
    static let key = applicationSpecificSharedDataKey(501)
    var enabled: Bool
    var options: [AyuGhostSwitch]

    mutating func update(_ f: (AyuSettings) -> AyuSettings) {
        var source = AyuSettings.default
        source.ghostOptions = self.options
        let updated = f(source).ghostOptions
        let known = Set(updated.map { $0.name })
        self.options = updated + self.options.filter { !known.contains($0.name) }
    }
}

// Each Account observes the same profile. Keep one local effective value so all
// existing transaction readers, including sending and read reports, see it too.
// Presence must wait for the first reconciliation on a cold launch.
func ayuManagedGhostSettings(accountManager: AccountManager<TelegramAccountManagerTypes>, postbox: Postbox) -> Signal<AyuSettings, NoError> {
    let key = AyuSharedGhostProfile.key
    return accountManager.sharedData(keys: [key])
    |> map { $0.entries[key] }
    |> distinctUntilChanged
    |> mapToQueue { sharedEntry -> Signal<Void, NoError> in
        return postbox.transaction { transaction -> Void in
            // An unreadable profile is not a request to restore the individual
            // switches. Keep the last effective settings until a valid update.
            let profile = sharedEntry?.get(AyuSharedGhostProfile.self)
            guard sharedEntry == nil || profile != nil else { return }
            let entry = transaction.getPreferencesEntry(key: PreferencesKeys.ayuSettings)
            var settings = AyuSettings.default
            if let entry {
                guard let decoded = entry.get(AyuSettings.self) else { return }
                settings = decoded
            }
            let previous = settings
            settings.selectGhostOptions(profile?.enabled == true ? profile?.options : nil)
            if settings != previous {
                transaction.updatePreferencesEntry(key: PreferencesKeys.ayuSettings) { _ in PreferencesEntry(settings) }
            }
        }
    }
    |> mapToSignal { _ -> Signal<AyuSettings, NoError> in
        return postbox.preferencesView(keys: [PreferencesKeys.ayuSettings])
        |> mapToSignal { view -> Signal<AyuSettings, NoError> in
            guard let entry = view.values[PreferencesKeys.ayuSettings] else { return .single(.default) }
            guard let settings = entry.get(AyuSettings.self) else { return .complete() }
            return .single(settings)
        }
    }
    |> distinctUntilChanged
}

public extension TelegramEngine {
    /// Use the current account once to seed the first shared profile. Switching
    /// back to shared mode reuses its previous values, including after a restart.
    func ayuSetSharedGhostMode(accountManager: AccountManager<TelegramAccountManagerTypes>, enabled: Bool) -> Signal<Never, NoError> {
        let key = AyuSharedGhostProfile.key
        return self.data.get(TelegramEngine.EngineData.Item.Configuration.Ayu())
        |> mapToSignal { settings -> Signal<Void, NoError> in
            let seed = settings.ghostOptions
            return accountManager.transaction { transaction -> Void in
                transaction.updateSharedData(key) { entry in
                    if let entry {
                        guard var profile = entry.get(AyuSharedGhostProfile.self), profile.enabled != enabled else { return entry }
                        profile.enabled = enabled
                        return PreferencesEntry(profile)
                    }
                    guard enabled else { return nil }
                    return PreferencesEntry(AyuSharedGhostProfile(enabled: true, options: seed))
                }
            }
        }
        |> ignoreValues
    }

    /// Change switches in the selected profile. Exceptions always use ayuUpdateSettings.
    func ayuUpdateGhostSettings(accountManager: AccountManager<TelegramAccountManagerTypes>, _ update: @escaping (AyuSettings) -> AyuSettings) -> Signal<Never, NoError> {
        let key = AyuSharedGhostProfile.key
        return accountManager.transaction { transaction -> Bool in
            guard let entry = transaction.getSharedData(key) else { return false }
            guard var profile = entry.get(AyuSharedGhostProfile.self) else { return true }
            guard profile.enabled else { return false }
            profile.update(update)
            transaction.updateSharedData(key) { _ in PreferencesEntry(profile) }
            return true
        }
        |> mapToSignal { shared -> Signal<Never, NoError> in
            if shared { return .complete() }
            return self.ayuUpdateSettings { previous in
                var settings = previous
                settings.selectGhostOptions(nil)
                settings.applyGhostOptions(from: update(settings))
                return settings
            }
        }
    }
}
