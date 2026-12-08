import Foundation

public enum NotchOTPExtractor {
    private static let contextRegex = try! NSRegularExpression(
        pattern: #"验证码|动态码|校验码|确认码|安全码|登录|登陆|\b(?:code|otp|passcode|pin|verification|authenticate)\b"#,
        options: .caseInsensitive
    )
    private static let candidateRegex = try! NSRegularExpression(
        pattern: #"(?<![\p{Latin}\d$￥¥€£.+/-])(?:\d{3}-\d{3}|\d{4,8})(?![\p{Latin}\d/-]|\.\d)"#
    )
    private static let dateRegex = try! NSRegularExpression(pattern: #"^(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])$"#)
    private static let rejectedPrefixRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:[$￥¥€£]\s*|(?:order|tracking|invoice|phone|tel|订单|快递|运单|金额|电话)[^\d\n]{0,12})$"#
    )
    private static let rejectedSuffixRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:元|美元|人民币|年|月|日|USD|CNY|EUR)"#,
        options: .caseInsensitive
    )

    public static func extract(from text: String, hidePreview: Bool = false) -> String? {
        guard !hidePreview, !text.isEmpty else { return nil }
        let source = text as NSString
        let range = NSRange(location: 0, length: source.length)
        let keywords = contextRegex.matches(in: text, range: range)
        var best: (code: String, distance: Int)?
        for candidate in candidateRegex.matches(in: text, range: range) {
            let code = source.substring(with: candidate.range)
            if let year = Int(code), (2024...2030).contains(year) { continue }
            if dateRegex.firstMatch(in: code, range: NSRange(location: 0, length: (code as NSString).length)) != nil { continue }
            let start = max(0, candidate.range.location - 28)
            let prefix = source.substring(with: NSRange(location: start, length: candidate.range.location - start))
            if rejectedPrefixRegex.firstMatch(
                in: prefix,
                range: NSRange(location: 0, length: (prefix as NSString).length)
            ) != nil { continue }
            let end = NSMaxRange(candidate.range)
            let suffix = source.substring(with: NSRange(location: end, length: min(8, source.length - end)))
            if rejectedSuffixRegex.firstMatch(
                in: suffix,
                range: NSRange(location: 0, length: (suffix as NSString).length)
            ) != nil { continue }
            let distance = keywords.map { keyword in
                max(0, max(candidate.range.location - NSMaxRange(keyword.range), keyword.range.location - end))
            }.min() ?? Int.max
            guard distance <= 32 else { continue }
            if distance < (best?.distance ?? Int.max) { best = (code, distance) }
        }
        return best?.code
    }
}
