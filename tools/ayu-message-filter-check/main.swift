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

var searchEvaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
require(searchEvaluation.shouldHide(text: "РЕКЛАМА", isBroadcastChannel: true, peerId: channelId), "search applies the shared rule to channels")
require(!searchEvaluation.shouldHide(text: "РЕКЛАМА", isBroadcastChannel: false, peerId: chatId), "search honors a shared-rule exception")
require(searchEvaluation.shouldHide(text: "[ad]", isBroadcastChannel: false, peerId: chatId), "search applies the selected chat rule")
require(!searchEvaluation.shouldHide(text: "[ad]", isBroadcastChannel: true, peerId: channelId), "search does not apply the chat rule to another dialog")
require(searchEvaluation.shouldHide(text: "discard", isBroadcastChannel: false, peerId: otherChatId), "search applies a reversed rule in its dialog")
require(!searchEvaluation.shouldHide(text: "KEEP this", isBroadcastChannel: false, peerId: otherChatId), "search keeps matching text for a reversed rule")
var searchRegex = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: regularExpressionFilters))
require(searchRegex.shouldHide(text: "скидка 20%", isBroadcastChannel: true, peerId: channelId), "search applies the shared regex")
require(!searchRegex.shouldHide(text: "скидка 20%", isBroadcastChannel: false, peerId: channelId), "search honors disabled shared rules for ordinary chats")
print("Ayu message search: all 8 checks passed.")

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
        androidRule("58501FBC-C69E-4BC0-A2B5-E27E9CCEAA0B", ""),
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
require(preview.invalidCount == 4 && preview.chatRuleCount == 1, "malformed, empty, and chat rules are reported")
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

let tagData = try JSONSerialization.data(withJSONObject: [
    "version": 2,
    "filters": [
        androidRule(importedId, "<button>"),
        androidRule(conflictedId, "<type>(1|3)</type>")
    ]
])
let tagImport = try AyuAndroidFilterImport(data: tagData)
let tagPreview = tagImport.preview(against: AyuMessageFilters())
require(tagPreview.invalidCount == 0 && tagPreview.additions.count == 2, "Android metadata patterns are accepted")
let tagFilters = AyuAndroidFilterImport.applying(tagPreview, to: AyuMessageFilters())
let buttonMessage = AyuFilterMetadata(type: .text, buttons: ["Yes", "No"])
let plainMessage = AyuFilterMetadata(type: .text, buttons: [])
let photoMessage = AyuFilterMetadata(type: .photo, buttons: [])
require(buttonMessage.formatted(text: "Hi") == "Hi\n\n<button>Yes</button>\n<button>No</button>\n\n<type>0</type>", "Android button layout")
var taggedEvaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: tagFilters))
require(taggedEvaluation.shouldHide(text: "", metadata: buttonMessage, isBroadcastChannel: true), "buttons without text")
require(taggedEvaluation.shouldHide(text: "", metadata: photoMessage, isBroadcastChannel: true), "uncaptioned photo")
require(taggedEvaluation.shouldHide(text: "caption", metadata: AyuFilterMetadata(type: .video, buttons: []), isBroadcastChannel: true), "video with caption")
require(!taggedEvaluation.shouldHide(text: "caption", metadata: plainMessage, isBroadcastChannel: true), "plain text does not match photo or buttons")
require(!taggedEvaluation.shouldHide(text: "", metadata: photoMessage, isBroadcastChannel: false), "shared metadata rule respects chat preference")
func checkMetadata(_ pattern: String, _ text: String, _ metadata: AyuFilterMetadata, regex: Bool = false, reversed: Bool = false) -> Bool {
    let rule = AyuMessageFilterRule(text: pattern, reversed: reversed, isRegex: regex)
    var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: AyuMessageFilters(rules: [rule])))
    return evaluation.shouldHide(text: text, metadata: metadata, isBroadcastChannel: true)
}
require(!checkMetadata("type", "Hi", plainMessage), "ordinary words ignore tag names")
require(!checkMetadata("1", "Hi", photoMessage), "ordinary numbers ignore type IDs")
require(!checkMetadata("Yes", "Hi", buttonMessage), "ordinary words ignore button captions")
require(!checkMetadata("<button>", "<button>", plainMessage), "a typed button tag is not a real button")
require(!checkMetadata("<type>1</type>", "<type>1</type>", plainMessage), "a typed photo tag is not a real photo")
require(!checkMetadata("<type>1</type>", "", AyuFilterMetadata(type: .text, buttons: ["<type>1</type>"])), "a photo tag in a button title does not change the media type")
require(!checkMetadata("<type>1</type>", "caption", AyuFilterMetadata(type: nil, buttons: []), reversed: true), "a reversed type selector skips unknown media")
require(checkMetadata("<type>1</type>", "caption", plainMessage, reversed: true), "a reversed type selector still hides a known nonmatch")
require(checkMetadata("<TyPe>1</tYpE>", "", photoMessage), "the photo selector honors case-insensitive matching")
require(checkMetadata("<BUTTON>", "", buttonMessage), "the button selector honors case-insensitive matching")
require(checkMetadata("<button>", "", buttonMessage), "literal button selector matches the actual markup")
require(checkMetadata("<type>1</type>", "", photoMessage), "literal photo selector matches an uncaptioned image")
require(checkMetadata("<type>1</type>", "<type>1</type>", plainMessage, regex: true), "Android regex still processes the full formatted string")
require(checkMetadata("^Hi\\z", "Hi", buttonMessage, regex: true), "plain regex retains original end of input")
require(!checkMetadata("keep", "", photoMessage, reversed: true), "uncaptioned media skips reversed text rules")
require(checkMetadata("<button>", "Hi", plainMessage, reversed: true), "reversed button marker")
require(checkMetadata("<button>Open https://example.org</button>", "", AyuFilterMetadata(type: .text, buttons: ["Open https://example.org"])), "link in button")
require(!checkMetadata("<type>1</type>", "", AyuFilterMetadata(type: .music, buttons: [])), "music is not a photo")
let mixedRules = [AyuMessageFilterRule(text: "<type>5</type>", isRegex: true), AyuMessageFilterRule(text: "^Hi\\z", isRegex: true)]
var mixedEvaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: AyuMessageFilters(rules: mixedRules)))
require(mixedEvaluation.shouldHide(text: "Hi", metadata: photoMessage, isBroadcastChannel: true), "plain and tagged regex buffers remain separate")
print("Android message metadata checks passed.")

let scopedTagImport = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: [
    "version": 2,
    "filters": [
        androidRule(importedId, "<type>1</type>"),
        androidRule(importedId, #"^<button>Open https://example\.org</button>$"#, dialogId: androidChat),
        androidRule(conflictedId, "<button>(")
    ],
    "exclusions": [["dialogId": androidChat, "filterId": importedId]]
]))
let scopedTagPreview = scopedTagImport.preview(against: AyuMessageFilters(), peerIdsByDialogId: assignments)
require(scopedTagPreview.invalidCount == 1 && scopedTagPreview.additions.count == 2, "malformed tag regex is skipped")
let scopedTags = AyuAndroidFilterImport.applying(scopedTagPreview, to: AyuMessageFilters(enableSharedInChats: true))
var scopedEvaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: scopedTags))
let linkButton = AyuFilterMetadata(type: .text, buttons: ["Open https://example.org"])
require(scopedEvaluation.shouldHide(text: "", metadata: linkButton, isBroadcastChannel: false, peerId: chatId), "imported button URL in the assigned chat")
require(!scopedEvaluation.shouldHide(text: "", metadata: linkButton, isBroadcastChannel: false, peerId: otherChatId), "button URL rule stays local")
require(!scopedEvaluation.shouldHide(text: "", metadata: photoMessage, isBroadcastChannel: false, peerId: chatId), "imported photo exception in the assigned chat")
require(scopedEvaluation.shouldHide(text: "", metadata: photoMessage, isBroadcastChannel: false, peerId: otherChatId), "shared photo rule outside the assigned chat")
let scopedTagsAgain = scopedTagImport.preview(against: scopedTags, peerIdsByDialogId: assignments)
require(scopedTagsAgain.additions.isEmpty && scopedTagsAgain.exclusionAdditions.isEmpty && scopedTagsAgain.duplicateCount == 3, "repeated tagged import is idempotent")

var malformedTag = androidRule(importedId, "<type>3</type>")
malformedTag.removeValue(forKey: "enabled")
let malformedTagImport = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: [
    "version": 2,
    "filters": [malformedTag],
    "exclusions": [["dialogId": androidExclusionChat, "filterId": importedId]]
]))
let malformedTagPreview = malformedTagImport.preview(against: scopedTags, peerIdsByDialogId: assignments)
require(malformedTagPreview.invalidCount == 1 && malformedTagPreview.exclusionCount == 1 && malformedTagPreview.exclusionAdditions.isEmpty, "a malformed shared row cannot attach its exception to an existing photo rule")
for scope in [Int64(0), androidChat] {
    var brokenRule = malformedTag
    brokenRule["dialogId"] = scope
    let brokenImport = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: [
        "version": 2,
        "filters": [brokenRule],
        "exclusions": [["dialogId": androidExclusionChat, "filterId": importedId]]
    ]))
    let brokenPreview = brokenImport.preview(against: scopedTags, peerIdsByDialogId: assignments)
    require(brokenPreview.invalidCount == 1, "a malformed imported row is counted once")
    require(brokenPreview.exclusionAdditions.count == (scope == 0 ? 0 : 1), "invalid scope blocks the exclusion, a distinct chat rule does not")
}

func importLinkTarget(_ value: String) -> String? {
    guard let link = URL(string: value) else {
        return nil
    }
    return AyuAndroidFilterImport.downloadURL(for: link)?.absoluteString
}

let linkPrefix = "tg://ayu/filters/import/"
for path in ["dpaste.com/H4EN4D8C4.txt", "gist.githubusercontent.com/user/123abc/raw/rules-v2.json", "pastebin.com/raw/AbC123", "nekobin.com/raw/sample"] {
    require(importLinkTarget(linkPrefix + path) == "https://" + path, "valid import link preserves the path")
}
require(importLinkTarget(linkPrefix + "DPASTE.COM/Foo.txt") == "https://dpaste.com/Foo.txt", "import host is case-insensitive")
require(importLinkTarget("TG://AYU/filters/import/dpaste.com/Foo.txt") == "https://dpaste.com/Foo.txt", "scheme and host are case-insensitive")
let longestPath = "dpaste.com/" + String(repeating: "a", count: 4096 - linkPrefix.utf8.count - "dpaste.com/".utf8.count)
require(importLinkTarget(linkPrefix + longestPath) == "https://" + longestPath, "an import link exactly at the byte limit is accepted")
require(importLinkTarget(linkPrefix + longestPath + "a") == nil, "one byte beyond the import limit is rejected")
for path in [
    "", "/dpaste.com/id", "dpaste.com", "dpaste.com/", "dpaste.com//id", "dpaste.com/./id", "dpaste.com/../id",
    "dpaste.com/%2e%2e/id", "dpaste.com/a%2Fb", "dpaste.com/id?next=1", "dpaste.com/id#part",
    "dpaste.com.example.org/id", "example.dpAste.com/id", "dpaste.com@other.example/id", "dpaste.com:8443/id",
    "dpaste.com%40other.example/id", "https://dpaste.com/id", "gist.github.com/user/id", "127.0.0.1/id",
    "dpaste.com/" + String(repeating: "a", count: 4096)
] {
    require(importLinkTarget(linkPrefix + path) == nil, "invalid target or path is rejected")
}
for prefix in ["https://ayu/filters/import/", "tg://other/filters/import/", "tg://ayu:443/filters/import/", "tg://ayu/other/import/", "tg://ayu/Filters/Import/", "tg://user@ayu/filters/import/"] {
    require(importLinkTarget(prefix + "dpaste.com/id") == nil, "non-Ayu import prefix is rejected")
}
print("Android scoped metadata and import link checks passed.")

// Exercise these paths in the standalone Swift check before building TelegramCore.
func checkSharedExportAndPause() throws {
    let sender: Int64 = 5_000_000_003
    let authors = AyuMessageFilters(hiddenSenderIds: [sender, 7, 8])
    let active = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: authors))
    require(authors.hasEnabledRules, "hidden senders alone enable filtering")
    require(active.shouldHideSender(authorId: sender, chatId: 1), "hidden sender in a group")
    require(!active.shouldHideSender(authorId: sender, chatId: sender), "direct chat stays readable")
    require(active.shouldHideSender(authorId: sender, chatId: sender, forwardedAuthorId: 7), "hidden forward source")
    require(active.shouldHideSender(authorId: nil, chatId: sender, inlineBotId: 8), "hidden inline bot")

    let phrase = AyuMessageFilterRule(text: "a.b", caseInsensitive: false, androidSourceId: UUID())
    let regex = AyuMessageFilterRule(text: "^end$", isRegex: true, androidSourceId: UUID())
    let scoped = AyuMessageFilterRule(peerId: 123, text: "local only")
    let marker = AyuMessageFilterRule(text: "<button>")
    let source = AyuMessageFilters(enabled: false, enableSharedInChats: true,
                                   rules: [phrase, regex, scoped, marker],
                                   exclusions: [AyuMessageFilterExclusion(filterId: regex.id, peerId: 123)],
                                   hiddenSenderIds: authors.hiddenSenderIds)
    let restored = try JSONDecoder().decode(AyuMessageFilters.self, from: JSONEncoder().encode(source))
    let paused = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: restored))
    require(restored == source && !restored.hasEnabledRules, "paused switch persists")
    require(!paused.needsMetadata && !paused.hasHiddenSenders, "paused rules skip metadata and senders")
    require(!restored.shouldHide(text: "a.b", peerId: 123, isBroadcastChannel: true), "paused text is visible")
    let exported = try AyuAndroidFilterExport(sharedFrom: source)
    require(exported.ruleCount == 2 && exported.convertedCount == 1 && exported.skippedCount == 1, "shared rows only")
    require(exported.chatRuleCount == 1 && exported.exclusionCount == 1, "scoped data stays local")
    let backup = try AyuAndroidFilterImport(data: exported.data)
    let preview = backup.preview(against: source)
    require(preview.duplicateCount == 2 && preview.conflictCount == 0, "v2 retains local origins on reimport")
    require(AyuAndroidFilterImport.applying(preview, to: source) == source, "reimport preserves all local settings")
    let fresh = AyuMessageFilters()
    let imported = AyuAndroidFilterImport.applying(backup.preview(against: fresh), to: fresh)
    require(imported.rules.count == 2 && imported.rules.allSatisfy { $0.androidSourceId == nil }, "private origins omitted")
    require(imported.shouldHide(text: "a.b", peerId: 1, isBroadcastChannel: true), "escaped phrase matches")
    require(!imported.shouldHide(text: "axb", peerId: 1, isBroadcastChannel: true), "escaped phrase stays literal")
}
try checkSharedExportAndPause()
print("Android shared export, pause and hidden senders passed.")
