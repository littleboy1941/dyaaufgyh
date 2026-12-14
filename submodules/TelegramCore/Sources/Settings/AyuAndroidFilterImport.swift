import Foundation

public struct AyuAndroidFilterImportPreview {
    public let additions: [AyuMessageFilterRule]
    public let exclusionAdditions: [AyuMessageFilterExclusion]
    public let duplicateCount: Int
    public let conflictCount: Int
    public let invalidCount: Int
    public let chatRuleCount: Int
    public let exclusionCount: Int
    public let removalCount: Int
    fileprivate let sharedRulesForExclusions: [UUID: AyuMessageFilterRule]
}

public struct AyuAndroidFilterImportChatGroup {
    public let dialogId: Int64
    public let ruleCount: Int
    public let exclusionCount: Int
    public let usernameHint: String?
}

public struct AyuAndroidFilterImport {
    public enum Error: Swift.Error, Equatable {
        case fileTooLarge
        case unsupportedVersion
        case tooManyRules
        case invalidFormat
    }

    public static let maximumFileSize = 1_048_576
    fileprivate static let maximumRuleCount = 1_000

    // AyuGram Android encodes the hostname as the first path segment after "import/".
    // Build a fresh HTTPS URL from the allowed parts, never by rewriting the scheme.
    public static func downloadURL(for link: URL) -> URL? {
        let address = link.absoluteString
        let authority = "tg://ayu"
        let route = "/filters/import/"
        guard address.utf8.count <= 4096, address.prefix(authority.count).lowercased() == authority,
              address.dropFirst(authority.count).hasPrefix(route) else {
            return nil
        }
        let parts = address.dropFirst(authority.count + route.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            return nil
        }
        let host = parts[0].lowercased()
        guard ["dpaste.com", "gist.githubusercontent.com", "pastebin.com", "nekobin.com"].contains(host) else {
            return nil
        }
        let path = parts.dropFirst()
        for segment in path {
            guard !segment.isEmpty, segment != ".", segment != "..", segment.utf8.allSatisfy({ byte in
                (65 ... 90).contains(byte) || (97 ... 122).contains(byte) || (48 ... 57).contains(byte)
                    || byte == 45 || byte == 46 || byte == 95 || byte == 126
            }) else {
                return nil
            }
        }
        return URL(string: "https://\(host)/\(path.joined(separator: "/"))")
    }

    public let chatGroups: [AyuAndroidFilterImportChatGroup]
    private let rules: [AyuMessageFilterRule]
    private let exclusions: [AndroidExclusion]
    private let rejectedSharedIds: Set<UUID>
    private let duplicateCount: Int
    private let conflictCount: Int
    private let invalidCount: Int
    private let invalidExclusionCount: Int
    private let removalCount: Int

    private struct RuleOrigin: Hashable {
        let id: UUID
        let peerId: Int64?

        init(id: UUID, peerId: Int64?) {
            self.id = id
            self.peerId = peerId
        }

        init?(imported rule: AyuMessageFilterRule) {
            guard let sourceId = rule.androidSourceId, let peerId = rule.peerId else {
                return nil
            }
            self.init(id: sourceId, peerId: peerId)
        }
    }

    public init(data: Data) throws {
        guard data.count <= Self.maximumFileSize else {
            throw Error.fileTooLarge
        }
        let export: AndroidExport
        do {
            export = try JSONDecoder().decode(AndroidExport.self, from: data)
        } catch let error as Error {
            throw error
        } catch {
            throw Error.invalidFormat
        }

        var firstRuleByOrigin: [RuleOrigin: AyuMessageFilterRule] = [:]
        var rulesByOrder: [AyuMessageFilterRule] = []
        var conflictingOrigins: Set<RuleOrigin> = []
        var rowCounts: [RuleOrigin: Int] = [:]
        // The source file can reuse its UUID in a different Android dialog or in the shared list.
        for rule in export.rules {
            let origin = RuleOrigin(id: rule.id, peerId: rule.peerId)
            rowCounts[origin, default: 0] += 1
            if let first = firstRuleByOrigin[origin] {
                if first != rule {
                    conflictingOrigins.insert(origin)
                }
            } else {
                firstRuleByOrigin[origin] = rule
                rulesByOrder.append(rule)
            }
        }

        var rules: [AyuMessageFilterRule] = []
        var rejectedSharedIds = export.malformedSharedIds
        var ruleCountByDialog: [Int64: Int] = [:]
        var duplicateCount = 0
        var conflictCount = 0
        var invalidCount = export.invalidCount
        for rule in rulesByOrder {
            let origin = RuleOrigin(id: rule.id, peerId: rule.peerId)
            let count = rowCounts[origin, default: 1]
            if conflictingOrigins.contains(origin) {
                conflictCount += count
                if rule.peerId == nil {
                    rejectedSharedIds.insert(rule.id)
                }
            } else if Self.isSupported(rule) {
                rules.append(rule)
                duplicateCount += count - 1
                if let dialogId = rule.peerId {
                    ruleCountByDialog[dialogId, default: 0] += 1
                }
            } else {
                invalidCount += count
                if rule.peerId == nil {
                    rejectedSharedIds.insert(rule.id)
                }
            }
        }
        let exclusionCountByDialog = Dictionary(grouping: export.exclusions, by: \.dialogId).mapValues(\.count)
        self.chatGroups = Set(ruleCountByDialog.keys).union(exclusionCountByDialog.keys).sorted().map { dialogId in
            AyuAndroidFilterImportChatGroup(dialogId: dialogId, ruleCount: ruleCountByDialog[dialogId, default: 0], exclusionCount: exclusionCountByDialog[dialogId, default: 0], usernameHint: export.usernameHint(for: dialogId))
        }
        self.rules = rules
        self.exclusions = export.exclusions
        self.rejectedSharedIds = rejectedSharedIds
        self.duplicateCount = duplicateCount
        self.conflictCount = conflictCount
        self.invalidCount = invalidCount
        self.invalidExclusionCount = export.invalidExclusionCount
        self.removalCount = export.removalCount
    }

    public func preview(against existing: AyuMessageFilters, peerIdsByDialogId: [Int64: Int64] = [:]) -> AyuAndroidFilterImportPreview {
        // Require an explicit one-to-one assignment for the dialogs found in this file.
        let chosenPeers = self.chatGroups.compactMap { group -> (Int64, Int64)? in
            guard let peerId = peerIdsByDialogId[group.dialogId], peerId != 0 else {
                return nil
            }
            return (group.dialogId, peerId)
        }
        let peerCounts = Dictionary(grouping: chosenPeers, by: { $0.1 }).mapValues(\.count)
        let mappedPeers = Dictionary(uniqueKeysWithValues: chosenPeers.filter { peerCounts[$0.1] == 1 })

        let existingById = Dictionary(grouping: existing.rules, by: \.id)
        var existingByOrigin: [RuleOrigin: [AyuMessageFilterRule]] = [:]
        for rule in existing.rules {
            if let origin = RuleOrigin(imported: rule) {
                existingByOrigin[origin, default: []].append(rule)
            }
        }
        var sharedRules = Self.unambiguousSharedRules(existingById)
        var additions: [AyuMessageFilterRule] = []
        var duplicateCount = self.duplicateCount
        var conflictCount = self.conflictCount
        var chatRuleCount = 0
        for sourceRule in self.rules {
            if let dialogId = sourceRule.peerId {
                guard let peerId = mappedPeers[dialogId] else {
                    chatRuleCount += 1
                    continue
                }
                let origin = RuleOrigin(id: sourceRule.id, peerId: peerId)
                let existingRules = existingByOrigin[origin, default: []]
                let rule = AyuMessageFilterRule(id: existingRules.first?.id ?? UUID(), peerId: peerId, text: sourceRule.text, reversed: sourceRule.reversed, caseInsensitive: sourceRule.caseInsensitive, enabled: sourceRule.enabled, isRegex: true, androidSourceId: sourceRule.id)
                if existingRules.isEmpty {
                    additions.append(rule)
                } else if existingRules.allSatisfy({ $0 == rule }) {
                    duplicateCount += 1
                } else {
                    conflictCount += 1
                }
            } else if let existingRules = existingById[sourceRule.id] {
                if existingRules.allSatisfy({ $0 == sourceRule }) {
                    duplicateCount += 1
                } else if existingRules.count == 1, let local = existingRules.first,
                          local.androidSharedRule == sourceRule {
                    // This is our own v2 representation. Preserve the original
                    // literal matcher and any local origin. Only an exact
                    // local match above may receive imported exclusions.
                    duplicateCount += 1
                    sharedRules.removeValue(forKey: sourceRule.id)
                } else {
                    conflictCount += 1
                    sharedRules.removeValue(forKey: sourceRule.id)
                }
            } else {
                additions.append(sourceRule)
                sharedRules[sourceRule.id] = sourceRule
            }
        }

        var exclusionAdditions: [AyuMessageFilterExclusion] = []
        var sharedRulesForExclusions: [UUID: AyuMessageFilterRule] = [:]
        var exclusionCount = self.invalidExclusionCount
        var knownExclusions = Set(existing.exclusions)
        for source in self.exclusions {
            guard let peerId = mappedPeers[source.dialogId], !self.rejectedSharedIds.contains(source.filterId),
                  let sharedRule = sharedRules[source.filterId] else {
                exclusionCount += 1
                continue
            }
            let exclusion = AyuMessageFilterExclusion(filterId: source.filterId, peerId: peerId)
            if knownExclusions.insert(exclusion).inserted {
                exclusionAdditions.append(exclusion)
                sharedRulesForExclusions[sharedRule.id] = sharedRule
            } else {
                duplicateCount += 1
            }
        }
        return AyuAndroidFilterImportPreview(additions: additions, exclusionAdditions: exclusionAdditions, duplicateCount: duplicateCount, conflictCount: conflictCount, invalidCount: self.invalidCount, chatRuleCount: chatRuleCount, exclusionCount: exclusionCount, removalCount: self.removalCount, sharedRulesForExclusions: sharedRulesForExclusions)
    }

    public static func applying(_ preview: AyuAndroidFilterImportPreview, to existing: AyuMessageFilters) -> AyuMessageFilters {
        var result = existing
        var ids = Set(result.rules.map(\.id))
        var origins = Set(result.rules.compactMap(RuleOrigin.init(imported:)))
        for rule in preview.additions {
            guard !ids.contains(rule.id) else {
                continue
            }
            if let origin = RuleOrigin(imported: rule), !origins.insert(origin).inserted {
                continue
            }
            ids.insert(rule.id)
            result.rules.append(rule)
        }
        if !preview.exclusionAdditions.isEmpty {
            let sharedRules = Self.unambiguousSharedRules(Dictionary(grouping: result.rules, by: \.id))
            var exclusions = Set(result.exclusions)
            for exclusion in preview.exclusionAdditions {
                guard let expectedRule = preview.sharedRulesForExclusions[exclusion.filterId],
                      sharedRules[exclusion.filterId] == expectedRule, exclusions.insert(exclusion).inserted else {
                    continue
                }
                result.exclusions.append(exclusion)
            }
        }
        return result
    }

    private static func unambiguousSharedRules(_ rulesById: [UUID: [AyuMessageFilterRule]]) -> [UUID: AyuMessageFilterRule] {
        return rulesById.compactMapValues { rules in
            guard let rule = rules.first, rule.peerId == nil, rules.allSatisfy({ $0 == rule }) else {
                return nil
            }
            return rule
        }
    }

    private static func isSupported(_ rule: AyuMessageFilterRule) -> Bool {
        guard !rule.text.isEmpty else {
            return false
        }
        return AyuMessageFilterRule.isValidRegularExpression(rule.text, caseInsensitive: rule.caseInsensitive)
    }

    private struct AndroidExport: Decodable {
        private enum CodingKeys: String, CodingKey {
            case version, filters, exclusions, removeExclusions, removeFiltersById, peers
        }

        var rules: [AyuMessageFilterRule] = []
        var exclusions: [AndroidExclusion] = []
        var malformedSharedIds: Set<UUID> = []
        var invalidCount = 0
        var invalidExclusionCount = 0
        let peerHints: [String: String]
        let removalCount: Int

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard try container.decode(Int.self, forKey: .version) == 2 else {
                throw Error.unsupportedVersion
            }

            var rows = try container.nestedUnkeyedContainer(forKey: .filters)
            guard (rows.count ?? 0) <= AyuAndroidFilterImport.maximumRuleCount else {
                throw Error.tooManyRules
            }
            while !rows.isAtEnd {
                let rowDecoder = try rows.superDecoder()
                if let rule = try? AyuMessageFilterRule(androidDecoder: rowDecoder) {
                    self.rules.append(rule)
                } else {
                    self.invalidCount += 1
                    // A broken shared row must not redirect its exclusions to a
                    // different rule already stored on the device with the same id.
                    if let fields = try? rowDecoder.container(keyedBy: AyuMessageFilterRule.AndroidCodingKeys.self),
                       let id = try? fields.decode(UUID.self, forKey: .id),
                       ((try? fields.decode(Int64.self, forKey: .dialogId)) ?? 0) == 0 {
                        self.malformedSharedIds.insert(id)
                    }
                }
            }
            if var rows = try? container.nestedUnkeyedContainer(forKey: .exclusions) {
                guard (rows.count ?? 0) <= AyuAndroidFilterImport.maximumRuleCount else {
                    throw Error.tooManyRules
                }
                while !rows.isAtEnd {
                    let rowDecoder = try rows.superDecoder()
                    if let exclusion = try? AndroidExclusion(from: rowDecoder), exclusion.dialogId != 0 {
                        self.exclusions.append(exclusion)
                    } else {
                        self.invalidExclusionCount += 1
                    }
                }
            }

            func entryCount(_ key: CodingKeys) -> Int {
                return (try? container.nestedUnkeyedContainer(forKey: key).count) ?? 0
            }
            self.peerHints = (try? container.decode([String: String].self, forKey: .peers)) ?? [:]
            self.removalCount = entryCount(.removeExclusions) + entryCount(.removeFiltersById)
        }

        func usernameHint(for dialogId: Int64) -> String? {
            guard let hint = self.peerHints[String(dialogId)], hint.first == "@", (2 ... 33).contains(hint.utf8.count),
                  hint.utf8.dropFirst().allSatisfy({ (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 95 }) else {
                return nil
            }
            return hint
        }
    }

    private struct AndroidExclusion: Decodable {
        let filterId: UUID
        let dialogId: Int64
    }
}

fileprivate extension AyuMessageFilterRule {
    enum AndroidCodingKeys: String, CodingKey {
        case id, dialogId, text, reversed, caseInsensitive, enabled
    }

    init(androidDecoder: Decoder) throws {
        let container = try androidDecoder.container(keyedBy: AndroidCodingKeys.self)
        guard container.contains(.dialogId) else {
            throw AyuAndroidFilterImport.Error.invalidFormat
        }
        let dialogId = try container.decodeIfPresent(Int64.self, forKey: .dialogId)
        guard dialogId != 0 else {
            throw AyuAndroidFilterImport.Error.invalidFormat
        }
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            peerId: dialogId,
            text: try container.decode(String.self, forKey: .text),
            reversed: try container.decode(Bool.self, forKey: .reversed),
            caseInsensitive: try container.decode(Bool.self, forKey: .caseInsensitive),
            enabled: try container.decode(Bool.self, forKey: .enabled),
            isRegex: true
        )
    }

    var androidSharedRule: AyuMessageFilterRule? {
        guard self.peerId == nil, !self.text.isEmpty else { return nil }
        let pattern: String
        if self.isRegex {
            pattern = self.text
        } else {
            // A Goldagram button/type selector checks metadata, not visible
            // text. A regex could instead hide a message quoting that tag.
            let lower = self.text.lowercased()
            guard !["<button>", "</button>", "<type>", "</type>"].contains(where: { lower.contains($0) }) else {
                return nil
            }
            pattern = NSRegularExpression.escapedPattern(for: self.text)
        }
        // The v2 format omits androidSourceId. Compare exactly the fields
        // we can round-trip, including the local rule ID and all three flags.
        return AyuMessageFilterRule(id: self.id, text: pattern, reversed: self.reversed,
                                    caseInsensitive: self.caseInsensitive, enabled: self.enabled, isRegex: true)
    }
}

// Only shared rules have a portable scope. Never encode a local peer, a peer
// hint, an exclusion or a removal command in the data the user can share.
public struct AyuAndroidFilterExport {
    public let data: Data
    public let ruleCount: Int
    public let convertedCount: Int
    public let skippedCount: Int
    public let chatRuleCount: Int
    public let exclusionCount: Int

    private struct Row: Encodable {
        let rule: AyuMessageFilterRule

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: AyuMessageFilterRule.AndroidCodingKeys.self)
            try container.encode(self.rule.id.uuidString.lowercased(), forKey: .id)
            // Android's Gson export uses serializeNulls(). Omitting this key
            // makes the filter's scope ambiguous to the existing iOS importer.
            try container.encodeNil(forKey: .dialogId)
            try container.encode(self.rule.text, forKey: .text)
            try container.encode(self.rule.reversed, forKey: .reversed)
            try container.encode(self.rule.caseInsensitive, forKey: .caseInsensitive)
            try container.encode(self.rule.enabled, forKey: .enabled)
        }
    }

    private struct Backup: Encodable {
        let version = 2
        let filters: [Row]
        let exclusions: [String] = []
        let peers: [String: String] = [:]
    }

    public init(sharedFrom filters: AyuMessageFilters) throws {
        let shared = filters.rules.filter { $0.peerId == nil }
        let counts = Dictionary(grouping: filters.rules, by: \.id).mapValues(\.count)
        var rows: [Row] = []
        var convertedCount = 0
        for original in shared {
            guard counts[original.id] == 1, let rule = original.androidSharedRule else { continue }
            guard AyuMessageFilterRule.isValidRegularExpression(rule.text, caseInsensitive: rule.caseInsensitive) else {
                continue
            }
            guard rows.count < AyuAndroidFilterImport.maximumRuleCount else {
                throw AyuAndroidFilterImport.Error.tooManyRules
            }
            if !original.isRegex { convertedCount += 1 }
            rows.append(Row(rule: rule))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Backup(filters: rows))
        guard data.count <= AyuAndroidFilterImport.maximumFileSize else {
            throw AyuAndroidFilterImport.Error.fileTooLarge
        }
        self.data = data
        self.ruleCount = rows.count
        self.convertedCount = convertedCount
        self.skippedCount = shared.count - rows.count
        self.chatRuleCount = filters.rules.count - shared.count
        self.exclusionCount = filters.exclusions.count
    }
}
