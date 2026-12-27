import CoreGraphics
import CryptoKit
import Foundation

/// Architecture: defines clipboard payloads, content classification, privacy filters, and search ordering.
/// Invariants: image bytes stay external, rich representations are size-bounded, and file paths are canonicalized.
/// Troubleshooting: validate URL schemes, color ranges, and deferred text sizes when captures are omitted.
public enum ClipboardItemKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case text, link, color, image, file
    public var id: String { rawValue }
    public var supportsPlainText: Bool { self != .image && self != .file }
}

public enum ClipboardFilterCategory: String, CaseIterable, Identifiable, Sendable {
    case all, pinned, text, image, link, color, file
    public var id: String { rawValue }
}

public struct ClipboardItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: ClipboardItemKind
    public let createdAt: Date
    public var lastUsedAt: Date
    public var isPinned: Bool
    public let sourceAppName: String?
    public let sourceAppBundleID: String?
    public var textContent: String?
    public let previewText: String
    public var normalizedSearchText: String
    public let filePaths: [String]
    public let imageBlobFilename: String?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let imageByteCount: Int?
    public let contentHash: String
    public let characterCount: Int
    public let colorHex: String?
    public private(set) var rtfData: Data?
    public private(set) var htmlData: Data?
    public var hasStoredRichFormatting: Bool?

    public var hasRichFormatting: Bool {
        hasStoredRichFormatting == true || rtfData != nil || htmlData != nil
    }

    public var isPayloadDeferred: Bool { textContent == nil && characterCount > 0 }

    public func richRepresentations(plainTextOnly: Bool) -> (rtf: Data?, html: Data?) {
        plainTextOnly ? (nil, nil) : (rtfData, htmlData)
    }

    public func withRichFormatting(rtfData: Data?, htmlData: Data?) -> ClipboardItem {
        var item = self
        item.rtfData = Self.boundedRepresentation(rtfData)
        item.htmlData = Self.boundedRepresentation(htmlData)
        if item.rtfData != nil || item.htmlData != nil {
            item.hasStoredRichFormatting = true
        }
        return item
    }

    public func withStoredRichFormatting(_ hasRichFormatting: Bool) -> ClipboardItem {
        var item = self
        item.hasStoredRichFormatting = hasRichFormatting
        return item
    }

    public func lightweightSummary() -> ClipboardItem {
        var summary = self
        summary.hasStoredRichFormatting = hasRichFormatting
        summary.rtfData = nil
        summary.htmlData = nil
        if let textContent, textContent.utf8.count > 4_096 || hasRichFormatting {
            summary.textContent = nil
        }
        summary.normalizedSearchText = String(normalizedSearchText.prefix(2_048))
        return summary
    }

    private static func boundedRepresentation(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty, data.count <= ClipboardCaptureLimits.maxRichRepresentationBytes else { return nil }
        return data
    }

    public static func browserURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    public init(
        id: UUID, kind: ClipboardItemKind, createdAt: Date, lastUsedAt: Date, isPinned: Bool,
        sourceAppName: String?, sourceAppBundleID: String?, textContent: String?, previewText: String,
        normalizedSearchText: String, filePaths: [String], imageBlobFilename: String?, imageWidth: Int?,
        imageHeight: Int?, imageByteCount: Int?, contentHash: String, characterCount: Int, colorHex: String?,
        hasStoredRichFormatting: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.sourceAppName = sourceAppName
        self.sourceAppBundleID = sourceAppBundleID
        self.textContent = textContent
        self.previewText = previewText
        self.normalizedSearchText = normalizedSearchText
        self.filePaths = filePaths
        self.imageBlobFilename = imageBlobFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageByteCount = imageByteCount
        self.contentHash = contentHash
        self.characterCount = characterCount
        self.colorHex = colorHex
        self.hasStoredRichFormatting = hasStoredRichFormatting
    }

    public static func makeText(
        _ rawText: String, sourceAppName: String? = nil, sourceAppBundleID: String? = nil, now: Date = Date(),
        rtfData: Data? = nil, htmlData: Data? = nil
    ) -> ClipboardItem? {
        guard rawText.utf8.count <= ClipboardCaptureLimits.maxTextBytes,
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let color = ClipboardColorParser.normalizedHex(from: trimmed)
        let isLink = browserURL(from: trimmed) != nil
        let rtf = boundedRepresentation(rtfData)
        let html = boundedRepresentation(htmlData)
        let hashData = rtf != nil || html != nil
            ? (try? JSONEncoder().encode([Data(rawText.utf8), rtf ?? Data(), html ?? Data()])) ?? Data(rawText.utf8)
            : Data(rawText.utf8)
        return build(kind: color != nil ? .color : (isLink ? .link : .text), data: hashData,
                     text: rawText, preview: rawText, color: color, sourceName: sourceAppName,
                     sourceID: sourceAppBundleID, now: now).withRichFormatting(rtfData: rtf, htmlData: html)
    }

    public static func makeImage(
        pngOrCompressedData: Data, width: Int, height: Int, blobExtension: String = "png",
        sourceAppName: String? = nil, sourceAppBundleID: String? = nil, now: Date = Date()
    ) -> ClipboardItem? {
        guard !pngOrCompressedData.isEmpty, pngOrCompressedData.count <= ClipboardCaptureLimits.maxImageBytes,
              width > 0, height > 0, !blobExtension.isEmpty, blobExtension.utf8.count <= 16,
              blobExtension.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return build(kind: .image, data: pngOrCompressedData, preview: "", imageExtension: blobExtension,
                     width: width, height: height, sourceName: sourceAppName, sourceID: sourceAppBundleID, now: now)
    }

    public static func makeFiles(
        _ paths: [String], sourceAppName: String? = nil, sourceAppBundleID: String? = nil, now: Date = Date()
    ) -> ClipboardItem? {
        let normalized = Set(paths.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }).sorted()
        guard !normalized.isEmpty else { return nil }
        let data = (try? JSONEncoder().encode(normalized)) ?? Data()
        return build(kind: .file, data: data, preview: normalized.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "),
                     paths: normalized, sourceName: sourceAppName, sourceID: sourceAppBundleID, now: now)
    }

    public static func makeNormalizedSearchText(
        textContent: String?,
        previewText: String,
        filePaths: [String],
        sourceAppName: String?,
        sourceAppBundleID: String?
    ) -> String {
        ([textContent ?? previewText] + filePaths + [sourceAppName ?? "", sourceAppBundleID ?? ""])
            .joined(separator: " ")
            .lowercased()
    }

    private static func build(
        kind: ClipboardItemKind, data: Data, text: String? = nil, preview: String, paths: [String] = [],
        color: String? = nil, imageExtension: String? = nil, width: Int? = nil, height: Int? = nil,
        sourceName: String?, sourceID: String?, now: Date
    ) -> ClipboardItem {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let boundedPreview = preview.prefix(1_024)
        let singleLine = boundedPreview.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let search = makeNormalizedSearchText(
            textContent: text,
            previewText: preview,
            filePaths: paths,
            sourceAppName: sourceName,
            sourceAppBundleID: sourceID
        )
        return ClipboardItem(id: UUID(), kind: kind, createdAt: now, lastUsedAt: now, isPinned: false,
                             sourceAppName: sourceName, sourceAppBundleID: sourceID, textContent: text,
                             previewText: String(singleLine.prefix(240)), normalizedSearchText: search, filePaths: paths,
                             imageBlobFilename: imageExtension.map { "\(hash).\($0)" }, imageWidth: width, imageHeight: height,
                             imageByteCount: kind == .image ? data.count : nil, contentHash: hash,
                             characterCount: text?.count ?? 0, colorHex: color)
    }
}

public enum ClipboardColorParser {
    public static func normalizedHex(from text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") {
            let digits = String(value.dropFirst())
            guard [3, 6, 8].contains(digits.count), digits.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { return nil }
            let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits.prefix(6))
            return "#" + expanded.uppercased()
        }
        guard let opening = value.firstIndex(of: "("), value.last == ")" else { return nil }
        let function = String(value[..<opening])
        let parts = value[value.index(after: opening)..<value.index(before: value.endIndex)]
            .split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if function == "rgb" || function == "rgba" {
            guard parts.count == (function == "rgb" ? 3 : 4) else { return nil }
            let components = parts.prefix(3).compactMap(Double.init)
            guard components.count == 3, components.allSatisfy({ $0.isFinite && (0...255).contains($0) && $0.rounded() == $0 }) else { return nil }
            if function == "rgba" {
                guard let alpha = Double(parts[3]), alpha.isFinite, (0...1).contains(alpha) else { return nil }
            }
            return hex(components)
        }
        guard function == "hsl", parts.count == 3, parts[1].hasSuffix("%"), parts[2].hasSuffix("%"),
              let hue = Double(parts[0]), let saturation = Double(parts[1].dropLast()), let lightness = Double(parts[2].dropLast()),
              hue.isFinite, (0...360).contains(hue), (0...100).contains(saturation), (0...100).contains(lightness) else { return nil }
        let chroma = (1 - abs(2 * lightness / 100 - 1)) * saturation / 100
        let sector = hue / 60
        let secondary = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
        let triples = [[chroma, secondary, 0], [secondary, chroma, 0], [0, chroma, secondary],
                       [0, secondary, chroma], [secondary, 0, chroma], [chroma, 0, secondary]]
        let offset = lightness / 100 - chroma / 2
        return hex(triples[min(Int(sector), 5)].map { ($0 + offset) * 255 })
    }

    public static func rgbComponents(fromHex hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard hex.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#"),
              let normalized = normalizedHex(from: hex), let number = UInt32(normalized.dropFirst(), radix: 16) else { return nil }
        return (UInt8((number >> 16) & 255), UInt8((number >> 8) & 255), UInt8(number & 255))
    }

    private static func hex(_ values: [Double]) -> String {
        "#" + values.map { String(format: "%02X", Int($0.rounded())) }.joined()
    }
}

public enum ClipboardPrivacyPolicy {
    public static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "Pasteboard generator type"
    ]
    public static let defaultSensitiveBundleIDs: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.dashlane.Dashlane", "com.lastpass.LastPass", "in.sinew.Enpass-Desktop"
    ]
    public static let internalMarkerType = "com.leeinx.saum.clipboard.internal"

    public static func shouldIgnore(
        pasteboardTypes: Set<String>, sourceBundleID: String?, excludedBundleIDs: Set<String>, ignoreConcealed: Bool
    ) -> Bool {
        if pasteboardTypes.contains(internalMarkerType) { return true }
        if ignoreConcealed && !pasteboardTypes.isDisjoint(with: concealedPasteboardTypes) { return true }
        return shouldIgnoreSource(sourceBundleID, excludedBundleIDs: excludedBundleIDs, ignoreConcealed: ignoreConcealed)
    }

    public static func shouldIgnoreSource(_ sourceBundleID: String?, excludedBundleIDs: Set<String>, ignoreConcealed: Bool) -> Bool {
        guard let bundle = sourceBundleID?.lowercased() else { return false }
        return excludedBundleIDs.contains { $0.lowercased() == bundle }
            || (ignoreConcealed && defaultSensitiveBundleIDs.contains { $0.lowercased() == bundle })
    }
}

/// A local capture heuristic. Scan a bounded UTF-8 prefix without retaining matches.
public enum ClipboardSensitivePatternDetector {
    private static let blockSize = 4 * 1024
    private static let keyLabels = ["", "RSA ", "EC ", "DSA ", "OPENSSH ", "ENCRYPTED "].map { Array(($0 + "PRIVATE KEY-----").utf8) }
    private static let githubPrefixes = ["ghp_", "gho_", "ghu_", "ghs_", "ghr_"].map { Array($0.utf8) }
    private struct ScanCursor {
        let bytes: String.UTF8View
        let end: String.Index
        let clean: Bool
        var index: String.Index
        var sawInvisible = false
        var byte: UInt8? { index < end ? bytes[index] : nil }
        var truncatedToken: Bool { index == end && end < bytes.endIndex && isTokenByte(bytes[end]) }

        init(_ bytes: String.UTF8View, clean: Bool) {
            self.bytes = bytes
            self.clean = clean
            index = bytes.startIndex
            end = bytes.index(index, offsetBy: ClipboardCaptureLimits.maxTextBytes, limitedBy: bytes.endIndex) ?? bytes.endIndex
            skipInvisible()
        }
        mutating func advance() {
            bytes.formIndex(after: &index)
            skipInvisible()
        }
        private mutating func skipInvisible() {
            while let byte, byte == 0xE2 || byte == 0xEF {
                let marker = bytes[index..<end].prefix(3)
                guard marker.elementsEqual([0xEF, 0xBB, 0xBF]) || marker.elementsEqual([0xE2, 0x81, 0xA0])
                    || (marker.starts(with: [0xE2, 0x80]) && marker.count == 3 && (0x8B...0x8D).contains(marker.last ?? 0)) else { break }
                sawInvisible = true
                guard clean else { break }
                index = marker.endIndex
            }
        }
        mutating func consumeToken() -> Int {
            var length = 0
            while let byte, isTokenByte(byte) {
                length += 1
                advance()
            }
            return length
        }
        mutating func take(_ expected: UInt8) -> Bool {
            guard byte == expected else { return false }
            advance()
            return true
        }
        func starts(with prefix: [UInt8]) -> Bool {
            var cursor = self
            return prefix.allSatisfy { cursor.take($0) }
        }
        func tokenPrefix(_ count: Int) -> [UInt8] {
            var cursor = self
            return (0..<count).map { _ in
                let byte = cursor.bytes[cursor.index]
                cursor.advance()
                return byte
            }
        }
    }

    public static func looksSensitive(_ text: String) -> Bool {
        var raw = ScanCursor(text.utf8, clean: false)
        if containsPattern(&raw) { return true }
        guard raw.sawInvisible else { return false }
        var cleaned = ScanCursor(text.utf8, clean: true)
        return containsPattern(&cleaned)
    }
    private static func containsPattern(_ cursor: inout ScanCursor) -> Bool {
        while cursor.index < cursor.end {
            let blockEnd = cursor.bytes.index(cursor.index, offsetBy: blockSize, limitedBy: cursor.end) ?? cursor.end
            // Finish each token and any PEM/JWT lookahead across block boundaries.
            while cursor.index < blockEnd {
                let start = cursor
                let length = cursor.consumeToken()
                guard length > 0 else {
                    cursor.advance()
                    continue
                }
                guard !cursor.truncatedToken else { return false }
                if length == 10, start.starts(with: Array("-----BEGIN".utf8)), isPrivateKeyLabel(cursor) { return true }
                if [20, 26, 39, 40, 93].contains(length), isProviderToken(start.tokenPrefix(length)[...]) { return true }
                if cursor.byte == 46, (12...1024).contains(length), length % 4 != 1,
                   isJSONObjectPrefix(start), isSignedJWT(header: start.tokenPrefix(length), remainder: cursor) { return true }
            }
        }
        return false
    }
    private static func isPrivateKeyLabel(_ remainder: ScanCursor) -> Bool {
        var cursor = remainder
        while let byte = cursor.byte, byte == 32 || byte == 9 || byte == 13 || byte == 10 { cursor.advance() }
        return cursor.index != remainder.index && keyLabels.contains { cursor.starts(with: $0) }
    }
    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }
    private static func isTokenByte(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == 45 || byte == 95 // Base64URL also permits - and _.
    }
    private static func isProviderToken(_ token: ArraySlice<UInt8>) -> Bool {
        if token.count == 20, token.starts(with: "AKIA".utf8) || token.starts(with: "ASIA".utf8) {
            return token.dropFirst(4).allSatisfy { (65...90).contains($0) || (48...57).contains($0) }
        }
        if token.count == 40, githubPrefixes.contains(where: { token.starts(with: $0) }) {
            return token.dropFirst(4).allSatisfy(isAlphanumeric)
        }
        if token.count == 93, token.starts(with: "github_pat_".utf8) {
            let body = token.dropFirst(11)
            return body.prefix(22).allSatisfy(isAlphanumeric) && body.dropFirst(22).first == 95
                && body.dropFirst(23).allSatisfy(isAlphanumeric)
        }
        if token.count == 26, token.starts(with: "glpat-".utf8) { return token.dropFirst(6).allSatisfy(isTokenByte) }
        return token.count == 39 && token.starts(with: "AIza".utf8) && token.dropFirst(4).allSatisfy(isTokenByte)
    }

    // Base64URL for an opening brace followed by a quote or JSON whitespace.
    private static func isJSONObjectPrefix(_ segment: ScanCursor) -> Bool {
        var cursor = segment
        return cursor.take(101) && (cursor.byte == 121 || cursor.byte == 119)
    }
    private static func isSignedJWT(header: [UInt8], remainder: ScanCursor) -> Bool {
        var cursor = remainder
        guard cursor.take(46), isJSONObjectPrefix(cursor) else { return false }
        let payloadLength = cursor.consumeToken()
        guard payloadLength >= 8, payloadLength % 4 != 1, cursor.take(46) else { return false }
        let signatureLength = cursor.consumeToken()
        guard signatureLength >= 16, signatureLength % 4 != 1, !cursor.truncatedToken else { return false }

        // Inspect only the bounded header. Never decode claims or verify signatures.
        var encoded = String(decoding: header, as: UTF8.self)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - header.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let algorithm = fields["alg"] as? String else { return false }
        return !algorithm.isEmpty && algorithm.lowercased() != "none"
    }
}

public enum ClipboardCaptureLimits {
    public static let maxRichRepresentationBytes = 256 * 1024
    public static let maxTextBytes = 512 * 1024
    public static let maxImageBytes = 10 * 1024 * 1024
    public static let maxTotalImageDiskBytes = 150 * 1024 * 1024
    public static let allowedHistoryCounts = [50, 100, 200, 500]
}

public enum ClipboardSearchEngine {
    private enum ASCIIMatchResult {
        case matched(Int)
        case noMatch
        case fallback
    }

    public static func searchWords(from query: String) -> [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func matchScore(words: [String], in text: String) -> Int? {
        guard !words.isEmpty else { return 0 }
        switch matchScoreASCII(words: words, in: text) {
        case .matched(let score):
            return score
        case .noMatch:
            return nil
        case .fallback:
            break
        }
        var score = 0
        for word in words {
            guard let value = matchGrapheme(word, in: text) else { return nil }
            score += value
        }
        return score
    }

    public static func filter(_ items: [ClipboardItem], query: String, category: ClipboardFilterCategory) -> [ClipboardItem] {
        let words = searchWords(from: query)
        if words.isEmpty {
            return items.filter { matches($0, category: category) }.sorted { precedes($0, $1) }
        }
        return items.compactMap { item -> (ClipboardItem, Int)? in
            guard matches(item, category: category),
                  let score = matchScore(words: words, in: item.normalizedSearchText) else { return nil }
            return (item, score)
        }.sorted { left, right in
            precedes(left.0, right.0, leftScore: left.1, rightScore: right.1)
        }.map(\.0)
    }

    public static func uuidPrecedes(_ lhs: UUID, _ rhs: UUID) -> Bool {
        withUnsafeBytes(of: lhs.uuid) { left in
            withUnsafeBytes(of: rhs.uuid) { right in
                guard let lBase = left.baseAddress, let rBase = right.baseAddress else { return false }
                return memcmp(lBase, rBase, 16) < 0
            }
        }
    }

    private static func matches(_ item: ClipboardItem, category: ClipboardFilterCategory) -> Bool {
        category == .all || (category == .pinned ? item.isPinned : category.rawValue == item.kind.rawValue)
    }

    private static func precedes(
        _ left: ClipboardItem,
        _ right: ClipboardItem,
        leftScore: Int? = nil,
        rightScore: Int? = nil
    ) -> Bool {
        if left.isPinned != right.isPinned { return left.isPinned }
        if let leftScore, let rightScore, leftScore != rightScore { return leftScore > rightScore }
        if left.lastUsedAt != right.lastUsedAt { return left.lastUsedAt > right.lastUsedAt }
        return uuidPrecedes(left.id, right.id)
    }

    private static func matchScoreASCII(words: [String], in text: String) -> ASCIIMatchResult {
        text.utf8.withContiguousStorageIfAvailable { textBytes in
            guard isASCII(textBytes) else { return .fallback }
            var total = 0
            for word in words {
                let wordOutcome: ASCIIMatchResult = word.utf8.withContiguousStorageIfAvailable { wordBytes in
                    guard isSearchableASCIIWord(wordBytes) else { return .fallback }
                    guard let value = matchASCII(wordBytes, in: textBytes) else { return .noMatch }
                    return .matched(value)
                } ?? .fallback
                switch wordOutcome {
                case .matched(let value):
                    total += value
                case .noMatch:
                    return .noMatch
                case .fallback:
                    return .fallback
                }
            }
            return .matched(total)
        } ?? .fallback
    }

    private static func isASCII(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        for byte in bytes where byte >= 0x80 {
            return false
        }
        return true
    }

    private static func isSearchableASCIIWord(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        for byte in bytes where byte >= 0x80 || byte == 0x0A || byte == 0x0D {
            return false
        }
        return true
    }

    private static func matchASCII(
        _ word: UnsafeBufferPointer<UInt8>,
        in text: UnsafeBufferPointer<UInt8>
    ) -> Int? {
        guard !word.isEmpty else { return 100 }
        guard let wordBase = word.baseAddress,
              let textBase = text.baseAddress,
              text.count >= word.count else {
            return nil
        }
        if memcmp(textBase, wordBase, word.count) == 0 { return 100 }
        if memmem(textBase, text.count, wordBase, word.count) != nil { return 60 }
        let rawBase = UnsafeRawPointer(textBase)
        var offset = 0
        for byte in word {
            let remaining = text.count - offset
            guard remaining > 0,
                  let found = memchr(textBase.advanced(by: offset), Int32(byte), remaining) else {
                return nil
            }
            offset = rawBase.distance(to: found) + 1
        }
        return 10
    }

    private static func matchGrapheme(_ word: String, in text: String) -> Int? {
        if text.hasPrefix(word) { return 100 }
        if text.contains(word) { return 60 }
        var cursor = text.startIndex
        for character in word {
            guard let found = text[cursor...].firstIndex(of: character) else { return nil }
            cursor = text.index(after: found)
        }
        return 10
    }
}

public struct ClipboardProgressiveTextBuffer: Sendable {
    public static let initialChunkLimit = 8_192
    public static let nextChunkLimit = 16_384

    public let fullText: String
    public let totalUTF8Bytes: Int
    public private(set) var loadedEndIndex: String.Index
    public private(set) var loadedUTF8Bytes = 0
    public private(set) var isComplete: Bool

    public init(fullText: String) {
        self.fullText = fullText
        totalUTF8Bytes = fullText.utf8.count
        loadedEndIndex = fullText.startIndex
        isComplete = fullText.isEmpty
    }

    public mutating func loadInitial() -> String {
        guard loadedEndIndex == fullText.startIndex else { return "" }
        return load(limit: Self.initialChunkLimit)
    }

    public mutating func loadNextChunk() -> String? {
        guard !isComplete else { return nil }
        return load(limit: Self.nextChunkLimit)
    }

    public mutating func loadAllRemaining() -> String? {
        guard !isComplete else { return nil }
        let chunk = String(fullText[loadedEndIndex...])
        loadedEndIndex = fullText.endIndex
        loadedUTF8Bytes += chunk.utf8.count
        isComplete = true
        return chunk
    }

    public mutating func upgrade(to newFullText: String, preserveFullLoad: Bool) -> (initial: String, remaining: String?) {
        self = ClipboardProgressiveTextBuffer(fullText: newFullText)
        let initial = loadInitial()
        let remaining = preserveFullLoad ? loadAllRemaining() : nil
        return (initial, remaining)
    }

    private mutating func load(limit: Int) -> String {
        var endIndex = loadedEndIndex
        var lastNewline: String.Index?
        var lastNewlineOffset = 0
        var scanned = 0
        while endIndex < fullText.endIndex, scanned < limit {
            let character = fullText[endIndex]
            fullText.formIndex(after: &endIndex)
            scanned += 1
            if character == "\n" {
                lastNewline = endIndex
                lastNewlineOffset = scanned
            }
        }
        if endIndex < fullText.endIndex, let lastNewline, scanned - lastNewlineOffset <= 512,
           lastNewlineOffset >= limit - 512 {
            endIndex = lastNewline
        }
        let chunk = String(fullText[loadedEndIndex..<endIndex])
        loadedEndIndex = endIndex
        loadedUTF8Bytes += chunk.utf8.count
        isComplete = endIndex == fullText.endIndex
        return chunk
    }
}

public enum ClipboardPanelAnchorKind: Sendable, Equatable {
    case textCaret
    case focusedInput
    case mousePointer
    case screenFallback
}

public struct ClipboardPanelAnchor: Sendable, Equatable {
    public let rect: CGRect
    public let kind: ClipboardPanelAnchorKind

    public init(rect: CGRect, kind: ClipboardPanelAnchorKind) {
        self.rect = rect
        self.kind = kind
    }
}

public struct ClipboardPanelPlacementResult: Sendable, Equatable {
    public let origin: CGPoint
    public let placedBelowAnchor: Bool

    public init(origin: CGPoint, placedBelowAnchor: Bool) {
        self.origin = origin
        self.placedBelowAnchor = placedBelowAnchor
    }
}

public enum ClipboardPanelPlacement {
    /// Converts a macOS Accessibility / CoreGraphics top-left global rect into AppKit bottom-left screen coordinates.
    public static func appKitRect(fromAccessibilityRect axRect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: axRect.minX,
            y: primaryScreenMaxY - axRect.maxY,
            width: axRect.width,
            height: axRect.height
        )
    }

    public static func isUsableCaretRect(_ appKitRect: CGRect, screenFrames: [CGRect]) -> Bool {
        guard appKitRect.minX.isFinite, appKitRect.minY.isFinite,
              appKitRect.width.isFinite, appKitRect.height.isFinite,
              appKitRect.width >= 0, appKitRect.height >= 1,
              appKitRect.height <= 400,
              appKitRect != .zero else {
            return false
        }
        let probe = CGRect(
            x: appKitRect.minX - 4,
            y: appKitRect.minY - 4,
            width: max(appKitRect.width, 1) + 8,
            height: max(appKitRect.height, 1) + 8
        )
        return screenFrames.contains { $0.intersects(probe) }
    }

    public static func isUsableFocusedInputRect(_ appKitRect: CGRect, screenFrames: [CGRect]) -> Bool {
        guard appKitRect.minX.isFinite, appKitRect.minY.isFinite,
              appKitRect.width >= 16, appKitRect.height >= 12,
              appKitRect.width <= 960, appKitRect.height <= 260 else {
            return false
        }
        return screenFrames.contains { $0.intersects(appKitRect) }
    }

    public static func placement(
        panelSize: CGSize,
        anchor: ClipboardPanelAnchor,
        visibleFrame: CGRect,
        gap: CGFloat = 10,
        edgeInset: CGFloat = 12
    ) -> ClipboardPanelPlacementResult {
        let minX = visibleFrame.minX + edgeInset
        let maxX = max(minX, visibleFrame.maxX - edgeInset - panelSize.width)
        let minY = visibleFrame.minY + edgeInset
        let maxY = max(minY, visibleFrame.maxY - edgeInset - panelSize.height)

        let preferredX: CGFloat = switch anchor.kind {
        case .textCaret, .mousePointer:
            anchor.rect.minX - 24
        case .focusedInput:
            anchor.rect.minX
        case .screenFallback:
            visibleFrame.midX - panelSize.width * 0.5
        }
        let x = min(max(preferredX, minX), maxX)

        if anchor.kind == .screenFallback {
            let fallbackY = visibleFrame.maxY - panelSize.height - 90
            return ClipboardPanelPlacementResult(
                origin: CGPoint(x: x, y: min(max(fallbackY, minY), maxY)),
                placedBelowAnchor: true
            )
        }

        let belowY = anchor.rect.minY - gap - panelSize.height
        if belowY >= minY {
            return ClipboardPanelPlacementResult(
                origin: CGPoint(x: x, y: min(belowY, maxY)),
                placedBelowAnchor: true
            )
        }

        let aboveY = anchor.rect.maxY + gap
        if aboveY <= maxY {
            return ClipboardPanelPlacementResult(
                origin: CGPoint(x: x, y: max(aboveY, minY)),
                placedBelowAnchor: false
            )
        }

        let spaceBelow = anchor.rect.minY - minY
        let spaceAbove = visibleFrame.maxY - edgeInset - anchor.rect.maxY
        let preferBelow = spaceBelow >= spaceAbove
        let candidateY = preferBelow ? belowY : aboveY
        return ClipboardPanelPlacementResult(
            origin: CGPoint(x: x, y: min(max(candidateY, minY), maxY)),
            placedBelowAnchor: preferBelow
        )
    }
}
