import Postbox
import TelegramCore
import XCTest

final class AyuChatOptionsTests: XCTestCase {
    func testReadOldPreferencesAndRoundTripEveryCombination() throws {
        struct Previous: Codable {
            var showMessageSeconds = true
        }
        let previous = try XCTUnwrap(PreferencesEntry(Previous())?.get(AyuSettings.self))
        let keys: [WritableKeyPath<AyuSettings, Bool>] = [
            \.addCommaAfterMention, \.hideKeyboardOnScroll, \.replaceEditedWithIcon, \.showForwardsCount, \.hideShareButton, \.showMessageDetails
        ]
        for key in keys {
            XCTAssertFalse(previous[keyPath: key])
            XCTAssertFalse(AyuSettings.default[keyPath: key])
        }
        for mask in 0 ..< 64 {
            var settings = previous
            for (index, key) in keys.enumerated() {
                settings[keyPath: key] = mask & (1 << index) != 0
            }
            let loaded = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
            let input = AyuChatInputOptions(settings: loaded)
            let appearance = AyuChatAppearance(settings: loaded)
            XCTAssertTrue(loaded.showMessageSeconds)
            XCTAssertEqual(input.addCommaAfterMention, mask & 1 != 0)
            XCTAssertEqual(input.hideKeyboardOnScroll, mask & 2 != 0)
            XCTAssertEqual(appearance.replaceEditedWithIcon, mask & 4 != 0)
            XCTAssertEqual(appearance.showForwardsCount, mask & 8 != 0)
            XCTAssertEqual(appearance.hideShareButton, mask & 16 != 0)
            XCTAssertEqual(loaded.showMessageDetails, mask & 32 != 0)
        }
    }
}
