import Foundation
import XCTest
import TelegramCore

final class AyuAndroidFilterImportTests: XCTestCase {
    func testSharedExportPreservesPrivateOriginOnReimport() throws {
        for isRegex in [false, true] {
            let rule = AyuMessageFilterRule(text: "a.b", reversed: true, caseInsensitive: false,
                                            enabled: false, isRegex: isRegex, androidSourceId: UUID())
            let source = AyuMessageFilters(rules: [rule])
            let exported = try AyuAndroidFilterExport(sharedFrom: source)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: exported.data) as? [String: Any])
            let rows = try XCTUnwrap(json["filters"] as? [[String: Any]])
            XCTAssertEqual(rows.count, 1)
            XCTAssertNil(rows.first?["androidSourceId"])
            json["exclusions"] = [["filterId": rule.id.uuidString, "dialogId": -42] as [String: Any]]
            let imported = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: json))
            let preview = imported.preview(against: source, peerIdsByDialogId: [-42: 123])
            XCTAssertEqual(preview.duplicateCount, 1)
            XCTAssertEqual(preview.conflictCount, 0)
            XCTAssertEqual(preview.exclusionCount, 1)
            XCTAssertTrue(preview.exclusionAdditions.isEmpty)
            XCTAssertEqual(AyuAndroidFilterImport.applying(preview, to: source), source)
            var changed = source
            changed.rules[0].enabled.toggle()
            XCTAssertEqual(imported.preview(against: changed).conflictCount, 1)
        }
    }

    func testSharedExportMatchesAndroidV2AndPreservesRegexFlags() throws {
        let first = AyuMessageFilterRule(text: #"^Привет\s+[0-9]+$"#, reversed: true, caseInsensitive: false, enabled: false, isRegex: true)
        let second = AyuMessageFilterRule(text: "<type>(1|3)</type>", isRegex: true)
        let local = AyuMessageFilterRule(peerId: -890123456789, text: "private", isRegex: true, androidSourceId: UUID())
        var source = AyuMessageFilters(enableSharedInChats: true, rules: [first, local, second], exclusions: [
            AyuMessageFilterExclusion(filterId: second.id, peerId: 123456789)
        ])
        source.enabled = false
        let result = try AyuAndroidFilterExport(sharedFrom: source)
        XCTAssertEqual(result.ruleCount, 2)
        XCTAssertEqual(result.convertedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.chatRuleCount, 1)
        XCTAssertEqual(result.exclusionCount, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "filters", "exclusions", "peers"])
        XCTAssertEqual(json["version"] as? Int, 2)
        XCTAssertEqual((json["exclusions"] as? [Any])?.count, 0)
        XCTAssertEqual((json["peers"] as? [String: Any])?.count, 0)
        let rows = try XCTUnwrap(json["filters"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [first.id, second.id].map { $0.uuidString.lowercased() })
        for row in rows {
            XCTAssertEqual(Set(row.keys), ["id", "dialogId", "text", "reversed", "caseInsensitive", "enabled"])
            XCTAssertTrue(row["dialogId"] is NSNull)
        }
        let imported = try AyuAndroidFilterImport(data: result.data)
        XCTAssertTrue(imported.chatGroups.isEmpty)
        let empty = AyuMessageFilters()
        let preview = imported.preview(against: empty)
        XCTAssertEqual(preview.additions, [first, second])
        XCTAssertEqual(preview.removalCount, 0)
        XCTAssertEqual(preview.invalidCount, 0)
        let applied = AyuAndroidFilterImport.applying(preview, to: empty)
        XCTAssertEqual(applied, AyuMessageFilters(rules: [first, second]))
        XCTAssertEqual(imported.preview(against: applied).duplicateCount, 2)
        XCTAssertEqual(try AyuAndroidFilterExport(sharedFrom: applied).data, result.data)
    }

    func testOrdinaryTextIsEscapedAndCannotBroadenIntoPattern() throws {
        let literal = AyuMessageFilterRule(text: #"C++ [a.b] (x)? \E $ * "#, caseInsensitive: false)
        let source = AyuMessageFilters(rules: [literal])
        let result = try AyuAndroidFilterExport(sharedFrom: source)
        XCTAssertEqual(result.convertedCount, 1)
        XCTAssertFalse(source.rules[0].isRegex)
        let imported = try AyuAndroidFilterImport(data: result.data)
        let preview = imported.preview(against: AyuMessageFilters())
        let added = try XCTUnwrap(preview.additions.first)
        XCTAssertTrue(added.isRegex)
        XCTAssertEqual(added.id, literal.id)
        let restored = AyuMessageFilters(rules: [added])
        XCTAssertTrue(restored.shouldHide(text: "before " + literal.text + "after", peerId: 1, isBroadcastChannel: true))
        XCTAssertFalse(restored.shouldHide(text: "C++ [azb] (x)?", peerId: 1, isBroadcastChannel: true))
        let existing = imported.preview(against: source)
        XCTAssertEqual(existing.conflictCount, 0)
        XCTAssertEqual(existing.duplicateCount, 1)
        XCTAssertTrue(existing.additions.isEmpty)
        XCTAssertEqual(AyuAndroidFilterImport.applying(existing, to: source), source)
        XCTAssertEqual(try AyuAndroidFilterExport(sharedFrom: restored).data, result.data)
    }

    func testLiteralRoundTripOnlyMatchesTheSameScopeFlagsAndUTF16() throws {
        let literal = AyuMessageFilterRule(text: "e\u{301}.*", reversed: true, caseInsensitive: false, enabled: false)
        let source = AyuMessageFilters(enabled: false, enableSharedInChats: true, rules: [literal])
        let result = try AyuAndroidFilterExport(sharedFrom: source)
        let imported = try AyuAndroidFilterImport(data: result.data)
        XCTAssertEqual(imported.preview(against: source).duplicateCount, 1)
        for change in 0 ..< 6 {
            var other = source
            switch change {
            case 0: other.rules[0].peerId = 123
            case 1: other.rules[0].reversed.toggle()
            case 2: other.rules[0].caseInsensitive.toggle()
            case 3: other.rules[0].enabled.toggle()
            case 4: other.rules[0].text = "\u{e9}.*"
            default: other.rules.append(literal)
            }
            let preview = imported.preview(against: other)
            XCTAssertEqual(preview.conflictCount, 1)
            XCTAssertEqual(preview.duplicateCount, 0)
            XCTAssertEqual(AyuAndroidFilterImport.applying(preview, to: other), other)
        }
        var target = AyuMessageFilters(enabled: false, enableSharedInChats: true)
        target = AyuAndroidFilterImport.applying(imported.preview(against: target), to: target)
        XCTAssertFalse(target.enabled)
        XCTAssertTrue(target.enableSharedInChats)
        XCTAssertEqual(target.rules.count, 1)
        XCTAssertEqual(try AyuAndroidFilterExport(sharedFrom: target).data, result.data)
    }

    func testExportedPhraseCannotReceiveAnExternalRegexExclusion() throws {
        let literal = AyuMessageFilterRule(text: "a.b")
        let source = AyuMessageFilters(rules: [literal])
        let result = try AyuAndroidFilterExport(sharedFrom: source)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        json["exclusions"] = [["filterId": literal.id.uuidString, "dialogId": -42] as [String: Any]]
        let imported = try AyuAndroidFilterImport(data: JSONSerialization.data(withJSONObject: json))
        let preview = imported.preview(against: source, peerIdsByDialogId: [-42: 123])
        XCTAssertEqual(preview.duplicateCount, 1)
        XCTAssertEqual(preview.exclusionCount, 1)
        XCTAssertTrue(preview.exclusionAdditions.isEmpty)
        XCTAssertEqual(AyuAndroidFilterImport.applying(preview, to: source), source)
    }

    func testUnsupportedRowsAndAmbiguousIdsAreCounted() throws {
        let first = AyuMessageFilterRule(text: "conflict", isRegex: true)
        let result = try AyuAndroidFilterExport(sharedFrom: AyuMessageFilters(rules: [
            first, AyuMessageFilterRule(id: first.id, text: "another"),
            AyuMessageFilterRule(text: "<BUTTON>"),
            AyuMessageFilterRule(text: "<type>3</type>"),
            AyuMessageFilterRule(text: "[", isRegex: true),
            AyuMessageFilterRule(text: ""),
            AyuMessageFilterRule(text: String(repeating: ".", count: 1025))
        ]))
        XCTAssertEqual(result.ruleCount, 0)
        XCTAssertEqual(result.convertedCount, 0)
        XCTAssertEqual(result.skippedCount, 7)
        let imported = try AyuAndroidFilterImport(data: result.data)
        XCTAssertTrue(imported.preview(against: AyuMessageFilters()).additions.isEmpty)
    }

    func testExportUsesSameCountAndSizeLimitsAsImportWithoutTruncating() throws {
        var filters = AyuMessageFilters(rules: (0 ..< 1000).map { AyuMessageFilterRule(text: "x\($0)", isRegex: true) })
        XCTAssertEqual(try AyuAndroidFilterExport(sharedFrom: filters).ruleCount, 1000)
        filters.rules.append(AyuMessageFilterRule(text: "overflow", isRegex: true))
        XCTAssertThrowsError(try AyuAndroidFilterExport(sharedFrom: filters)) { error in
            XCTAssertEqual(error as? AyuAndroidFilterImport.Error, .tooManyRules)
        }
        let text = String(repeating: "я", count: 600)
        filters.rules = (0 ..< 1000).map { _ in AyuMessageFilterRule(text: text, isRegex: true) }
        XCTAssertThrowsError(try AyuAndroidFilterExport(sharedFrom: filters)) { error in
            XCTAssertEqual(error as? AyuAndroidFilterImport.Error, .fileTooLarge)
        }
    }
}
