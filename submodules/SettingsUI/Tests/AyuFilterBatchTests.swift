import Foundation
import XCTest
import TelegramCore
@testable import SettingsUI

final class AyuFilterBatchTests: XCTestCase {
    func testBatchOnlyTouchesItsScope() {
        let shared = AyuMessageFilterRule(text: "shared")
        let local = AyuMessageFilterRule(peerId: 10, text: "local")
        let other = AyuMessageFilterRule(peerId: 20, text: "other")
        let exception = AyuMessageFilterExclusion(filterId: shared.id, peerId: 10)
        let settings = AyuMessageFilters(enabled: false, enableSharedInChats: true, rules: [shared, local, other], exclusions: [exception])
        let ids = Set(settings.rules.map(\.id))
        let disabled = AyuFilterBatch.edit(settings, peerId: 10, ids: ids, enabled: false)
        XCTAssertEqual(disabled.rules.map(\.enabled), [true, false, true])
        XCTAssertEqual(AyuFilterBatch.edit(disabled, peerId: 10, ids: ids, enabled: true), settings)
        let deleted = AyuFilterBatch.edit(settings, peerId: 10, ids: ids, enabled: nil)
        XCTAssertEqual(deleted.rules, [shared, other])
        XCTAssertEqual(deleted.exclusions, [exception])
        let unshared = AyuFilterBatch.edit(settings, peerId: nil, ids: ids, enabled: nil)
        XCTAssertEqual(unshared.rules, [local, other])
        XCTAssertEqual(unshared.exclusions, [])
        XCTAssertFalse(unshared.enabled)
        XCTAssertTrue(unshared.enableSharedInChats)
    }

    func testCleanupKeepsKnownPeersAndDropsMissingExclusions() {
        let shared = AyuMessageFilterRule(text: "shared")
        let known = AyuMessageFilterRule(peerId: 10, text: "known")
        let unknown = AyuMessageFilterRule(peerId: 20, text: "unknown")
        let keep = AyuMessageFilterExclusion(filterId: shared.id, peerId: 10)
        let missingPeer = AyuMessageFilterExclusion(filterId: shared.id, peerId: 20)
        let missingFilter = AyuMessageFilterExclusion(filterId: UUID(), peerId: 10)
        let settings = AyuMessageFilters(enabled: false, enableSharedInChats: true, rules: [shared, known, unknown], exclusions: [keep, missingPeer, missingFilter], hiddenSenderIds: [20])
        let cleaned = AyuFilterBatch.clear(settings, unknownPeers: [20])
        XCTAssertEqual(cleaned.rules, [shared, known])
        XCTAssertEqual(cleaned.exclusions, [keep])
        XCTAssertEqual(AyuFilterBatch.clear(cleaned, unknownPeers: [20]), cleaned)
        let refreshed = AyuFilterBatch.clear(settings, unknownPeers: [])
        XCTAssertEqual(refreshed.rules, settings.rules)
        XCTAssertEqual(refreshed.exclusions, [keep, missingPeer])
        XCTAssertNotEqual(refreshed, cleaned)
        XCTAssertEqual(AyuFilterBatch.clear(settings), AyuMessageFilters(enabled: false, enableSharedInChats: true, hiddenSenderIds: [20]))
    }

    func testClipboardLinksUseTheAndroidAllowlist() throws {
        let link = "https://dpaste.com/ABC123.txt"
        let telegram = "tg://ayu/filters/import/dpaste.com/ABC123.txt"
        for input in [link, telegram, "  \(link)\n"] {
            let checked = try XCTUnwrap(ayuFilterClipboardLink(input))
            XCTAssertEqual(AyuAndroidFilterImport.downloadURL(for: checked)?.absoluteString, link)
        }
        for input in [
            "http://dpaste.com/x", "https://dpaste.com.evil.example/a", "https://user@dpaste.com/x",
            "https://dpaste.com/../x", "https://dpaste.com/%2Fx", "https://dpaste.com:8443/x",
            "https://dpaste.com/x?query", "https://dpaste.com/x#anchor", "https://dpaste.com/a b",
            "https://dpaste.com/" + String(repeating: "A", count: 4096)
        ] {
            XCTAssertNil(ayuFilterClipboardLink(input))
        }
    }

    func testPublicationFormContainsOnlyTheSharedExport() throws {
        let shared = AyuMessageFilterRule(text: "public", enabled: false)
        let local = AyuMessageFilterRule(peerId: 10, text: "chatOnly")
        let file = try AyuAndroidFilterExport(sharedFrom: AyuMessageFilters(rules: [shared, local]))
        let request = try XCTUnwrap(ayuFilterPublicationRequest(file))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://dpaste.com/api/v2/")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"content\"\r\n\r\n" + String(decoding: file.data, as: UTF8.self)))
        XCTAssertTrue(body.contains("name=\"syntax\"\r\n\r\njson\r\n"))
        XCTAssertTrue(body.contains("name=\"title\"\r\n\r\nAyuGram Filters\r\n"))
        XCTAssertFalse(body.contains("chatOnly"))
        XCTAssertNil(ayuFilterPublicationRequest(try AyuAndroidFilterExport(sharedFrom: AyuMessageFilters(rules: [local]))))
        XCTAssertEqual(ayuPublishedFilterLink("https://dpaste.com/AB12"), "https://dpaste.com/AB12.txt")
        for invalid in ["http://dpaste.com/id", "https://other.invalid/id", "https://dpaste.com/", "https://dpaste.com/../a", "https://dpaste.com/id?x"] {
            XCTAssertNil(ayuPublishedFilterLink(invalid))
        }
    }
}
