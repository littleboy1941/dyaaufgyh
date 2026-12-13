import Foundation
import XCTest
import TelegramCore
@testable import ChatTextInputPanelNode

final class AyuPluginDraftSelectionTests: XCTestCase {
    func testOnlyPlainRunsInsideSelectionMayChange() {
        func allowed(_ range: NSRange, _ text: String) -> Bool {
            return ayuCanReplaceDraftSelection(in: ChatInputContent(blocks: [
                .paragraph(.init(runs: [
                    .init(text: "🏠", attributes: .init(bold: true)),
                    .init(text: ".hi "),
                    .init(text: "Я"),
                    .init(text: "!", attributes: .init(spoiler: true)),
                    .init(text: "URL", attributes: .init(entity: .url("https://example.org"))),
                    .init(text: "x", attributes: .init(formula: "x"))
                ]))
            ]), range: range, text: text)
        }
        XCTAssertTrue(allowed(NSRange(location: 2, length: 5), ".hi Я"))
        XCTAssertFalse(allowed(NSRange(location: 0, length: 7), "🏠.hi Я"))
        XCTAssertFalse(allowed(NSRange(location: 2, length: 6), ".hi Я!"))
        XCTAssertFalse(allowed(NSRange(location: 8, length: 3), "URL"))
        XCTAssertFalse(allowed(NSRange(location: 11, length: 1), "x"))
        XCTAssertFalse(allowed(NSRange(location: 2, length: 5), ".hi я"))
    }

    func testSelectionMatchesExactUnicodeAndGraphemeBoundaries() {
        func allowed(_ range: NSRange, _ text: String) -> Bool {
            return ayuCanReplaceDraftSelection(in: ChatInputContent(blocks: [
                .paragraph(.init(runs: [.init(text: "a\u{301}🦊\u{fffc}")]))
            ]), range: range, text: text)
        }
        XCTAssertTrue(allowed(NSRange(location: 0, length: 4), "a\u{301}🦊"))
        XCTAssertFalse(allowed(NSRange(location: 0, length: 2), "á"))
        XCTAssertFalse(allowed(NSRange(location: 0, length: 1), "a"))
        XCTAssertFalse(allowed(NSRange(location: 2, length: 1), "\u{fffd}"))
        XCTAssertFalse(allowed(NSRange(location: 4, length: 1), "\u{fffc}"))
        XCTAssertFalse(allowed(NSRange(location: 2, length: 0), ""))
        XCTAssertFalse(allowed(NSRange(location: NSNotFound, length: 1), "x"))
        XCTAssertFalse(allowed(NSRange(location: 1, length: Int.max), "x"))
    }

    func testSelectionCannotDetachAccentsOrSplitEmojiAcrossRuns() {
        for (base, suffix) in [("a", "\u{301}"), ("👍", "🏽"), ("👩", "\u{200d}💻"), ("🇨", "🇦")] {
            let content = ChatInputContent(blocks: [
                .paragraph(.init(runs: [.init(text: "x" + base), .init(text: suffix)]))
            ])
            func allowed(_ start: Int, _ text: String) -> Bool {
                return ayuCanReplaceDraftSelection(in: content, range: NSRange(location: start, length: text.utf16.count), text: text)
            }
            XCTAssertTrue(allowed(1, base + suffix))
            XCTAssertFalse(allowed(1, base))
            XCTAssertFalse(allowed(1 + base.utf16.count, suffix))
        }
        let object = "\u{fffc}\u{301}"
        let content = ChatInputContent(blocks: [.paragraph(.init(runs: [.init(text: object)]))])
        XCTAssertFalse(ayuCanReplaceDraftSelection(in: content, range: NSRange(location: 0, length: 2), text: object))
    }

    func testMultiParagraphSelectionCannotFlattenBlocks() {
        let both = NSRange(location: 0, length: 3)
        XCTAssertTrue(ayuCanReplaceDraftSelection(in: .init(blocks: [
            .paragraph(.init(runs: [.init(text: "x")])),
            .paragraph(.init(runs: [.init(text: "y")]))
        ]), range: both, text: "x\ny"))
        XCTAssertFalse(ayuCanReplaceDraftSelection(in: .init(blocks: [
            .paragraph(.init(runs: [.init(text: "x")])),
            .table(.init()),
            .paragraph(.init(runs: [.init(text: "y")]))
        ]), range: both, text: "x\ny"))
        XCTAssertFalse(ayuCanReplaceDraftSelection(in: .init(blocks: [
            .paragraph(.init(runs: [.init(text: "x")])),
            .paragraph(.init(style: .heading1, runs: [.init(text: "y")]))
        ]), range: both, text: "x\ny"))
    }
}
