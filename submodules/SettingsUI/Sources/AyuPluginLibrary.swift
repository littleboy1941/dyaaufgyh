import Foundation
import CryptoKit

/// This account's small set of explicit, native text transformations.
/// A library contains neither source files nor a record of the user's inputs.
struct AyuPluginLibrary: Codable {
    static let ruleLimit = 64
    static let repositoryLimit = 24
    static let byteLimit = 1_048_576

    enum Failure: Error {
        case invalid
        case changed
        case full
    }

    struct Entry: Codable, Equatable {
        let revision: UUID
        let original: AyuPluginTextRule
        let template: String?
        let enabled: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            return lhs.revision == rhs.revision
        }

        var configured: AyuPluginTextRule? {
            guard let template else { return self.original }
            return self.original.withTemplate(template)
        }

        func contains(_ query: String, category: AyuPluginCatalog.Category?) -> Bool {
            let rule = self.original
            if let category, !rule.catalogCategories.contains(category.rawValue) { return false }
            var terms = [rule.name, rule.pluginId, rule.author ?? "", rule.version]
            terms.append(contentsOf: rule.catalogCategories)
            terms.append(contentsOf: rule.catalogCategories.compactMap { AyuPluginCatalog.Category(rawValue: $0)?.title })
            return query.isEmpty || terms.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    enum Match: Equatable {
        case missing
        case same
        case differentVersion
        case differentSize
        case differentFile

        var label: String? {
            switch self {
            case .missing: return nil
            case .same: return "Сохранено"
            case .differentVersion: return "Другая версия"
            case .differentSize: return "Другой размер"
            case .differentFile: return "Другой SHA-256"
            }
        }
    }

    private(set) var version = 1
    private(set) var rules: [Entry] = []
    private(set) var repositories: [String] = []
    var compact = false
    private(set) var safeMode = false

    static func digest(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func entry(for id: String) -> Entry? {
        return self.rules.first { $0.original.pluginId.utf8.elementsEqual(id.utf8) }
    }

    func match(_ item: AyuPluginCatalog.Item) -> Match {
        guard let rule = self.entry(for: item.id)?.original else { return .missing }
        guard rule.version.utf8.elementsEqual(item.version.utf8) else { return .differentVersion }
        guard rule.sourceByteCount == item.size else { return .differentSize }
        return rule.sourceSHA256 == item.sha256 ? .same : .differentFile
    }

    // A digest change alone does not mean that the executable text steps
    // changed. Compare the configured versions, including user overrides.
    func review(_ proposed: AyuPluginTextRule) -> String {
        let next = proposed.reviewSteps.joined(separator: "\n")
        let current = "Операции в Goldagram\n" + next
        guard proposed.canEditDraft, let stored = self.entry(for: proposed.pluginId)?.configured else { return current }
        let prior = stored.reviewSteps.joined(separator: "\n")
        if !prior.utf8.elementsEqual(next.utf8) {
            return "После замены\n" + next + "\n\nСейчас сохранено · " + stored.version + "\n" + prior
        }
        if stored.sourceSHA256 != proposed.sourceSHA256 {
            return current + "\n\nФайл отличается от сохранённой версии. Текстовые операции совпадают."
        }
        return current
    }

    // A changed file never overwrites an entry chosen in an older UI snapshot.
    // The original template stays intact, including after several custom edits.
    mutating func save(_ original: AyuPluginTextRule, template: String?, replacing revision: UUID?) throws {
        guard original.validForLibrary else { throw Failure.invalid }
        let old = self.entry(for: original.pluginId)
        guard old?.revision == revision else { throw Failure.changed }
        if old == nil {
            guard self.rules.count < Self.ruleLimit else { throw Failure.full }
            // Avoid two visually identical keys with different UTF-8 bytes.
            guard !self.rules.contains(where: { $0.original.pluginId == original.pluginId }) else { throw Failure.invalid }
        }
        var stored = original
        if let prior = old?.original, stored.catalogCategories.isEmpty, stored.sourceSHA256 == prior.sourceSHA256 {
            stored.catalogCategories = prior.catalogCategories
        }
        // Adding a file or replacing a rule never opts it into the editor.
        let entry = Entry(revision: UUID(), original: stored, template: template, enabled: false)
        guard entry.configured != nil else { throw Failure.invalid }
        if let old { self.rules.removeAll { $0 == old } }
        self.rules.insert(entry, at: 0)
    }

    mutating func setEnabled(_ enabled: Bool, for entry: Entry) throws {
        guard let index = self.rules.firstIndex(of: entry) else { throw Failure.changed }
        guard self.rules[index].enabled != enabled else { return }
        self.rules[index] = Entry(revision: UUID(), original: entry.original, template: entry.template, enabled: enabled)
    }

    mutating func setSafeMode(_ value: Bool) {
        guard self.safeMode != value else { return }
        self.safeMode = value
        if value {
            // A confirmation opened before safe mode must remain stale even
            // when the user has left safe mode in the meantime.
            self.rules = self.rules.map { entry in
                guard entry.enabled else { return entry }
                return Entry(revision: UUID(), original: entry.original, template: entry.template, enabled: true)
            }
        }
    }

    func draftRules(temporary: (id: UUID, rule: AyuPluginTextRule)?) -> [(id: UUID, rule: AyuPluginTextRule)] {
        guard !self.safeMode else { return [] }
        var choices: [(id: UUID, rule: AyuPluginTextRule)] = []
        if let temporary, temporary.rule.canEditDraft { choices.append(temporary) }
        for entry in self.rules where entry.enabled {
            guard entry.original.pluginId != temporary?.rule.pluginId,
                  let rule = entry.configured, rule.canEditDraft else { continue }
            choices.append((entry.revision, rule))
        }
        return choices
    }

    mutating func remove(_ entry: Entry) throws {
        guard self.entry(for: entry.original.pluginId) == entry else { throw Failure.changed }
        self.rules.removeAll { $0 == entry }
    }

    mutating func addRepository(_ input: String) throws {
        guard let link = AyuPluginCatalog.githubIndex(input)?.absoluteString,
              AyuPluginCatalog.githubIndex(link)?.absoluteString == link else { throw Failure.invalid }
        guard !self.repositories.contains(link) else { return }
        guard self.repositories.count < Self.repositoryLimit else { throw Failure.full }
        self.repositories.insert(link, at: 0)
    }

    mutating func removeRepository(_ link: String) throws {
        guard let index = self.repositories.firstIndex(of: link) else { throw Failure.changed }
        self.repositories.remove(at: index)
    }

    private var valid: Bool {
        return self.version == 1
            && self.rules.count <= Self.ruleLimit && self.repositories.count <= Self.repositoryLimit
            && Set(self.rules.map(\.revision)).count == self.rules.count
            && Set(self.rules.map { $0.original.pluginId }).count == self.rules.count
            && self.rules.allSatisfy { $0.original.validForLibrary && $0.configured != nil }
            && Set(self.repositories).count == self.repositories.count
            && self.repositories.allSatisfy { AyuPluginCatalog.githubIndex($0)?.absoluteString == $0 }
    }

    private static func file(_ directory: URL) -> URL {
        return directory.appendingPathComponent("ayu-plugin-rules.json", isDirectory: false)
    }

    static func read(from directory: URL) throws -> Self {
        let url = self.file(directory)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Self()
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value <= UInt64(Self.byteLimit) else { throw Failure.invalid }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.byteLimit,
              let library = try? JSONDecoder().decode(Self.self, from: data), library.valid else { throw Failure.invalid }
        return library
    }

    func write(to directory: URL) throws {
        guard self.valid else { throw Failure.invalid }
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.byteLimit else { throw Failure.full }
        try data.write(to: Self.file(directory), options: [.atomic, .completeFileProtection])
    }
}
