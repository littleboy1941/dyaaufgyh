import XCTest
@testable import TelegramCore
@testable import TranslateUI

final class AyuChatTranslationRouteTests: XCTestCase {
    private let peerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(101))

    func testNativeTranslationTakesPrecedenceOverOnDeviceOption() {
        for isPremium in [true, false] {
            for autoTranslate in [true, false] {
                for deviceAvailable in [true, false] {
                    let route = AyuChatTranslationRoute(isPremium: isPremium, autoTranslate: autoTranslate, deviceAvailable: deviceAvailable, telegramAvailable: true)
                    let disabled = AyuChatTranslationRoute(isPremium: isPremium, autoTranslate: autoTranslate, deviceAvailable: deviceAvailable, telegramAvailable: false)
                    XCTAssertEqual(disabled, deviceAvailable ? .device : .unavailable)
                    if isPremium || autoTranslate {
                        XCTAssertEqual(route, .telegram)
                    } else {
                        XCTAssertEqual(route, deviceAvailable ? .device : .unavailable)
                    }
                }
            }
        }
    }

    func testPollOrderingAndIncompleteResponse() throws {
        let id = EngineMessage.Id(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: 1)
        let content = AyuDeviceTranslationContent.poll(question: "Question", options: ["Yes", "", "No"], solution: "Explanation")
        XCTAssertEqual(content.parts, ["Question", "Yes", "", "No", "Explanation"])
        var responses: [AnyHashable: String] = [
            AyuTranslationPart(messageId: id, index: 4): "Пояснение",
            AyuTranslationPart(messageId: id, index: 1): "Да",
            AyuTranslationPart(messageId: id, index: 0): "Вопрос"
        ]
        XCTAssertNil(content.attribute(messageId: id, results: responses, toLang: "ru"))
        responses[AyuTranslationPart(messageId: id, index: 3)] = "Нет"
        let attribute = try XCTUnwrap(content.attribute(messageId: id, results: responses, toLang: "ru"))
        XCTAssertEqual(attribute.text, "Вопрос")
        XCTAssertEqual(attribute.additional.map(\.text), ["Да", "", "Нет"])
        XCTAssertEqual(attribute.pollSolution?.text, "Пояснение")
        XCTAssertEqual(attribute.toLang, "ru")
        XCTAssertNotEqual(content, .poll(question: "Question", options: ["No", "", "Yes"], solution: "Explanation"))
    }

    func testTranscriptAndCaptionStayWithTheirMessage() throws {
        let captionId = EngineMessage.Id(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: 2)
        let transcriptId = EngineMessage.Id(peerId: self.peerId, namespace: Namespaces.Message.Cloud, id: 3)
        let responses: [AnyHashable: String] = [
            AyuTranslationPart(messageId: captionId, index: 0): "Подпись",
            AyuTranslationPart(messageId: transcriptId, index: 0): "Расшифровка"
        ]
        let transcript = AyuDeviceTranslationContent.transcription("Transcript")
        XCTAssertNotEqual(transcript, .text("Transcript"))
        let translated = try XCTUnwrap(transcript.attribute(messageId: transcriptId, results: responses, toLang: "ru"))
        XCTAssertEqual(translated.text, "Расшифровка")
        XCTAssertTrue(translated.additional.isEmpty)
        XCTAssertNil(translated.pollSolution)
        let caption = AyuDeviceTranslationContent.text("Caption")
        XCTAssertEqual(caption.attribute(messageId: captionId, results: responses, toLang: "ru")?.text, "Подпись")
        XCTAssertNil(transcript.attribute(messageId: transcriptId, results: [AyuTranslationPart(messageId: transcriptId, index: 0): "  "], toLang: "ru"))
    }

    func testCancellationNeverReusesSessionForAnotherLanguagePair() throws {
        guard #available(iOS 18.0, macCatalyst 26.0, *) else { throw XCTSkip("Requires system translation") }
        let queue = ExperimentalInternalTranslationServiceImpl.TranslationTaskContainer()
        queue.tasks.append(.init(id: 1, texts: [:], fromLang: "en", toLang: "ru", completion: { _ in }))
        queue.tasks.append(.init(id: 2, texts: [:], fromLang: "de", toLang: "en", completion: { _ in }))
        XCTAssertEqual(queue.scheduleNext()?.id, 1)
        XCTAssertNil(queue.scheduleNext())
        queue.tasks.removeFirst()
        XCTAssertNil(queue.beginScheduled())
        XCTAssertEqual(queue.scheduleNext()?.id, 2)
        XCTAssertEqual(queue.beginScheduled()?.id, 2)
        queue.tasks.append(.init(id: 3, texts: [:], fromLang: "es", toLang: "ru", completion: { _ in }))
        XCTAssertNil(queue.scheduleNext())
        queue.finish()
        XCTAssertEqual(queue.scheduleNext()?.id, 3)
        XCTAssertEqual(queue.beginScheduled()?.id, 3)
        queue.finish()
        XCTAssertNil(queue.scheduleNext())
    }
}
