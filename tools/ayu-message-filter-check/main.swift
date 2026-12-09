import Foundation
internal import AyuRegex

func require(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else {
        fatalError("Filter check failed: \(name)")
    }
}

let channelId: Int64 = 10
let chatId: Int64 = 20
let otherChatId: Int64 = 30
let shared = AyuMessageFilterRule(text: "Реклама")
let local = AyuMessageFilterRule(peerId: chatId, text: "[ad]", caseInsensitive: false)
let reverse = AyuMessageFilterRule(peerId: otherChatId, text: "keep", reversed: true)
let disabled = AyuMessageFilterRule(text: "always", enabled: false)
let empty = AyuMessageFilterRule(text: "", reversed: true)

var filters = AyuMessageFilters()
require(!filters.shouldHide(text: "Реклама", peerId: channelId, isBroadcastChannel: true), "old data defaults to no filters")
filters.rules = [shared, local, reverse, disabled, empty]
require(filters.shouldHide(text: "Это РЕКЛАМА", peerId: channelId, isBroadcastChannel: true), "shared rule and Cyrillic case")
require(!filters.shouldHide(text: "Это РЕКЛАМА", peerId: chatId, isBroadcastChannel: false), "shared rules are off in chats by default")
require(filters.shouldHide(text: "test [ad]", peerId: chatId, isBroadcastChannel: false), "per-chat rule with literal punctuation")
require(!filters.shouldHide(text: "test [AD]", peerId: chatId, isBroadcastChannel: false), "case-sensitive rule")
require(!filters.shouldHide(text: "test [ad]", peerId: channelId, isBroadcastChannel: true), "per-chat isolation")
require(filters.shouldHide(text: "discard", peerId: otherChatId, isBroadcastChannel: false), "reversed rule hides a nonmatch")
require(!filters.shouldHide(text: "KEEP this", peerId: otherChatId, isBroadcastChannel: false), "reversed rule keeps a match")
require(!filters.shouldHide(text: "", peerId: otherChatId, isBroadcastChannel: false), "message without text has no preview match")
require(!filters.shouldHide(text: "always", peerId: channelId, isBroadcastChannel: true), "disabled and empty rules do not match")
filters.enableSharedInChats = true
require(filters.shouldHide(text: "Реклама", peerId: chatId, isBroadcastChannel: false), "shared rules can apply in chats")
filters.exclusions = [
    AyuMessageFilterExclusion(filterId: shared.id, peerId: chatId),
    AyuMessageFilterExclusion(filterId: local.id, peerId: chatId)
]
require(!filters.shouldHide(text: "Реклама", peerId: chatId, isBroadcastChannel: false), "exclusions skip a shared rule in one chat")
require(filters.shouldHide(text: "Реклама", peerId: channelId, isBroadcastChannel: true), "shared rule still applies elsewhere")
require(filters.shouldHide(text: "[ad]", peerId: chatId, isBroadcastChannel: false), "shared exclusion cannot cancel a local rule")
let encoded = try JSONEncoder().encode(filters)
let decoded = try JSONDecoder().decode(AyuMessageFilters.self, from: encoded)
require(decoded == filters, "persistence preserves rules, options, identifiers, and exemptions")

let legacyRule = try JSONDecoder().decode(AyuMessageFilterRule.self, from: Data("""
{"id":"64493880-6920-4CA7-890D-E045E115AD84","text":"[ad]","reversed":false,"caseInsensitive":false,"enabled":true}
""".utf8))
require(!legacyRule.isRegex, "old persisted rule remains literal")
let regexRule = AyuMessageFilterRule(text: #"^скидка \d+%$"#, isRegex: true)
let reversedRegex = AyuMessageFilterRule(peerId: chatId, text: #"\bkeep\b"#, reversed: true, isRegex: true)
let regularExpressionFilters = AyuMessageFilters(rules: [regexRule, reversedRegex])
let matcher = AyuMessageFilterMatcher(filters: regularExpressionFilters, peerId: channelId)
var evaluation = AyuMessageFilterEvaluation(matcher: matcher)
require(evaluation.shouldHide(text: "предложение\nСКИДКА 20%\nсегодня", isBroadcastChannel: true), "regex uses multiline find and Unicode case folding")
require(!evaluation.shouldHide(text: "СКИДКА много%", isBroadcastChannel: true), "regex enforces patterns")
require(!evaluation.shouldHide(text: "СКИДКА 10%", isBroadcastChannel: false), "shared regex follows normal chat scope")
require(regularExpressionFilters.shouldHide(text: "drop", peerId: chatId, isBroadcastChannel: false), "reverse regex hides a definite nonmatch")
require(!regularExpressionFilters.shouldHide(text: "KEEP", peerId: chatId, isBroadcastChannel: false), "reverse regex keeps a match")
require(!regularExpressionFilters.shouldHide(text: String(repeating: "a", count: Int(AYU_REGEX_MAX_TEXT_LENGTH) + 1), peerId: chatId, isBroadcastChannel: false), "reverse regex skips an over-limit subject")
let invalid = AyuMessageFilterRule(text: "[", reversed: true, isRegex: true)
require(!AyuMessageFilters(rules: [invalid]).shouldHide(text: "visible", peerId: channelId, isBroadcastChannel: true), "malformed reverse regex keeps the message visible")
require(!AyuMessageFilterRule.isValidRegularExpression(#"\q"#, caseInsensitive: true), "unknown escapes fail validation")
require(!AyuMessageFilterRule.isValidRegularExpression(String(repeating: "a", count: Int(AYU_REGEX_MAX_PATTERN_LENGTH) + 1), caseInsensitive: false), "over-limit pattern fails validation")
let savedRegexRule = try JSONDecoder().decode(AyuMessageFilterRule.self, from: JSONEncoder().encode(regexRule))
require(savedRegexRule == regexRule, "regex flag survives persistence")
let composed = AyuMessageFilterRule(text: "\u{E9}", isRegex: true)
var decomposed = composed
decomposed.text = "e\u{301}"
require(composed != decomposed, "distinct UTF-16 regex edits are detected")
let pattern: [UInt16] = Array("hello".utf16)
let text: [UInt16] = Array("well hello there".utf16)
let compiled = pattern.withUnsafeBufferPointer { AyuRegexCompile($0.baseAddress, $0.count, false) }
require(compiled != nil, "native regex compiles")
let outcome = text.withUnsafeBufferPointer { AyuRegexFind(compiled, $0.baseAddress, $0.count, 0) }
AyuRegexDestroy(compiled)
require(outcome == Int32(AYU_REGEX_ERROR), "exhausted native budget returns an error")
print("Ayu message filters: all 29 checks passed.")
