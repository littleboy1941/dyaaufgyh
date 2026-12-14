import Foundation

/// A plain text setting for commands using .format(name=name).
/// Compile the template once. Never interpret braces inside the supplied name.
struct AyuPluginTemplate: Codable {
    let title: String
    let value: String
    let command: String
    let usage: String
    private let parts: [[UInt8]]
    private let literalSize: Int

    // The derived byte arrays and sizes never come from the file.
    private enum CodingKeys: String, CodingKey {
        case title, value, command, usage
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let title = try fields.decode(String.self, forKey: .title)
        let value = try fields.decode(String.self, forKey: .value)
        let command = try fields.decode(String.self, forKey: .command)
        let usage = try fields.decode(String.self, forKey: .usage)
        guard [title, command, usage].allSatisfy({ AyuPluginTextRule.validLiteral($0) }),
              let template = AyuPluginTemplate(title: title, value: value, command: command, usage: usage) else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: fields, debugDescription: "Invalid plugin template")
        }
        self = template
    }

    init?(title: String, value: String, command: String, usage: String) {
        guard !title.isEmpty, title.utf8.count <= 128,
              !command.isEmpty, command.utf8.count <= 128,
              value.utf8.count <= 512,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
                      || $0.value == 0x2028 || $0.value == 0x2029 || $0.value == 0xfffc
              }) else { return nil }

        var bytes = Array(value.utf8)[...]
        var literal: [UInt8] = []
        var parts: [[UInt8]] = []
        let placeholder = Array("{name}".utf8)
        while let byte = bytes.first {
            if bytes.starts(with: placeholder) {
                parts.append(literal)
                literal = []
                bytes = bytes.dropFirst(placeholder.count)
            } else {
                bytes = bytes.dropFirst()
                if byte == 123 || byte == 125 {
                    guard bytes.first == byte else { return nil }
                    bytes = bytes.dropFirst()
                }
                literal.append(byte)
            }
        }
        parts.append(literal)
        self.title = title
        self.value = value
        self.command = command
        self.usage = usage
        self.parts = parts
        self.literalSize = parts.reduce(0) { $0 + $1.count }
    }

    func apply(_ input: String) -> AyuPluginTextRule.Outcome {
        let text = AyuPluginTextRule.strip(input)
        guard text.utf8.starts(with: self.command.utf8) else { return .unchanged }
        // The delimiter is exactly one ASCII space, including when a combining
        // scalar follows it. A Character-based split would lose that boundary.
        guard let separator = text.utf8.firstIndex(of: 32) else { return .modified(self.usage) }
        let tail = text.utf8[text.utf8.index(after: separator)...]
        let name = AyuPluginTextRule.strip(String(decoding: tail, as: UTF8.self))
        guard !name.isEmpty else { return .modified(self.usage) }
        let size = self.literalSize + name.utf8.count * (self.parts.count - 1)
        guard size <= AyuPluginTextRule.textLimit else { return .tooLong }
        var result: [UInt8] = []
        result.reserveCapacity(size)
        for (index, part) in self.parts.enumerated() {
            if index != 0 { result.append(contentsOf: name.utf8) }
            result.append(contentsOf: part)
        }
        return .modified(String(decoding: result, as: UTF8.self))
    }
}
