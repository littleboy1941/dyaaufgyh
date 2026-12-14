import XCTest
@testable import ChatTextInputPanelNode

final class ChatComposerCalculatorTests: XCTestCase {
    func testCurrencyConversionUsesOnlyValidatedRates() {
        let rates = ["USD": 1.0, "RUB": 80.0, "EUR": 0.8]
        XCTAssertEqual(ChatComposerCalculator.currencyConversion(for: "10,5 евро в RUB")?.result(unitsPerUSD: rates), "1050 RUB")
        XCTAssertEqual(ChatComposerCalculator.currencyConversion(for: "40 руб to usd")?.result(unitsPerUSD: rates), "0.5 USD")
        XCTAssertNil(ChatComposerCalculator.currencyConversion(for: "10 USD в EUR")?.result(unitsPerUSD: ["USD": 1, "EUR": .infinity]))
        XCTAssertNil(ChatComposerCalculator.currencyConversion(for: "1 USD to USD"))
        XCTAssertNil(ChatComposerCalculator.currencyConversion(for: "1 kg to EUR"))
    }

    func testArithmeticRespectsPrecedenceAndAssociativity() {
        XCTAssertEqual(ChatComposerCalculator.result(for: "2 + 3 * 4"), "14")
        XCTAssertEqual(ChatComposerCalculator.result(for: "(2 + 3) × 4"), "20")
        XCTAssertEqual(ChatComposerCalculator.result(for: "8 ÷ 4 ÷ 2"), "1")
        XCTAssertEqual(ChatComposerCalculator.result(for: "2^3^2"), "512")
        XCTAssertEqual(ChatComposerCalculator.result(for: "−2^2"), "-4")
        XCTAssertEqual(ChatComposerCalculator.result(for: "2^-2"), "0.25")
    }

    func testDecimalsAndIncompleteExpressions() {
        XCTAssertEqual(ChatComposerCalculator.result(for: "0,1 + .2"), "0.3")
        XCTAssertEqual(ChatComposerCalculator.result(for: "0 * -1"), "0")

        for expression in ["123", "1 +", "(2 + 3", "1 + 2)", "1 / 0", "2^1024", "1 2 + 3", "1 +\n2", "2 * kg", String(repeating: "1+", count: 65) + "1"] {
            XCTAssertNil(ChatComposerCalculator.result(for: expression), expression)
        }
    }

    func testUnitConversionsKeepDestinationAndDecimalSeparator() {
        XCTAssertEqual(ChatComposerCalculator.result(for: "10 км в м"), "10000 м")
        XCTAssertEqual(ChatComposerCalculator.result(for: "2.5 kg to g"), "2500 g")
        XCTAssertEqual(ChatComposerCalculator.result(for: "1,0 дюйм в см"), "2,54 см")
        XCTAssertEqual(ChatComposerCalculator.result(for: " .5 h TO min "), "30 min")
        XCTAssertEqual(ChatComposerCalculator.result(for: "1 ч в мин"), "60 мин")
        XCTAssertEqual(ChatComposerCalculator.result(for: "32°F в °C"), "0 °C")
        XCTAssertEqual(ChatComposerCalculator.result(for: "100 °С в °F"), "212 °F")
        XCTAssertEqual(ChatComposerCalculator.result(for: "−40 °C to °F"), "-40 °F")
        XCTAssertEqual(ChatComposerCalculator.result(for: "273,15 K в °С"), "0 °С")
        XCTAssertEqual(ChatComposerCalculator.result(for: "−459.67 °F to K"), "0 K")
        XCTAssertEqual(ChatComposerCalculator.result(for: "0.000000000000001 K to K"), "1e-15 K")
    }

    func testRejectsUnknownMixedAndMalformedConversions() {
        for expression in ["10 км в кг", "1 кг в °C", "100 USD to EUR", "1 C to F", "10 км м", "1 кмв м", "1 0 км в м", "1.2,3 m to cm", "1 м\nв см", "1 m to cm extra"] {
            XCTAssertNil(ChatComposerCalculator.result(for: expression), expression)
        }
    }

    func testUTCConversionHandlesSignedOffsetsAndDayRollover() {
        XCTAssertEqual(ChatComposerCalculator.result(for: "18:30 UTC+7 в UTC+3"), "14:30 UTC+3")
        XCTAssertEqual(ChatComposerCalculator.result(for: "23:45 UTC в UTC+5:30"), "05:15 UTC+5:30 (+1 дн.)")
        XCTAssertEqual(ChatComposerCalculator.result(for: " 0:05 utc+05:45 TO utc−3:30 "), "14:50 UTC−3:30 (−1 дн.)")
        XCTAssertEqual(ChatComposerCalculator.result(for: "23:59 UTC-12 to UTC+14"), "01:59 UTC+14 (+2 дн.)")
        XCTAssertEqual(ChatComposerCalculator.result(for: "0:00 UTC+14 to UTC-12"), "22:00 UTC-12 (−2 дн.)")
        XCTAssertEqual(ChatComposerCalculator.result(for: "01:00 UTC+1 to UTC"), "00:00 UTC")
        XCTAssertEqual(ChatComposerCalculator.result(for: "09:30 UTC в UTC+0"), "09:30 UTC+0")
    }

    func testRejectsInvalidOrAmbiguousTimeConversions() {
        for expression in ["24:00 UTC to UTC+1", "12:60 UTC в UTC", "9:3 UTC to UTC", "9:30 UTC+14:01 to UTC", "9:30 UTC to UTC−12:01", "9:30 UTC to UTC+5:60", "9:30 UTC to UTC−19", "9:30 MSK to PST", "9:30 UTC to Asia/Tokyo", "9:30 UTC to UTC\n", "9:30 UTC UTC+3", "9:30UTC to UTC+3", "9:30 UTC+03: to UTC"] {
            XCTAssertNil(ChatComposerCalculator.result(for: expression), expression)
        }
    }
}
