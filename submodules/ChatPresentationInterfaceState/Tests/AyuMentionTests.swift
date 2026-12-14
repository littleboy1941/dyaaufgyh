import ChatPresentationInterfaceState
import TelegramCore
import XCTest

final class AyuMentionTests: XCTestCase {
    private func user(username: String? = nil, inline: Bool = false) -> EnginePeer {
        let id = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(101))
        return .user(TelegramUser(
            id: id, accessHash: nil, firstName: "Лена 🌻", lastName: nil, username: username, phone: nil, photo: [],
            botInfo: inline ? BotUserInfo(flags: [], inlinePlaceholder: "Поиск") : nil, restrictionInfo: nil,
            flags: [], emojiStatus: nil,
            usernames: username.map { [TelegramPeerUsername(flags: [.isActive], username: $0)] } ?? [],
            storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil,
            profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil
        ))
    }

    func testMentionSuffixLeavesInlineQueryAndLegacyDefaultsAlone() {
        XCTAssertEqual(chatTextInputMentionText(peer: self.user(username: "example"))?.string, "@example ")
        XCTAssertEqual(chatTextInputMentionText(peer: self.user(username: "example"), addComma: true)?.string, "@example, ")
        XCTAssertEqual(chatTextInputMentionText(peer: self.user(username: "inline_bot", inline: true), addComma: true)?.string, "@inline_bot ")
    }

    func testNameEntityExcludesCommaAndSpace() throws {
        let mention = try XCTUnwrap(chatTextInputMentionText(peer: self.user(), addComma: true))
        XCTAssertEqual(mention.string, "Лена 🌻, ")
        XCTAssertFalse(mention.attributes(at: 0, effectiveRange: nil).isEmpty)
        XCTAssertTrue(mention.attributes(at: mention.length - 2, effectiveRange: nil).isEmpty)
        XCTAssertTrue(mention.attributes(at: mention.length - 1, effectiveRange: nil).isEmpty)
    }
}
