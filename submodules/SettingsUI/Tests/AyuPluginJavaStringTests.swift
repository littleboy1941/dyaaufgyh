import Foundation
import XCTest
@testable import SettingsUI

final class AyuPluginJavaStringTests: XCTestCase {
    // The local JDK check reads these same vectors, never the source of a plugin.
    private let vectors: [(String, String, String)] = [
        ("trim()", "\u{0}\t  Тест 🦊\r\u{1f}", "Тест 🦊"),
        ("trim()", "\u{2003}текст\u{3000}", "\u{2003}текст\u{3000}"),
        ("trim()", " \u{301}x \n", "\u{301}x"),
        ("trim()", "\n\r\t", ""),
        ("strip()", "\u{2003}текст\u{3000}", "текст"),
        ("strip()", "\u{1680}\u{a0}x\u{2007} \u{202f}\u{205f}", "\u{a0}x\u{2007} \u{202f}"),
        ("strip()", "\u{9}\u{1c}\u{2000}\u{2006}\u{2008}\u{200a}\u{2028}\u{2029}", ""),
        ("strip()", "\u{0}\u{85}x\u{200b}\u{feff}", "\u{0}\u{85}x\u{200b}\u{feff}"),
        ("strip()", "", ""),
        ("stripLeading()", "\u{3000}a\u{301} ", "a\u{301} "),
        ("stripTrailing()", " a\u{301}\u{3000}", " a\u{301}"),
        ("concat($)", "e\u{301}", "e\u{301}!🦊"),
        ("concat(String($))", "", "!🦊"),
        ("replace(String($),String($))", "aaaab", "🦊🦊b"),
        ("replace(String($),String($))", "aabaaa", "🦊b🦊a"),
        ("repeat(0)", "x", ""),
        ("repeat(1)", "👨‍👩‍👧‍👦", "👨‍👩‍👧‍👦"),
        ("repeat(3)", "Я🦊", "Я🦊Я🦊Я🦊")
    ]

    private func parse(_ body: String, literals: [String] = []) -> AyuPluginJavaString? {
        return AyuPluginJavaString(code: "params.message=str(" + body + ")", literals: literals)
    }

    func testJavaStringVectors() throws {
        for (operation, input, expected) in self.vectors {
            let arguments = operation.hasPrefix("replace(") ? ["aa", "🦊"] : (operation.contains("$") ? ["!🦊"] : [])
            let rule = try XCTUnwrap(self.parse("String(params.message)." + operation, literals: arguments))
            let output = try XCTUnwrap(rule.apply(input, limit: 4096))
            XCTAssertTrue(output.utf8.elementsEqual(expected.utf8), operation)
        }
    }

    func testJavaStringNestedCallsKeepArgumentOrderAndLimitEveryStep() throws {
        let edit = "String(params.message).replace(String($),String($))"
        let exact = try XCTUnwrap(self.parse(edit, literals: [".", "а"]))
        XCTAssertEqual(exact.apply("a.b.", limit: 6), "aаbа")
        XCTAssertNil(exact.apply("a.b.", limit: 5))
        XCTAssertNil(self.parse(edit, literals: ["", "a"]))
        XCTAssertNil(self.parse(edit, literals: ["a"]))
        let nested = "String(String(String(params.message).trim()).concat($)).concat(String($))"
        let rule = try XCTUnwrap(self.parse(nested, literals: ["Я", "🦊"]))
        XCTAssertEqual(rule.apply(" x ", limit: 7), "xЯ🦊")
        XCTAssertNil(rule.apply(" x ", limit: 6))
        let repeated = try XCTUnwrap(self.parse("String(params.message).repeat(64)"))
        XCTAssertEqual(repeated.apply("🦊", limit: 256), String(repeating: "🦊", count: 64))
        XCTAssertNil(repeated.apply("🦊", limit: 255))
        let intermediate = try XCTUnwrap(self.parse("String(String(params.message).repeat(2)).trim()"))
        XCTAssertNil(intermediate.apply("  ", limit: 3))
        XCTAssertNil(rule.apply(" x ", limit: -1))
    }

    func testJavaStringRequiresMatchingImportAndWholeCallback() throws {
        let source = """
        from java.lang import String
        from base_plugin import BasePlugin, HookResult, HookStrategy
        __id__ = "java_text"
        __name__ = "Строки"
        __version__ = "1"
        class TextExample(BasePlugin):
            def on_plugin_load(self):
                self.add_on_send_message_hook()
            def on_send_message_hook(self, account, params):
                params.message = str(String(String(params.message).trim()).concat("!"))
                return HookResult(strategy=HookStrategy.MODIFY, params=params)
        """
        func read(_ code: String) -> AyuPluginTextRule? {
            let data = Data(code.utf8)
            var header = AyuPluginCatalog.SourceMetadata()
            guard case .source = AyuPluginCatalog.FileReview.inspect(data, metadata: { header = $0 }) else { return nil }
            return AyuPluginTextRule(source: data, header: header)
        }
        let rule = try XCTUnwrap(read(source))
        XCTAssertTrue(rule.usesJavaString)
        XCTAssertEqual(rule.draftReplacement("  Пример 🦊\n"), "Пример 🦊!")
        XCTAssertEqual(rule.preview(String(repeating: "я", count: 2048)), .tooLong)
        let replace = source.replacingOccurrences(of: ".concat(\"!\")", with: ".replace(String(\"a\"), String(\"я\"))")
        let replacing = try XCTUnwrap(read(replace))
        XCTAssertEqual(replacing.draftReplacement(" aab "), "яяb")
        XCTAssertEqual(replacing.draftReplacement(" aaб "), "яяб")
        for (old, new) in [
            ("from java.lang import String", ""),
            ("from java.lang import String", "from java.lang import String, System"),
            ("class TextExample", "class String"),
            ("str(String(String(params.message).trim()).concat(\"!\"))", "params.message.lower()"),
            ("String(String(params.message).trim())", "String(params.message).trim()")
        ] {
            let changed = source.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(changed, source)
            XCTAssertNil(read(changed))
        }
        XCTAssertNil(read(source + "\n        extra()"))
    }

    func testJavaStringRejectsUnknownCallsAndAmbiguousOrExcessiveArguments() {
        for method in ["replace($,$)", "replaceAll($,$)", "toLowerCase()", "toUpperCase()", "substring(1)",
                       "repeat(65)", "repeat(00)", "repeat(-1)", "repeat(1.0)", "repeat(n)", "concat(other)",
                       "trim().concat($)", "trim())+str(String(params.message).trim(", "getClass()"] {
            let arguments = method.filter { $0 == "$" }.map { _ in "x" }
            XCTAssertNil(self.parse("String(params.message)." + method, literals: arguments), method)
        }
        XCTAssertNil(self.parse("String(params.message).concat($)"))
        XCTAssertNil(self.parse("String(params.message).trim()", literals: ["extra"]))
        XCTAssertNil(self.parse("String(other).trim()"))
        XCTAssertNil(self.parse("String(params.message).concat($)", literals: ["\u{202e}"]))
        XCTAssertNil(self.parse("String(params.message).concat($)", literals: [String(repeating: "я", count: 257)]))
        let eight = String(repeating: "String(", count: 8) + "params.message" + String(repeating: ").trim()", count: 8)
        XCTAssertNotNil(self.parse(eight))
        XCTAssertNil(self.parse("String(" + eight + ").trim()"))
    }
}
