import Foundation

public struct AyuMessageFilterRule: Codable, Equatable, Identifiable {
    public let id: UUID
    // A nil peer id denotes a shared rule.
    public var peerId: Int64?
    public var text: String
    public var reversed: Bool
    public var caseInsensitive: Bool
    public var enabled: Bool

    public init(id: UUID = UUID(), peerId: Int64? = nil, text: String, reversed: Bool = false, caseInsensitive: Bool = true, enabled: Bool = true) {
        self.id = id
        self.peerId = peerId
        self.text = text
        self.reversed = reversed
        self.caseInsensitive = caseInsensitive
        self.enabled = enabled
    }
}

public struct AyuMessageFilterExclusion: Codable, Equatable {
    public let filterId: UUID
    public let peerId: Int64

    public init(filterId: UUID, peerId: Int64) {
        self.filterId = filterId
        self.peerId = peerId
    }
}

public struct AyuMessageFilters: Codable, Equatable {
    public var enableSharedInChats: Bool
    public var rules: [AyuMessageFilterRule]
    public var exclusions: [AyuMessageFilterExclusion]

    public init(enableSharedInChats: Bool = false, rules: [AyuMessageFilterRule] = [], exclusions: [AyuMessageFilterExclusion] = []) {
        self.enableSharedInChats = enableSharedInChats
        self.rules = rules
        self.exclusions = exclusions
    }

    public func shouldHide(text: String, peerId: Int64, isBroadcastChannel: Bool) -> Bool {
        guard !text.isEmpty, !self.rules.isEmpty else {
            return false
        }

        let excluded = Set(self.exclusions.lazy.filter { $0.peerId == peerId }.map { $0.filterId })
        let sharedApplies = isBroadcastChannel || self.enableSharedInChats
        return self.rules.contains { rule in
            guard rule.enabled, !rule.text.isEmpty else {
                return false
            }
            if let rulePeerId = rule.peerId {
                guard rulePeerId == peerId else {
                    return false
                }
            } else if !sharedApplies || excluded.contains(rule.id) {
                return false
            }

            var options: String.CompareOptions = .literal
            if rule.caseInsensitive {
                options.insert(.caseInsensitive)
            }
            let matches = text.range(of: rule.text, options: options) != nil
            return rule.reversed ? !matches : matches
        }
    }
}
