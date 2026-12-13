import Foundation

/// Evidence for the review screen only. The text rule parser independently decides
/// whether the complete file has a portable equivalent. No source literals are kept.
/// API reference: https://plugins.exteragram.app/docs (plugin-class,
/// xposed-hooking, partial-hooks, hook-utils, class-proxy, pip).
struct AyuPluginCompatibility: Equatable {
    enum Kind: String, CaseIterable {
        case hooks = "Xposed. Нужен перехват методов Android."
        case partialHooks = "exteraHook. Для частичных перехватов нужны exteraHook 1.0 и SDK 1.4.6.4 или новее на Android."
        case java = "Java и Android. Для этих обращений нужны классы Android или мост Chaquopy."
        case sdk = "SDK exteraGram. Эти интерфейсы Android не подключены к Goldagram."
        case python = "Python. Для импорта модулей и выполнения вызовов нужен интерпретатор."
        case packages = "Заявлены зависимости Python. Goldagram не устанавливает пакеты."
    }

    private(set) var evidence: [Kind: [String]] = [:]
    private(set) var truncated = false

    // Keep a separate statement inside each f-string expression. String contents,
    // comments, and the literal part of a format specifier never enter the tokens.
    struct Statement {
        private var tokens: [String] = []
        private var overflow = false

        mutating func add(_ token: String) {
            if self.tokens.count < 512 {
                self.tokens.append(token)
            } else {
                self.overflow = true
            }
        }

        mutating func finish(in report: inout AyuPluginCompatibility) {
            if self.overflow {
                report.truncated = true
            } else if !self.tokens.isEmpty {
                report.inspect(self.tokens)
            }
            self.tokens.removeAll(keepingCapacity: true)
            self.overflow = false
        }
    }

    private mutating func record(_ kind: Kind, _ name: String) {
        guard name.utf8.count <= 96 else {
            self.truncated = true
            return
        }
        if self.evidence[kind]?.contains(name) == true { return }
        guard (self.evidence[kind]?.count ?? 0) < 8 else {
            self.truncated = true
            return
        }
        self.evidence[kind, default: []].append(name)
    }

    mutating func noteCatalogRequirements() {
        self.record(.packages, "extera-plugins.json")
    }

    private mutating func imported(_ path: String) {
        // Do not display arbitrary strings or control characters from the source.
        guard !path.isEmpty, path.utf8.allSatisfy({
            (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0)
                || $0 == 95 || $0 == 46 || $0 == 42
        }) else {
            self.truncated = true
            return
        }
        if ["base_plugin.BasePlugin", "base_plugin.HookResult", "base_plugin.HookStrategy",
            "typing.Any", "typing.List"].contains(path) { return }
        if ["base_plugin.MethodHook", "base_plugin.MethodReplacement", "base_plugin.BaseHook",
            "base_plugin.HookFilter", "base_plugin.hook_filters"].contains(path)
            || Self.belongs(path, to: ["de.robv.android.xposed", "io.github.libxposed"]) {
            self.record(.hooks, path)
        } else if Self.belongs(path, to: [
            "java", "javax", "android", "androidx", "dalvik", "org.telegram", "com.exteragram",
            "com.radolyn.ayugram", "com.chaquo", "hook_utils", "extera_utils.classes"
        ]) {
            self.record(.java, path)
        } else if Self.belongs(path, to: ["base_plugin", "client_utils", "android_utils", "file_utils", "ui", "extera_utils"]) {
            self.record(.sdk, path)
        } else {
            self.record(.python, path)
        }
    }

    private static func belongs(_ path: String, to modules: [String]) -> Bool {
        return modules.contains { path == $0 || path.hasPrefix($0 + ".") }
    }

    private mutating func inspect(_ tokens: [String]) {
        if let position = tokens.firstIndex(of: "import") {
            var prefix = ""
            if let from = tokens[..<position].lastIndex(of: "from") {
                prefix = tokens[(from + 1) ..< position].joined()
                if !prefix.hasSuffix(".") { prefix.append(".") }
            }
            let names = tokens.dropFirst(position + 1).filter { $0 != "(" && $0 != ")" }
            for entry in names.split(separator: ",") {
                let name = entry.prefix { $0 != "as" }.joined()
                self.imported(prefix + name)
            }
            return
        }
        if tokens.starts(with: ["__requirements__", "="]), tokens.count > 2, tokens[2] != "=",
           tokens != ["__requirements__", "=", "[", "]"], tokens != ["__requirements__", "=", "(", ")"] {
            self.record(.packages, "__requirements__")
        }
        for i in tokens.indices where tokens[i] == "(" && i > 0 {
            let name = tokens[i - 1]
            let definition = i >= 2 && tokens[i - 2] == "def"
            if definition {
                switch name {
                case "before_hooked_method", "after_hooked_method", "replace_hooked_method":
                    self.record(.hooks, name)
                case "pre_request_hook", "post_request_hook", "on_update_hook", "on_updates_hook",
                     "on_plugin_unload", "on_app_event", "create_settings":
                    self.record(.sdk, name)
                default: break
                }
                continue
            }
            switch name {
            case "hook_method", "hook_all_methods", "hook_all_constructors", "unhook_method", "hook_filters":
                self.record(.hooks, name)
            case "hook_call_site", "hook_field_read", "hook_field_write", "hook_string_constant",
                 "hook_return_value", "unhook_partial":
                self.record(.partialHooks, name)
            case "jclass", "dynamic_proxy", "java_subclass", "find_class", "java_class",
                 "joverride", "joverload", "jmethod", "jMVELmethod", "jMVELoverride", "jfield",
                 "jconstructor", "jpreconstructor", "get_method", "get_constructor", "get_field",
                 "get_private_field", "set_private_field",
                 "get_static_private_field", "set_static_private_field":
                self.record(.java, name)
            case "add_hook", "remove_hook", "add_menu_item", "remove_menu_item", "get_setting", "set_setting",
                 "send_request", "send_message", "send_text", "send_photo", "send_document", "send_video",
                 "send_audio", "edit_message", "get_messages_controller", "get_messages_storage",
                 "get_last_fragment", "copy_to_clipboard", "run_on_queue", "run_on_ui_thread":
                self.record(.sdk, name)
            case "client" where i >= 3 && tokens[i - 3] == "self" && tokens[i - 2] == ".":
                self.record(.sdk, "self.client")
            case "exec", "eval", "__import__", "import_module":
                self.record(.python, name)
            default: break
            }
        }
    }

    var lines: [String] {
        var result: [String] = []
        for category in Kind.allCases {
            guard let names = self.evidence[category] else { continue }
            result.append(category.rawValue + "\n" + names.joined(separator: ", "))
        }
        if self.truncated { result.append("Часть имён или длинных выражений пропущена.") }
        return result
    }
}
