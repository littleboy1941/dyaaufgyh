import Foundation
import CryptoKit

/// Only repository metadata is decoded. The index never selects a local path or downloads code.
struct AyuPluginCatalog: Equatable {
    static let byteLimit = 1_048_576
    static let sourceByteLimit = 2 * 1024 * 1024

    static func canReviewStandalone(_ file: URL) -> Bool {
        return ["plugin", "py"].contains(file.pathExtension.lowercased())
    }

    enum Failure: Error {
        case invalidIndex
        case unsupportedVersion
        case differentFile
    }

    // PluginCategory.<clinit>, Android 20261104 full. An unknown tag
    // stays searchable in the full list and never becomes a UI command.
    enum Category: String, CaseIterable {
        case appearance, chats, media, privacy, tools, integrations, fun, libraries

        var title: String {
            switch self {
            case .appearance: return "Оформление"
            case .chats: return "Чаты"
            case .media: return "Медиа"
            case .privacy: return "Конфиденциальность"
            case .tools: return "Инструменты"
            case .integrations: return "Интеграции"
            case .fun: return "Развлечения"
            case .libraries: return "Библиотеки"
            }
        }
    }

    struct SourceMetadata: Equatable {
        enum Field: String, CaseIterable {
            case id = "__id__"
            case name = "__name__"
            case version = "__version__"
            case author = "__author__"
            case app = "__app_version__"
            case sdk = "__sdk_version__"
            case minimum = "__min_version__"
            case description = "__description__"
        }

        private(set) var values: [Field: String] = [:]
        private(set) var ambiguous = Set<Field>()
        var compatibility = AyuPluginCompatibility()
        var sourceByteCount = 0

        func unavailableReasons(ruleLimit: Int) -> [String] {
            var reasons = [String]()
            if self.sourceByteCount > ruleLimit {
                reasons.append("Размер файла \(self.sourceByteCount) байт. Предел пробы \(ruleLimit / 1024) КиБ.")
            }
            let missing = [Field.id, .name, .version].filter { self.values[$0] == nil && !self.ambiguous.contains($0) }
            if !missing.isEmpty {
                reasons.append("В начале строки не найдены поля " + missing.map(\.rawValue).joined(separator: ", ") + ".")
            }
            if !self.ambiguous.isEmpty {
                let fields = Field.allCases.filter { self.ambiguous.contains($0) }
                reasons.append("Пропущены повторяющиеся или вычисляемые поля " + fields.map(\.rawValue).joined(separator: ", ") + ".")
            }
            return reasons
        }

        // Read only standalone string assignments at column zero, identified
        // outside comments, expressions and strings by the scanner below.
        // Conflicting assignments never overwrite the first declaration.
        mutating func record(_ field: Field, bytes: [UInt8], after end: Int, standalone: Bool) {
            // obj.__id__ is not a write to the module's __id__. A line
            // continuation can separate the dot from the attribute name.
            if !standalone {
                var previous = end - field.rawValue.utf8.count
                while previous > 0 && [9, 10, 12, 13, 32, 92].contains(bytes[previous - 1]) { previous -= 1 }
                if previous > 0 && bytes[previous - 1] == 46 { return }
            }
            var i = end
            while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 12) { i += 1 }
            guard i < bytes.count else { return }
            let direct = bytes[i] == 61 && (i + 1 == bytes.count || bytes[i + 1] != 61)
            // Annotated and augmented writes cannot be represented by a
            // standalone literal. Discard a previously seen value as well.
            if !direct {
                let operatorBytes = bytes[i...].prefix(3)
                guard (standalone && (bytes[i] == 58 || bytes[i] == 92)) ||
                    ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "@=", "**=", "//=", "<<=", ">>=", ":="]
                        .contains(where: { operatorBytes.starts(with: $0.utf8) }) else { return }
            }
            guard standalone, direct, self.values[field] == nil, !self.ambiguous.contains(field),
                  let value = Self.literal(bytes, start: i + 1, field: field) else {
                self.values.removeValue(forKey: field)
                self.ambiguous.insert(field)
                return
            }
            self.values[field] = value
        }

        private static func literal(_ bytes: [UInt8], start: Int, field: Field) -> String? {
            let multiline = field == .description
            var i = start
            let limit = min(bytes.count, start + (multiline ? 2048 : 512))
            while i < limit, bytes[i] == 32 || bytes[i] == 9 { i += 1 }
            guard i < limit, bytes[i] == 34 || bytes[i] == 39 else { return nil }
            let quote = bytes[i]
            let triple = i + 2 < limit && bytes[i + 1] == quote && bytes[i + 2] == quote
            i += triple ? 3 : 1
            var literal: [UInt8] = []
            while i < limit {
                let byte = bytes[i]
                if byte == quote && (!triple || (i + 2 < limit && bytes[i + 1] == quote && bytes[i + 2] == quote)) {
                    i += triple ? 3 : 1
                    while i < limit, bytes[i] == 32 || bytes[i] == 9 { i += 1 }
                    guard i == bytes.count || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 35 else { return nil }
                    let original = String(decoding: literal, as: UTF8.self)
                    let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = field == .id || field == .version ? original : trimmed
                    guard !trimmed.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil,
                          !value.unicodeScalars.contains(where: {
                              (0x2028 ... 0x202e).contains($0.value) || (0x2066 ... 0x2069).contains($0.value)
                          }) else { return nil }
                    return value
                } else if byte == 92 {
                    i += 1
                    guard i < limit, bytes[i] == 34 || bytes[i] == 39 || bytes[i] == 92 else { return nil }
                    literal.append(bytes[i])
                } else if multiline && triple && (byte == 10 || byte == 13 || byte == 9) {
                    if literal.last != 32 { literal.append(32) }
                } else {
                    literal.append(byte)
                }
                i += 1
            }
            return nil
        }

        func disagrees(with item: Item) -> Bool {
            return self.values[.id].map { !$0.utf8.elementsEqual(item.id.utf8) } == true
                || self.values[.version].map { !$0.utf8.elementsEqual(item.version.utf8) } == true
        }
    }

    enum FileReview: Equatable {
        case checksumOnly
        case unsupportedEncoding
        case source([Reference])

        enum Reference: String, CaseIterable {
            case network = "Сетевые запросы"
            case files = "Работа с файлами"
            case messages = "Сообщения"
            case clipboard = "Буфер обмена"
            case hooks = "Перехват событий приложения"
            case dynamicCode = "Динамическое выполнение кода"
        }

        // Check the first two physical lines before interpreting any metadata.
        // A stream of valid UTF-8 bytes can declare a different codec in Python.
        static func supportsEncoding(_ bytes: ArraySlice<UInt8>) -> Bool {
            var input = bytes
            for _ in 0 ..< 2 {
                let line = input.prefix { $0 != 10 && $0 != 13 }
                input = input.dropFirst(line.count)
                if input.first == 13 { input = input.dropFirst() }
                if input.first == 10 { input = input.dropFirst() }
                let body = line.drop(while: { $0 == 32 || $0 == 9 || $0 == 12 })
                if body.isEmpty { continue }
                guard body.first == 35 else { break }
                let comment = String(decoding: body, as: UTF8.self)
                if let range = comment.range(of: #"coding[:=][ \t]*[a-zA-Z0-9._-]+"#, options: .regularExpression) {
                    let codec = comment[range].dropFirst(7).trimmingCharacters(in: .whitespaces).lowercased()
                    return ["utf-8", "utf8", "utf_8"].contains(codec)
                }
            }
            return true
        }

        // A bounded scan of Python identifiers, never an evaluator.
        // Skip comments, quoted strings, escaped quotes and triple-quoted documentation.
        static func inspect(_ data: Data, metadata: ((SourceMetadata) -> Void)? = nil) -> FileReview {
            guard !data.isEmpty, data.count <= AyuPluginCatalog.sourceByteLimit,
                  !data.contains(0) else { return .checksumOnly }
            let bytes = [UInt8](data)
            let first = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            guard Self.supportsEncoding(bytes[first...]) else { return .unsupportedEncoding }
            guard String(data: data, encoding: .utf8) != nil else { return .checksumOnly }
            let references: [String: Reference] = [
                "requests": .network, "urllib": .network, "httpx": .network, "socket": .network,
                "aiohttp": .network, "send_request": .network, "OkHttpClient": .network,
                "open": .files, "pathlib": .files, "shutil": .files, "file_utils": .files, "FileInputStream": .files,
                "FileOutputStream": .files, "read_bytes": .files, "write_bytes": .files,
                "send_message": .messages, "sendMessage": .messages, "get_messages_controller": .messages,
                "send_text": .messages, "edit_message": .messages, "get_messages_storage": .messages,
                "send_photo": .messages, "send_document": .messages, "send_video": .messages, "send_audio": .messages,
                "MessagesController": .messages, "MessagesStorage": .messages, "SendMessagesHelper": .messages,
                "ClipboardManager": .clipboard, "setPrimaryClip": .clipboard, "getPrimaryClip": .clipboard, "copy_to_clipboard": .clipboard,
                "add_hook": .hooks, "hook_method": .hooks, "add_on_send_message_hook": .hooks, "hook_all_methods": .hooks,
                "hook_all_constructors": .hooks, "hook_call_site": .hooks, "hook_field_read": .hooks,
                "hook_field_write": .hooks, "hook_string_constant": .hooks, "hook_return_value": .hooks,
                "eval": .dynamicCode, "exec": .dynamicCode, "importlib": .dynamicCode, "__import__": .dynamicCode
            ]
            var found = Set<Reference>()
            var header = SourceMetadata()
            header.sourceByteCount = bytes.count
            var i = first
            func identifier(_ byte: UInt8) -> Bool {
                return byte == 95 || (65 ... 90).contains(byte) || (97 ... 122).contains(byte) || (48 ... 57).contains(byte) || byte >= 128
            }
            // Python interpolations contain code. Walk them with the same cursor
            // and a fixed nesting limit, skipping literal double braces.
            func skipString(formatted: Bool, depth: Int) -> Bool {
                let quote = bytes[i]
                let triple = i + 2 < bytes.count && bytes[i + 1] == quote && bytes[i + 2] == quote
                i += triple ? 3 : 1
                while i < bytes.count {
                    if bytes[i] == 92 {
                        i += 1
                        if i < bytes.count && (!formatted || bytes[i] != 123) {
                            if bytes[i] == 13 && i + 1 < bytes.count && bytes[i + 1] == 10 { i += 1 }
                            i += 1
                        }
                    } else if bytes[i] == quote && (!triple || (i + 2 < bytes.count && bytes[i + 1] == quote && bytes[i + 2] == quote)) {
                        i += triple ? 3 : 1
                        return true
                    } else if formatted && bytes[i] == 123 {
                        i += 1
                        if i < bytes.count && bytes[i] == 123 {
                            i += 1
                        } else if depth >= 16 || !scanCode(depth: depth + 1) {
                            return false
                        }
                    } else if !triple && (bytes[i] == 10 || bytes[i] == 13) {
                        return false
                    } else {
                        i += 1
                    }
                }
                return false
            }
            func scanCode(depth: Int) -> Bool {
                var closing: [UInt8] = []
                var moduleStatement = false
                var statement = AyuPluginCompatibility.Statement()
                defer { statement.finish(in: &header.compatibility) }
                while i < bytes.count {
                    let byte = bytes[i]
                    let atModuleStart = depth == 0 && closing.isEmpty && !moduleStatement
                        && (i == first || bytes[i - 1] == 10 || bytes[i - 1] == 13)
                    if atModuleStart && byte != 32 && byte != 9 && byte != 12 {
                        moduleStatement = true
                    }
                    if byte == 35 {
                        while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 }
                    } else if byte == 34 || byte == 39 {
                        if metadata != nil { statement.add("$") }
                        guard skipString(formatted: false, depth: depth) else { return false }
                    } else if byte == 92, i + 1 < bytes.count, bytes[i + 1] == 10 || bytes[i + 1] == 13 {
                        i += 2
                        if bytes[i - 1] == 13 && i < bytes.count && bytes[i] == 10 { i += 1 }
                    } else if depth > 0 && closing.isEmpty && byte == 58 {
                        // The format specifier is literal text, apart from nested fields.
                        i += 1
                        while i < bytes.count {
                            let part = bytes[i]
                            i += 1
                            if part == 125 { return true }
                            if part == 123 {
                                guard depth < 16, scanCode(depth: depth + 1) else { return false }
                            }
                        }
                        return false
                    } else if identifier(byte) {
                        let start = i
                        while i < bytes.count && identifier(bytes[i]) { i += 1 }
                        guard i - start <= 40 else {
                            if metadata != nil { statement.add("?") }
                            continue
                        }
                        let token = String(decoding: bytes[start ..< i], as: UTF8.self)
                        if metadata != nil {
                            statement.add(token == "__requirements__" && !atModuleStart ? "?" : token)
                        }
                        if let reference = references[token] { found.insert(reference) }
                        if moduleStatement, closing.isEmpty, metadata != nil, let field = SourceMetadata.Field(rawValue: token) {
                            header.record(field, bytes: bytes, after: i, standalone: atModuleStart)
                        }
                        if i < bytes.count, bytes[i] == 34 || bytes[i] == 39,
                           ["f", "fr", "rf"].contains(token.lowercased()) {
                            guard skipString(formatted: true, depth: depth) else { return false }
                        }
                    } else {
                        i += 1
                        if depth > 0 && byte == 125 && closing.isEmpty { return true }
                        if closing.isEmpty && (byte == 10 || byte == 13) { moduleStatement = false }
                        if metadata != nil {
                            if byte == 59 || byte == 10 || byte == 13 {
                                if closing.isEmpty { statement.finish(in: &header.compatibility) }
                            } else if byte != 32 && byte != 9 && byte != 12 {
                                statement.add(String(Unicode.Scalar(byte)))
                            }
                        }
                        switch byte {
                        case 40, 91, 123:
                            guard closing.count < 200 else { return false }
                            closing.append(byte == 40 ? 41 : byte + 2)
                        case 41, 93, 125:
                            guard closing.popLast() == byte else { return false }
                        default:
                            break
                        }
                    }
                }
                return depth == 0 && closing.isEmpty
            }
            guard scanCode(depth: 0) else { return .checksumOnly }
            metadata?(header)
            return .source(Reference.allCases.filter { found.contains($0) })
        }
    }

    struct Item: Decodable, Equatable {
        let id: String
        let name: String
        let version: String
        let file: String
        let size: Int
        let sha256: String
        let author: String?
        let description: String?
        let app_version: String?
        let sdk_version: String?
        let category: Strings?
        let requirements: Strings?

        struct Strings: Decodable, Equatable {
            let values: [String]

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let single = try? container.decode(String.self) {
                    self.values = single.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                } else {
                    self.values = try container.decode([String].self)
                }
            }
        }

        private var fileExtension: String {
            let path = URLComponents(string: self.file)?.path ?? self.file
            return (path as NSString).pathExtension.lowercased()
        }

        var isArchive: Bool {
            return self.fileExtension == "elyx" || self.fileExtension == "eaf"
        }

        var readable: Bool {
            let maximum: Int
            switch self.fileExtension {
            case "plugin", "py": maximum = AyuPluginCatalog.sourceByteLimit
            case "elyx", "eaf": maximum = 10 * 1024 * 1024
            default: return false
            }
            return (1 ... maximum).contains(self.size)
        }

        func matches(_ data: Data) -> Bool {
            guard self.readable, data.count == self.size else { return false }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return digest == self.sha256
        }

        func review(_ data: Data, metadata: ((SourceMetadata) -> Void)? = nil) throws -> FileReview {
            guard self.matches(data) else { throw Failure.differentFile }
            guard self.fileExtension == "plugin" || self.fileExtension == "py" else { return .checksumOnly }
            return FileReview.inspect(data, metadata: metadata)
        }

        var categories: Set<Category> {
            return Set((self.category?.values ?? []).compactMap {
                Category(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            })
        }

        func contains(_ query: String) -> Bool {
            if query.isEmpty { return true }
            var terms = [self.name, self.id, self.author ?? "", self.description ?? ""]
            terms.append(contentsOf: self.category?.values ?? [])
            terms.append(contentsOf: self.categories.map(\.title))
            terms.append(contentsOf: self.requirements?.values ?? [])
            return terms.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private struct Index: Decodable {
        let schema: Int
        let name: String
        let plugins: [Item]
    }

    let name: String
    let plugins: [Item]
    let categories: [Category]

    func matchingIndices(_ text: String, category: Category?) -> [Int] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return self.plugins.indices.filter { index in
            let plugin = self.plugins[index]
            if let category, !plugin.categories.contains(category) { return false }
            return plugin.contains(query)
        }
    }

    init(data: Data) throws {
        guard data.count <= Self.byteLimit, String(data: data, encoding: .utf8) != nil,
              let index = try? JSONDecoder().decode(Index.self, from: data) else { throw Failure.invalidIndex }
        guard index.schema == 1 else { throw Failure.unsupportedVersion }
        func validLabel(_ value: String) -> Bool {
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.utf8.count <= 512 && value.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard validLabel(index.name) else { throw Failure.invalidIndex }
        var ids = Set<String>()
        for entry in index.plugins {
            guard validLabel(entry.id), validLabel(entry.name), validLabel(entry.version),
                  ids.insert(entry.id).inserted, entry.size > 0, !entry.file.isEmpty,
                  entry.sha256.utf8.count == 64,
                  entry.sha256.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }),
                  (entry.category?.values.count ?? 0) <= 3 else { throw Failure.invalidIndex }
        }
        self.name = index.name
        let known = index.plugins.reduce(into: Set<Category>()) { $0.formUnion($1.categories) }
        self.categories = Category.allCases.filter { known.contains($0) }
        self.plugins = index.plugins.sorted { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    static func githubIndex(_ input: String) -> URL? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // https://plugins.exteragram.app/docs/plugin-repositories
        // Decode one sharing link locally. Neither Telegram nor a channel
        // repository is contacted. Only a direct GitHub URL may be embedded.
        guard input.utf8.count <= 2048, let share = URLComponents(string: input) else { return nil }
        if share.host?.lowercased() == "t.me" {
            guard share.scheme?.lowercased() == "https", share.port == nil,
                  share.user == nil, share.password == nil, share.fragment == nil,
                  share.percentEncodedPath == "/exteraPluginRepo",
                  let items = share.queryItems, items.count == 1, items[0].name == "git",
                  let destination = items[0].value else { return nil }
            return self.directGitHubIndex(destination)
        }
        return self.directGitHubIndex(input)
    }

    // Build links only from a validated index. Owner, repo, branch and
    // subdirectory must lead back to the exact same file when pasted.
    static func repositoryPage(_ input: String) -> URL? {
        guard let index = self.githubIndex(input) else { return nil }
        let parts = index.path.split(separator: "/").dropLast()
        guard parts.count >= 3 else { return nil }
        var link = "https://github.com/" + parts.prefix(2).joined(separator: "/")
        let ref = parts.dropFirst(2).joined(separator: "/")
        if ref != "HEAD" { link += "/tree/" + ref }
        guard self.githubIndex(link) == index else { return nil }
        return URL(string: link)
    }

    static func repositoryShareLink(_ input: String) -> String? {
        guard let index = self.githubIndex(input) else { return nil }
        guard let page = self.repositoryPage(input),
              let encoded = page.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            return index.absoluteString
        }
        let link = "https://t.me/exteraPluginRepo?git=" + encoded
        return self.githubIndex(link) == index ? link : index.absoluteString
    }

    private static func directGitHubIndex(_ input: String) -> URL? {
        guard input.utf8.count <= 2048, let parts = URLComponents(string: input),
              parts.scheme?.lowercased() == "https", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        guard !parts.percentEncodedPath.contains("//") else { return nil }
        var path = parts.percentEncodedPath.split(separator: "/").map(String.init)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        guard path.count >= 2, path.allSatisfy({ part in
            part != "." && part != ".." && part.unicodeScalars.allSatisfy(allowed.contains)
        }) else { return nil }
        switch parts.host?.lowercased() {
        case "github.com":
            if path.count == 2 {
                path.append("HEAD")
            } else {
                guard path.count >= 4 else { return nil }
                if path[2] == "blob" {
                    guard path.count >= 5, path.last == "extera-plugins.json", !parts.percentEncodedPath.hasSuffix("/") else { return nil }
                    path.removeLast()
                } else if path[2] != "tree" {
                    return nil
                }
                path.remove(at: 2)
            }
            path.append("extera-plugins.json")
        case "raw.githubusercontent.com":
            guard path.count >= 4, path.last == "extera-plugins.json", !parts.percentEncodedPath.hasSuffix("/") else { return nil }
        default:
            return nil
        }
        return URL(string: "https://raw.githubusercontent.com/" + path.joined(separator: "/"))
    }
}
