import Foundation

/// A category belongs to the active account. Changes to other categories may arrive while the editor is open.
public struct NewsLocalCategoryEdit {
    public static let categoryLimit = 50
    public static let channelLimit = 500

    private let original: String?
    private let originalIds: [Int64]?
    public let title: String?
    public let ids: [Int64]

    public init?(categories: [String: [Int64]], original: String?, title: String?, ids: [Int64]) {
        let originalIds = original.flatMap { categories[$0] }
        guard original == nil || originalIds != nil else { return nil }
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title {
            guard !title.isEmpty, title.count <= 48, title.utf8.count <= 256,
                  title.rangeOfCharacter(from: .controlCharacters) == nil,
                  title.rangeOfCharacter(from: .newlines) == nil,
                  !ids.isEmpty, ids.count <= Self.channelLimit else { return nil }
        } else {
            guard original != nil, ids.isEmpty else { return nil }
        }
        self.original = original
        self.originalIds = originalIds
        self.title = title
        self.ids = Array(Set(ids)).sorted()
        guard self.applying(to: categories) != nil else { return nil }
    }

    /// nil means the operation conflicts with another edit. An empty dictionary means the last category was removed.
    public func applying(to categories: [String: [Int64]]) -> [String: [Int64]]? {
        var result = categories
        if let original = self.original {
            guard result[original] == self.originalIds else { return nil }
            result.removeValue(forKey: original)
        }
        if let title = self.title {
            guard result.count < Self.categoryLimit,
                  !result.keys.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }) else { return nil }
            result[title] = self.ids
        }
        return result
    }
}
