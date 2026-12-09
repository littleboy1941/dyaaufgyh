import Foundation
#if canImport(AyuRegex)
internal import AyuRegex
#endif

public struct AyuMessageFilterRule: Codable, Equatable, Identifiable {
    public let id: UUID
    // A nil peer id denotes a shared rule.
    public var peerId: Int64?
    public var text: String
    public var reversed: Bool
    public var caseInsensitive: Bool
    public var enabled: Bool
    public var isRegex: Bool
    public let androidSourceId: UUID?

    public init(id: UUID = UUID(), peerId: Int64? = nil, text: String, reversed: Bool = false, caseInsensitive: Bool = true, enabled: Bool = true, isRegex: Bool = false, androidSourceId: UUID? = nil) {
        self.id = id
        self.peerId = peerId
        self.text = text
        self.reversed = reversed
        self.caseInsensitive = caseInsensitive
        self.enabled = enabled
        self.isRegex = isRegex
        self.androidSourceId = androidSourceId
    }

    private enum CodingKeys: String, CodingKey {
        case id, peerId, text, reversed, caseInsensitive, enabled, isRegex, androidSourceId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.peerId = try container.decodeIfPresent(Int64.self, forKey: .peerId)
        self.text = try container.decode(String.self, forKey: .text)
        self.reversed = try container.decode(Bool.self, forKey: .reversed)
        self.caseInsensitive = try container.decode(Bool.self, forKey: .caseInsensitive)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        self.isRegex = try container.decodeIfPresent(Bool.self, forKey: .isRegex) ?? false
        self.androidSourceId = try container.decodeIfPresent(UUID.self, forKey: .androidSourceId)
    }

    public static func isValidRegularExpression(_ pattern: String, caseInsensitive: Bool) -> Bool {
        return AyuCompiledRegularExpression(pattern: pattern, caseInsensitive: caseInsensitive) != nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        return lhs.id == rhs.id && lhs.peerId == rhs.peerId && lhs.reversed == rhs.reversed && lhs.androidSourceId == rhs.androidSourceId
            && lhs.caseInsensitive == rhs.caseInsensitive && lhs.enabled == rhs.enabled && lhs.isRegex == rhs.isRegex
            && lhs.text.utf16.elementsEqual(rhs.text.utf16)
    }
}

public struct AyuMessageFilterExclusion: Codable, Hashable {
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
        var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: self, peerId: peerId))
        return evaluation.shouldHide(text: text, isBroadcastChannel: isBroadcastChannel)
    }
}

public final class AyuMessageFilterMatcher {
    private struct PreparedRule {
        let rule: AyuMessageFilterRule
        let expression: AyuCompiledRegularExpression?

        init?(rule: AyuMessageFilterRule) {
            self.rule = rule
            if rule.isRegex {
                guard let expression = AyuCompiledRegularExpression(pattern: rule.text, caseInsensitive: rule.caseInsensitive) else {
                    return nil
                }
                self.expression = expression
            } else {
                self.expression = nil
            }
        }
    }

    private let enableSharedInChats: Bool
    private let rules: [PreparedRule]

    public init(filters: AyuMessageFilters, peerId: Int64) {
        let excluded = Set(filters.exclusions.lazy.filter { $0.peerId == peerId }.map { $0.filterId })
        self.enableSharedInChats = filters.enableSharedInChats
        self.rules = filters.rules.compactMap { rule in
            guard rule.enabled, !rule.text.isEmpty else {
                return nil
            }
            let appliesToPeer = rule.peerId.map { $0 == peerId } ?? !excluded.contains(rule.id)
            return appliesToPeer ? PreparedRule(rule: rule) : nil
        }
    }

    fileprivate func shouldHide(text: String, isBroadcastChannel: Bool, remainingRegexNanoseconds: inout UInt64) -> Bool {
        guard !text.isEmpty else {
            return false
        }
        let sharedApplies = isBroadcastChannel || self.enableSharedInChats
        var encodedText: [UInt16]?
        return self.rules.contains { prepared in
            let rule = prepared.rule
            if rule.peerId == nil && !sharedApplies {
                return false
            }

            let matches: Bool
            if let expression = prepared.expression {
                guard remainingRegexNanoseconds > 0, text.utf16.count <= AyuCompiledRegularExpression.maximumTextLength else {
                    return false
                }
                if encodedText == nil {
                    encodedText = Array(text.utf16)
                }
                guard let encodedText, let result = expression.matches(text: encodedText, remainingNanoseconds: &remainingRegexNanoseconds) else {
                    return false
                }
                matches = result
            } else {
                let options: String.CompareOptions = rule.caseInsensitive ? [.literal, .caseInsensitive] : .literal
                matches = text.range(of: rule.text, options: options) != nil
            }
            return rule.reversed ? !matches : matches
        }
    }
}

public struct AyuMessageFilterEvaluation {
    private let matcher: AyuMessageFilterMatcher
    // Share one regex budget across all messages in a history update.
    private var remainingRegexNanoseconds: UInt64 = 6_000_000

    public init(matcher: AyuMessageFilterMatcher) {
        self.matcher = matcher
    }

    public mutating func shouldHide(text: String, isBroadcastChannel: Bool) -> Bool {
        return self.matcher.shouldHide(text: text, isBroadcastChannel: isBroadcastChannel, remainingRegexNanoseconds: &self.remainingRegexNanoseconds)
    }
}

private final class AyuCompiledRegularExpression {
    #if canImport(AyuRegex)
    private let handle: OpaquePointer
    static let maximumTextLength = Int(AYU_REGEX_MAX_TEXT_LENGTH)
    #else
    static let maximumTextLength = 0
    #endif

    init?(pattern: String, caseInsensitive: Bool) {
        #if canImport(AyuRegex)
        guard !pattern.isEmpty, pattern.utf16.count <= Int(AYU_REGEX_MAX_PATTERN_LENGTH) else {
            return nil
        }
        let handle = Array(pattern.utf16).withUnsafeBufferPointer { buffer in
            AyuRegexCompile(buffer.baseAddress, buffer.count, caseInsensitive)
        }
        guard let handle else {
            return nil
        }
        self.handle = handle
        #else
        return nil
        #endif
    }

    #if canImport(AyuRegex)
    deinit {
        AyuRegexDestroy(self.handle)
    }
    #endif

    func matches(text: [UInt16], remainingNanoseconds: inout UInt64) -> Bool? {
        #if canImport(AyuRegex)
        let started = DispatchTime.now().uptimeNanoseconds
        let result = text.withUnsafeBufferPointer { buffer in
            AyuRegexFind(self.handle, buffer.baseAddress, buffer.count, remainingNanoseconds)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        remainingNanoseconds -= min(remainingNanoseconds, elapsed)
        switch result {
        case Int32(AYU_REGEX_MATCH):
            return true
        case Int32(AYU_REGEX_NO_MATCH):
            return false
        default:
            return nil
        }
        #else
        return nil
        #endif
    }
}
