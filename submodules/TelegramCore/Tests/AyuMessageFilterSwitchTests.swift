import Foundation
import Postbox
import XCTest
@testable import TelegramCore

final class AyuMessageFilterSwitchTests: XCTestCase {
    func testPausedSettingsKeepHiddenSenderIdsInPostbox() throws {
        let settings = AyuMessageFilters(enabled: false, hiddenSenderIds: [5_000_000_003, -4_300_000_242, 17])
        let entry = try XCTUnwrap(PreferencesEntry(settings))
        var decoded = try XCTUnwrap(entry.get(AyuMessageFilters.self))
        XCTAssertEqual(decoded, settings)
        XCTAssertFalse(decoded.hasEnabledRules)
        decoded.enabled = true
        let evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: decoded))
        for sender in settings.hiddenSenderIds {
            XCTAssertTrue(evaluation.shouldHideSender(authorId: sender, chatId: 42))
            XCTAssertFalse(evaluation.shouldHideSender(authorId: sender, chatId: sender))
        }
    }

    func testOlderSettingsKeepActiveRulesAndDisabledStateRoundTrips() throws {
        let shared = AyuMessageFilterRule(text: "один")
        let excluded = AyuMessageFilterExclusion(filterId: shared.id, peerId: 7)
        let original = AyuMessageFilters(enableSharedInChats: true, rules: [
            shared, AyuMessageFilterRule(peerId: 7, text: "два"), AyuMessageFilterRule(text: "три", enabled: false)
        ], exclusions: [excluded])
        let data = try JSONEncoder().encode(original)
        var old = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "enabled")
        old.removeValue(forKey: "hiddenSenderIds")
        var filters = try JSONDecoder().decode(AyuMessageFilters.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(filters, original)
        XCTAssertTrue(filters.hasEnabledRules)
        XCTAssertTrue(filters.shouldHide(text: "один", peerId: 8, isBroadcastChannel: false))
        XCTAssertTrue(filters.shouldHide(text: "два", peerId: 7, isBroadcastChannel: false))
        filters.enabled = false
        let paused = try JSONDecoder().decode(AyuMessageFilters.self, from: JSONEncoder().encode(filters))
        XCTAssertEqual(paused, filters)
        XCTAssertFalse(paused.hasEnabledRules)
        for scope in [Int64(7), 8] {
            for broadcast in [true, false] {
                var evaluation = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: paused))
                for text in ["один", "два", "три"] {
                    XCTAssertFalse(paused.shouldHide(text: text, peerId: scope, isBroadcastChannel: broadcast))
                    XCTAssertFalse(evaluation.shouldHide(text: text, isBroadcastChannel: broadcast, peerId: scope))
                }
            }
        }
        var resumed = paused
        resumed.enabled = true
        XCTAssertEqual(resumed, original)
        XCTAssertFalse(resumed.shouldHide(text: "один", peerId: 7, isBroadcastChannel: true))
        XCTAssertFalse(resumed.shouldHide(text: "три", peerId: 8, isBroadcastChannel: true))
        XCTAssertTrue(resumed.shouldHide(text: "два", peerId: 7, isBroadcastChannel: false))
    }

    func testHiddenSendersWorkWithoutTextRulesAndFollowTheSwitch() throws {
        var filters = AyuMessageFilters(hiddenSenderIds: [17, 18, 19])
        XCTAssertTrue(filters.hasEnabledRules)
        let decoded = try JSONDecoder().decode(AyuMessageFilters.self, from: JSONEncoder().encode(filters))
        XCTAssertEqual(decoded, filters)
        let active = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: decoded))
        XCTAssertTrue(active.shouldHideSender(authorId: 17, chatId: 42))
        XCTAssertFalse(active.shouldHideSender(authorId: 17, chatId: 17))
        XCTAssertTrue(active.shouldHideSender(authorId: 17, chatId: 17, forwardedAuthorId: 18))
        XCTAssertTrue(active.shouldHideSender(authorId: nil, chatId: 17, inlineBotId: 19))
        XCTAssertFalse(active.shouldHideSender(authorId: 2, chatId: 42, forwardedAuthorId: 3, inlineBotId: 4))
        filters.enabled = false
        let paused = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        XCTAssertFalse(filters.hasEnabledRules)
        XCTAssertFalse(paused.shouldHideSender(authorId: 17, chatId: 42, forwardedAuthorId: 18, inlineBotId: 19))
    }

    func testPausedRulesDoNotRequestMetadata() {
        let rule = AyuMessageFilterRule(text: AyuFilterMessageType.photo.filterTag, reversed: true)
        var filters = AyuMessageFilters(enabled: false, rules: [rule])
        let paused = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        XCTAssertFalse(paused.needsMetadata)
        filters.enabled = true
        let resumed = AyuMessageFilterEvaluation(matcher: AyuMessageFilterMatcher(filters: filters))
        XCTAssertTrue(resumed.needsMetadata)
        filters.rules[0].enabled = false
        XCTAssertFalse(filters.hasEnabledRules)
    }
}
