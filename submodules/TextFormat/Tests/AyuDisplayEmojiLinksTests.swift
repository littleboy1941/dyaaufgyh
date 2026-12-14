import TelegramCore
@testable import TextFormat
import XCTest

final class AyuDisplayEmojiLinksTests: XCTestCase {
    private func link(_ range: Range<Int>, _ value: String = "42") -> MessageTextEntity {
        return MessageTextEntity(range: range, type: .TextUrl(url: "tg://emoji?id=" + value))
    }

    func testOneGraphemeAndOriginalLinkUnchanged() {
        let family = "👩🏽‍💻"
        let text = "😀 " + family + "!"
        let range = 3 ..< (3 + family.utf16.count)
        let original = [self.link(range), MessageTextEntity(range: range, type: .Spoiler)]
        let display = ayuDisplayEmojiLinks(text: text, entities: original)
        XCTAssertEqual(display[0], MessageTextEntity(range: range, type: .CustomEmoji(stickerPack: nil, fileId: 42)))
        XCTAssertEqual(display[1], original[1])
        XCTAssertEqual(original[0], self.link(range))
        for end in 3 ..< range.upperBound {
            let partial = [self.link(3 ..< end)]
            XCTAssertEqual(ayuDisplayEmojiLinks(text: text, entities: partial), partial)
        }
    }

    func testMalformedLinksAndOffsetsStayUnchanged() {
        for id in ["", "0", "-1", "+1", " 42", "٤٢", "42&x=y", "9223372036854775808"] {
            let input = [self.link(0 ..< 2, id)]
            XCTAssertEqual(ayuDisplayEmojiLinks(text: "😀", entities: input), input)
        }
        for range in [-1 ..< 2, 0 ..< 0, 0 ..< 1, 1 ..< 2, 2 ..< 3, 0 ..< 3, 0 ..< 4] {
            let input = [self.link(range)]
            XCTAssertEqual(ayuDisplayEmojiLinks(text: "😀x", entities: input), input)
        }
    }

    func testExistingEmojiAmbiguousLinkAndCodeArePreserved() {
        let range = 0 ..< 2
        let native = MessageTextEntity(range: range, type: .CustomEmoji(stickerPack: nil, fileId: 11))
        for other in [native, self.link(range, "99"), MessageTextEntity(range: range, type: .Code),
                      MessageTextEntity(range: range, type: .Pre(language: nil)), MessageTextEntity(range: range, type: .Mention)] {
            let input = [self.link(range), other]
            XCTAssertEqual(ayuDisplayEmojiLinks(text: "😀", entities: input), input)
        }
    }
}
