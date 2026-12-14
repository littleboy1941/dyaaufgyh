import Foundation

enum ChatComposerCalculator {
    private static let currencyCodes: Set<String> = {
        if #available(iOS 16, macOS 13, *) {
            return Set(Locale.commonISOCurrencyCodes)
        }
        return Set(Locale.isoCurrencyCodes)
    }()

    // Accept a signed number, a source unit, «в» or «to», and a destination unit.
    private static let conversionPattern = try? NSRegularExpression(
        pattern: #"\A\h*([-+−]?(?:[0-9]+(?:[.,][0-9]*)?|[.,][0-9]+))\h*([\p{L}°]+)\h+(?:в|to)\h+([\p{L}°]+)\h*\z"#,
        options: [.caseInsensitive]
    )
    private static let utcConversionPattern = try? NSRegularExpression(
        pattern: #"\A\h*([0-9]{1,2}):([0-9]{2})\h+(UTC(?:[+−-][0-9]{1,2}(?::[0-9]{2})?)?)\h+(?:в|to)\h+(UTC(?:[+−-][0-9]{1,2}(?::[0-9]{2})?)?)\h*\z"#,
        options: [.caseInsensitive]
    )

    struct CurrencyConversion {
        let amount: Double
        let from: String
        let to: String
        let comma: Bool

        func result(unitsPerUSD: [String: Double]) -> String? {
            guard let source = unitsPerUSD[self.from], source.isFinite, source > 0,
                  let target = unitsPerUSD[self.to], target.isFinite, target > 0 else { return nil }
            let value = self.amount / source * target
            guard value.isFinite else { return nil }
            let formatted = ChatComposerCalculator.format(value)
            return (self.comma ? formatted.replacingOccurrences(of: ".", with: ",") : formatted) + " " + self.to
        }
    }

    static func currencyConversion(for expression: String) -> CurrencyConversion? {
        guard expression.utf16.count <= 128,
              let match = self.conversionPattern?.firstMatch(in: expression, range: NSRange(expression.startIndex..<expression.endIndex, in: expression)),
              let number = Range(match.range(at: 1), in: expression),
              let from = Range(match.range(at: 2), in: expression),
              let to = Range(match.range(at: 3), in: expression) else { return nil }
        func code(_ value: Substring) -> String {
            switch value.lowercased() {
            case "руб", "рублей", "рубля", "рубль": return "RUB"
            case "доллар", "доллара", "долларов": return "USD"
            case "евро": return "EUR"
            default: return value.uppercased()
            }
        }
        let source = code(expression[from])
        let target = code(expression[to])
        let text = expression[number]
        guard source != target, self.currencyCodes.contains(source), self.currencyCodes.contains(target),
              let amount = Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")),
              amount.isFinite else { return nil }
        return CurrencyConversion(amount: amount, from: source, to: target, comma: text.contains(","))
    }

    static func result(for expression: String) -> String? {
        guard expression.utf16.count <= 128,
              !expression.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) }) else {
            return nil
        }
        var parser = Parser(tokens: Array(expression))
        if let value = parser.parseExpression(), parser.current == nil, parser.hasBinaryOperation {
            return self.format(value)
        }
        return self.convert(expression) ?? self.convertUTC(expression)
    }

    private static func format(_ value: Double) -> String {
        return String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value == 0.0 ? 0.0 : value).lowercased()
    }

    private static func convertUTC(_ expression: String) -> String? {
        let wholeExpression = NSRange(expression.startIndex..<expression.endIndex, in: expression)
        guard let match = self.utcConversionPattern?.firstMatch(in: expression, range: wholeExpression),
              let hourRange = Range(match.range(at: 1), in: expression),
              let minuteRange = Range(match.range(at: 2), in: expression),
              let sourceRange = Range(match.range(at: 3), in: expression),
              let targetRange = Range(match.range(at: 4), in: expression),
              let hour = Int(expression[hourRange]), hour < 24,
              let minute = Int(expression[minuteRange]), minute < 60,
              let sourceOffset = self.utcOffset(expression[sourceRange]),
              let targetOffset = self.utcOffset(expression[targetRange]) else {
            return nil
        }

        let minutesPerDay = 24 * 60
        let convertedMinutes = hour * 60 + minute - sourceOffset + targetOffset
        let minutes = (convertedMinutes % minutesPerDay + minutesPerDay) % minutesPerDay
        let dayChange = (convertedMinutes - minutes) / minutesPerDay
        let clock = String(format: "%02d:%02d", minutes / 60, minutes % 60)
        let target = expression[targetRange].uppercased()
        if dayChange == 0 {
            return "\(clock) \(target)"
        }
        let sign = dayChange > 0 ? "+" : "−"
        return "\(clock) \(target) (\(sign)\(abs(dayChange)) дн.)"
    }

    private static func utcOffset(_ zone: Substring) -> Int? {
        let offset = zone.dropFirst(3)
        guard let sign = offset.first else {
            return 0
        }
        let components = offset.dropFirst().split(separator: ":")
        guard let hourText = components.first, let hours = Int(hourText) else {
            return nil
        }
        let minutes = components.count == 2 ? Int(components[1]) : 0
        guard let minutes, minutes < 60 else {
            return nil
        }
        let offsetMinutes = (hours * 60 + minutes) * (sign == "+" ? 1 : -1)
        // Use the range of civil UTC offsets, including fractional offsets.
        return (-12 * 60 ... 14 * 60).contains(offsetMinutes) ? offsetMinutes : nil
    }

    private static func convert(_ expression: String) -> String? {
        let wholeExpression = NSRange(expression.startIndex..<expression.endIndex, in: expression)
        guard let match = self.conversionPattern?.firstMatch(in: expression, range: wholeExpression),
              let numberRange = Range(match.range(at: 1), in: expression),
              let sourceRange = Range(match.range(at: 2), in: expression),
              let targetRange = Range(match.range(at: 3), in: expression),
              let source = ConversionUnit(expression[sourceRange]),
              let target = ConversionUnit(expression[targetRange]),
              source.dimension == target.dimension else {
            return nil
        }
        let number = expression[numberRange]
        let normalizedNumber = number.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
        guard let value = Double(normalizedNumber), value.isFinite else {
            return nil
        }
        let converted: Double
        if source == target {
            converted = value
        } else {
            converted = (value - source.zero) * source.factor * target.divisor / source.divisor / target.factor + target.zero
        }
        guard converted.isFinite else {
            return nil
        }
        let formatted = self.format(converted)
        let displayNumber = number.contains(",") ? formatted.replacingOccurrences(of: ".", with: ",") : formatted
        return "\(displayNumber) \(expression[targetRange])"
    }

    private struct ConversionUnit: Equatable {
        enum Dimension: Equatable {
            case length, mass, time, temperature
        }

        let dimension: Dimension
        let factor: Double
        let divisor: Double
        let zero: Double

        private init(_ dimension: Dimension, factor: Double, divisor: Double = 1, zero: Double = 0) {
            self.dimension = dimension
            self.factor = factor
            self.divisor = divisor
            self.zero = zero
        }

        init?(_ symbol: Substring) {
            switch symbol.lowercased() {
            case "mm", "мм": self.init(.length, factor: 0.001)
            case "cm", "см": self.init(.length, factor: 0.01)
            case "m", "м": self.init(.length, factor: 1)
            case "km", "км": self.init(.length, factor: 1_000)
            case "in", "дюйм": self.init(.length, factor: 0.0254)
            case "ft", "фут": self.init(.length, factor: 0.3048)
            case "mi", "миля": self.init(.length, factor: 1_609.344)
            case "mg", "мг": self.init(.mass, factor: 0.000_001)
            case "g", "г": self.init(.mass, factor: 0.001)
            case "kg", "кг": self.init(.mass, factor: 1)
            case "t", "т": self.init(.mass, factor: 1_000)
            case "lb", "фунт": self.init(.mass, factor: 0.453_592_37)
            case "ms", "мс": self.init(.time, factor: 0.001)
            case "s", "с", "сек": self.init(.time, factor: 1)
            case "min", "мин": self.init(.time, factor: 60)
            case "h", "ч": self.init(.time, factor: 3_600)
            case "d", "day", "д", "дн": self.init(.time, factor: 86_400)
            case "°c", "°с": self.init(.temperature, factor: 1)
            case "°f", "°ф": self.init(.temperature, factor: 5, divisor: 9, zero: 32)
            case "k", "к": self.init(.temperature, factor: 1, zero: 273.15)
            default: return nil
            }
        }
    }

    private struct Parser {
        let tokens: [Character]
        private var index = 0
        private(set) var hasBinaryOperation = false

        init(tokens: [Character]) {
            self.tokens = tokens
        }

        var current: Character? {
            return self.index < self.tokens.count ? self.tokens[self.index] : nil
        }

        private mutating func skipSpaces() {
            while self.current?.isWhitespace == true {
                self.index += 1
            }
        }

        mutating func parseExpression(minimumPrecedence: Int = 1) -> Double? {
            guard var result = self.parseFactor() else {
                return nil
            }
            self.skipSpaces()
            while let symbol = self.current, let operation = Operation(symbol), operation.precedence >= minimumPrecedence {
                self.hasBinaryOperation = true
                self.index += 1
                let nextPrecedence = operation == .power ? operation.precedence : operation.precedence + 1
                guard let right = self.parseExpression(minimumPrecedence: nextPrecedence),
                      let value = operation.evaluate(result, right) else {
                    return nil
                }
                result = value
                self.skipSpaces()
            }
            return result
        }

        private mutating func parseFactor() -> Double? {
            self.skipSpaces()
            switch self.current {
            case "+", "-", "−":
                let isNegative = self.current != "+"
                self.index += 1
                guard let value = self.parseExpression(minimumPrecedence: Operation.power.precedence) else {
                    return nil
                }
                return isNegative ? -value : value
            case "(":
                self.index += 1
                guard let value = self.parseExpression(), self.current == ")" else {
                    return nil
                }
                self.index += 1
                return value
            default:
                let start = self.index
                while let token = self.current, token.isASCII && (token.isNumber || token == "." || token == ",") {
                    self.index += 1
                }
                let number = String(self.tokens[start ..< self.index]).replacingOccurrences(of: ",", with: ".")
                guard let value = Double(number), value.isFinite else {
                    return nil
                }
                return value
            }
        }
    }

    private enum Operation {
        case add, subtract, multiply, divide, power

        init?(_ symbol: Character) {
            switch symbol {
            case "+": self = .add
            case "-", "−": self = .subtract
            case "*", "×": self = .multiply
            case "/", "÷": self = .divide
            case "^": self = .power
            default: return nil
            }
        }

        var precedence: Int {
            switch self {
            case .add, .subtract: return 1
            case .multiply, .divide: return 2
            case .power: return 3
            }
        }

        func evaluate(_ left: Double, _ right: Double) -> Double? {
            let value: Double
            switch self {
            case .add: value = left + right
            case .subtract: value = left - right
            case .multiply: value = left * right
            case .divide: value = left / right
            case .power: value = pow(left, right)
            }
            return value.isFinite ? value : nil
        }
    }
}
