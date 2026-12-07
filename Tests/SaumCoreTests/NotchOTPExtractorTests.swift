import XCTest
@testable import SaumCore

final class NotchOTPExtractorTests: XCTestCase {
    func testChineseAndEnglishCodes() {
        let messages = [
            ("【银行】您的验证码是482910，请勿泄露。", "482910"),
            ("动态码：8172", "8172"),
            ("校验码 91827364", "91827364"),
            ("确认码：78451", "78451"),
            ("安全码 625819", "625819"),
            ("登录 284619", "284619"),
            ("登陆：827364", "827364"),
            ("Your verification code is 482910. Do not share it.", "482910"),
            ("Apple ID Code: 482910", "482910"),
            ("Your iCloud verification code is: 827364", "827364"),
            ("OTP: 123-456", "123-456"),
            ("Use 839271 to authenticate", "839271"),
            ("Your passcode is 174829", "174829"),
            ("PIN: 9182", "9182"),
            ("验证码为123456，5分钟内有效", "123456")
        ]
        for (message, expected) in messages {
            XCTAssertEqual(NotchOTPExtractor.extract(from: message), expected, message)
        }
    }

    func testFalsePositives() {
        let messages = [
            "", "   ", "482910", "Your code costs $1234", "验证码服务 ￥5000", "code price $ 1234",
            "verification 5000元", "code for 2024", "code for 2030", "2026-12-07", "code 12/07/2026",
            "verification call 13800138000", "code phone: 5551234", "code tracking: 12345678",
            "code order ID: 12345678", "验证码订单号：12345678", "code AB123456", "code 123456789",
            "code +1234567", "code 123.4567", "PIN 123", "decode 123456", "code 5000 USD", "code 20261207",
            "验证码日期20261207", "verification 555-123-4567", "code tracking number 12345678"
        ]
        for message in messages {
            XCTAssertNil(NotchOTPExtractor.extract(from: message), message)
        }
        for year in 2024...2030 {
            XCTAssertNil(NotchOTPExtractor.extract(from: "verification code \(year)"))
        }
    }

    func testPrivacyAndNearestContext() {
        XCTAssertNil(NotchOTPExtractor.extract(from: "OTP: 482910", hidePreview: true))
        XCTAssertEqual(NotchOTPExtractor.extract(from: "Order ID: 12345678. Your OTP is 482910"), "482910")
        XCTAssertEqual(NotchOTPExtractor.extract(from: "验证码2026，实际验证码是482910"), "482910")
        XCTAssertNil(NotchOTPExtractor.extract(from: "code " + String(repeating: " ", count: 40) + "482910"))
    }
}
