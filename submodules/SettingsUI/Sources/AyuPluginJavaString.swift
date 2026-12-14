import Foundation

/// A bounded native translation of string expressions, without loading Java.
/// A constructor yields a Java object, while a Java String method result
/// crosses back as Python str. Require another explicit String(...) wrapper
/// for each subsequent Java call. See Chaquopy 16:
/// https://github.com/chaquo/chaquopy/blob/16.0.0/product/runtime/src/main/python/java/class.pxi#L788
/// https://github.com/chaquo/chaquopy/blob/16.0.0/product/runtime/src/main/python/java/conversion.pxi#L85
struct AyuPluginJavaString: Codable {
    private enum Operation: Codable {
        case trim
        case strip
        case stripLeading
        case stripTrailing
        case concat(String)
        case replace(String, String)
        case repeatText(Int)
    }

    private let operations: [Operation]

    var operationCount: Int { self.operations.count }

    var reviewSteps: [String] {
        return self.operations.map { operation in
            switch operation {
            case .trim: return "Java · trim()"
            case .strip: return "Java · strip()"
            case .stripLeading: return "Java · stripLeading()"
            case .stripTrailing: return "Java · stripTrailing()"
            case let .concat(value): return "Java · concat(\(String(reflecting: value)))"
            case let .replace(old, new): return "Java · replace(\(String(reflecting: old)), \(String(reflecting: new)))"
            case let .repeatText(count): return "Java · repeat(\(count))"
            }
        }
    }

    // Re-check persisted operations before using any count in arithmetic.
    var validForLibrary: Bool {
        guard (1 ... 8).contains(self.operationCount) else { return false }
        return self.operations.allSatisfy { operation in
            switch operation {
            case .trim, .strip, .stripLeading, .stripTrailing:
                return true
            case let .concat(value):
                return AyuPluginTextRule.validLiteral(value)
            case let .replace(old, new):
                return !old.isEmpty && AyuPluginTextRule.validLiteral(old) && AyuPluginTextRule.validLiteral(new)
            case let .repeatText(count):
                return (0 ... 64).contains(count)
            }
        }
    }

    enum Input {
        case message
        case draft
    }

    init?(code: String, literals: [String], input: Input = .message) {
        guard code.utf8.count <= 1024, code.utf8.allSatisfy({ $0 < 128 }), literals.count <= 8 else { return nil }
        var rest = code[...]
        var arguments = literals.makeIterator()
        func take(_ prefix: String) -> Bool {
            guard rest.hasPrefix(prefix) else { return false }
            rest = rest.dropFirst(prefix.count)
            return true
        }

        let target = input == .draft ? "param.args[0]" : "params.message"
        guard take(target + "=str(") else { return nil }
        var depth = 0
        while take("String(") {
            depth += 1
            guard depth <= 8 else { return nil }
        }
        // The first argument has type CharSequence. Require explicit conversion
        // before passing it to a Java String constructor.
        guard depth > 0, take(input == .draft ? "str(param.args[0])" : "params.message") else { return nil }
        var operations: [Operation] = []
        for _ in 0 ..< depth {
            guard take(").") else { return nil }
            if take("trim()") {
                operations.append(.trim)
            } else if take("strip()") {
                operations.append(.strip)
            } else if take("stripLeading()") {
                operations.append(.stripLeading)
            } else if take("stripTrailing()") {
                operations.append(.stripTrailing)
            } else if take("concat($)") || take("concat(String($))") {
                guard let suffix = arguments.next(), suffix.utf8.count <= 512,
                      !suffix.unicodeScalars.contains(where: {
                          $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
                              || $0.value == 0x2028 || $0.value == 0x2029 || $0.value == 0xfffc
                      }) else { return nil }
                operations.append(.concat(suffix))
            } else if take("replace(String($),String($))") {
                // Explicit Java Strings select the literal CharSequence overload.
                guard let old = arguments.next(), !old.isEmpty, old.utf8.count <= 512,
                      let new = arguments.next(), new.utf8.count <= 512 else { return nil }
                operations.append(.replace(old, new))
            } else if take("repeat(") {
                let digits = rest.prefix { $0 >= "0" && $0 <= "9" }
                guard (1 ... 2).contains(digits.count), let count = Int(digits),
                      count <= 64, String(count) == digits else { return nil }
                rest = rest.dropFirst(digits.count)
                guard take(")") else { return nil }
                operations.append(.repeatText(count))
            } else {
                return nil
            }
        }
        guard rest == ")", arguments.next() == nil else { return nil }
        self.operations = operations
    }

    /// Character.isWhitespace(int) on JDK 17. In particular, U+00A0,
    /// U+2007 and U+202F are nonbreaking and survive strip().
    private static func isJavaWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09 ... 0x0d, 0x1c ... 0x20, 0x1680, 0x2000 ... 0x2006,
             0x2008 ... 0x200a, 0x2028 ... 0x2029, 0x205f, 0x3000:
            return true
        default:
            return false
        }
    }

    private static func stripped(_ text: String, leading: Bool, trailing: Bool, trim: Bool = false) -> String {
        let scalars = Array(text.unicodeScalars)
        func remove(_ scalar: Unicode.Scalar) -> Bool {
            return trim ? scalar.value <= 0x20 : Self.isJavaWhitespace(scalar)
        }
        var lower = 0
        var upper = scalars.count
        while leading && lower < upper && remove(scalars[lower]) { lower += 1 }
        while trailing && lower < upper && remove(scalars[upper - 1]) { upper -= 1 }
        var result = ""
        result.unicodeScalars.append(contentsOf: scalars[lower ..< upper])
        return result
    }

    func apply(_ input: String, limit: Int) -> String? {
        guard input.utf8.count <= limit else { return nil }
        var text = input
        for operation in self.operations {
            switch operation {
            case .trim:
                text = Self.stripped(text, leading: true, trailing: true, trim: true)
            case .strip:
                text = Self.stripped(text, leading: true, trailing: true)
            case .stripLeading:
                text = Self.stripped(text, leading: true, trailing: false)
            case .stripTrailing:
                text = Self.stripped(text, leading: false, trailing: true)
            case let .concat(suffix):
                guard suffix.utf8.count <= limit - text.utf8.count else { return nil }
                text.append(contentsOf: suffix)
            case let .replace(old, new):
                guard let result = AyuPluginTextRule.replacing(text, old: old, new: new, limit: limit) else { return nil }
                text = result
            case let .repeatText(count):
                guard count == 0 || text.utf8.count <= limit / count else { return nil }
                text = String(repeating: text, count: count)
            }
        }
        return text
    }
}
