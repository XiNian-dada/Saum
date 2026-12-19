import Foundation

/// Architecture: applies bounded JSON, line, URL, Base64, and case transforms to clipboard text.
/// Invariants: oversized input is rejected and Base64 output must be valid UTF-8 without control characters.
/// Troubleshooting: inspect input byte counts, percent escapes, and JSON container shape when transforms are unavailable.
public enum ClipboardTextTransform: String, CaseIterable, Identifiable, Sendable {
    case formatJSON
    case minifyJSON
    case joinLines
    case trimLines
    case urlEncode
    case urlDecode
    case base64Decode
    case uppercase
    case lowercase

    public var id: String { rawValue }

    public var labelKey: String {
        switch self {
        case .formatJSON: "clipboard.transform.format_json"
        case .minifyJSON: "clipboard.transform.minify_json"
        case .joinLines: "clipboard.transform.join_lines"
        case .trimLines: "clipboard.transform.trim_lines"
        case .urlEncode: "clipboard.transform.url_encode"
        case .urlDecode: "clipboard.transform.url_decode"
        case .base64Decode: "clipboard.transform.base64_decode"
        case .uppercase: "clipboard.transform.uppercase"
        case .lowercase: "clipboard.transform.lowercase"
        }
    }

    public var symbolName: String {
        switch self {
        case .formatJSON: "curlybraces"
        case .minifyJSON: "arrow.down.right.and.arrow.up.left"
        case .joinLines: "text.alignleft"
        case .trimLines: "scissors"
        case .urlEncode: "link.badge.plus"
        case .urlDecode: "link"
        case .base64Decode: "text.badge.checkmark"
        case .uppercase: "textformat.size.larger"
        case .lowercase: "textformat.size.smaller"
        }
    }
}

public enum ClipboardTextTransformer: Sendable {
    public static let maxInputBytes = 1_048_576

    public static func apply(_ transform: ClipboardTextTransform, to input: String) -> String? {
        guard !input.isEmpty, input.utf8.count <= maxInputBytes else { return nil }

        switch transform {
        case .formatJSON, .minifyJSON:
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isJSONContainer(trimmed),
                  let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data, options: []) else { return nil }
            let options: JSONSerialization.WritingOptions = transform == .formatJSON
                ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                : [.withoutEscapingSlashes]
            guard let output = try? JSONSerialization.data(withJSONObject: object, options: options) else { return nil }
            return String(data: output, encoding: .utf8)
        case .joinLines:
            let lines = input.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return nil }
            return lines.joined(separator: " ")
        case .trimLines:
            let lines = input.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let first = lines.firstIndex { !$0.isEmpty }
            let last = lines.lastIndex { !$0.isEmpty }
            guard let first, let last else { return nil }
            return lines[first...last].joined(separator: "\n")
        case .urlEncode:
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return input.addingPercentEncoding(withAllowedCharacters: unreserved)
        case .urlDecode:
            guard hasPercentEscape(input),
                  let output = input.removingPercentEncoding,
                  output != input else { return nil }
            return output
        case .base64Decode:
            return decodeBase64(input)
        case .uppercase:
            return input.uppercased()
        case .lowercase:
            return input.lowercased()
        }
    }

    public static func availableTransforms(
        for input: String,
        isPayloadDeferred: Bool = false
    ) -> [ClipboardTextTransform] {
        if isPayloadDeferred { return ClipboardTextTransform.allCases }
        guard !input.isEmpty, input.utf8.count <= maxInputBytes else { return [] }

        var transforms: [ClipboardTextTransform] = []
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isJSONContainer(trimmed),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data, options: [])) != nil {
            transforms.append(contentsOf: [.formatJSON, .minifyJSON])
        }
        if input.contains(where: \.isNewline) { transforms.append(.joinLines) }
        if let trimmedLines = apply(.trimLines, to: input), trimmedLines != input {
            transforms.append(.trimLines)
        }
        if apply(.urlDecode, to: input) != nil { transforms.append(.urlDecode) }
        if apply(.base64Decode, to: input) != nil { transforms.append(.base64Decode) }
        transforms.append(.urlEncode)
        if input != input.uppercased() { transforms.append(.uppercase) }
        if input != input.lowercased() { transforms.append(.lowercase) }
        return transforms
    }

    private static func isJSONContainer(_ input: String) -> Bool {
        input.first == "{" || input.first == "["
    }

    private static func hasPercentEscape(_ input: String) -> Bool {
        let bytes = Array(input.utf8)
        guard bytes.count >= 3 else { return false }
        return (0..<(bytes.count - 2)).contains { index in
            bytes[index] == 37 && isHex(bytes[index + 1]) && isHex(bytes[index + 2])
        }
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private static func decodeBase64(_ input: String) -> String? {
        let compact = input.filter { !$0.isWhitespace && !$0.isNewline }
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard compact.count >= 4 else { return nil }
        let remainder = compact.count % 4
        guard remainder != 1 else { return nil }
        let padded = compact + String(repeating: "=", count: remainder == 0 ? 0 : 4 - remainder)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard padded.unicodeScalars.allSatisfy(allowed.contains),
              let data = Data(base64Encoded: padded),
              let output = String(data: data, encoding: .utf8),
              output.unicodeScalars.allSatisfy(isAllowedTextScalar) else { return nil }
        return output
    }

    private static func isAllowedTextScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\t" || scalar == "\n" || scalar == "\r" { return true }
        return scalar.properties.generalCategory != .control
    }
}
