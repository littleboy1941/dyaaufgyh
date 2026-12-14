import Foundation
import Postbox
import TelegramApi
import XCTest
@testable import TelegramCore

final class AyuCompatibilityTests: XCTestCase {
    func testLegacyEmojiProjectionIsNeverSentTwice() {
        let range = 1 ..< 3
        let emoji = MessageTextEntity(range: range, type: .CustomEmoji(stickerPack: nil, fileId: 42))
        let link = MessageTextEntity(range: range, type: .TextUrl(url: "tg://emoji?id=42"))
        let bold = MessageTextEntity(range: range, type: .Bold)
        for pair in [[emoji, link, bold], [link, emoji, bold]] {
            let entities = apiEntitiesFromMessageTextEntities(pair, associatedPeers: SimpleDictionary())
            XCTAssertEqual(entities.count, 2)
            guard case let .messageEntityTextUrl(url)? = entities.first else {
                XCTFail("The original TextUrl must survive re-serialization")
                continue
            }
            XCTAssertEqual(url.offset, 1)
            XCTAssertEqual(url.length, 2)
            XCTAssertEqual(url.url, "tg://emoji?id=42")
        }
        for other in [
            MessageTextEntity(range: range, type: .TextUrl(url: "tg://emoji?id=43")),
            MessageTextEntity(range: 3 ..< 5, type: .TextUrl(url: "tg://emoji?id=42")),
            MessageTextEntity(range: range, type: .TextUrl(url: "tg://emoji?id=42&x=1"))
        ] {
            XCTAssertEqual(apiEntitiesFromMessageTextEntities([other, emoji], associatedPeers: SimpleDictionary()).count, 2)
        }
    }

    func testMediaOptionsRestoreSettingsOnlyAfterOptIn() throws {
        struct Legacy: Encodable {
            var allowScreenCapture = true
            var ignoreCopyRestrictions = true
            var keepSelfDestructingMedia = true
            var dontNotifyScreenshots = true
            var dontNotifyScreenshotsInSecretChats = false
        }
        var settings = try XCTUnwrap(PreferencesEntry(Legacy())?.get(AyuSettings.self))
        XCTAssertFalse(settings.mediaControlsEnabled)
        let original = AyuMediaOptions(settings: settings)
        XCTAssertFalse(original.allowScreenCapture || original.keepSelfDestructingMedia || original.ignoreCopyRestrictions)
        XCTAssertFalse(original.dontNotifyScreenshots || original.dontNotifyScreenshotsInSecretChats)
        for mask in 0 ..< 32 {
            settings.mediaControlsEnabled = true
            settings.allowScreenCapture = mask & 1 != 0
            settings.ignoreCopyRestrictions = mask & 2 != 0
            settings.keepSelfDestructingMedia = mask & 4 != 0
            settings.dontNotifyScreenshots = mask & 8 != 0
            settings.dontNotifyScreenshotsInSecretChats = mask & 16 != 0
            let other = try XCTUnwrap(PreferencesEntry(settings)?.get(AyuSettings.self))
            let options = AyuMediaOptions(settings: other)
            XCTAssertEqual(options.allowScreenCapture, settings.allowScreenCapture)
            XCTAssertEqual(options.ignoreCopyRestrictions, settings.ignoreCopyRestrictions)
            XCTAssertEqual(options.keepSelfDestructingMedia, settings.keepSelfDestructingMedia)
            XCTAssertEqual(options.dontNotifyScreenshots, settings.dontNotifyScreenshots)
            XCTAssertEqual(options.dontNotifyScreenshotsInSecretChats, settings.dontNotifyScreenshotsInSecretChats)
            settings.mediaControlsEnabled = false
            XCTAssertEqual(AyuMediaOptions(settings: settings), original)
        }
    }
}
