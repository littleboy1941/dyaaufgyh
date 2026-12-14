import Foundation
import XCTest
@testable import SettingsUI

final class AyuPluginCatalogTests: XCTestCase {
    private let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func item(_ id: String = "example") -> [String: Any] {
        return ["id": id, "name": "Пример", "author": "Андрей", "version": "1.2.3", "size": 3,
                "sha256": self.digest, "file": "folder/test.plugin", "category": ["tools", "chats"],
                "requirements": "demo, sample", "sdk_version": ">=1"]
    }

    private func parse(_ items: [[String: Any]], schema: Int = 1) throws -> AyuPluginCatalog {
        let data = try JSONSerialization.data(withJSONObject: ["schema": schema, "name": "Test", "plugins": items])
        return try AyuPluginCatalog(data: data)
    }

    func testReadSortFindAndCompareContents() throws {
        var first = self.item("1")
        first["requirements"] = ["pkg"]
        first["category"] = "music"
        first["file"] = "https://example.org/a.elyx"
        let catalog = try self.parse([self.item("2"), first])
        XCTAssertEqual(catalog.plugins.map(\.id), ["1", "2"])
        XCTAssertEqual(catalog.plugins[0].requirements?.values, ["pkg"])
        XCTAssertEqual(catalog.plugins[1].requirements?.values, ["demo", "sample"])
        XCTAssertFalse(catalog.plugins[0].contains("музыка"))
        XCTAssertTrue(catalog.plugins[0].contains("Music"))
        XCTAssertTrue(catalog.plugins[0].contains("PKG"))
        XCTAssertTrue(catalog.plugins[0].isArchive)
        XCTAssertFalse(catalog.plugins[1].isArchive)
        XCTAssertTrue(catalog.plugins[1].contains("ПРИМЕР"))
        XCTAssertTrue(catalog.plugins[1].contains("андрей"))
        XCTAssertTrue(catalog.plugins[0].matches(Data("abc".utf8)))
        XCTAssertFalse(catalog.plugins[0].matches(Data("abd".utf8)))
        XCTAssertFalse(catalog.plugins[0].matches(Data("abc ".utf8)))
    }

    func testAndroidCategoriesIntersectSearchAndPreserveOriginalIndices() throws {
        var first = self.item("1")
        first["category"] = " CHATS, tools, Tools"
        var second = self.item("2")
        second["category"] = ["media", "unknown"]
        second["author"] = "Анна"
        var third = self.item("3")
        third.removeValue(forKey: "category")
        let catalog = try self.parse([third, second, first])
        XCTAssertEqual(catalog.categories, [.chats, .media, .tools])
        XCTAssertEqual(catalog.matchingIndices("", category: nil), [0, 1, 2])
        XCTAssertEqual(catalog.matchingIndices("  АННА ", category: .media), [1])
        XCTAssertEqual(catalog.matchingIndices("анна", category: .tools), [])
        XCTAssertEqual(catalog.matchingIndices("Чаты", category: .tools), [0])
        XCTAssertEqual(catalog.matchingIndices("unknown", category: nil), [1])
        XCTAssertEqual(catalog.matchingIndices("", category: .libraries), [])
        XCTAssertEqual(AyuPluginCatalog.Category.allCases.count, 8)
    }

    func testPythonCatalogEntryRequiresExactBytesJustLikeStandalonePlugin() throws {
        var entry = self.item("plain")
        entry["file"] = "scripts/example.PY"
        let catalog = try self.parse([entry])
        let file = try XCTUnwrap(catalog.plugins.first)
        XCTAssertTrue(file.readable)
        XCTAssertEqual(try file.review(Data("abc".utf8)), .source([]))
        XCTAssertThrowsError(try file.review(Data("abd".utf8)))
        entry["file"] = "scripts/example.pyc"
        XCTAssertFalse(try self.parse([entry]).plugins[0].readable)
    }

    func testInvalidIndexAndUnsupportedFiles() throws {
        XCTAssertTrue(try self.parse([]).plugins.isEmpty)
        XCTAssertThrowsError(try self.parse([], schema: 2))
        XCTAssertThrowsError(try self.parse([self.item(), self.item()]))
        XCTAssertThrowsError(try AyuPluginCatalog(data: Data(repeating: 32, count: AyuPluginCatalog.byteLimit + 1)))
        for key in ["id", "name", "version", "size", "sha256", "file"] {
            var broken = self.item()
            broken.removeValue(forKey: key)
            XCTAssertThrowsError(try self.parse([broken]))
        }
        var bad = self.item()
        bad["sha256"] = self.digest.uppercased()
        XCTAssertThrowsError(try self.parse([bad]))
        bad = self.item()
        bad["size"] = 2 * 1024 * 1024 + 1
        XCTAssertFalse(try self.parse([bad]).plugins[0].readable)
        bad["file"] = "example.eaf"
        XCTAssertTrue(try self.parse([bad]).plugins[0].readable)
        bad["file"] = "unknown"
        XCTAssertFalse(try self.parse([bad]).plugins[0].readable)
    }

    func testOnlyExplicitGitHubIndexLocations() {
        let raw = "https://raw.githubusercontent.com/org/repo/"
        XCTAssertEqual(AyuPluginCatalog.githubIndex("https://github.com/org/repo/")?.absoluteString, raw + "HEAD/extera-plugins.json")
        XCTAssertEqual(AyuPluginCatalog.githubIndex("https://github.com/org/repo/tree/main/x")?.absoluteString, raw + "main/x/extera-plugins.json")
        let direct = raw + "main/x/extera-plugins.json"
        XCTAssertEqual(AyuPluginCatalog.githubIndex("https://github.com/org/repo/blob/main/x/extera-plugins.json")?.absoluteString, direct)
        XCTAssertNil(AyuPluginCatalog.githubIndex("https://github.com/org/repo/blob/main/x/other.json"))
        XCTAssertNil(AyuPluginCatalog.githubIndex("https://github.com/org/repo/blob/extera-plugins.json"))
        XCTAssertEqual(AyuPluginCatalog.githubIndex(direct)?.absoluteString, direct)
        for bad in ["file:///tmp/a", "https://github.com.fake.org/org/repo", "http://github.com/org/repo",
                    "https://github.com/org/repo/tree", "https://github.com/org/repo/tree/../x",
                    "https://github.com/org/repo?test", "https://github.com/org/repo/tree/a%2Fb",
                    "https://github.com/org//repo", raw + "main//extera-plugins.json", direct + "/",
                    "https://user@github.com/org/repo", raw + "main/code.plugin"] {
            XCTAssertNil(AyuPluginCatalog.githubIndex(bad), bad)
        }
    }

    func testReviewRequiresMatchingContentsAndOnlyScansTextPlugins() throws {
        let plugin = try self.parse([self.item()]).plugins[0]
        XCTAssertThrowsError(try plugin.review(Data("xyz".utf8)))
        XCTAssertEqual(try plugin.review(Data("abc".utf8)), .source([]))
        var archive = self.item()
        archive["file"] = "bundle.elyx"
        XCTAssertEqual(try self.parse([archive]).plugins[0].review(Data("abc".utf8)), .checksumOnly)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data([0, 0])), .checksumOnly)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data([255])), .checksumOnly)
    }

    func testSharedCatalogLinksResolveToGitHubOnly() {
        let host = "https://t.me/exteraPluginRepo"
        let github = "https%3A%2F%2Fgithub.com%2Forg%2Frepo"
        let raw = "https://raw.githubusercontent.com/org/repo/"
        let link = host + "?git=" + github
        XCTAssertEqual(AyuPluginCatalog.githubIndex(link)?.absoluteString, raw + "HEAD/extera-plugins.json")
        XCTAssertEqual(AyuPluginCatalog.githubIndex(link + "%2Ftree%2Fmain%2Fsub")?.absoluteString, raw + "main/sub/extera-plugins.json")
        XCTAssertEqual(AyuPluginCatalog.githubIndex(host + "?git=https%3A%2F%2Fraw.githubusercontent.com%2Forg%2Frepo%2Fmain%2Fextera-plugins.json")?.absoluteString, raw + "main/extera-plugins.json")
        for bad in [
            host + "?c=someChannel", host + "?git", host + "?git=", link + "&c=someChannel",
            link + "&git=" + github, link + "#fragment", link + "%3Ftoken%3Ddemo",
            "http://t.me/exteraPluginRepo?git=" + github, "https://user@t.me/exteraPluginRepo?git=" + github,
            "https://t.me:443/exteraPluginRepo?git=" + github, "https://t.me/exteraPluginRepo/other?git=" + github,
            host + "?git=https%3A%2F%2Ft.me%2FexteraPluginRepo%3Fgit%3D" + github,
            host + "?git=https%3A%2F%2Fgithub.com.example.org%2Forg%2Frepo",
            host + "?git=https%3A%2F%2Fgithub.com%40example.org%2Forg%2Frepo",
            host + "?git=http%3A%2F%2Fgithub.com%2Forg%2Frepo",
            host + "?git=https%3A%2F%2F127.0.0.1%2Fextera-plugins.json",
            host + "?git=file%3A%2F%2F%2Ftmp%2Fextera-plugins.json",
            link + "%2Ftree%2Fmain%2F..%2Fx", link + "%2Ftree%2Fmain%2Fa%252Fb"
        ] {
            XCTAssertNil(AyuPluginCatalog.githubIndex(bad), bad)
        }
    }

    func testPluginSourceTypesAndRejectionReasons() {
        for path in ["example.plugin", "example.PY", "example.py"] {
            XCTAssertTrue(AyuPluginCatalog.canReviewStandalone(URL(fileURLWithPath: path)))
        }
        for path in ["example.pyc", "example.py.txt", "example.elyx", "example.eaf", "example"] {
            XCTAssertFalse(AyuPluginCatalog.canReviewStandalone(URL(fileURLWithPath: path)))
        }
        let code = Data("__id__ = 'plugin'\n__version__ = get_version()\n".utf8)
        var metadata = AyuPluginCatalog.SourceMetadata()
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(code) { metadata = $0 }, .source([]))
        XCTAssertEqual(metadata.sourceByteCount, code.count)
        let reasons = metadata.unavailableReasons(ruleLimit: AyuPluginTextRule.sourceLimit)
        XCTAssertEqual(reasons.count, 2)
        XCTAssertTrue(reasons.joined().contains("__name__"))
        XCTAssertTrue(reasons.joined().contains("__version__"))
        XCTAssertFalse(reasons.joined().contains("__id__"))
        XCTAssertEqual(metadata.unavailableReasons(ruleLimit: code.count - 1).count, 3)
    }

    func testReviewSkipsCommentsLiteralsAndUnrelatedNames() {
        let source = """
        # send_message and ClipboardManager
        '''open
        exec'''
        label = "not \\"eval\\""
        reopen = my_send_message
        import requests
        self.add_hook()
        requests.get(url)
        """
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)), .source([.network, .hooks]))
        let more = "import pathlib\r\n# hook_method\r\nsend_message()\nclipboard.getPrimaryClip()\nimport importlib"
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(more.utf8)), .source([.files, .messages, .clipboard, .dynamicCode]))
    }

    func testReviewIncludesCodeInFormatStringsAndSkipsEscapedBraces() {
        let source = #"""
        label = f"{{open}} {{requests}} {send_message('eval')}"
        value = RF'''{ {'hook_method': clipboard.getPrimaryClip()} }'''
        """#
        let data = Data([0xef, 0xbb, 0xbf]) + Data(source.utf8)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(data), .source([.messages, .clipboard]))
        let withBOM = Data([0xef, 0xbb, 0xbf]) + Data("requests.get(url)".utf8)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(withBOM), .source([.network]))
    }

    func testPlainPluginMetadataDoesNotParseCommentStringOrIndentedDecoys() throws {
        let source = """
        # __author__ = "wrong"
        '''doc
        __version__ = "wrong"
        '''
        __name__ = 'Пример' # note
        __id__ = "example"
        __version__ = '1.2.3'
        __app_version__ = ">=11.1"
        __sdk_version__ = ">=1.4"
        __author__ = "@tester"
        __description__ = '''one
        two'''
        class Example:
            __author__ = 'wrong'
        """
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(source.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        var header = AyuPluginCatalog.SourceMetadata()
        let result = AyuPluginCatalog.FileReview.inspect(bytes) { header = $0 }
        XCTAssertEqual(result, .source([]))
        XCTAssertEqual(header.values[.name], "Пример")
        XCTAssertEqual(header.values[.author], "@tester")
        XCTAssertEqual(header.values[.description], "one two")
        XCTAssertEqual(header.values[.app], ">=11.1")
        XCTAssertEqual(header.values[.sdk], ">=1.4")
        XCTAssertTrue(header.ambiguous.isEmpty)
        let catalog = try self.parse([self.item(), self.item("other")])
        XCTAssertFalse(header.disagrees(with: catalog.plugins[0]))
        XCTAssertTrue(header.disagrees(with: catalog.plugins[1]))
    }

    func testBackslashInCommentDoesNotHideMetadataOrDuplicates() {
        for separator in ["\n", "\r\n", "\r"] {
            let source = ["# path \\", "__id__ = 'demo'", "__version__ = '1'", "# path \\",
                          "__version__ = '2'", "call(\\", "__name__ = 'nested')"].joined(separator: separator)
            var header = AyuPluginCatalog.SourceMetadata()
            XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { header = $0 }, .source([]))
            XCTAssertEqual(header.values, [.id: "demo"])
            XCTAssertEqual(header.ambiguous, [.version])
        }
    }

    func testSecondaryAssignmentsInvalidateEarlierMetadata() {
        for assignment in ["other = __id__ = 'second'", "other = \\\n   __id__ = 'second'",
                           "other = 1; __id__ = 'second'", "other = \\\r\n__id__ = 'second'",
                           "__id__ += '2'", "__id__: str = 'second'", "__id__ \\\n  = 'second'"] {
            let source = "__id__ = 'first'\n" + assignment
            var header = AyuPluginCatalog.SourceMetadata()
            XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { header = $0 }, .source([]))
            XCTAssertNil(header.values[.id])
            XCTAssertEqual(header.ambiguous, [.id])
        }
    }

    func testAttributeWritesAndComparisonsKeepModuleMetadata() {
        for line in ["obj.__id__ = 'attr'", "obj. \\\n __id__ = 'attr'", "obj.__id__ += 'x'",
                     "if __id__ == 'first': pass", "x = __id__ != 'second'"] {
            let source = "__id__ = 'first'\n" + line
            var header = AyuPluginCatalog.SourceMetadata()
            XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { header = $0 }, .source([]))
            XCTAssertEqual(header.values[.id], "first")
            XCTAssertTrue(header.ambiguous.isEmpty)
        }
    }

    func testUnsupportedPythonCodecSkipsMetadata() {
        for eol in ["\r", "\r\n", "\n"] {
            for prefix in ["", "#!/bin/python" + eol, "\u{feff}" + eol] {
                let source = prefix + "# coding: latin-1" + eol + "__id__ = 'é'"
                XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { _ in
                    XCTFail("Unexpected metadata")
                }, .unsupportedEncoding)
            }
        }
    }

    func testCatalogIdentityUsesExactUTF8() throws {
        var entry = self.item("é")
        entry["version"] = "é"
        let item = try self.parse([entry]).plugins[0]
        for (id, version, mismatch) in [("é", "é", false), ("e\u{301}", "é", true), ("é", "e\u{301}", true),
                                        (" é", "é", true), ("é", "é ", true)] {
            let source = "__id__ = '\(id)'\n__version__ = '\(version)'"
            var header = AyuPluginCatalog.SourceMetadata()
            XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { header = $0 }, .source([]))
            XCTAssertEqual(header.disagrees(with: item), mismatch)
        }
    }

    func testComputedDuplicateAndMisleadingFieldsAreOmitted() {
        let source = """
        __version__ = 'first'
        __version__ = 'second'
        __name__ = f'{open("example")}'
        __author__ = "one" + "two"
        __id__ = 'ok\u{202e}bad'
        __min_version__ = "11.12"
        example(
        __sdk_version__ = "nested"
        )
        """
        var header = AyuPluginCatalog.SourceMetadata()
        let review = AyuPluginCatalog.FileReview.inspect(Data(source.utf8)) { header = $0 }
        XCTAssertEqual(review, .source([.files]))
        XCTAssertEqual(header.values, [.minimum: "11.12"])
        XCTAssertEqual(header.ambiguous, Set([.id, .name, .author, .version]))
        let malformed = Data("__name__ = 'ok'\n'''unfinished".utf8)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(malformed) { _ in XCTFail("Partial metadata") }, .checksumOnly)
    }

    func testReviewDeclinesMalformedEmptyOversizedAndDeeplyNestedText() {
        for text in ["", "'''unfinished", "'unfinished\nopen()", "f'{open()'", String(repeating: "f'{", count: 10000),
                     "import os\nx = [()", "f'{call([)}'", "x = )", "x = ([)]", String(repeating: "[", count: 201) + String(repeating: "]", count: 201)] {
            XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(text.utf8)), .checksumOnly)
        }
        let size = AyuPluginCatalog.sourceByteLimit
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(repeating: 32, count: size)), .source([]))
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(Data(repeating: 32, count: size + 1)), .checksumOnly)
    }

    private func dependencies(_ code: String) throws -> AyuPluginCompatibility {
        var result: AyuPluginCompatibility?
        let review = AyuPluginCatalog.FileReview.inspect(Data(code.utf8)) { result = $0.compatibility }
        guard case .source = review else { throw AyuPluginCatalog.Failure.differentFile }
        return try XCTUnwrap(result)
    }

    func testPluginCompatibilityCollectsAndroidAndPythonImports() throws {
        let sample = #"""
        import json, os.path as paths
        from typing import Any, List
        from base_plugin import BasePlugin, HookResult, HookStrategy, MethodHook as MH
        from hook_utils import (
            find_class as resolve,
            get_method,
        )
        from java.lang import String
        from org.telegram.messenger import MessagesController
        from de.robv.android.xposed import XC_MethodHook
        from ui.settings import Header, Switch
        from client_utils import \
            send_text as send
        __requirements__ = ["demo"]
        """#
        let result = try self.dependencies(sample.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(result.evidence[.python], ["json", "os.path"])
        XCTAssertEqual(result.evidence[.java], [
            "hook_utils.find_class", "hook_utils.get_method", "java.lang.String", "org.telegram.messenger.MessagesController"
        ])
        XCTAssertEqual(result.evidence[.hooks], ["base_plugin.MethodHook", "de.robv.android.xposed.XC_MethodHook"])
        XCTAssertEqual(result.evidence[.sdk], ["ui.settings.Header", "ui.settings.Switch", "client_utils.send_text"])
        XCTAssertEqual(result.evidence[.packages], ["__requirements__"])
        XCTAssertFalse(result.truncated)
    }

    func testPluginCompatibilityIgnoresStringsCommentsAndUncalledNames() throws {
        let sample = #"""
        # import requests
        '''from hook_utils import get_method
        self.hook_method(x)'''
        value = "from java import jclass"
        text = f"{{send_text()}} {value:hook_method()}"
        __requirements__ = []
        __requirements__ == ["demo"]
        class Shadow:
            __requirements__ = ["nested"]
        from base_plugin import BasePlugin, HookResult, HookStrategy
        def hook_method(fake): pass
        get_private_field = None
        self.add_on_send_message_hook()
        """#
        XCTAssertTrue(try self.dependencies(sample).lines.isEmpty)
    }

    func testPluginCompatibilityCallbacksAndExpressions() throws {
        let sample = #"""
        def create_settings(self): pass
        def before_hooked_method(self, param): pass
        label = f"{self.get_setting('name')} {item:{java_class(x)}}"
        self.hook_method(target, cb); self.hook_return_value(other, cb)
        obj = jclass("example.View")
        module = __import__("hidden")
        """#
        let result = try self.dependencies(sample)
        XCTAssertEqual(result.evidence[.hooks], ["before_hooked_method", "hook_method"])
        XCTAssertEqual(result.evidence[.partialHooks], ["hook_return_value"])
        XCTAssertEqual(result.evidence[.sdk], ["create_settings", "get_setting"])
        XCTAssertEqual(result.evidence[.java], ["java_class", "jclass"])
        XCTAssertEqual(result.evidence[.python], ["__import__"])
        XCTAssertFalse(result.lines.joined().contains("hidden"))
    }

    func testPluginCompatibilityDistinguishesSDKBridgeAndPartialHooks() throws {
        let sample = #"""
        from extera_utils.classes import java_subclass as subclass, joverride
        from com.radolyn.ayugram import AyuConfig
        from android_utils import copy_to_clipboard
        from file_utils import read_file
        from base_plugin import MethodReplacement
        @joverride()
        def custom(self):
            self.client(0).send_text(message)
            self.hook_field_read(method, get_field(cls, field), callback)
            self.hook_all_constructors(cls, callback)
            self.unhook_partial(handle)
        """#
        let data = Data(sample.utf8)
        XCTAssertEqual(AyuPluginCatalog.FileReview.inspect(data), .source([.files, .messages, .clipboard, .hooks]))
        let result = try self.dependencies(sample)
        XCTAssertEqual(result.evidence[.hooks], ["base_plugin.MethodReplacement", "hook_all_constructors"])
        XCTAssertEqual(result.evidence[.partialHooks], ["hook_field_read", "unhook_partial"])
        XCTAssertEqual(result.evidence[.java], [
            "extera_utils.classes.java_subclass", "extera_utils.classes.joverride", "com.radolyn.ayugram.AyuConfig",
            "joverride", "get_field"
        ])
        XCTAssertEqual(result.evidence[.sdk], ["android_utils.copy_to_clipboard", "file_utils.read_file", "self.client", "send_text"])
        XCTAssertNil(result.evidence[.packages])
        XCTAssertNil(result.evidence[.python])
    }

    func testPluginCompatibilityBoundsAndCatalogRequirements() throws {
        let code = (1 ... 100).map { "import module\($0)" }.joined(separator: "\n")
        var result = try self.dependencies(code)
        XCTAssertEqual(result.evidence[.python]?.count, 8)
        XCTAssertTrue(result.truncated)
        result.noteCatalogRequirements()
        XCTAssertEqual(result.evidence[.packages], ["extera-plugins.json"])
        let long = String(repeating: "a+", count: 300) + "b\nimport java"
        let limited = try self.dependencies(long)
        XCTAssertTrue(limited.truncated)
        XCTAssertEqual(limited.evidence[.java], ["java"])
    }
}
