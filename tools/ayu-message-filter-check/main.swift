import Foundation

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
print("Ayu message filters: all 15 checks passed.")
