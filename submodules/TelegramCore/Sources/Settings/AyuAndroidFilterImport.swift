import Foundation

public struct AyuAndroidFilterImportPreview {
    public let additions: [AyuMessageFilterRule]
    public let duplicateCount: Int
    public let conflictCount: Int
    public let invalidCount: Int
    public let chatRuleCount: Int
    public let exclusionCount: Int
    public let removalCount: Int
}

public struct AyuAndroidFilterImport {
    public enum Error: Swift.Error, Equatable {
        case fileTooLarge
        case unsupportedVersion
        case tooManyRules
        case invalidFormat
    }

    public static let maximumFileSize = 1_048_576
    private static let maximumRuleCount = 1_000

    private let rules: [AyuMessageFilterRule]
    private let duplicateCount: Int
    private let conflictCount: Int
    private let invalidCount: Int
    private let chatRuleCount: Int
    private let exclusionCount: Int
    private let removalCount: Int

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

        var firstRuleById: [UUID: AyuMessageFilterRule] = [:]
        var rulesByOrder: [AyuMessageFilterRule] = []
        var conflictingIds: Set<UUID> = []
        var rowCounts: [UUID: Int] = [:]
        for rule in export.sharedRules {
            rowCounts[rule.id, default: 0] += 1
            if let first = firstRuleById[rule.id] {
                if first != rule {
                    conflictingIds.insert(rule.id)
                }
            } else {
                firstRuleById[rule.id] = rule
                rulesByOrder.append(rule)
            }
        }

        var rules: [AyuMessageFilterRule] = []
        var duplicateCount = 0
        var conflictCount = 0
        var invalidCount = export.invalidCount
        for rule in rulesByOrder {
            let count = rowCounts[rule.id, default: 1]
            if conflictingIds.contains(rule.id) {
                conflictCount += count
            } else if Self.isSupported(rule) {
                rules.append(rule)
                duplicateCount += count - 1
            } else {
                invalidCount += count
            }
        }

        self.rules = rules
        self.duplicateCount = duplicateCount
        self.conflictCount = conflictCount
        self.invalidCount = invalidCount
        self.chatRuleCount = export.chatRuleCount
        self.exclusionCount = export.exclusionCount
        self.removalCount = export.removalCount
    }

    public func preview(against existing: AyuMessageFilters) -> AyuAndroidFilterImportPreview {
        let existingById = Dictionary(grouping: existing.rules, by: \.id)
        var additions: [AyuMessageFilterRule] = []
        var duplicateCount = self.duplicateCount
        var conflictCount = self.conflictCount
        for rule in self.rules {
            if let existingRules = existingById[rule.id] {
                if existingRules.allSatisfy({ $0 == rule }) {
                    duplicateCount += 1
                } else {
                    conflictCount += 1
                }
            } else {
                additions.append(rule)
            }
        }
        return AyuAndroidFilterImportPreview(additions: additions, duplicateCount: duplicateCount, conflictCount: conflictCount, invalidCount: self.invalidCount, chatRuleCount: self.chatRuleCount, exclusionCount: self.exclusionCount, removalCount: self.removalCount)
    }

    public static func applying(_ preview: AyuAndroidFilterImportPreview, to existing: AyuMessageFilters) -> AyuMessageFilters {
        var result = existing
        var ids = Set(result.rules.map(\.id))
        for rule in preview.additions where ids.insert(rule.id).inserted {
            result.rules.append(rule)
        }
        return result
    }

    private static func isSupported(_ rule: AyuMessageFilterRule) -> Bool {
        guard !rule.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              rule.text.range(of: "<button", options: .caseInsensitive) == nil,
              rule.text.range(of: "<type", options: .caseInsensitive) == nil else {
            return false
        }
        return AyuMessageFilterRule.isValidRegularExpression(rule.text, caseInsensitive: rule.caseInsensitive)
    }

    private struct AndroidExport: Decodable {
        private enum CodingKeys: String, CodingKey {
            case version, filters, exclusions, removeExclusions, removeFiltersById
        }

        var sharedRules: [AyuMessageFilterRule] = []
        var chatRuleCount = 0
        var invalidCount = 0
        let exclusionCount: Int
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
                switch try? AndroidRule(from: rowDecoder) {
                case let .shared(rule):
                    self.sharedRules.append(rule)
                case .chat:
                    self.chatRuleCount += 1
                case nil:
                    self.invalidCount += 1
                }
            }

            func entryCount(_ key: CodingKeys) throws -> Int {
                guard container.contains(key), try !container.decodeNil(forKey: key) else {
                    return 0
                }
                return try container.nestedUnkeyedContainer(forKey: key).count ?? 0
            }
            self.exclusionCount = try entryCount(.exclusions)
            self.removalCount = try entryCount(.removeExclusions) + entryCount(.removeFiltersById)
        }
    }

    private enum AndroidRule: Decodable {
        private enum CodingKeys: String, CodingKey {
            case id, dialogId, text, reversed, caseInsensitive, enabled
        }

        case shared(AyuMessageFilterRule)
        case chat

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.dialogId) else {
                throw Error.invalidFormat
            }
            if try container.decodeNil(forKey: .dialogId) {
                self = .shared(AyuMessageFilterRule(
                    id: try container.decode(UUID.self, forKey: .id),
                    text: try container.decode(String.self, forKey: .text),
                    reversed: try container.decode(Bool.self, forKey: .reversed),
                    caseInsensitive: try container.decode(Bool.self, forKey: .caseInsensitive),
                    enabled: try container.decode(Bool.self, forKey: .enabled),
                    isRegex: true
                ))
            } else {
                guard try container.decode(Int64.self, forKey: .dialogId) != 0 else {
                    throw Error.invalidFormat
                }
                self = .chat
            }
        }
    }
}
