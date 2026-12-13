import Foundation
#if canImport(AyuRegex)
internal import AyuRegex
#endif

// UUID's standard Codable implementation asks for a single-value container,
// which the Postbox adapter does not implement. Keep the JSON UUID spelling.
private extension KeyedDecodingContainer {
    func ayuFilterUUID(forKey key: Key) throws -> UUID {
        guard let id = UUID(uuidString: try self.decode(String.self, forKey: key)) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid filter identifier")
        }
        return id
    }
}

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
        self.id = try container.ayuFilterUUID(forKey: .id)
        self.peerId = try container.decodeIfPresent(Int64.self, forKey: .peerId)
        self.text = try container.decode(String.self, forKey: .text)
        self.reversed = try container.decode(Bool.self, forKey: .reversed)
        self.caseInsensitive = try container.decode(Bool.self, forKey: .caseInsensitive)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        self.isRegex = try container.decodeIfPresent(Bool.self, forKey: .isRegex) ?? false
        if container.contains(.androidSourceId), try !container.decodeNil(forKey: .androidSourceId) {
            self.androidSourceId = try container.ayuFilterUUID(forKey: .androidSourceId)
        } else {
            self.androidSourceId = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id.uuidString, forKey: .id)
        try container.encodeIfPresent(self.peerId, forKey: .peerId)
        try container.encode(self.text, forKey: .text)
        try container.encode(self.reversed, forKey: .reversed)
        try container.encode(self.caseInsensitive, forKey: .caseInsensitive)
        try container.encode(self.enabled, forKey: .enabled)
        try container.encode(self.isRegex, forKey: .isRegex)
        try container.encodeIfPresent(self.androidSourceId?.uuidString, forKey: .androidSourceId)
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

    private enum CodingKeys: String, CodingKey {
        case filterId, peerId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.filterId = try container.ayuFilterUUID(forKey: .filterId)
        self.peerId = try container.decode(Int64.self, forKey: .peerId)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.filterId.uuidString, forKey: .filterId)
        try container.encode(self.peerId, forKey: .peerId)
    }
}

public struct AyuMessageFilters: Codable, Equatable {
    public var enabled: Bool
    public var enableSharedInChats: Bool
    public var rules: [AyuMessageFilterRule]
    public var exclusions: [AyuMessageFilterExclusion]
    public var hiddenSenderIds: Set<Int64>

    public init(enabled: Bool = true, enableSharedInChats: Bool = false, rules: [AyuMessageFilterRule] = [], exclusions: [AyuMessageFilterExclusion] = [], hiddenSenderIds: Set<Int64> = []) {
        self.enabled = enabled
        self.enableSharedInChats = enableSharedInChats
        self.rules = rules
        self.exclusions = exclusions
        self.hiddenSenderIds = hiddenSenderIds
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, enableSharedInChats, rules, exclusions, hiddenSenderIds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Earlier preferences always applied each enabled rule.
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.enableSharedInChats = try container.decode(Bool.self, forKey: .enableSharedInChats)
        self.rules = try container.decode([AyuMessageFilterRule].self, forKey: .rules)
        self.exclusions = try container.decode([AyuMessageFilterExclusion].self, forKey: .exclusions)
        self.hiddenSenderIds = Set(try container.decodeIfPresent([Int64].self, forKey: .hiddenSenderIds) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.enabled, forKey: .enabled)
        try container.encode(self.enableSharedInChats, forKey: .enableSharedInChats)
        try container.encode(self.rules, forKey: .rules)
        try container.encode(self.exclusions, forKey: .exclusions)
        try container.encode(self.hiddenSenderIds.sorted(), forKey: .hiddenSenderIds)
    }

    public var hasEnabledRules: Bool {
        return self.enabled && (!self.hiddenSenderIds.isEmpty || self.rules.contains(where: \.enabled))
    }

    public func shouldHide(text: String, peerId: Int64, isBroadcastChannel: Bool) -> Bool {
        var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: self, peerId: peerId))
        return evaluation.shouldHide(text: text, isBroadcastChannel: isBroadcastChannel)
    }
}

// Android's MessageObject constants, independent of iOS media enum ordering.
public enum AyuFilterMessageType: Int, CaseIterable {
    case text = 0, photo = 1, voice = 2, video = 3, location = 4, roundVideo = 5
    case animation = 8, file = 9, contact = 12, sticker = 13, music = 14
    case animatedSticker = 15, poll = 17, emoji = 19, story = 23, storyMention = 24
    case giveaway = 26, giveawayResults = 28

    public var filterTag: String {
        return "<type>\(self.rawValue)</type>"
    }
}

struct AyuFilterMetadata {
    let type: AyuFilterMessageType?
    let buttons: [String]

    func formatted(text: String) -> String {
        var result = text
        if !self.buttons.isEmpty {
            result += "\n\n" + self.buttons.map { "<button>\($0)</button>" }.joined(separator: "\n")
        }
        if let type = self.type {
            result += "\n\n" + type.filterTag
        }
        return result
    }
}

public final class AyuMessageFilterMatcher {
    private enum LiteralSelector {
        case button
        case messageType(AyuFilterMessageType)
    }

    private struct PreparedRule {
        let rule: AyuMessageFilterRule
        let expression: AyuCompiledRegularExpression?
        let usesMetadata: Bool
        let selector: LiteralSelector?

        init?(rule: AyuMessageFilterRule) {
            self.rule = rule
            let pattern = rule.text.lowercased()
            self.usesMetadata = pattern.contains("<button>") || pattern.contains("</button>")
                || pattern.contains("<type>") || pattern.contains("</type>")
            let literal = rule.caseInsensitive ? pattern : rule.text
            if rule.isRegex || !self.usesMetadata {
                self.selector = nil
            } else if literal == "<button>" {
                self.selector = .button
            } else if let type = AyuFilterMessageType.allCases.first(where: { $0.filterTag == literal }) {
                self.selector = .messageType(type)
            } else {
                self.selector = nil
            }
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
    private let peerId: Int64?
    private let exclusions: Set<AyuMessageFilterExclusion>
    private let rules: [PreparedRule]
    fileprivate let hiddenSenderIds: Set<Int64>
    fileprivate let needsMetadata: Bool

    public init(filters: AyuMessageFilters, peerId: Int64? = nil) {
        self.enableSharedInChats = filters.enableSharedInChats
        self.hiddenSenderIds = filters.enabled ? filters.hiddenSenderIds : []
        self.peerId = peerId
        // Direct users such as archive searches can construct a matcher even
        // with no active filters. Avoid compiling regexes or reading metadata.
        guard filters.enabled else {
            self.exclusions = []
            self.rules = []
            self.needsMetadata = false
            return
        }
        let exclusions = Set(filters.exclusions)
        self.exclusions = peerId == nil ? exclusions : []
        self.rules = filters.rules.compactMap { rule in
            guard rule.enabled, !rule.text.isEmpty else {
                return nil
            }
            guard let peerId else {
                return PreparedRule(rule: rule)
            }
            let appliesToPeer = rule.peerId.map { $0 == peerId } ?? !exclusions.contains(AyuMessageFilterExclusion(filterId: rule.id, peerId: peerId))
            return appliesToPeer ? PreparedRule(rule: rule) : nil
        }
        self.needsMetadata = self.rules.contains(where: { $0.usesMetadata })
    }

    fileprivate func shouldHide(text plainText: String, metadata: AyuFilterMetadata?, isBroadcastChannel: Bool, peerId: Int64?, remainingRegexNanoseconds: inout UInt64) -> Bool {
        let sharedApplies = isBroadcastChannel || self.enableSharedInChats
        let peerId = self.peerId ?? peerId
        var taggedText: String?
        var plainUTF16: [UInt16]?
        var taggedUTF16: [UInt16]?
        return self.rules.contains { prepared in
            let rule = prepared.rule
            if let rulePeerId = rule.peerId {
                guard rulePeerId == peerId else {
                    return false
                }
            } else {
                guard sharedApplies else {
                    return false
                }
                if let peerId, self.exclusions.contains(AyuMessageFilterExclusion(filterId: rule.id, peerId: peerId)) {
                    return false
                }
            }

            // A literal template tests the actual message. A user can type the
            // same tag in a caption or a button label. Android regex rules
            // still see the entire formatted string, including that caption.
            if let selector = prepared.selector {
                guard let metadata else {
                    return false
                }
                let matches: Bool
                switch selector {
                case .button:
                    matches = !metadata.buttons.isEmpty
                case let .messageType(expected):
                    guard let actual = metadata.type else {
                        return false
                    }
                    matches = actual == expected
                }
                return matches != rule.reversed
            }

            // Existing text rules must not match tag names, URLs or synthetic type numbers.
            let text: String
            if prepared.usesMetadata {
                guard let metadata else {
                    return false
                }
                if taggedText == nil {
                    taggedText = metadata.formatted(text: plainText)
                }
                text = taggedText ?? ""
            } else {
                text = plainText
            }
            guard !text.isEmpty else {
                return false
            }
            let matches: Bool
            if let expression = prepared.expression {
                guard remainingRegexNanoseconds > 0, text.utf16.count <= AyuCompiledRegularExpression.maximumTextLength else {
                    return false
                }
                let encodedText: [UInt16]
                if prepared.usesMetadata {
                    encodedText = taggedUTF16 ?? Array(text.utf16)
                    taggedUTF16 = encodedText
                } else {
                    encodedText = plainUTF16 ?? Array(text.utf16)
                    plainUTF16 = encodedText
                }
                guard let result = expression.matches(text: encodedText, remainingNanoseconds: &remainingRegexNanoseconds) else {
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
    var needsMetadata: Bool { self.matcher.needsMetadata }
    var hasHiddenSenders: Bool { !self.matcher.hiddenSenderIds.isEmpty }

    func shouldHideSender(authorId: Int64?, chatId: Int64, forwardedAuthorId: Int64? = nil, inlineBotId: Int64? = nil) -> Bool {
        let hidden = self.matcher.hiddenSenderIds
        guard !hidden.isEmpty else { return false }
        // The sender's own dialog stays readable. The origins of a forward
        // or inline result are checked independently, even in a direct chat.
        if let authorId, authorId != chatId, hidden.contains(authorId) { return true }
        if let forwardedAuthorId, hidden.contains(forwardedAuthorId) { return true }
        if let inlineBotId, hidden.contains(inlineBotId) { return true }
        return false
    }
    // Share one regex budget across all messages in a history or search update.
    private var remainingRegexNanoseconds: UInt64 = 6_000_000

    public init(matcher: AyuMessageFilterMatcher) {
        self.matcher = matcher
    }

    public mutating func shouldHide(text: String, isBroadcastChannel: Bool, peerId: Int64? = nil) -> Bool {
        return self.shouldHide(text: text, metadata: nil, isBroadcastChannel: isBroadcastChannel, peerId: peerId)
    }

    mutating func shouldHide(text: String, metadata: AyuFilterMetadata?, isBroadcastChannel: Bool, peerId: Int64? = nil) -> Bool {
        return self.matcher.shouldHide(text: text, metadata: metadata, isBroadcastChannel: isBroadcastChannel, peerId: peerId, remainingRegexNanoseconds: &self.remainingRegexNanoseconds)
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
