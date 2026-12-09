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

func androidRule(_ id: String, _ pattern: String, dialogId: Any = NSNull()) -> [String: Any] {
    return ["id": id, "dialogId": dialogId, "text": pattern, "enabled": true, "caseInsensitive": true, "reversed": false]
}

let importedId = "A15BFB32-4F6A-48A5-80A3-7760B017AFEF"
let conflictedId = "E1C950C1-07EC-4359-A3CC-529B0DC39727"
let rawPattern = " e\u{301}.* "
var missingScope = androidRule("402E6E0E-FC91-47BA-8466-12E07D8F549B", "missing scope")
missingScope.removeValue(forKey: "dialogId")
let importedRule = androidRule(importedId, rawPattern)
let fixture: [String: Any] = [
    "version": 2,
    "filters": [
        importedRule,
        importedRule,
        androidRule(importedId, "chat rule", dialogId: -1636445956),
        androidRule(conflictedId, "first"),
        androidRule(conflictedId, "second"),
        androidRule("58501FBC-C69E-4BC0-A2B5-E27E9CCEAA0B", "<button>"),
        androidRule("0FD18B2A-B9D6-46F2-9604-D924ED8A2E3F", "["),
        missingScope,
        NSNull()
    ],
    "exclusions": [["filterId": importedId, "dialogId": 1636445956]],
    "removeFiltersById": [shared.id.uuidString],
    "removeExclusions": [["filterId": shared.id.uuidString, "dialogId": chatId]]
]
let androidData = try JSONSerialization.data(withJSONObject: fixture)
let androidImport = try AyuAndroidFilterImport(data: androidData)
let preview = androidImport.preview(against: filters)
require(preview.additions.count == 1, "only the valid shared Android rule is proposed")
require(preview.additions.first?.isRegex == true, "Android v2 text is a regex")
require(preview.additions.first?.text.utf16.elementsEqual(rawPattern.utf16) == true, "import preserves significant spaces and UTF-16")
require(preview.duplicateCount == 1 && preview.conflictCount == 2, "duplicates and conflicting shared rows are counted")
require(preview.invalidCount == 4 && preview.chatRuleCount == 1, "malformed, special, and chat rules are reported")
require(preview.exclusionCount == 1 && preview.removalCount == 2, "non-applied Android records are counted")
let merged = AyuAndroidFilterImport.applying(preview, to: filters)
require(Array(merged.rules.dropLast()) == filters.rules, "import appends without deleting or replacing existing rules")
require(merged.exclusions == filters.exclusions && merged.enableSharedInChats == filters.enableSharedInChats, "import leaves exemptions and account settings intact")
require(androidImport.preview(against: merged).additions.isEmpty && androidImport.preview(against: merged).duplicateCount == 2, "repeated import reports the existing identical rule")
require(AyuAndroidFilterImport.applying(preview, to: merged) == merged, "confirming the same preview is idempotent")
var changedAfterPreview = filters
let localCollision = AyuMessageFilterRule(id: UUID(uuidString: importedId)!, peerId: chatId, text: "new local rule")
changedAfterPreview.rules.append(localCollision)
require(androidImport.preview(against: changedAfterPreview).conflictCount == 3, "a known rule in any scope reserves its UUID")
require(AyuAndroidFilterImport.applying(preview, to: changedAfterPreview) == changedAfterPreview, "a UUID created after preview is preserved")

func expectImportError(_ expected: AyuAndroidFilterImport.Error, _ data: Data, _ name: String) {
    do {
        _ = try AyuAndroidFilterImport(data: data)
        fatalError("Filter check failed: \(name)")
    } catch {
        require(error as? AyuAndroidFilterImport.Error == expected, name)
    }
}

expectImportError(.unsupportedVersion, Data(#"{"version":3,"filters":[]}"#.utf8), "unknown file version is rejected")
expectImportError(.invalidFormat, Data(#"{"version":2,"filters":{}}"#.utf8), "filter list must be an array")
expectImportError(.fileTooLarge, Data(count: AyuAndroidFilterImport.maximumFileSize + 1), "import rejects excess file bytes")
let oversizedList = try JSONSerialization.data(withJSONObject: ["version": 2, "filters": Array(repeating: NSNull(), count: 1001)])
expectImportError(.tooManyRules, oversizedList, "import rejects excessive rows before compiling patterns")
let whitespaceImport = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: [
    "version": 2,
    "filters": [androidRule(importedId, " "), androidRule(conflictedId, "<typewriter>")],
    "removeFiltersById": ["unexpected": true],
    "removeExclusions": "unexpected"
]))
let whitespacePreview = whitespaceImport.preview(against: filters)
require(whitespacePreview.additions.map(\.text) == [" ", "<typewriter>"], "spaces and text resembling Android tags remain valid")
require(whitespacePreview.removalCount == 0, "malformed removal directives do not affect valid additions")

let androidChat: Int64 = -1636445956
let androidExclusionChat: Int64 = 1636445956
require(androidImport.chatGroups.map(\.dialogId) == [androidChat, androidExclusionChat], "negative and positive Android IDs are distinct mapping rows")
let assignments: [Int64: Int64] = [androidChat: chatId, androidExclusionChat: otherChatId]
let mappedPreview = androidImport.preview(against: filters, peerIdsByDialogId: assignments)
let mappedRule = mappedPreview.additions.first(where: { $0.peerId != nil })!
let mappedShared = mappedPreview.additions.first(where: { $0.peerId == nil })!
require(mappedRule.peerId == chatId && mappedRule.text == "chat rule", "scoped rules apply to the selected iOS chat")
require(mappedRule.id != mappedShared.id && mappedRule.androidSourceId == mappedShared.id, "shared and scoped rules with the same Android UUID coexist")
let expectedExclusion = AyuMessageFilterExclusion(filterId: mappedShared.id, peerId: otherChatId)
require(mappedPreview.exclusionAdditions == [expectedExclusion] && mappedPreview.exclusionCount == 0, "exclusion references the common rule and its mapped chat")
let mappedFilters = AyuAndroidFilterImport.applying(mappedPreview, to: filters)
require(mappedFilters.exclusions == filters.exclusions + [expectedExclusion], "confirm appends the previewed exception")
let roundTripMapped = try JSONDecoder().decode(AyuMessageFilters.self, from: JSONEncoder().encode(mappedFilters))
require(roundTripMapped == mappedFilters && roundTripMapped.rules.contains(mappedRule), "scoped import identity survives the preferences round trip")

let repeatedPreview = androidImport.preview(against: mappedFilters, peerIdsByDialogId: assignments)
require(repeatedPreview.additions.isEmpty && repeatedPreview.exclusionAdditions.isEmpty, "reimport leaves mapped rules and exclusions alone")
let concurrentPreview = androidImport.preview(against: filters, peerIdsByDialogId: assignments)
require(AyuAndroidFilterImport.applying(concurrentPreview, to: mappedFilters) == mappedFilters, "confirmation rechecks Android origin and local IDs")
let anotherMapping = androidImport.preview(against: mappedFilters, peerIdsByDialogId: [androidChat: channelId, androidExclusionChat: otherChatId])
require(anotherMapping.additions.count == 1 && anotherMapping.additions.first?.peerId == channelId, "same Android rule may be deliberately imported to a different chat")
let duplicateMapping = androidImport.preview(against: filters, peerIdsByDialogId: [androidChat: chatId, androidExclusionChat: chatId])
require(duplicateMapping.additions.count == 1 && duplicateMapping.chatRuleCount == 1 && duplicateMapping.exclusionAdditions.isEmpty, "ambiguous mappings cannot silently merge Android chats")

let exclusionsOnly = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: [
    "version": 2,
    "filters": [],
    "exclusions": [
        ["dialogId": androidExclusionChat, "filterId": mappedShared.id.uuidString],
        ["dialogId": androidExclusionChat, "filterId": mappedShared.id.uuidString],
        ["dialogId": androidChat, "filterId": reverse.id.uuidString]
    ],
    "peers": [String(androidExclusionChat): "@Example_Channel", String(androidChat): "https://t.me/+example"]
]))
let sharedOnly = AyuAndroidFilterImport.applying(preview, to: filters)
let exclusionPreview = exclusionsOnly.preview(against: sharedOnly, peerIdsByDialogId: assignments)
require(exclusionPreview.additions.isEmpty && exclusionPreview.exclusionAdditions == [expectedExclusion] && exclusionPreview.duplicateCount == 1 && exclusionPreview.exclusionCount == 1, "exclusion-only file skips references to local rules and deduplicates matching entries")
require(exclusionsOnly.chatGroups.first?.usernameHint == nil && exclusionsOnly.chatGroups.last?.usernameHint == "@Example_Channel", "only plain username hints are displayed")
var editedShared = sharedOnly
editedShared.rules[editedShared.rules.count - 1].text = "replaced after preview"
require(AyuAndroidFilterImport.applying(exclusionPreview, to: editedShared) == editedShared, "an exclusion cannot attach to a rule changed after preview")
require(androidImport.preview(against: editedShared, peerIdsByDialogId: assignments).exclusionAdditions.isEmpty, "a shared UUID conflict prevents importing its exclusion")
var removedShared = sharedOnly
removedShared.rules.removeLast()
require(AyuAndroidFilterImport.applying(exclusionPreview, to: removedShared) == removedShared, "an exclusion cannot attach to a rule removed after preview")
print("Android filter import: all 33 checks passed.")
