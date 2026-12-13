import Foundation
import XCTest
@testable import SettingsUI

final class AyuPluginTextRuleTests: XCTestCase {
    // Shape of the outgoing-message example in the SDK's Plugin Class guide.
    private let guide = """
    from typing import Any
    from base_plugin import BasePlugin, HookResult, HookStrategy
    __id__ = "demo"
    __name__ = 'Привет'
    __version__ = '1'
    __icon__ = "exteraPlugins/1"

    class Welcome(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook()

        def on_send_message_hook(self, account: int, params: Any) -> HookResult:
            result = HookResult()
            if hasattr(params, "message") and isinstance(params.message, str):
                if params.message.startswith(".hi "):
                    params.message = params.message.replace(".hi ", "Привет, ")
                    result.strategy = HookStrategy.MODIFY
                    result.params = params
            return result
    """

    private let direct = """
    from base_plugin import BasePlugin, HookStrategy, HookResult
    __id__ = "sample"
    __name__ = "Проба"
    __version__ = "2"
    class Sample(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook(100)
        def on_send_message_hook(self, account, params):
            if params.message:
                params.message = params.message.replace('a', 'aa').replace('b', 'bb')
                return HookResult(strategy=HookStrategy.MODIFY, params=params)
            return HookResult()
    """

    private func rule(_ source: String, report: (AyuPluginTextRule.Issue) -> Void = { _ in }) -> AyuPluginTextRule? {
        let bytes = Data(source.utf8)
        var header = AyuPluginCatalog.SourceMetadata()
        guard case .source = AyuPluginCatalog.FileReview.inspect(bytes, metadata: { header = $0 }) else { return nil }
        return AyuPluginTextRule(source: bytes, header: header, report: report)
    }

    func testGuideMatchesOnlyPrefixAndReplacesAllOccurrences() throws {
        let source = "\u{feff}" + self.guide.replacingOccurrences(of: "\n", with: "\r\n")
        let rule = try XCTUnwrap(self.rule(source))
        XCTAssertEqual(rule.preview(".hi Вера"), .modified("Привет, Вера"))
        XCTAssertEqual(rule.preview(".hi Антон, .hi Оля!"), .modified("Привет, Антон, Привет, Оля!"))
        XCTAssertEqual(rule.preview("до .hi Антон"), .unchanged)
        XCTAssertEqual(rule.preview(".Hi Вера"), .unchanged)
        XCTAssertEqual(rule.preview(""), .unchanged)
    }

    func testChainingOnOriginalOccurrencesAndCaseConversions() throws {
        let rule = try XCTUnwrap(self.rule(self.direct))
        XCTAssertEqual(rule.preview(""), .unchanged)
        XCTAssertEqual(rule.preview("apple"), .modified("aapple"))
        XCTAssertEqual(rule.preview("broke"), .modified("bbroke"))
        XCTAssertEqual(rule.preview("abab"), .modified("aabbaabb"))
        let convert = self.direct
            .replacingOccurrences(of: ".replace('a', 'aa').replace('b', 'bb')", with: ".strip().lower().replace('ё', 'е').upper() # note")
            .replacingOccurrences(of: "HookStrategy.MODIFY", with: "HookStrategy.MODIFY_FINAL")
        XCTAssertEqual(try XCTUnwrap(self.rule(convert)).preview("  Ёжик  "), .modified("ЕЖИК"))
    }

    func testBoundedReplaceAndAffixesAreLiteralAndOnlyRunOnce() throws {
        func converted(_ calls: String) -> AyuPluginTextRule? {
            return self.rule(self.direct.replacingOccurrences(of: ".replace('a', 'aa').replace('b', 'bb')", with: calls))
        }
        let rule = try XCTUnwrap(converted(".removeprefix('.hi ').removesuffix('!').replace('я', '🦊', 1)"))
        XCTAssertEqual(rule.preview(".hi .hi я я!!"), .modified(".hi 🦊 я!"))
        XCTAssertEqual(rule.preview(".hi я!"), .modified("🦊"))
        XCTAssertEqual(rule.preview(".HI я"), .modified(".HI 🦊"))
        let bytes = try XCTUnwrap(converted(".removeprefix('e').removesuffix('é')"))
        XCTAssertEqual(bytes.preview("e\u{301}e\u{301}"), .modified("\u{301}e\u{301}"))
        XCTAssertEqual(bytes.preview("eé"), .modified(""))
        XCTAssertEqual(try XCTUnwrap(converted(".replace('aa', 'b', 1)")).preview("aaaaa"), .modified("baaa"))
        XCTAssertEqual(try XCTUnwrap(converted(".replace('a', 'b', 0)")).preview("aa"), .modified("aa"))
        XCTAssertEqual(try XCTUnwrap(converted(".replace('a', 'bb', 1)")).preview(String(repeating: "a", count: 4096)), .tooLong)
        for invalid in [".replace('', 'x', 1)", ".replace('a', 'x', 01)", ".replace('a', 'x', count)",
                        ".replace('a', 'x', 1.0)", ".removeprefix(other)", ".removesuffix('a', 'b')"] {
            XCTAssertNil(converted(invalid), invalid)
        }
    }

    func testExactCommandLiteralAndCancellation() throws {
        let exact = self.direct.replacingOccurrences(of: "if params.message:", with: "if params.message == '.ping':")
        let command = exact.replacingOccurrences(of: "params.message.replace('a', 'aa').replace('b', 'bb')", with: "\"#\\\"ok\\\"\"")
        let rule = try XCTUnwrap(self.rule(command))
        XCTAssertEqual(rule.preview(".ping"), .modified("#\"ok\""))
        XCTAssertEqual(rule.preview(".ping "), .unchanged)
        let cancel = exact
            .replacingOccurrences(of: "params.message = params.message.replace('a', 'aa').replace('b', 'bb')", with: "# block")
            .replacingOccurrences(of: "HookStrategy.MODIFY, params=params", with: "HookStrategy.CANCEL")
        let block = try XCTUnwrap(self.rule(cancel))
        XCTAssertEqual(block.preview(".ping"), .cancelled)
        XCTAssertEqual(block.preview(".ping pong"), .unchanged)
        XCTAssertFalse(block.canEditDraft)
        XCTAssertNil(block.draftReplacement(".ping"))
        var library = AyuPluginLibrary()
        XCTAssertThrowsError(try library.save(block, template: nil, replacing: nil))
        XCTAssertTrue(library.rules.isEmpty)
    }

    func testManualDraftOnlyOffersRealNonemptyChanges() throws {
        let rule = try XCTUnwrap(self.rule(self.guide))
        XCTAssertTrue(rule.canEditDraft)
        XCTAssertEqual(rule.name, "Привет")
        XCTAssertEqual(rule.draftReplacement(".hi Юля"), "Привет, Юля")
        XCTAssertNil(rule.draftReplacement(""))
        XCTAssertNil(rule.draftReplacement("Привет, Юля"))
        XCTAssertNil(rule.draftReplacement(".hi " + String(repeating: "x", count: 4096)))
        XCTAssertNil(rule.draftReplacement(".hi \u{fffc}"))
        let placeholder = self.guide.replacingOccurrences(of: "Привет, ", with: "\u{fffc}")
        XCTAssertNil(try XCTUnwrap(self.rule(placeholder)).draftReplacement(".hi Юля"))
        let source = self.direct.replacingOccurrences(of: "params.message.replace('a', 'aa').replace('b', 'bb')", with: "params.message.strip()")
        let trim = try XCTUnwrap(self.rule(source))
        XCTAssertEqual(trim.preview("   "), .modified(""))
        XCTAssertNil(trim.draftReplacement("   "))
        XCTAssertNil(trim.draftReplacement("unchanged"))
        XCTAssertEqual(trim.draftReplacement("  word "), "word")
    }

    func testByteLimitsAndExactUnicodeMatching() throws {
        let rule = try XCTUnwrap(self.rule(self.direct))
        let limit = AyuPluginTextRule.textLimit
        XCTAssertEqual(rule.preview(String(repeating: "a", count: limit / 2)), .modified(String(repeating: "a", count: limit)))
        XCTAssertEqual(rule.preview(String(repeating: "b", count: 1 + limit / 2)), .tooLong)
        XCTAssertEqual(rule.preview(String(repeating: "🖤", count: 1 + limit / 4)), .tooLong)
        let unicode = self.direct.replacingOccurrences(of: ".replace('a', 'aa').replace('b', 'bb')", with: ".replace('é', 'X')")
        XCTAssertEqual(try XCTUnwrap(self.rule(unicode)).preview("ée\u{301}"), .modified("Xe\u{301}"))
        XCTAssertNil(self.rule(self.direct + "\n#" + String(repeating: "a", count: AyuPluginTextRule.sourceLimit)))
    }

    private var templatePlugin: String {
        return """
        from typing import Any, List
        from base_plugin import BasePlugin, HookResult, HookStrategy
        from ui.settings import Header, Input, Text
        __id__ = "thanks"
        __version__ = "1.1"
        __name__ = "Благодарность"
        DEFAULT_TEMPLATE = "Спасибо, {name}!"
        class Thanks(BasePlugin):
            def on_plugin_load(self):
                self.add_on_send_message_hook()
                self.logger.info("ready")
            def create_settings(self) -> List[Any]:
                return [
                    Header(text="Параметры"),
                    Input(
                        key="greeting",
                        text="Обращение",
                        default=DEFAULT_TEMPLATE,
                        subtext="Укажите {name}",
                        icon="msg_edit",
                    ),
                    Text(
                        text="Подсказка",
                        subtext=".thx Анна",
                        icon="msg_info",
                    ),
                ]
            def on_send_message_hook(self, account: int, params: Any) -> HookResult:
                if not isinstance(getattr(params, "message", None), str):
                    return HookResult()
                raw_text = params.message.strip()
                if not raw_text.startswith(".thx"):
                    return HookResult()
                parts = raw_text.split(" ", 1)
                name = parts[1].strip() if len(parts) > 1 else ""
                if not name:
                    params.message = "Добавьте имя"
                    return HookResult(strategy=HookStrategy.MODIFY, params=params)
                template = self.get_setting("greeting", DEFAULT_TEMPLATE)
                try:
                    params.message = template.format(name=name)
                except Exception:
                    params.message = "Ошибка"
                return HookResult(strategy=HookStrategy.MODIFY, params=params)
        """
    }

    func testSettingsTemplateIsBoundToOneFieldAndOneRule() throws {
        let original = try XCTUnwrap(self.rule(self.templatePlugin))
        XCTAssertEqual(original.templateInput?.title, "Обращение")
        XCTAssertEqual(original.templateInput?.value, "Спасибо, {name}!")
        XCTAssertEqual(original.preview(".thx"), .modified("Добавьте имя"))
        XCTAssertEqual(original.preview(".thx\tЮля"), .modified("Добавьте имя"))
        XCTAssertEqual(original.preview(" .thx  Иван Иванов "), .modified("Спасибо, Иван Иванов!"))
        XCTAssertEqual(original.preview(".THX Иван"), .unchanged)
        XCTAssertEqual(original.preview("до .thx Иван"), .unchanged)
        let custom = try XCTUnwrap(original.withTemplate("{{{name}}} и {name}"))
        XCTAssertEqual(custom.draftReplacement(".thx a{name}"), "{a{name}} и a{name}")
        XCTAssertEqual(original.draftReplacement(".thx Оля"), "Спасибо, Оля!")
        XCTAssertNil(try XCTUnwrap(self.rule(self.direct)).withTemplate("{name}"))
        let constant = try XCTUnwrap(original.withTemplate("ок"))
        XCTAssertEqual(constant.preview(".thx Ира"), .modified("ок"))
    }

    func testTemplateRestrictionsAndByteLimits() throws {
        let rule = try XCTUnwrap(self.rule(self.templatePlugin))
        for invalid in ["", " ", "{", "}", "{}", "{other}", "{name!s}", "{name.__class__}", "{name[0]}", "{name:99}", "\u{202e}", "\u{fffc}", "a\nb", String(repeating: "я", count: 257)] {
            XCTAssertNil(rule.withTemplate(invalid), invalid)
        }
        XCTAssertNotNil(rule.withTemplate(String(repeating: "я", count: 256)))
        let twice = try XCTUnwrap(rule.withTemplate("{name}{name}"))
        let name = String(repeating: "я", count: 1024)
        XCTAssertEqual(twice.preview(".thx " + name), .modified(name + name))
        XCTAssertEqual(twice.preview(".thx " + name + "a"), .tooLong)
        for (old, new) in [
            ("key=\"greeting\"", "key=\"other\""),
            ("self.logger.info(\"ready\")", "self.logger.info(params)"),
            ("template.format(name=name)", "template.format(name=params)"),
            ("split(\" \", 1)", "split(\" \", 2)"),
            ("Header(text=", "Action(text="),
            ("Спасибо, {name}!", "{name.__class__}"),
            ("if not name:", "if name:")
        ] {
            let changed = self.templatePlugin.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(changed, self.templatePlugin)
            XCTAssertNil(self.rule(changed))
        }
        XCTAssertNil(self.rule(self.templatePlugin + "\n        extra()"))
    }

    func testDraftHookTransformsOnlyOneSpecificArgument() throws {
        let source = """
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import get_method
        __id__ = "draft"
        __name__ = "Скобки"
        __version__ = "1"
        class Brackets(MethodHook):
            def before_hooked_method(self, param):
                text = param.args[0]
                param.args[0] = f"[{text}]"
        class Draft(BasePlugin):
            def on_plugin_load(self):
                method = get_method("org.telegram.ui.Components.ChatActivityEnterView", "setFieldText", "java.lang.CharSequence")
                if method is None:
                    return
                self.hook_method(method, Brackets())
        """
        let rule = try XCTUnwrap(self.rule(source))
        XCTAssertTrue(rule.usesDraftHook)
        XCTAssertFalse(rule.usesJavaString)
        XCTAssertEqual(rule.draftReplacement("x{text}"), "[x{text}]")
        var library = AyuPluginLibrary()
        try library.save(rule, template: nil, replacing: nil)
        let restored = try JSONDecoder().decode(AyuPluginLibrary.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(restored.entry(for: "draft")?.configured?.draftReplacement("пример"), "[пример]")
        XCTAssertEqual(rule.preview(String(repeating: "а", count: 2048)), .tooLong)
        let trim = source.replacingOccurrences(of: "text = param.args[0]\n        param.args[0] = f\"[{text}]\"",
            with: "param.args[0] = str(param.args[0]).strip().upper()")
        XCTAssertNotEqual(trim, source)
        XCTAssertEqual(try XCTUnwrap(self.rule(trim)).draftReplacement(" проба "), "ПРОБА")
        for (old, new) in [
            ("setFieldText", "setCaption"), ("ChatActivityEnterView", "SomeOtherView"),
            ("java.lang.CharSequence", "java.lang.String"), ("param.args[0]", "param.args[1]"),
            ("before_hooked_method", "after_hooked_method"), ("Brackets()", "Other()"),
            ("{text}", "{text.upper()}"), ("{text}", "{text}{other}"),
            ("{text}", "{text.__class__}"), ("f\"[", "f \"["), ("class Draft", "class Brackets"),
            ("return", "return 1"), ("from hook_utils", "from other")
        ] {
            let changed = source.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(changed, source)
            XCTAssertNil(self.rule(changed))
        }
        XCTAssertNil(self.rule(source + "\n        extra()"))
        XCTAssertNil(self.rule("from java.lang import String\n" + source))
    }

    func testDraftHookOverloadsAndMixedExpressions() throws {
        let combinedDraft = """
        from base_plugin import BasePlugin, MethodHook
        from hook_utils import get_method
        from java.lang import String
        __id__ = "draft_mixed"
        __name__ = "Черновик"
        __version__ = "1"
        class DraftText(MethodHook):
            def before_hooked_method(self, param):
                param.args[0] = str(param.args[0]).removeprefix(".go ").strip()
                param.args[0] = str(String(str(param.args[0])).concat("!"))
                text = str(param.args[0])
                param.args[0] = f"[{text}]"
        class Draft(BasePlugin):
            def on_plugin_load(self):
                method = get_method("org.telegram.ui.Components.ChatActivityEnterView", "setFieldText", "java.lang.CharSequence", "boolean", "boolean")
                self.hook_method(method, DraftText())
        """
        for count in 0 ... 2 {
            let argument = ", \"boolean\""
            let variant = combinedDraft.replacingOccurrences(of: argument + argument, with: String(repeating: argument, count: count))
            let rule = try XCTUnwrap(self.rule(variant))
            XCTAssertTrue(rule.usesDraftHook)
            XCTAssertTrue(rule.usesJavaString)
            XCTAssertEqual(rule.draftReplacement(".go  Привет 🌲 "), "[Привет 🌲!]")
            var library = AyuPluginLibrary()
            try library.save(rule, template: nil, replacing: nil)
            let restored = try JSONDecoder().decode(AyuPluginLibrary.self, from: JSONEncoder().encode(library))
            XCTAssertEqual(restored.entry(for: "draft_mixed")?.configured?.draftReplacement(".go  раз "), "[раз!]")
        }
        for (old, value) in [
            ("boolean", "java.lang.Boolean"), ("boolean", "int"),
            ("boolean", "boolean\", \"boolean"), ("param.args[0]", "param.args[1]"),
            ("String(str(param.args[0]))", "String(str(param.args[2]))"),
            ("String(str(param.args[0]))", "String(params.message)"),
            ("from java.lang import String\n", ""), ("concat", "unknown"),
            (".strip()", String(repeating: ".strip()", count: 6)),
            ("text = str(param.args[0])", "text = str(param.args[1])")
        ] {
            let changed = combinedDraft.replacingOccurrences(of: old, with: value)
            XCTAssertNotEqual(changed, combinedDraft)
            XCTAssertNil(self.rule(changed))
        }
    }

    private let mixedCommand = """
    from java.lang import String
    from base_plugin import BasePlugin, HookResult, HookStrategy
    __id__ = "mixed"
    __name__ = "Объявление"
    __version__ = "1"
    class Announcement(BasePlugin):
        def on_plugin_load(self):
            self.add_on_send_message_hook()
        def on_send_message_hook(self, account, params):
            if params.message.startswith(".news "):
                params.message = params.message[6:].lstrip()
                params.message = str(String(params.message).stripTrailing())
                params.message = f"Сегодня — {params.message}!"
                return HookResult(strategy=HookStrategy.MODIFY, params=params)
            return HookResult()
    """

    func testMixedCommandRunsInOrderAndRejectsUnsupportedRemainder() throws {
        let rule = try XCTUnwrap(self.rule(self.mixedCommand))
        XCTAssertTrue(rule.usesJavaString)
        XCTAssertEqual(rule.draftReplacement(".news    встреча   "), "Сегодня — встреча!")
        XCTAssertEqual(rule.preview(".news \u{a0}🦊\u{a0} "), .modified("Сегодня — 🦊\u{a0}!"))
        XCTAssertEqual(rule.preview(".NEWS текст"), .unchanged)
        XCTAssertEqual(rule.preview(".news " + String(repeating: "a", count: 4090)), .tooLong)
        for (old, new) in [
            ("[6:]", "[n:]"), ("[6:]", "[6:2:1]"), ("[6:]", "[01:]"), ("[6:]", "[0]"),
            ("[6:]", "[-10000:]"), ("[6:]", "[1:] + params.message"),
            ("{params.message}", "{params.message.upper()}"), ("{params.message}", "{params.message}{x}"),
            ("{params.message}", "{params.message!r}"), ("stripTrailing", "getClass"),
            ("lstrip()", String(repeating: "strip().", count: 6) + "strip()"),
            ("lstrip()", "strip()\n            other()")
        ] {
            XCTAssertNil(self.rule(self.mixedCommand.replacingOccurrences(of: old, with: new)), new)
        }
    }

    func testLibraryReviewsConfiguredTextOperationsInOrder() throws {
        var library = AyuPluginLibrary()
        let mixed = try XCTUnwrap(self.rule(self.mixedCommand))
        try library.save(mixed, template: nil, replacing: nil)
        let steps = mixed.reviewSteps
        XCTAssertEqual(steps.count, 5)
        XCTAssertEqual(Array(steps[1 ... 3]), ["Срез [6:]", "lstrip()", "Java · stripTrailing()"])
        XCTAssertFalse(library.review(mixed).contains("После замены"))
        let same = try XCTUnwrap(self.rule("# note\n" + self.mixedCommand))
        XCTAssertTrue(library.review(same).contains("Текстовые операции совпадают."))
        let changed = try XCTUnwrap(self.rule(self.mixedCommand.replacingOccurrences(of: "stripTrailing()", with: "trim()")))
        let report = library.review(changed)
        XCTAssertTrue(report.contains("После замены"))
        XCTAssertTrue(report.contains("Java · trim()"))
        XCTAssertTrue(report.contains("Java · stripTrailing()"))
        let original = try XCTUnwrap(self.rule(self.templatePlugin))
        try library.save(original, template: "Здравствуйте, {name}", replacing: nil)
        XCTAssertTrue(library.review(original).contains("Здравствуйте, {name}"))
        let configured = try XCTUnwrap(original.withTemplate("Здравствуйте, {name}"))
        XCTAssertFalse(library.review(configured).contains("После замены"))
    }

    func testLiteralConcatenationAndInvalidAssignments() throws {
        let target = "params.message = params.message.replace('a', 'aa').replace('b', 'bb')"
        func parsed(_ value: String) -> AyuPluginTextRule? {
            return self.rule(self.direct.replacingOccurrences(of: target, with: value))
        }
        for (code, expected) in [
            ("params.message += ' +'", "🦊 +"),
            ("params.message = params.message + '!'", "🦊!"),
            ("params.message = '# ' + params.message", "# 🦊"),
            ("params.message = '[' + params.message + ']'", "[🦊]"),
            ("params.message += '!'\n            params.message = '!' + params.message", "!🦊!")
        ] {
            let rule = try XCTUnwrap(parsed(code))
            XCTAssertEqual(rule.draftReplacement("🦊"), expected)
            XCTAssertTrue(rule.validForLibrary)
            XCTAssertEqual(rule.preview(String(repeating: "x", count: 4096)), .tooLong)
        }
        for code in ["params.message + = '!'", "params.message += params.message", "params.message += name",
                     "params.message = prefix + params.message + suffix", "params.message = '+' + params.message + call()"] {
            XCTAssertNil(parsed(code), code)
        }
    }

    func testLibraryEnabledRulesAndSafeModeInvalidateOpenEditorActions() throws {
        var library = AyuPluginLibrary()
        let thanks = try XCTUnwrap(self.rule(self.templatePlugin))
        let mixed = try XCTUnwrap(self.rule(self.mixedCommand))
        try library.save(thanks, template: "Здравствуй, {name}", replacing: nil)
        try library.save(mixed, template: nil, replacing: nil)
        XCTAssertTrue(library.draftRules(temporary: nil).isEmpty)
        let first = try XCTUnwrap(library.entry(for: "thanks"))
        try library.setEnabled(true, for: first)
        XCTAssertThrowsError(try library.setEnabled(false, for: first))
        let second = try XCTUnwrap(library.entry(for: "mixed"))
        try library.setEnabled(true, for: second)
        let before = library.draftRules(temporary: nil)
        XCTAssertEqual(before.map { $0.rule.pluginId }, ["mixed", "thanks"])
        XCTAssertEqual(before.last?.rule.draftReplacement(".thx Маша"), "Здравствуй, Маша")
        let oldIds = Set(before.map { $0.id })
        let temporary = (id: UUID(), rule: thanks)
        let temporaryMenu = library.draftRules(temporary: temporary)
        XCTAssertEqual(temporaryMenu.map { $0.rule.pluginId }, ["thanks", "mixed"])
        XCTAssertEqual(temporaryMenu.first?.id, temporary.id)
        XCTAssertEqual(temporaryMenu.first?.rule.draftReplacement(".thx Маша"), "Спасибо, Маша!")
        library.setSafeMode(true)
        XCTAssertTrue(library.draftRules(temporary: temporary).isEmpty)
        let data = try JSONEncoder().encode(library)
        var restored = try JSONDecoder().decode(AyuPluginLibrary.self, from: data)
        XCTAssertTrue(restored.safeMode)
        XCTAssertTrue(restored.draftRules(temporary: nil).isEmpty)
        restored.setSafeMode(false)
        let after = restored.draftRules(temporary: nil)
        XCTAssertEqual(after.map { $0.rule.pluginId }, ["mixed", "thanks"])
        XCTAssertTrue(oldIds.isDisjoint(with: after.map { $0.id }))
        let current = try XCTUnwrap(restored.entry(for: "thanks"))
        try restored.setEnabled(false, for: current)
        XCTAssertEqual(restored.rules.count, 2)
        XCTAssertEqual(restored.draftRules(temporary: nil).map { $0.rule.pluginId }, ["mixed"])
        XCTAssertThrowsError(try restored.remove(current))
        let revision = try XCTUnwrap(restored.entry(for: "mixed")?.revision)
        try restored.save(mixed, template: nil, replacing: revision)
        XCTAssertTrue(restored.draftRules(temporary: nil).isEmpty)
        XCTAssertEqual(restored.rules.count, 2)
    }

    func testLibraryPersistsOnlyRecognizedRulesAndOverridesInOneAccount() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = root.appendingPathComponent("first", isDirectory: true)
        let second = root.appendingPathComponent("second", isDirectory: true)
        try files.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: second, withIntermediateDirectories: true)
        var library = try AyuPluginLibrary.read(from: first)
        var mixed = try XCTUnwrap(self.rule(self.mixedCommand))
        mixed.catalogCategories = ["chats", "tools"]
        try library.save(mixed, template: nil, replacing: nil)
        let original = try XCTUnwrap(self.rule(self.templatePlugin))
        try library.save(original, template: "Здравствуйте, {name}!", replacing: nil)
        try library.addRepository("https://github.com/demo/list")
        library.compact = true
        try library.write(to: first)
        let fresh = try AyuPluginLibrary.read(from: second)
        XCTAssertFalse(fresh.compact)
        XCTAssertTrue(fresh.repositories.isEmpty && fresh.rules.isEmpty)
        var restored = try AyuPluginLibrary.read(from: first)
        XCTAssertTrue(restored.compact)
        XCTAssertEqual(restored.repositories, ["https://raw.githubusercontent.com/demo/list/HEAD/extera-plugins.json"])
        XCTAssertEqual(restored.rules.map { $0.original.pluginId }, ["thanks", "mixed"])
        let entry = try XCTUnwrap(restored.entry(for: "thanks"))
        XCTAssertEqual(entry.configured?.draftReplacement(".thx Маша"), "Здравствуйте, Маша!")
        XCTAssertEqual(entry.original.draftReplacement(".thx Маша"), "Спасибо, Маша!")
        let command = try XCTUnwrap(restored.entry(for: "mixed"))
        XCTAssertTrue(command.contains("чаты", category: .tools))
        XCTAssertFalse(command.contains("чаты", category: .privacy))
        XCTAssertEqual(command.configured?.draftReplacement(".news    встреча   "), "Сегодня — встреча!")
        let saved = try Data(contentsOf: first.appendingPathComponent("ayu-plugin-rules.json"))
        let content = String(decoding: saved, as: UTF8.self)
        for excluded in ["self.logger.info", "base_plugin", "java.lang", "встреча", "Маша", "literalSize", "parts"] {
            XCTAssertFalse(content.contains(excluded))
        }
        try restored.save(entry.original, template: nil, replacing: entry.revision)
        XCTAssertEqual(restored.entry(for: "thanks")?.configured?.draftReplacement(".thx Вера"), "Спасибо, Вера!")
        try restored.remove(command)
        try restored.write(to: first)
        XCTAssertNil(try AyuPluginLibrary.read(from: first).entry(for: "mixed"))
    }

    func testLibraryRejectsStaleSnapshotsInvalidTemplatesAndExcessiveCounts() throws {
        var library = AyuPluginLibrary()
        let first = try XCTUnwrap(self.rule(self.templatePlugin))
        try library.save(first, template: nil, replacing: nil)
        let prior = try XCTUnwrap(library.entry(for: first.pluginId))
        XCTAssertThrowsError(try library.save(first, template: "bad {value}", replacing: prior.revision))
        XCTAssertThrowsError(try library.save(first, template: nil, replacing: nil))
        XCTAssertEqual(library.entry(for: first.pluginId), prior)
        try library.save(first, template: "Hello {name}", replacing: prior.revision)
        XCTAssertThrowsError(try library.remove(prior))
        XCTAssertThrowsError(try library.save(first, template: nil, replacing: prior.revision))
        let direct = try XCTUnwrap(self.rule(self.direct))
        XCTAssertThrowsError(try library.save(direct, template: "Hello", replacing: nil))
        for index in 1 ..< AyuPluginLibrary.ruleLimit {
            let source = self.direct.replacingOccurrences(of: "sample", with: "test_\(index)")
            try library.save(try XCTUnwrap(self.rule(source)), template: nil, replacing: nil)
        }
        XCTAssertThrowsError(try library.save(direct, template: nil, replacing: nil))
        let current = try XCTUnwrap(library.entry(for: first.pluginId))
        try library.save(first, template: nil, replacing: current.revision)
        XCTAssertEqual(library.rules.count, AyuPluginLibrary.ruleLimit)
        XCTAssertEqual(library.rules.first?.original.pluginId, first.pluginId)
    }

    func testLibraryComparesExactIdVersionAndFileDigest() throws {
        var library = AyuPluginLibrary()
        let source = self.guide.replacingOccurrences(of: "demo", with: "é")
        let rule = try XCTUnwrap(self.rule(source))
        try library.save(rule, template: nil, replacing: nil)
        let other = try XCTUnwrap(self.rule(self.guide.replacingOccurrences(of: "demo", with: "e\u{301}")))
        XCTAssertNil(library.entry(for: other.pluginId))
        XCTAssertThrowsError(try library.save(other, template: nil, replacing: nil))
        func item(id: String, version: String, hash: String, delta: Int = 0) throws -> AyuPluginCatalog.Item {
            let fields: [String: Any] = ["id": id, "version": version, "sha256": hash, "size": source.utf8.count + delta, "name": "Test", "file": "demo.plugin"]
            return try JSONDecoder().decode(AyuPluginCatalog.Item.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let matches = try item(id: rule.pluginId, version: rule.version, hash: rule.sourceSHA256)
        XCTAssertTrue(matches.matches(Data(source.utf8)))
        XCTAssertEqual(library.match(matches), .same)
        XCTAssertEqual(library.match(try item(id: other.pluginId, version: "1", hash: rule.sourceSHA256)), .missing)
        XCTAssertEqual(library.match(try item(id: rule.pluginId, version: "1 ", hash: rule.sourceSHA256)), .differentVersion)
        XCTAssertEqual(library.match(try item(id: rule.pluginId, version: "1", hash: rule.sourceSHA256, delta: 1)), .differentSize)
        XCTAssertEqual(library.match(try item(id: rule.pluginId, version: "1", hash: other.sourceSHA256)), .differentFile)
    }

    func testLibraryRejectsCorruptFilesAndLeavesThemIntact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("ayu-plugin-rules.json")
        var library = AyuPluginLibrary()
        let code = self.mixedCommand.replacingOccurrences(of: "stripTrailing()", with: "repeat(2)")
        try library.save(try XCTUnwrap(self.rule(code)), template: nil, replacing: nil)
        try library.write(to: root)
        let encoded = try Data(contentsOf: file)
        let json = String(decoding: encoded, as: UTF8.self)
        for (old, new) in [("\"_0\":2", "\"_0\":-2"), ("\"version\":1", "\"version\":99"),
                           ("\"repositories\":[]", "\"repositories\":[\"https://example.org\"]"),
                           ("\"catalogCategories\":[]", "\"catalogCategories\":[\"unknown\"]")] {
            let invalid = Data(json.replacingOccurrences(of: old, with: new).utf8)
            XCTAssertNotEqual(encoded, invalid)
            try invalid.write(to: file)
            XCTAssertThrowsError(try AyuPluginLibrary.read(from: root))
            XCTAssertEqual(try Data(contentsOf: file), invalid)
        }
        try Data(repeating: 32, count: AyuPluginLibrary.byteLimit + 1).write(to: file)
        XCTAssertThrowsError(try AyuPluginLibrary.read(from: root))
    }

    func testRepositoryShareLinksPreserveBranchAndDirectory() throws {
        for page in ["https://github.com/demo/list", "https://github.com/demo/list/tree/dev/include",
                     "https://github.com/org-name/repo.name/tree/main/ru_RU"] {
            let index = try XCTUnwrap(AyuPluginCatalog.githubIndex(page))
            XCTAssertEqual(AyuPluginCatalog.repositoryPage(index.absoluteString)?.absoluteString, page)
            let share = try XCTUnwrap(AyuPluginCatalog.repositoryShareLink(index.absoluteString))
            XCTAssertTrue(share.hasPrefix("https://t.me/exteraPluginRepo?git="))
            XCTAssertEqual(AyuPluginCatalog.githubIndex(share), index)
            XCTAssertEqual(AyuPluginCatalog.repositoryShareLink(share), share)
            XCTAssertEqual(AyuPluginCatalog.repositoryPage(share)?.absoluteString, page)
        }
        for bad in ["https://github.com/demo/list?branch=main", "https://example.org/a", "file:///tmp/x"] {
            XCTAssertNil(AyuPluginCatalog.repositoryPage(bad))
            XCTAssertNil(AyuPluginCatalog.repositoryShareLink(bad))
        }
    }

    func testLibraryKeepsOnlyCanonicalApprovedRepositoryAddresses() throws {
        var library = AyuPluginLibrary()
        try library.addRepository("https://github.com/demo/list")
        try library.addRepository("https://t.me/exteraPluginRepo?git=https://github.com/demo/list")
        try library.addRepository("https://raw.githubusercontent.com/demo/list/HEAD/extera-plugins.json")
        XCTAssertEqual(library.repositories.count, 1)
        for link in ["file:///tmp/list", "http://github.com/demo/list", "https://github.com/demo/list?x=1", "https://example.org/demo/list"] {
            XCTAssertThrowsError(try library.addRepository(link))
        }
        let canonical = try XCTUnwrap(library.repositories.first)
        try library.removeRepository(canonical)
        XCTAssertThrowsError(try library.removeRepository(canonical))
        for index in 0 ..< AyuPluginLibrary.repositoryLimit {
            try library.addRepository("https://github.com/demo/repo_\(index)")
        }
        XCTAssertThrowsError(try library.addRepository("https://github.com/demo/extra"))
        XCTAssertEqual(library.repositories.count, AyuPluginLibrary.repositoryLimit)
    }

    func testMixedCommandReportsPhysicalLineAndRejectsWholeRule() throws {
        let command = self.mixedCommand
        let eight = command.replacingOccurrences(of: "lstrip()", with: String(repeating: "strip().", count: 4) + "strip()")
        XCTAssertNotNil(self.rule(eight) { _ in XCTFail("Unexpected issue") })
        let nine = eight.replacingOccurrences(of: "[6:]", with: "[6:].strip()")
        let unsupported = "# comment\n\n" + command.replacingOccurrences(of: "stripTrailing()", with: "getClass()")
        let cases: [(String, AyuPluginTextRule.Issue)] = [
            (nine, .operationLimit(13)),
            (unsupported.replacingOccurrences(of: "\n", with: "\r\n"), .assignment(14)),
            (command.replacingOccurrences(of: "[6:]", with: "[6:] + params.message"), .assignment(11)),
            (command.replacingOccurrences(of: "[6:]", with: "[6:] * 2"), .syntax(11)),
            (command.replacingOccurrences(of: "lstrip()", with: "lstrip()\n            other()"), .unexpected(12)),
            (command.components(separatedBy: "\n").dropLast().joined(separator: "\n"), .incomplete)
        ]
        for (source, expected) in cases {
            var issues: [AyuPluginTextRule.Issue] = []
            XCTAssertNil(self.rule(source) { issues.append($0) })
            XCTAssertEqual(issues, [expected])
        }
    }

    func testPythonScalarSlicesAndSuffix() throws {
        let source = self.direct.replacingOccurrences(of: "if params.message:", with: "if params.message.endswith('!'):")
        for (expression, expected) in [("[1:-1]", "🦊e\u{301}"), ("[-2:].rstrip()", "\u{301}!"),
                                       ("[-9999:2]", "A🦊"), ("[8:2]", ""), ("[:3]", "A🦊e")] {
            let command = source.replacingOccurrences(of: ".replace('a', 'aa').replace('b', 'bb')", with: expression)
            let rule = try XCTUnwrap(self.rule(command))
            XCTAssertEqual(rule.preview("A🦊e\u{301}!"), .modified(expected))
            XCTAssertEqual(rule.preview("A🦊e\u{301}?"), .unchanged)
        }
        XCTAssertEqual(AyuPluginTextRule.strip(" \u{301}a\u{85}"), "\u{301}a")
        XCTAssertEqual(AyuPluginTextRule.strip("\u{1c}a\u{a0}", leading: false), "\u{1c}a")
        XCTAssertEqual(AyuPluginTextRule.strip("\u{1c}a\u{200b}", trailing: false), "a\u{200b}")
    }

    func testDeclaredEncodingMustBeUTF8() {
        for prefix in ["# coding: latin-1\n", "#!/bin/python\n# coding=cp1251\n", "\n# coding: ascii\n"] {
            XCTAssertNil(self.rule(prefix + self.guide))
        }
        for prefix in ["# coding: utf-8\n", "#!/bin/python\r\n# coding=UTF_8\r\n", "# example\n\n# coding: latin-1\n"] {
            XCTAssertNotNil(self.rule(prefix + self.guide))
        }
    }

    func testUnsupportedStatementsRejectWholeRule() {
        for extra in ["import requests", "import java", "open('somefile')", "if True:", "self.hook_method(x)",
                      "__name__ = 'duplicate'", "__requirements__ = 'extra'", "return HookResult()",
                      "class Another(BasePlugin):", "    def extra(self):", "            self.logger.info('test')"] {
            XCTAssertNil(self.rule(self.guide + "\n" + extra), extra)
        }
        let cases = [
            ("__version__ = '1'", ""),
            ("__id__ = \"demo\"", "__id__ = build_id()"),
            ("class Welcome", "class HookResult"),
            ("self.add_on_send_message_hook()", "pass"),
            ("self.add_on_send_message_hook()", "self.add_on_send_message_hook(); extra()"),
            ("startswith", "startswithUnknown"),
            ("result.params = params", "result.params = other"),
            ("result.strategy = HookStrategy.MODIFY", "result.strategy = HookStrategy.CANCEL"),
            ("return result", "return HookResult()"),
            ("\"Привет, \"", "f'{name}'"),
            ("\"Привет, \"", "get_value()"),
            ("\"Привет, \"", "\"test\u{202e}\""),
            ("replace(\".hi \",", "replace(\"\","),
            ("replace(\".hi \",", "replace(params.message,"),
            ("            if params", "             if params"),
            ("if hasattr", "if not hasattr"),
            ("params.message.replace", "params.message.__class__.replace")
        ]
        for (before, after) in cases {
            let changed = self.guide.replacingOccurrences(of: before, with: after)
            XCTAssertNotEqual(changed, self.guide)
            XCTAssertNil(self.rule(changed), changed)
        }
        let expanded = self.direct.replacingOccurrences(of: ".replace('a', 'aa').replace('b', 'bb')", with: String(repeating: ".strip()", count: 9))
        XCTAssertNil(self.rule(expanded))
    }
}
