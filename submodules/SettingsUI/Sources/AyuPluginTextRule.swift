import Foundation

/// The plain-text subset of https://plugins.exteragram.app/docs/plugin-class.
/// A file must describe one supported text transformation from start to finish.
/// No part of the Python source, including imports, is ever executed.
struct AyuPluginTextRule: Codable {
    static let sourceLimit = 32 * 1024
    static let textLimit = 4096

    enum Outcome: Equatable {
        case unchanged
        case modified(String)
        case cancelled
        case tooLong
    }

    // Keep diagnostics independent of the source contents and the draft.
    enum Issue: Equatable {
        case syntax(Int)
        case assignment(Int)
        case operationLimit(Int)
        case unexpected(Int)
        case incomplete

        var message: String {
            switch self {
            case let .syntax(line):
                return "Строка \(line) содержит запись, которую Goldagram не разбирает."
            case let .assignment(line):
                return "В строке \(line) не распознано преобразование params.message. Проверьте операцию и её аргументы."
            case let .operationLimit(line):
                return "В строке \(line) превышен предел в восемь операций на всё правило."
            case let .unexpected(line):
                return "Строка \(line) не подходит под ожидаемый порядок команд. Правило целиком пропущено."
            case .incomplete:
                return "В конце обработчика не хватает команд для возврата результата."
            }
        }
    }

    private enum Condition: Codable {
        case always
        case nonempty
        case prefix(String)
        case suffix(String)
        case exact(String)
    }

    private enum Operation: Codable {
        case constant(String)
        case replace(String, String, Int?)
        case removePrefix(String)
        case removeSuffix(String)
        case uppercase
        case lowercase
        case strip(leading: Bool, trailing: Bool)
        case slice(Int?, Int?)
        case javaString(AyuPluginJavaString)
        case surround(String, String)
        case cancel
    }

    let name: String
    let pluginId: String
    let version: String
    let author: String?
    let sourceSHA256: String
    let sourceByteCount: Int
    var catalogCategories: [String] = []
    private let condition: Condition
    private let operations: [Operation]
    private var template: AyuPluginTemplate?
    private(set) var usesDraftHook = false

    static func validLiteral(_ value: String) -> Bool {
        return value.utf8.count <= 512 && !value.unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
                || $0.value == 0x2028 || $0.value == 0x2029 || $0.value == 0xfffc
        }
    }

    // Keep an on-disk rule within the same editing limits as a freshly parsed
    // one. Nothing read here resolves a class, file path, URL or Python name.
    var validForLibrary: Bool {
        guard self.canEditDraft,
              [self.name, self.pluginId, self.version].allSatisfy({ !$0.isEmpty && Self.validLiteral($0) }),
              self.author.map({ Self.validLiteral($0) }) ?? true,
              (1 ... Self.sourceLimit).contains(self.sourceByteCount),
              self.sourceSHA256.utf8.count == 64,
              self.sourceSHA256.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }),
              self.catalogCategories.count <= 3,
              Set(self.catalogCategories).count == self.catalogCategories.count,
              self.catalogCategories.allSatisfy({ AyuPluginCatalog.Category(rawValue: $0) != nil }) else { return false }
        switch self.condition {
        case .always: break
        case .nonempty:
            guard !self.usesDraftHook, self.template == nil else { return false }
        case let .prefix(value), let .suffix(value), let .exact(value):
            guard !self.usesDraftHook, self.template == nil, !value.isEmpty,
                  value.utf8.count <= 128, Self.validLiteral(value) else { return false }
        }
        if self.template != nil { return self.operations.isEmpty && !self.usesDraftHook }
        guard (1 ... 8).contains(self.operations.count) else { return false }
        var cost = 0
        for operation in self.operations {
            cost += 1
            switch operation {
            case .cancel: return false
            case .uppercase, .lowercase: break
            case let .strip(leading, trailing):
                guard leading || trailing else { return false }
            case let .constant(value), let .removePrefix(value), let .removeSuffix(value):
                guard Self.validLiteral(value) else { return false }
            case let .surround(prefix, suffix):
                guard Self.validLiteral(prefix), Self.validLiteral(suffix) else { return false }
            case let .replace(old, new, count):
                guard !old.isEmpty, Self.validLiteral(old), Self.validLiteral(new),
                      (0 ... 9999).contains(count ?? 0) else { return false }
            case let .slice(start, stop):
                guard (-9999 ... 9999).contains(start ?? 0), (-9999 ... 9999).contains(stop ?? 0) else { return false }
            case let .javaString(expression):
                guard expression.validForLibrary else { return false }
                cost += expression.operationCount - 1
            }
        }
        return cost <= 8
    }

    var usesJavaString: Bool {
        return self.operations.contains { operation in
            if case .javaString = operation { return true }
            return false
        }
    }

    // Review the actual local transformation, including the values it will
    // use. Do not retain source lines, sample text or a user's draft.
    var reviewSteps: [String] {
        func quoted(_ value: String) -> String { return String(reflecting: value) }
        if let template {
            return ["Команда \(quoted(template.command))", "Шаблон \(quoted(template.value))", "Без аргумента \(quoted(template.usage))"]
        }
        var steps: [String] = []
        if self.usesDraftHook { steps.append("MethodHook · текст черновика") }
        switch self.condition {
        case .always: break
        case .nonempty: steps.append("Для непустого текста")
        case let .prefix(value): steps.append("Если начинается с \(quoted(value))")
        case let .suffix(value): steps.append("Если заканчивается на \(quoted(value))")
        case let .exact(value): steps.append("При полном совпадении с \(quoted(value))")
        }
        for operation in self.operations {
            switch operation {
            case let .constant(value): steps.append("Весь текст заменить на \(quoted(value))")
            case let .replace(old, new, count):
                let argument = count.map { ", \($0)" } ?? ""
                steps.append("replace(\(quoted(old)), \(quoted(new))\(argument))")
            case let .removePrefix(value): steps.append("removeprefix(\(quoted(value)))")
            case let .removeSuffix(value): steps.append("removesuffix(\(quoted(value)))")
            case .uppercase: steps.append("upper()")
            case .lowercase: steps.append("lower()")
            case let .strip(leading, trailing): steps.append(leading ? (trailing ? "strip()" : "lstrip()") : "rstrip()")
            case let .slice(start, stop):
                steps.append("Срез [\(start.map { String($0) } ?? ""):\(stop.map { String($0) } ?? "")]")
            case let .javaString(expression): steps.append(contentsOf: expression.reviewSteps)
            case let .surround(prefix, suffix): steps.append("\(quoted(prefix)) + текст + \(quoted(suffix))")
            case .cancel: steps.append("Отмена отправки в Android")
            }
        }
        return steps
    }

    var templateInput: (title: String, value: String)? {
        guard let template = self.template else { return nil }
        return (template.title, template.value)
    }

    func withTemplate(_ text: String) -> AyuPluginTextRule? {
        guard let original = self.template,
              let setting = AyuPluginTemplate(title: original.title, value: text, command: original.command, usage: original.usage) else { return nil }
        var copy = self
        copy.template = setting
        return copy
    }

    var canEditDraft: Bool {
        if case .cancel? = self.operations.first { return false }
        return true
    }

    func draftReplacement(_ input: String) -> String? {
        guard !input.isEmpty, !input.contains("\u{fffc}"), case let .modified(output) = self.preview(input),
              !output.contains("\u{fffc}"),
              !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !output.utf8.elementsEqual(input.utf8) else { return nil }
        return output
    }

    var inputHint: String {
        if let template = self.template { return template.command + " Имя" }
        switch self.condition {
        case let .prefix(command): return "Начните с «\(command)»"
        case let .suffix(command): return "Завершите текст на «\(command)»"
        case let .exact(command): return "Введите «\(command)»"
        case .nonempty, .always: return "Введите пример текста"
        }
    }

    // Python indexes strings by code point. A space followed by a combining
    // mark is still stripped, even if Swift sees one extended grapheme.
    static func strip(_ text: String, leading: Bool = true, trailing: Bool = true) -> String {
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x09 ... 0x0d, 0x1c ... 0x20, 0x85, 0xa0, 0x1680, 0x2000 ... 0x200a,
                 0x2028, 0x2029, 0x202f, 0x205f, 0x3000:
                return true
            default:
                return false
            }
        }
        var view = text.unicodeScalars[...]
        if leading { view = view.drop(while: isSpace) }
        if trailing {
            while let last = view.last, isSpace(last) { view = view.dropLast() }
        }
        return String(view)
    }

    private static func slice(_ text: String, from start: Int?, to stop: Int?) -> String {
        let scalars = Array(text.unicodeScalars)
        func offset(_ value: Int) -> Int {
            return value < 0 ? max(0, scalars.count + value) : min(value, scalars.count)
        }
        let lower = offset(start ?? 0)
        let upper = offset(stop ?? scalars.count)
        guard lower < upper else { return "" }
        var result = ""
        result.unicodeScalars.append(contentsOf: scalars[lower ..< upper])
        return result
    }

    // Both Python str.replace and Java String.replace(CharSequence, CharSequence)
    // operate on literal, non-overlapping matches. Work on bytes to avoid
    // Swift's canonical-equivalence comparisons and bound every expansion.
    static func replacing(_ text: String, old: String, new: String, count: Int? = nil, limit: Int) -> String? {
        guard !old.isEmpty, text.utf8.count <= limit, (count ?? 0) >= 0 else { return nil }
        let source = Data(text.utf8)
        let needle = Data(old.utf8)
        let replacement = Data(new.utf8)
        var result = Data()
        var start = 0
        var remaining = count ?? Int.max
        while remaining > 0, let match = source.range(of: needle, in: start ..< source.count) {
            guard result.count + (match.lowerBound - start) + replacement.count <= limit else { return nil }
            result.append(source[start ..< match.lowerBound])
            result.append(replacement)
            start = match.upperBound
            remaining -= 1
        }
        guard result.count + (source.count - start) <= limit else { return nil }
        result.append(source[start...])
        return String(decoding: result, as: UTF8.self)
    }

    func preview(_ input: String) -> Outcome {
        guard input.utf8.count <= Self.textLimit else { return .tooLong }
        if let template = self.template { return template.apply(input) }
        switch self.condition {
        case .always:
            break
        case .nonempty:
            guard !input.isEmpty else { return .unchanged }
        case let .prefix(prefix):
            guard input.utf8.starts(with: prefix.utf8) else { return .unchanged }
        case let .suffix(suffix):
            guard input.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8) else { return .unchanged }
        case let .exact(command):
            guard input.utf8.elementsEqual(command.utf8) else { return .unchanged }
        }

        var text = input
        for operation in self.operations {
            switch operation {
            case let .constant(value):
                text = value
            case let .replace(old, new, count):
                guard let result = Self.replacing(text, old: old, new: new, count: count, limit: Self.textLimit) else { return .tooLong }
                text = result
            case let .removePrefix(prefix):
                if text.utf8.starts(with: prefix.utf8) {
                    text = String(decoding: text.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
                }
            case let .removeSuffix(suffix):
                if text.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8) {
                    text = String(decoding: text.utf8.dropLast(suffix.utf8.count), as: UTF8.self)
                }
            case .uppercase:
                text = text.uppercased()
            case .lowercase:
                text = text.lowercased()
            case let .strip(leading, trailing):
                text = Self.strip(text, leading: leading, trailing: trailing)
            case let .slice(start, stop):
                text = Self.slice(text, from: start, to: stop)
            case let .javaString(expression):
                guard let value = expression.apply(text, limit: Self.textLimit) else { return .tooLong }
                text = value
            case let .surround(prefix, suffix):
                guard prefix.utf8.count + text.utf8.count + suffix.utf8.count <= Self.textLimit else { return .tooLong }
                text = prefix + text + suffix
            case .cancel:
                return .cancelled
            }
            guard text.utf8.count <= Self.textLimit else { return .tooLong }
        }
        return .modified(text)
    }

    // Replace simple literals with a marker that cannot occur outside them.
    // Preserve boundaries between words, indentation and the order of statements.
    // Reject continuations, triple strings and unknown punctuation. The
    // supported formatted literals contain one fixed placeholder.
    private struct Line {
        let number: Int
        let indent: Int
        let code: String
        let literals: [String]

        init?(_ bytes: ArraySlice<UInt8>, number: Int) {
            self.number = number
            var rest = bytes
            while rest.first == 32 { rest = rest.dropFirst() }
            self.indent = bytes.count - rest.count
            var code = ""
            var literals: [String] = []
            var previousWord = false
            func word(_ byte: UInt8) -> Bool {
                return (65 ... 90).contains(byte) || (97 ... 122).contains(byte) || (48 ... 57).contains(byte) || byte == 95
            }
            while let byte = rest.first {
                if byte == 35 { break }
                if byte == 32 {
                    rest = rest.dropFirst()
                    continue
                }
                if word(byte) {
                    let token = rest.prefix(while: word)
                    if previousWord { code += " " }
                    code += String(decoding: token, as: UTF8.self)
                    rest = rest.dropFirst(token.count)
                    previousWord = true
                    continue
                }
                previousWord = false
                rest = rest.dropFirst()
                if byte == 34 || byte == 39 {
                    if code.hasSuffix("=f"), bytes[..<(rest.startIndex - 1)].last != 102 { return nil }
                    var value: [UInt8] = []
                    while let part = rest.first, part != byte {
                        if part == 92 {
                            rest = rest.dropFirst()
                            guard let escaped = rest.first, [34, 39, 92].contains(escaped) else { return nil }
                        }
                        guard let next = rest.first, value.count < 512 else { return nil }
                        value.append(next)
                        rest = rest.dropFirst()
                    }
                    guard rest.first == byte else { return nil }
                    rest = rest.dropFirst()
                    let literal = String(decoding: value, as: UTF8.self)
                    guard !literal.unicodeScalars.contains(where: {
                        $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
                            || $0.value == 0x2028 || $0.value == 0x2029
                    }) else { return nil }
                    literals.append(literal)
                    code += "$"
                } else if byte == 45, rest.first == 62 {
                    code += "->"
                    rest = rest.dropFirst()
                } else if byte == 61, rest.first == 61 {
                    code += "=="
                    rest = rest.dropFirst()
                } else if byte == 43, rest.first == 61 {
                    code += "+="
                    rest = rest.dropFirst()
                } else if byte == 61, code.last == "=" || code.last == "+" {
                    return nil
                } else if byte == 45, code.last == "[" || code.last == ":" {
                    code += "-"
                } else if [40, 41, 43, 44, 46, 58, 61, 62, 91, 93].contains(byte) {
                    code.unicodeScalars.append(Unicode.Scalar(byte))
                } else {
                    return nil
                }
            }
            self.code = code
            self.literals = literals
        }
    }

    init?(source: Data, header: AyuPluginCatalog.SourceMetadata, report: (Issue) -> Void = { _ in }) {
        guard source.count <= Self.sourceLimit, header.ambiguous.isEmpty,
              let pluginId = header.values[.id], let name = header.values[.name], let version = header.values[.version],
              let text = String(data: source, encoding: .utf8) else { return nil }
        self.name = name
        self.pluginId = pluginId
        self.version = version
        self.author = header.values[.author]
        self.sourceSHA256 = AyuPluginLibrary.digest(source)
        self.sourceByteCount = source.count
        var bytes = Array(text.replacingOccurrences(of: "\r\n", with: "\n").utf8)[...]
        if bytes.starts(with: [0xef, 0xbb, 0xbf]) { bytes = bytes.dropFirst(3) }
        guard !bytes.contains(0), !bytes.contains(13), AyuPluginCatalog.FileReview.supportsEncoding(bytes) else { return nil }
        var lines: [Line] = []
        for (index, part) in bytes.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            guard let line = Line(part, number: index + 1) else {
                report(.syntax(index + 1))
                return nil
            }
            if !line.code.isEmpty { lines.append(line) }
        }
        var index = 0
        func take(_ indent: Int, _ options: String...) -> Bool {
            guard index < lines.count, lines[index].indent == indent, options.contains(lines[index].code) else { return false }
            index += 1
            return true
        }

        var sdk = false
        var typed = false
        var typedList = false
        var settings = false
        var defaultTemplate: String?
        var javaString = false
        var methodHook = false
        var methodLookup = false
        var fields = Set<String>()
        while index < lines.count, lines[index].indent == 0 {
            let line = lines[index]
            if take(0, "from base_plugin import BasePlugin,HookResult,HookStrategy",
                       "from base_plugin import BasePlugin,HookStrategy,HookResult") {
                guard !sdk else { return nil }
                sdk = true
            } else if take(0, "from typing import Any", "from typing import Any,List") {
                guard !typed else { return nil }
                typed = true
                typedList = line.code.hasSuffix(",List")
            } else if take(0, "from ui.settings import Header,Input,Text") {
                guard !settings else { return nil }
                settings = true
            } else if take(0, "DEFAULT_TEMPLATE=$") {
                guard defaultTemplate == nil else { return nil }
                defaultTemplate = line.literals.first
            } else if take(0, "from java.lang import String") {
                guard !javaString else { return nil }
                javaString = true
            } else if take(0, "from base_plugin import BasePlugin,MethodHook", "from base_plugin import MethodHook,BasePlugin") {
                guard !methodHook else { return nil }
                methodHook = true
            } else if take(0, "from hook_utils import get_method") {
                guard !methodLookup else { return nil }
                methodLookup = true
            } else if line.code.hasSuffix("=$") {
                let name = String(line.code.dropLast(2))
                guard fields.insert(name).inserted else { return nil }
                if name != "__icon__" {
                    guard let field = AyuPluginCatalog.SourceMetadata.Field(rawValue: name),
                          let value = line.literals.first, let declared = header.values[field],
                          declared.utf8.elementsEqual(value.utf8) else { return nil }
                }
                index += 1
            } else {
                break
            }
        }
        guard fields.isSuperset(of: ["__id__", "__name__", "__version__"]), index < lines.count else { return nil }
        if methodHook || methodLookup {
            guard methodHook, methodLookup, !typed, !settings, defaultTemplate == nil, !sdk,
                  let operations = Self.parseDraftHook(lines[index...], javaString: javaString, report: report) else { return nil }
            self.condition = .always
            self.operations = operations
            self.usesDraftHook = true
            return
        }
        guard sdk, lines[index].indent == 0,
              lines[index].code.range(of: #"^class [A-Z][A-Za-z0-9_]*\(BasePlugin\):$"#, options: .regularExpression) != nil,
              !["True", "False", "None", "HookResult", "HookStrategy", "Any", "BasePlugin", "List", "String", "Header", "Input", "Text", "DEFAULT_TEMPLATE"].contains(where: {
                  lines[index].code == "class \($0)(BasePlugin):"
              }) else { return nil }
        index += 1
        guard take(4, "def on_plugin_load(self):"), index < lines.count, lines[index].indent == 8,
              lines[index].code.range(of: #"^self\.add_on_send_message_hook\(((priority=)?(0|[1-9][0-9]{0,4}))?\)$"#, options: .regularExpression) != nil else { return nil }
        index += 1
        if settings || defaultTemplate != nil {
            guard settings, typedList, !javaString, let defaultTemplate,
                  let template = Self.parseTemplate(lines[index...], value: defaultTemplate) else { return nil }
            self.condition = .always
            self.operations = []
            self.template = template
            return
        }
        guard take(4, "def on_send_message_hook(self,account,params):")
            || (typed && take(4, "def on_send_message_hook(self,account:int,params:Any)->HookResult:")) else { return nil }

        func unexpected() {
            report(index < lines.count ? .unexpected(lines[index].number) : .incomplete)
        }
        let resultObject = take(8, "result=HookResult()")
        var body = 8
        if take(body, "if hasattr(params,$)and isinstance(params.message,str):", "if isinstance(getattr(params,$,None),str):") {
            guard lines[index - 1].literals == ["message"] else { return nil }
            body += 4
        } else if take(body, "if isinstance(params.message,str):") {
            body += 4
        }
        if take(body, "if params.message.startswith($):", "if params.message.endswith($):", "if params.message==$:") {
            let match = lines[index - 1]
            guard let command = match.literals.first, !command.isEmpty, command.utf8.count <= 128 else { return nil }
            if match.code.contains("startswith") {
                self.condition = .prefix(command)
            } else if match.code.contains("endswith") {
                self.condition = .suffix(command)
            } else {
                self.condition = .exact(command)
            }
            body += 4
        } else if take(body, "if params.message:") {
            self.condition = .nonempty
            body += 4
        } else {
            self.condition = .always
        }

        if !resultObject && !javaString && take(body, "return HookResult(strategy=HookStrategy.CANCEL)") {
            self.operations = [.cancel]
        } else {
            var operations: [Operation] = []
            var remaining = 8
            var usedJava = false
            while index < lines.count, lines[index].indent == body,
                  lines[index].code.hasPrefix("params.message=") || lines[index].code.hasPrefix("params.message+=") {
                let assignment = lines[index]
                if javaString, let expression = AyuPluginJavaString(code: assignment.code, literals: assignment.literals) {
                    remaining -= expression.operationCount
                    operations.append(.javaString(expression))
                    usedJava = true
                } else {
                    guard let next = Self.parseAssignment(assignment) else {
                        report(.assignment(assignment.number))
                        return nil
                    }
                    remaining -= next.count
                    operations.append(contentsOf: next)
                }
                guard remaining >= 0 else {
                    report(.operationLimit(assignment.number))
                    return nil
                }
                index += 1
            }
            guard !operations.isEmpty else { unexpected(); return nil }
            self.operations = operations
            if resultObject {
                guard take(body, "result.strategy=HookStrategy.MODIFY", "result.strategy=HookStrategy.MODIFY_FINAL"),
                      take(body, "result.params=params") else { unexpected(); return nil }
            } else {
                guard take(body, "return HookResult(strategy=HookStrategy.MODIFY,params=params)",
                           "return HookResult(strategy=HookStrategy.MODIFY_FINAL,params=params)") else { unexpected(); return nil }
            }
            // Report an unexpected statement before checking for an unused import.
            guard usedJava == javaString else { return nil }
        }
        if resultObject {
            guard take(8, "return result") else { unexpected(); return nil }
        } else if body > 8 {
            guard take(8, "return HookResult()") else { unexpected(); return nil }
        }
        guard index == lines.count else { unexpected(); return nil }
    }

    // Only the first argument of the draft setter is portable.
    // No method lookup, registration, callbacks, or access to the Android object.
    private static func parseDraftHook(_ lines: ArraySlice<Line>, javaString: Bool, report: (Issue) -> Void) -> [Operation]? {
        var rest = lines
        func take(_ indent: Int, _ code: String) -> Bool {
            guard let line = rest.first, line.indent == indent, line.code == code else { return false }
            rest = rest.dropFirst()
            return true
        }
        func className(parent: String) -> String? {
            let suffix = "(\(parent)):"
            guard let line = rest.first, line.indent == 0, line.code.hasPrefix("class "), line.code.hasSuffix(suffix) else { return nil }
            let name = String(line.code.dropFirst(6).dropLast(suffix.count))
            guard let first = name.utf8.first, (65 ... 90).contains(first), name.utf8.count <= 80,
                  name.utf8.allSatisfy({ (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || $0 == 95 }),
                  !["None", "True", "False", "BasePlugin", "MethodHook", "String"].contains(name) else { return nil }
            rest = rest.dropFirst()
            return name
        }
        guard let handler = className(parent: "MethodHook"),
              take(4, "def before_hooked_method(self,param):") else { return nil }
        var operations: [Operation] = []
        var remaining = 8
        var usedJava = false
        while let line = rest.first, line.indent == 8 {
            var operationLine = line.number
            if take(8, "text=param.args[0]") || take(8, "text=str(param.args[0])") {
                guard let valueLine = rest.first, let format = valueLine.literals.first, take(8, "param.args[0]=f$") else {
                    report(.assignment(rest.first?.number ?? line.number))
                    return nil
                }
                let pieces = format.components(separatedBy: "{text}")
                guard pieces.count == 2, pieces.allSatisfy({ !$0.utf8.contains(123) && !$0.utf8.contains(125) }) else {
                    report(.assignment(valueLine.number))
                    return nil
                }
                operationLine = valueLine.number
                operations.append(.surround(pieces[0], pieces[1]))
                remaining -= 1
            } else if javaString, let expression = AyuPluginJavaString(code: line.code, literals: line.literals, input: .draft) {
                rest = rest.dropFirst()
                usedJava = true
                operations.append(.javaString(expression))
                remaining -= expression.operationCount
            } else {
                guard let parsed = Self.parseAssignment(line, prefix: "param.args[0]=str(param.args[0]).") else {
                    report(.assignment(line.number))
                    return nil
                }
                rest = rest.dropFirst()
                operations.append(contentsOf: parsed)
                remaining -= parsed.count
            }
            guard remaining >= 0 else {
                report(.operationLimit(operationLine))
                return nil
            }
        }
        guard !operations.isEmpty, usedJava == javaString,
              let plugin = className(parent: "BasePlugin"), plugin != handler,
              take(4, "def on_plugin_load(self):"), let lookup = rest.first else { return nil }
        // DEX 20261104: (CharSequence), (CharSequence, boolean),
        // (CharSequence, boolean, boolean). The rule can only use args[0].
        let extra = lookup.literals.count - 3
        guard (0 ... 2).contains(extra),
              lookup.literals == ["org.telegram.ui.Components.ChatActivityEnterView", "setFieldText", "java.lang.CharSequence"] + Array(repeating: "boolean", count: extra),
              take(8, "method=get_method($,$,$" + String(repeating: ",$", count: extra) + ")") else { return nil }
        if take(8, "if method is None:") {
            guard take(12, "return") else { return nil }
        }
        guard take(8, "self.hook_method(method,\(handler)())"), rest.isEmpty else { return nil }
        return operations
    }

    // https://plugins.exteragram.app/docs/first-plugin
    // Bind one Input to get_setting. Only the text field changes state.
    // Static documentation and the optional literal startup log have no effects.
    private static func parseTemplate(_ lines: ArraySlice<Line>, value: String) -> AyuPluginTemplate? {
        var rest = lines
        func take(_ indent: Int, _ code: String) -> Bool {
            guard let line = rest.first, line.indent == indent, line.code == code else { return false }
            rest = rest.dropFirst()
            return true
        }
        func literal(_ indent: Int, _ code: String) -> String? {
            guard let text = rest.first?.literals.first, take(indent, code) else { return nil }
            return text
        }
        _ = take(8, "self.logger.info($)")
        guard take(4, "def create_settings(self)->List[Any]:"), take(8, "return[") else { return nil }
        _ = take(12, "Header(text=$),")
        guard take(12, "Input("),
              let key = literal(16, "key=$,"), !key.isEmpty,
              let title = literal(16, "text=$,"),
              take(16, "default=DEFAULT_TEMPLATE,") else { return nil }
        _ = take(16, "subtext=$,")
        _ = take(16, "icon=$,")
        guard take(12, "),") else { return nil }
        if take(12, "Text(") {
            guard take(16, "text=$,") else { return nil }
            _ = take(16, "subtext=$,")
            _ = take(16, "icon=$,")
            guard take(12, "),") else { return nil }
        }
        guard take(8, "]"),
              take(4, "def on_send_message_hook(self,account:int,params:Any)->HookResult:"),
              literal(8, "if not isinstance(getattr(params,$,None),str):") == "message",
              take(12, "return HookResult()"),
              take(8, "raw_text=params.message.strip()"),
              let command = literal(8, "if not raw_text.startswith($):"),
              take(12, "return HookResult()"),
              literal(8, "parts=raw_text.split($,1)") == " ",
              literal(8, "name=parts[1].strip()if len(parts)>1 else$") == "",
              take(8, "if not name:"),
              let usage = literal(12, "params.message=$"),
              take(12, "return HookResult(strategy=HookStrategy.MODIFY,params=params)"),
              let setting = literal(8, "template=self.get_setting($,DEFAULT_TEMPLATE)"),
              setting.utf8.elementsEqual(key.utf8) else { return nil }
        if take(8, "try:") {
            // Invalid template edits are rejected by the editor before activation.
            guard take(12, "params.message=template.format(name=name)"),
                  take(8, "except Exception:"), take(12, "params.message=$") else { return nil }
        } else {
            guard take(8, "params.message=template.format(name=name)") else { return nil }
        }
        guard take(8, "return HookResult(strategy=HookStrategy.MODIFY,params=params)"), rest.isEmpty else { return nil }
        return AyuPluginTemplate(title: title, value: value, command: command, usage: usage)
    }

    private static func parseAssignment(_ line: Line, prefix: String = "params.message=params.message.") -> [Operation]? {
        var operations: [Operation] = []
        let chain: Substring
        if prefix == "params.message=params.message." {
            switch line.code {
            case "params.message+=$", "params.message=params.message+$":
                guard line.literals.count == 1 else { return nil }
                return [.surround("", line.literals[0])]
            case "params.message=$+params.message":
                guard line.literals.count == 1 else { return nil }
                return [.surround(line.literals[0], "")]
            case "params.message=$+params.message+$":
                guard line.literals.count == 2 else { return nil }
                return [.surround(line.literals[0], line.literals[1])]
            default: break
            }
        }
        if prefix == "params.message=params.message.", line.code == "params.message=$", let value = line.literals.first {
            return [.constant(value)]
        } else if prefix == "params.message=params.message.", line.code == "params.message=f$", let value = line.literals.first {
            let parts = value.components(separatedBy: "{params.message}")
            guard parts.count == 2, parts.allSatisfy({ !$0.utf8.contains(123) && !$0.utf8.contains(125) }) else { return nil }
            return [.surround(parts[0], parts[1])]
        } else if prefix == "params.message=params.message.", line.code.hasPrefix("params.message=params.message[") {
            let rest = line.code.dropFirst(prefix.count)
            guard let end = rest.firstIndex(of: "]") else { return nil }
            let bounds = rest[..<end].split(separator: ":", omittingEmptySubsequences: false)
            guard bounds.count == 2 else { return nil }
            let start = Int(bounds[0])
            let stop = Int(bounds[1])
            for (bound, number) in zip(bounds, [start, stop]) where !bound.isEmpty {
                guard let number, (-9999 ... 9999).contains(number), String(number) == bound else { return nil }
            }
            operations.append(.slice(start, stop))
            let tail = rest[rest.index(after: end)...]
            if tail.isEmpty { return operations }
            guard tail.first == "." else { return nil }
            chain = tail.dropFirst()
        } else {
            guard line.code.hasPrefix(prefix) else { return nil }
            chain = line.code.dropFirst(prefix.count)
        }
        let calls = chain.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 8).contains(calls.count) else { return nil }
        var args = line.literals.makeIterator()
        for call in calls {
            switch call {
            case "replace($,$)":
                guard let old = args.next(), !old.isEmpty, let new = args.next() else { return nil }
                operations.append(.replace(old, new, nil))
            case "removeprefix($)":
                guard let prefix = args.next() else { return nil }
                operations.append(.removePrefix(prefix))
            case "removesuffix($)":
                guard let suffix = args.next() else { return nil }
                operations.append(.removeSuffix(suffix))
            case let limited where limited.hasPrefix("replace($,$,") && limited.hasSuffix(")"):
                let digits = limited.dropFirst("replace($,$,".count).dropLast()
                guard (1 ... 4).contains(digits.count), let count = Int(digits), String(count) == digits,
                      let old = args.next(), !old.isEmpty, let new = args.next() else { return nil }
                operations.append(.replace(old, new, count))
            case "upper()": operations.append(.uppercase)
            case "lower()": operations.append(.lowercase)
            case "strip()": operations.append(.strip(leading: true, trailing: true))
            case "lstrip()": operations.append(.strip(leading: true, trailing: false))
            case "rstrip()": operations.append(.strip(leading: false, trailing: true))
            default: return nil
            }
        }
        guard args.next() == nil else { return nil }
        return operations
    }
}
